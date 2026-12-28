import 'dart:async';
import 'dart:io';

import 'package:http/http.dart' as http;

import 'api_client.dart';
import 'native_player.dart';
import 'desktop_platform.dart' show isWindowsDesktop;

/// User-facing explanations only. Raw exceptions can contain signed video URLs
/// or backend response bodies and must never become the on-screen message.
enum PlaybackIssue {
  network('网络连接异常', '请检查 Wi-Fi 或移动网络，连接正常后重试。'),
  timeout('加载超时', '网络或视频响应较慢，请稍后重试。'),
  unavailable('视频暂时无法播放', '播放地址可能已失效，可以重试获取新地址，或切换其他剧集。'),
  service('播放服务暂时不可用', '请稍后重试，或先观看其他剧集。'),
  decoding('视频解析失败', '视频格式可能不受支持，可以重试或切换其他剧集。'),
  unsupportedCodec(
    '该集暂不支持播放',
    '这一集只提供当前客户端无法解码的视频编码（bytevc2），重试也无法播放，请先观看其他剧集。',
  ),
  unknown('播放失败', '请重试，或切换其他剧集。'),
  empty('暂无可播放剧集', '返回后试试其他作品。');

  final String title;
  final String message;

  const PlaybackIssue(this.title, this.message);

  /// Returns copy specific to a retained Media3 error code.
  ///
  /// [duringPlayback] means a frame was already shown, which distinguishes a
  /// playback-time decoding failure from a format that failed preparation.
  String titleFor({int? errorCode, bool duringPlayback = false}) {
    if (this != decoding) return title;
    if (errorCode == 4003 && duringPlayback) return '播放中断（解码异常）';
    return switch (errorCode) {
      2003 => '视频内容异常',
      3001 => '视频文件损坏',
      3002 => '播放清单损坏',
      3003 => '视频容器不受支持',
      3004 => '播放清单不受支持',
      4001 => '解码器初始化失败',
      4002 => '解码器查询失败',
      4004 => '设备解码能力不足',
      4005 || 5400106 => '视频格式不受支持',
      4006 => '解码器资源被占用',
      _ => title,
    };
  }

  String messageFor({int? errorCode, bool duringPlayback = false}) {
    if (this != decoding) return message;
    if (errorCode == 4003 && duringPlayback) {
      return '播放过程中解码器发生异常，请重试或切换其他剧集。';
    }
    return switch (errorCode) {
      2003 => '播放服务返回的内容不是有效视频，请稍后重试，或切换其他剧集。',
      3001 => '视频容器数据异常，无法继续播放，请切换其他剧集。',
      3002 => '播放清单数据异常，无法继续播放，请稍后重试或切换其他剧集。',
      3003 => '当前播放器不支持这个视频的容器格式，请切换其他剧集。',
      3004 => '当前播放器不支持这个播放清单格式，请切换其他剧集。',
      4001 => '无法启动视频解码器，请重试，或切换其他剧集。',
      4002 => '无法确认设备是否支持当前视频格式，请重试，或切换其他剧集。',
      4004 => '当前视频超出了设备的解码能力，请切换其他剧集。',
      4005 || 5400106 => '视频格式可能不受支持，可以重试或切换其他剧集。',
      4006 => '视频解码资源被系统回收或正被其他应用占用，请关闭其他播放后重试，或切换其他剧集。',
      _ => message,
    };
  }

  /// 预编译核心编码门的拒绝文案：上游这一集只给了 bytevc2，
  /// 没有可解码的版本。它和普通 500 同状态码，只能按文案区分；
  /// `test/rust_host_integration_test.dart` 钉住了两侧一致。
  static const unsupportedCodecError = '该视频暂不支持播放';

  /// 结论是确定的：换地址、换档位重试都拿不到能解码的流。
  bool get retryable => this != unsupportedCodec;

  /// A Windows decoder failure before the first frame can use the existing
  /// silent retry to ask VOD for a different codec. Network errors cannot.
  static bool needsCodecFallback(Object error) =>
      isWindowsDesktop &&
      error is NativePlaybackException &&
      error.isVideoDecoderError &&
      fromError(error) == decoding;

  static PlaybackIssue fromError(Object error) {
    if (error is ApiException && error.message == unsupportedCodecError) {
      return unsupportedCodec;
    }
    if (error is TimeoutException) return timeout;
    if (error is NativePlaybackException) {
      final status = error.httpStatusCode;
      // The native crypto reader also reports successful 200/206 responses.
      // Those describe the last transfer, not the cause of a decoder failure.
      if (status != null && status >= 400 && status <= 599) {
        return _fromHttpStatus(status);
      }
      // Media3 and HarmonyOS AVPlayer codes retained by the native bridge.
      return switch (error.errorCode ?? 0) {
        2001 => network, // IO_NETWORK_CONNECTION_FAILED
        2002 => timeout, // IO_NETWORK_CONNECTION_TIMEOUT
        2004 || 2005 => unavailable, // HTTP status / missing file
        2003 || >= 3001 && <= 3004 || >= 4001 && <= 4006 => decoding,
        5400106 => decoding, // AVPlayer: unsupported format
        _ => unknown,
      };
    }
    if (error is ApiException) {
      if (error.statusCode case final int status) {
        return _fromHttpStatus(status);
      }
      return error.message == '获取播放地址失败' ? unavailable : service;
    }
    if (error is http.ClientException) {
      // API calls use a local backend. A refused loopback connection says
      // nothing about whether Wi-Fi or mobile data is connected.
      final host = error.uri?.host;
      if (host == '127.0.0.1' || host == 'localhost' || host == '::1') {
        return service;
      }
      return network;
    }
    if (error is SocketException) return network;
    return unknown;
  }

  static PlaybackIssue _fromHttpStatus(int status) => switch (status) {
    408 || 504 => timeout,
    429 || >= 500 && <= 599 => service,
    401 || 403 || 404 || 410 || 416 => unavailable,
    _ => unknown,
  };
}
