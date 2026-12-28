import 'package:flutter/foundation.dart';
import 'package:flutter/services.dart';

class PipService {
  PipService._(this._channel) : _isAndroid = _isAndroidPlatform {
    _channel.setMethodCallHandler(handlePlatformCall);
  }

  @visibleForTesting
  PipService.forTesting(MethodChannel channel, {bool Function()? isAndroid})
    : _channel = channel,
      _isAndroid = isAndroid ?? _isAndroidPlatform {
    _channel.setMethodCallHandler(handlePlatformCall);
  }

  static final PipService instance = PipService._(
    const MethodChannel('app/pip'),
  );

  static bool _isAndroidPlatform() =>
      !kIsWeb && defaultTargetPlatform == TargetPlatform.android;

  final MethodChannel _channel;
  final bool Function() _isAndroid;
  bool? _supported;
  Future<bool>? _supportedRequest;

  final ValueNotifier<bool> inPictureInPicture = ValueNotifier<bool>(false);

  Future<bool> supported() {
    if (!_isAndroid()) return Future<bool>.value(false);
    final cached = _supported;
    if (cached != null) return Future<bool>.value(cached);
    return _supportedRequest ??= _querySupported().then((value) {
      _supported = value;
      _supportedRequest = null;
      return value;
    });
  }

  Future<bool> _querySupported() async {
    try {
      return await _channel.invokeMethod<bool>('supported') ?? false;
    } on PlatformException {
      return false;
    } on MissingPluginException {
      return false;
    }
  }

  Future<bool> update({
    required bool auto,
    required int width,
    required int height,
    Rect? sourceRect,
  }) async {
    if (!_isAndroid() || width <= 0 || height <= 0) return false;
    final dimensions = clampPipDimensions(width, height);
    try {
      return await _channel.invokeMethod<bool>('update', {
            'auto': auto,
            'width': dimensions.width,
            'height': dimensions.height,
            if (sourceRect != null)
              'sourceRect': {
                'left': sourceRect.left.round(),
                'top': sourceRect.top.round(),
                'right': sourceRect.right.round(),
                'bottom': sourceRect.bottom.round(),
              },
          }) ??
          false;
    } on PlatformException {
      return false;
    } on MissingPluginException {
      return false;
    }
  }

  Future<bool> enter({
    required bool auto,
    required int width,
    required int height,
    Rect? sourceRect,
  }) async {
    if (!await update(
      auto: auto,
      width: width,
      height: height,
      sourceRect: sourceRect,
    )) {
      return false;
    }
    try {
      return await _channel.invokeMethod<bool>('enter') ?? false;
    } on PlatformException {
      return false;
    } on MissingPluginException {
      return false;
    }
  }

  @visibleForTesting
  Future<Object?> handlePlatformCall(MethodCall call) async {
    if (call.method == 'changed' && call.arguments is bool) {
      inPictureInPicture.value = call.arguments as bool;
      return null;
    }
    throw MissingPluginException('Unsupported PiP callback: ${call.method}');
  }

  @visibleForTesting
  void resetForTesting() {
    _supported = null;
    _supportedRequest = null;
    inPictureInPicture.value = false;
  }

  @visibleForTesting
  void disposeForTesting() {
    _channel.setMethodCallHandler(null);
    inPictureInPicture.dispose();
  }
}

({int width, int height}) clampPipDimensions(int width, int height) {
  if (width <= 0 || height <= 0) return (width: width, height: height);
  final ratio = width / height;
  if (ratio < 100 / 239) return (width: 100, height: 239);
  if (ratio > 239 / 100) return (width: 239, height: 100);
  return (width: width, height: height);
}

({int width, int height}) pipDisplayDimensions(
  int width,
  int height,
  int rotationCorrection,
) {
  if (rotationCorrection == 90 || rotationCorrection == 270) {
    return (width: height, height: width);
  }
  return (width: width, height: height);
}
