// Explicit debug-only entrypoint: starts the unmodified original application.
// No diagnostic screen or production menu is added. Normal main has no hooks.
import 'dart:async';
import 'dart:convert';
import 'dart:developer' as developer;
import 'dart:io';
import 'dart:ui' as ui;

import 'package:flutter/foundation.dart';
import 'package:flutter/material.dart';
import 'package:flutter/services.dart';
import 'package:fqapp/main.dart' as original;
import 'package:fqapp/models/media_item.dart';
import 'package:fqapp/pages/settings_page.dart';
import 'package:fqapp/pages/about_page.dart';
import 'package:fqapp/pages/multi_device_sync_page.dart';
import 'package:fqapp/pages/pdf_reader_page.dart';
import 'package:fqapp/pages/reader_page.dart';
import 'package:fqapp/pages/webdav_sync_page.dart';
import 'package:fqapp/services/api_client.dart';
import 'package:fqapp/services/app_theme_style.dart';
import 'package:fqapp/services/harmony_secure_key_storage.dart';
import 'package:fqapp/services/local_pdf_document.dart';
import 'package:fqapp/services/native_player.dart';
import 'package:fqapp/services/reader_device.dart';
import 'package:fqapp/services/system_tts.dart';
import 'package:fqapp/services/imported_book_store.dart';
import 'package:fqapp/services/shelf_group_store.dart';
import 'package:fqapp/services/shelf_store.dart';
import 'package:fqapp/services/sync/multi_device_sync_service.dart';
import 'package:fqapp/services/sync/sync_settings_store.dart';
import 'package:path_provider/path_provider.dart';

NativePlayer? _player;
ReaderDevice? _reader;
StreamSubscription<dynamic>? _tts;
final List<String> _ttsEvents = [];

void main() {
  if (!kDebugMode) throw StateError('Acceptance entrypoint is debug-only');
  original.main();
  developer.registerExtension('ext.fqapp.acceptance', (method, args) async {
    try {
      final value = await _run(args);
      return developer.ServiceExtensionResponse.result(jsonEncode(value));
    } catch (error) {
      // Deliberately omit URLs, keys, user text and raw exception payloads.
      return developer.ServiceExtensionResponse.result(
        jsonEncode({
          'ok': false,
          'kind': error.runtimeType.toString(),
          if (error is PlatformException) 'code': error.code,
        }),
      );
    }
  });
}

Future<Map<String, Object?>> _run(Map<String, String> args) async {
  switch (args['action']) {
    case 'secureWebDavRoundTrip':
      const storage = HarmonySecureKeyStorage();
      const key = 'fqapp.webdav.config.v1';
      const fixture =
          '{"enabled":false,"directory":"http://127.0.0.1/webdav/","username":"fixture","password":"synthetic"}';
      await storage.write(key, fixture);
      final matched = await storage.read(key) == fixture;
      await storage.delete(key);
      return {'ok': matched && await storage.read(key) == null};
    case 'secureSyncRoundTrip':
      // The multi-device sync keys must pass the native key whitelist.
      const storage = HarmonySecureKeyStorage();
      for (final key in const [
        'fqapp.multi-device-sync.config.v1',
        'fqapp.multi-device-sync.providers.v1',
      ]) {
        if (await storage.read(key) != null) {
          return {'ok': false, 'reason': 'existing sync configuration'};
        }
        const fixture = '{"provider":"webdav","password":"synthetic"}';
        await storage.write(key, fixture);
        final matched = await storage.read(key) == fixture;
        await storage.delete(key);
        if (!matched || await storage.read(key) != null) return {'ok': false};
      }
      return {'ok': true};
    case 'shelfSet':
      await _setShelf(jsonDecode(args['items']!) as List);
      return {'ok': true, 'shelf': _shelfTitles()};
    case 'shelfDump':
      return {
        'ok': true,
        'shelf': _shelfTitles(),
        'groups': ShelfGroupStore.instance.groups.values.toList(),
      };
    case 'comments':
      return _comments(args);
    case 'pdf':
      final path = await _pdfFixture();
      const renderer = MethodChannelLocalPdfRenderer();
      final page = await renderer.renderPage(
        path,
        pageIndex: 1,
        targetWidth: 900,
      );
      final codec = await ui.instantiateImageCodec(page.bytes);
      final frame = await codec.getNextFrame();
      return {
        'ok': true,
        'pages': await renderer.pageCount(path),
        'width': frame.image.width,
        'height': frame.image.height,
      };
    case 'voices':
      return {
        'ok': true,
        'engines': (await SystemTts.engines()).engines.length,
        'voices': [
          for (final voice in await SystemTts.voices())
            '${voice.name}:${voice.label}',
        ],
      };
    case 'ttsPreview':
      await SystemTts.preview(
        prefs: SystemTtsPreferences(rate: 1.2, voice: args['voice']),
      );
    case 'host':
      // Drives one user-visible host dialog; only shapes are reported.
      return _host(args);
    case 'webdavPreview':
    case 'webdavConnect':
    case 'webdavSync':
    case 'webdavStop':
      return _webdav(args);
    case 'uiPage':
      final navigator = _navigator();
      navigator.popUntil((route) => route.isFirst);
      final page = switch (args['page']) {
        'settings' => const SettingsPage(),
        'about' => const AboutPage(),
        'webdav' => const WebDavSyncPage(),
        'sync' => const MultiDeviceSyncPage(),
        'reader' => await _readerFixture(),
        'onlineReader' => await _onlineReader(args),
        'pdf' => PdfReaderPage(
          bookId: 'local_acceptance_pdf',
          title: 'PDF 验证',
          filePath: await _pdfFixture(),
          initialPageCount: 1,
        ),
        'home' => null,
        _ => throw ArgumentError('Unsupported UI page'),
      };
      if (page != null) {
        unawaited(
          navigator.push(MaterialPageRoute<void>(builder: (_) => page)),
        );
      }
    case 'uiOrientation':
      await const MethodChannel('fqapp/display').invokeMethod<void>(
        'setOrientation',
        {'orientation': args['orientation'] ?? 'restore'},
      );
    case 'uiStyle':
      await AppThemeStyleStore.instance.select(
        args['style'] == 'classic'
            ? AppThemeStyle.classic
            : AppThemeStyle.archive,
      );
    case 'uiMetrics':
      final view = WidgetsBinding.instance.platformDispatcher.views.first;
      return {
        'ok': true,
        'physicalWidth': view.physicalSize.width,
        'physicalHeight': view.physicalSize.height,
        'density': view.devicePixelRatio,
        'logicalWidth': view.physicalSize.width / view.devicePixelRatio,
        'logicalHeight': view.physicalSize.height / view.devicePixelRatio,
        'native': await const MethodChannel(
          'fqapp/display',
        ).invokeMethod<Object?>('cutoutInsets'),
      };
    case 'playerStart':
      await _player?.dispose();
      final encrypted = args['encrypted'] == 'true';
      final player = _player = NativePlayer();
      player.audioOnly = args['audio'] == 'true';
      final name = args['audio'] == 'true'
          ? 'audio-encrypted'
          : encrypted
          ? 'encrypted'
          : 'clear';
      await player.create(
        'http://127.0.0.1:19090/$name.mp4',
        encrypted ? '00112233445566778899aabbccddeeff' : '',
      );
      await player.play();
    case 'playerPause':
      await _player!.pause();
    case 'playerResume':
      await _player!.play();
    case 'playerSeek':
      await _player!.seek(
        Duration(milliseconds: int.parse(args['positionMs']!)),
      );
    case 'playerRate':
      await _player!.setRate(double.parse(args['rate']!));
    case 'playerDispose':
      await _player?.dispose();
      _player = null;
    case 'readerStart':
      _reader ??= ReaderDevice();
      final status = await _reader!.start(followSystem: false, brightness: 0.4);
      if (status == null ||
          status.systemBrightness == null ||
          (status.systemBrightness! - 0.4).abs() > 0.02) {
        return {
          'ok': false,
          'readerStatus': status != null,
          'brightness': status?.systemBrightness,
        };
      }
      if (!await _reader!.setBrightness(followSystem: false, brightness: 0.6)) {
        throw StateError('Reader brightness change failed');
      }
      await _reader!.keepScreenOn(true);
      await _reader!.setImmersive(true);
    case 'readerStop':
      await _reader?.close();
      _reader = null;
    case 'ttsStart':
      _ttsEvents.clear();
      _tts ??= SystemTts.events.listen((value) {
        if (value is Map && value['type'] is String) {
          _ttsEvents.add(value['type'] as String);
        }
      });
      await SystemTts.initialize(const SystemTtsPreferences());
      await SystemTts.speak('鸿蒙应用中文朗读验证。保持原来的阅读界面。', 'harmonyAcceptance');
    case 'ttsStop':
      await SystemTts.shutdown();
    case 'backgroundStart':
      await const MethodChannel(
        'fqapp/native_player',
      ).invokeMethod<void>('startListenForeground', {
        'title': 'fqapp 验证',
        'episode': '系统媒体会话',
        'playing': true,
        'hasPrev': true,
        'hasNext': true,
        'positionMs': 0,
        'durationMs': 15000,
        'speed': 1.0,
      });
    case 'backgroundStop':
      await const MethodChannel(
        'fqapp/native_player',
      ).invokeMethod<void>('stopListenForeground');
    case 'exportFixture':
      final result = await const MethodChannel('fqapp/downloads')
          .invokeMapMethod<String, Object?>('saveText', {
            'fileName': 'fq-harmony-acceptance.txt',
            'text':
                '鸿蒙移植验证\n\n第一章 原版界面\n这是公开测试文本，用于验证系统文件选择、导入和阅读。\n\n第二章 离线阅读\n离线正文应在重新启动后保持可读。\n',
          });
      if (result?['public'] != true) throw StateError('Document export failed');
    case 'importFixture':
      final book = await ImportedBookStore.instance.pickAndImport();
      if (book == null || book.chapters.length != 2) {
        throw StateError('Document import failed');
      }
      return {'ok': true, 'chapters': book.chapters.length};
    case 'status':
      break;
    default:
      throw ArgumentError('Unsupported acceptance action');
  }
  return {
    'ok': true,
    'player': _player == null
        ? null
        : {
            'playing': _player!.playing,
            'firstFrame': _player!.firstFrameRendered,
            'positionMs': _player!.position.inMilliseconds,
            'durationMs': _player!.duration.inMilliseconds,
            'width': _player!.videoWidth,
            'height': _player!.videoHeight,
            'error': _player!.lastError != null,
          },
    'ttsEvents': List<String>.of(_ttsEvents),
  };
}

/// Accepts the self-signed certificate of the loopback fixture server only.
class _LoopbackTls extends HttpOverrides {
  @override
  HttpClient createHttpClient(SecurityContext? context) =>
      super.createHttpClient(context)
        ..badCertificateCallback = (_, host, _) => host == '127.0.0.1';
}

const _fixturePrefix = '99000';

Map<String, String> _shelfTitles() => {
  for (final record in ShelfStore.instance.records())
    if (record.item.id.startsWith(_fixturePrefix))
      record.item.id: record.item.title,
};

/// Replaces only the synthetic fixture books; any other record is kept.
Future<void> _setShelf(List<dynamic> items) async {
  final shelf = ShelfStore.instance;
  await shelf.removeKeys([
    for (final record in shelf.records())
      if (record.item.id.startsWith(_fixturePrefix))
        ShelfStore.keyOf(record.item),
  ]);
  final folders = <String, String>{};
  for (final raw in items.cast<Map<String, dynamic>>()) {
    final id = raw['id'] as String;
    if (!id.startsWith(_fixturePrefix)) throw ArgumentError('Fixture id');
    final item = MediaItem(
      id: id,
      title: raw['title'] as String,
      cover: '',
      author: '',
      badge: '',
      ep: '',
      kind: 'book',
    );
    await shelf.restoreAll([
      ShelfRecord(
        item: item,
        addedAt: DateTime.fromMillisecondsSinceEpoch(raw['at'] as int),
      ),
    ]);
    if (raw['group'] case final String group) {
      folders[ShelfStore.contentKeyOf(item)] = group;
    }
  }
  if (folders.isNotEmpty) {
    await ShelfGroupStore.instance.fileIntoNamedGroups(folders);
  }
}

Future<Map<String, Object?>> _webdav(Map<String, String> args) async {
  HttpOverrides.global = _LoopbackTls();
  final service = MultiDeviceSyncService.instance;
  await service.initialize();
  final config = {
    'provider': 'webdav',
    'endpoint': 'https://127.0.0.1:19443/dav/',
    'username': args['user'] ?? 'fixture',
    'password': 'synthetic',
    'enabled': 'true',
    if (args['preferLocal'] == 'true') syncPreferLocalKey: 'true',
  };
  Map<String, Object?>? counts;
  if (args['action'] == 'webdavPreview' || args['action'] == 'webdavConnect') {
    final preview = await service.previewWebDav(config);
    counts = {
      'cloud': preview.cloudShelf,
      'local': preview.localShelf,
      'merged': preview.mergedShelf,
      'localRemovals': preview.localRemovals,
    };
    if (args['action'] == 'webdavConnect') {
      await service.configure({...config, 'webdavPreview': preview.revision});
      await service.sync();
    }
  } else if (args['action'] == 'webdavSync') {
    await service.sync();
  } else {
    await service.setAutoSync(false);
  }
  return {
    'ok': true,
    'preview': ?counts,
    'status': service.status,
    'enabled': service.enabled,
    'preferLocalPending': service.config[syncPreferLocalKey] == 'true',
    'shelf': _shelfTitles(),
  };
}

const _liveBook = '7143038691944959011';

/// Counts only: no comment text or user names leave the device.
Future<Map<String, Object?>> _comments(Map<String, String> args) async {
  final api = ApiClient.instance;
  final book = args['book'] ?? _liveBook;
  final chapter = (await api.directoryChapters(book)).expand((v) => v).first;
  final para = int.parse(args['para'] ?? '0');
  final ideas = await api.chapterIdeas(
    chapter.itemId,
    itemVersion: chapter.version,
  );
  final page = await api.paragraphComments(
    book,
    chapter.itemId,
    itemVersion: chapter.version,
    paraIndex: para,
  );
  final next = await api.paragraphComments(
    book,
    chapter.itemId,
    itemVersion: chapter.version,
    paraIndex: para,
    cursor: '${page.nextOffset}',
  );
  final comment = page.comments.reduce(
    (a, b) => a.replyCount >= b.replyCount ? a : b,
  );
  final replies = await api.paragraphCommentReplies(
    book,
    chapter.itemId,
    comment,
    paraIndex: para,
    itemVersion: chapter.version,
  );
  return {
    'ok': true,
    'ideas': ideas.isNotEmpty,
    'comments': page.comments.length,
    'withText': page.comments.where((c) => c.text.isNotEmpty).length,
    'total': page.totalCount,
    'nextPage': next.comments.length,
    'replyCount': comment.replyCount,
    'replies': replies.replies.length,
    'moreReplies': replies.hasMore,
  };
}

Future<Widget> _onlineReader(Map<String, String> args) async {
  final book = args['book'] ?? _liveBook;
  final volumes = await ApiClient.instance.directoryChapters(book);
  return ReaderPage(
    bookId: book,
    title: '在线阅读验证',
    chapters: [for (final volume in volumes) ...volume],
    startIndex: 0,
  );
}

Future<Map<String, Object?>> _host(Map<String, String> args) async {
  const downloads = MethodChannel('fqapp/downloads');
  final root = await getApplicationSupportDirectory();
  switch (args['step']) {
    case 'saveBytes':
      final reply = await downloads
          .invokeMapMethod<String, Object?>('saveBytes', {
            'fileName': 'fq-harmony-acceptance.epub',
            'bytes': Uint8List.fromList(utf8.encode('synthetic')),
          });
      return {'ok': true, 'path': reply?['path']};
    case 'saveMedia':
      final source = File('${root.path}/acceptance-media.bin');
      await source.writeAsBytes(List.filled(300000, 7));
      final reply = await downloads
          .invokeMapMethod<String, Object?>('saveMediaFile', {
            'sourcePath': source.path,
            'fileName': '第0001集.mp4',
            'size': 300000,
            'folder': '验证媒体',
          });
      await source.delete();
      return {'ok': true, 'path': reply?['path']};
    case 'saveImage':
      final recorder = ui.PictureRecorder();
      Canvas(recorder).drawColor(const Color(0xff3366cc), BlendMode.src);
      final image = await recorder.endRecording().toImage(320, 200);
      final png = await image.toByteData(format: ui.ImageByteFormat.png);
      final reply = await downloads
          .invokeMapMethod<String, Object?>('saveImage', {
            'fileName': 'fq-harmony-acceptance.png',
            'bytes': png!.buffer.asUint8List(),
            'mimeType': 'image/png',
          });
      return {'ok': true, 'path': reply?['path']};
    case 'pickBooks':
    case 'pickFolder':
      final store = ImportedBookStore.instance;
      final folder = args['step'] == 'pickFolder'
          ? await store.pickBookFolder()
          : null;
      final books = folder?.files ?? await store.pickBookFiles();
      if (books == null) return {'ok': true, 'cancelled': true};
      final result = await store.importBatch(books, skipDuplicates: false);
      return {
        'ok': true,
        'picked': [for (final book in books) book.relativePath],
        'imported': [for (final book in result.imported) book.format],
        'failures': [
          for (final failure in result.failures)
            '${failure.name}: ${failure.reason}',
        ],
      };
    case 'pickImage':
      final reply = await const MethodChannel(
        'fqapp/reader',
      ).invokeMapMethod<String, Object?>('pickImage');
      return {
        'ok': true,
        'name': reply?['name'],
        'bytes': (reply?['bytes'] as Uint8List?)?.length,
      };
  }
  throw ArgumentError('Unsupported host step');
}

/// A two-page PDF with one filled rectangle per page.
Future<String> _pdfFixture() async {
  final body = StringBuffer('%PDF-1.4\n');
  final offsets = <int>[];
  void add(String object) {
    offsets.add(body.length);
    body.write('${offsets.length} 0 obj\n$object\nendobj\n');
  }

  add('<< /Type /Catalog /Pages 2 0 R >>');
  add('<< /Type /Pages /Kids [3 0 R 5 0 R] /Count 2 >>');
  for (final color in ['0.8 0.2 0.2', '0.2 0.4 0.8']) {
    final content = '$color rg 60 60 180 280 re f';
    add(
      '<< /Type /Page /Parent 2 0 R /MediaBox [0 0 300 400] '
      '/Resources << >> /Contents ${offsets.length + 2} 0 R >>',
    );
    add('<< /Length ${content.length} >>\nstream\n$content\nendstream');
  }
  final xref = body.length;
  body.write('xref\n0 ${offsets.length + 1}\n0000000000 65535 f \n');
  for (final offset in offsets) {
    body.write('${offset.toString().padLeft(10, '0')} 00000 n \n');
  }
  body.write(
    'trailer\n<< /Size ${offsets.length + 1} /Root 1 0 R >>\n'
    'startxref\n$xref\n%%EOF\n',
  );
  final root = await getApplicationSupportDirectory();
  final file = File('${root.path}/acceptance.pdf');
  await file.writeAsString(body.toString());
  return file.path;
}

NavigatorState _navigator() {
  NavigatorState? found;
  void visit(Element element) {
    if (found != null) return;
    if (element is StatefulElement && element.state is NavigatorState) {
      found = element.state as NavigatorState;
      return;
    }
    element.visitChildren(visit);
  }

  WidgetsBinding.instance.rootElement!.visitChildren(visit);
  return found ?? (throw StateError('Root navigator unavailable'));
}

Future<Widget> _readerFixture() async {
  final first = List.filled(
    28,
    '这是一段公开生成的平板阅读验证文本，用于检查横屏、竖屏、章节目录和阅读工具栏。',
  ).join('\n\n');
  final second = List.filled(20, '切换屏幕方向后，正文应重新排版，内容和工具栏保持可操作。').join('\n\n');
  final text = '平板界面验证\n\n第一章 宽屏阅读\n$first\n\n第二章 旋转与恢复\n$second';
  final book = await ImportedBookStore.instance.importBytes(
    fileName: 'tablet-acceptance.txt',
    bytes: Uint8List.fromList(utf8.encode(text)),
  );
  return ReaderPage(
    bookId: book.id,
    title: book.title,
    chapters: book.chapters,
    startIndex: 0,
    localOnly: true,
  );
}
