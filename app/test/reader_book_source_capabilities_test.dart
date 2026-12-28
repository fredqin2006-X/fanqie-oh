import 'dart:async';
import 'dart:convert';

import 'package:flutter/material.dart';
import 'package:flutter/services.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:http/http.dart' as http;
import 'package:http/testing.dart';

import 'package:fqapp/models/book_detail.dart';
import 'package:fqapp/models/media_item.dart';
import 'package:fqapp/pages/reader_page.dart';
import 'package:fqapp/pages/shuqi_detail_page.dart';
import 'package:fqapp/services/api_client.dart';
import 'package:fqapp/services/app_theme_style.dart';
import 'package:fqapp/services/reader_device.dart';
import 'package:fqapp/widgets/reader/reader_classic_more_sheet.dart';

import 'support/app_ui_host.dart';
import 'support/fakes.dart';

void main() {
  final binding = TestWidgetsFlutterBinding.ensureInitialized();
  setUpAll(() {
    http.runWithClient(
      () => ApiClient.instance,
      () => MockClient(
        (_) async => http.Response(
          jsonEncode({'code': 0, 'data': <String, Object>{}}),
          200,
          headers: {'content-type': 'application/json; charset=utf-8'},
        ),
      ),
    );
  });
  setUp(() {
    setSingleChapterPrefs({
      'reader_page_mode': 'paged',
      'reader_page_turn_style': 'none',
    });
    resetAppUiTestDiagnostics();
    binding.handleAppLifecycleStateChanged(AppLifecycleState.resumed);
    for (final channel in _channels) {
      TestDefaultBinaryMessengerBinding.instance.defaultBinaryMessenger
          .setMockMethodCallHandler(
            MethodChannel(channel),
            (call) async => call.method == 'initialize' ? 4000 : null,
          );
    }
  });
  tearDown(() {
    for (final channel in _channels) {
      TestDefaultBinaryMessengerBinding.instance.defaultBinaryMessenger
          .setMockMethodCallHandler(MethodChannel(channel), null);
    }
  });
  testWidgets(
    'Shuqi details receive raw ID and never use Fanqie author route',
    (tester) async {
      final book = _book('7654321', source: 'shuqi');
      await _pumpReader(
        tester,
        book: book,
        readerBookId: 'shuqi:${book.id}',
        detailLoader: () async => const BookDetail(
          author: BookAuthor(id: 'shuqi-author', name: '书旗作者'),
        ),
      );
      await _openMore(tester);
      final more = tester.widget<ReaderClassicMoreSheet>(
        find.byType(ReaderClassicMoreSheet),
      );
      expect(more.canDetails, isTrue);
      expect(more.onAuthor, isNull);
      expect(find.text('书旗作者'), findsOneWidget);
      expect(
        tester.widget<InkWell>(_key('classic-reader-author')).onTap,
        isNull,
      );
      await tester.tap(_key('classic-reader-details'));
      await pumpReaderAndSettle(tester);
      final detailPage = tester.widget<ShuqiDetailPage>(
        find.byType(ShuqiDetailPage),
      );
      expect(detailPage.bookId, book.id);
      expect(detailPage.bookId, isNot(startsWith('shuqi:')));
      expect(tester.takeException(), isNull);
      await pumpReaderWidget(tester, const SizedBox());
      await pumpReaderAndSettle(tester);
    },
  );
}

const _channels = [
  'fqapp/system_tts',
  'fqapp/system_tts_events',
  'fqapp/native_player',
];

MediaItem _book(String id, {String source = 'fanqie'}) => MediaItem(
  id: id,
  title: '书籍标题',
  author: '示例保存的作者',
  cover: '',
  badge: '',
  ep: '',
  kind: 'book',
  source: source,
  intro: '示例的书籍简介',
  categories: ['离线分类'],
  wordNumber: 12345,
);

Finder _key(String value) => find.byKey(ValueKey(value));

Future<void> _pumpReader(
  WidgetTester tester, {
  required MediaItem book,
  required Future<BookDetail> Function() detailLoader,
  String? readerBookId,
}) async {
  tester.view.physicalSize = const Size(390, 844);
  tester.view.devicePixelRatio = 1;
  addTearDown(tester.view.resetPhysicalSize);
  addTearDown(tester.view.resetDevicePixelRatio);
  final style = AppThemeStyleStore();
  addTearDown(style.dispose);
  await style.select(AppThemeStyle.classic);
  await pumpReaderWidget(
    tester,
    AppUiHost(
      store: style,
      home: ReaderPage(
        bookId: readerBookId ?? book.id,
        title: book.title,
        shelfItem: book,
        chapters: [Chapter(itemId: 'chapter-1', title: '第一章', volumeName: '')],
        startIndex: 0,
        bookDetailLoader: detailLoader,
        readerDevice: _Device(),
        readerStore: MemoryReaderStore(),
        chapterCache: MemoryChapterCache(),
        chapterLoader: (_) async => '第一章的正文。',
      ),
    ),
  );
  await pumpReaderAndSettle(tester);
}

Future<void> _openControls(WidgetTester tester) async {
  if (_key('reader-classic-toolbar').evaluate().isEmpty) {
    await tester.tapAt(tester.getRect(_key('reader-page-surface')).center);
    await pumpReaderAndSettle(tester);
  }
}

Future<void> _openMore(WidgetTester tester) async {
  await _openControls(tester);
  await tester.tap(_key('reader-classic-more'));
  await pumpReaderAndSettle(tester);
  expect(find.byType(ReaderClassicMoreSheet), findsOneWidget);
}

class _Device extends ReaderDevice {
  @override
  Stream<ReaderDeviceStatus> get changes => const Stream.empty();
  @override
  Future<ReaderDeviceStatus?> start({
    required bool followSystem,
    required double brightness,
  }) async => ReaderDeviceStatus(
    time: DateTime(2026, 10, 30, 9),
    battery: 80,
    systemBrightness: .45,
  );
  @override
  Future<bool> setBrightness({
    required bool followSystem,
    required double brightness,
  }) async => true;
  @override
  Future<void> suspend() async {}
  @override
  Future<void> close() async {}
  @override
  Future<ReaderFont?> pickFont() async => null;
}
