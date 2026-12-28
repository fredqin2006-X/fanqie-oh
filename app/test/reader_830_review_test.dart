import 'dart:async';
import 'package:flutter/services.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:flutter/material.dart';
import 'package:shared_preferences/shared_preferences.dart';

import 'package:fqapp/models/media_item.dart';
import 'package:fqapp/pages/reader_page.dart';
import 'package:fqapp/services/app_theme_style.dart';
import 'package:fqapp/services/chapter_text_formatter.dart';
import 'package:fqapp/services/reader_bookmark_store.dart';
import 'package:fqapp/services/reader_characters.dart';
import 'package:fqapp/services/reader_device.dart';
import 'package:fqapp/services/reader_epub_projection.dart';
import 'package:fqapp/services/reader_highlight_rules.dart';
import 'package:fqapp/services/reader_preferences.dart';
import 'package:fqapp/services/reader_underline_store.dart';
import 'package:fqapp/widgets/reader/reader_book_notes.dart';
import 'package:fqapp/widgets/reader/reader_chapter_layout.dart';
import 'package:fqapp/widgets/reader/reader_classic_chrome.dart';
import 'package:fqapp/widgets/reader/reader_controls.dart';
import 'package:fqapp/widgets/reader/reader_joined_scroll.dart';
import 'package:fqapp/widgets/reader/reader_theme.dart';
import 'package:fqapp/widgets/wenku/wenku_ui.dart';

import 'support/app_ui_host.dart';
import 'support/fakes.dart';

const _bookId = 'reader-830-review-book';
const _bookTitle = '审查测试';
const _joinedPreferences = <String, Object>{
  'reader_page_mode': 'scroll',
  'reader_scroll_chapter_mode': 'joined',
};

class _StubDevice extends ReaderDevice {
  @override
  Stream<ReaderDeviceStatus> get changes => const Stream.empty();

  @override
  Future<ReaderDeviceStatus?> start({
    required bool followSystem,
    required double brightness,
  }) async => ReaderDeviceStatus(
    time: DateTime(2026, 4, 15, 20, 30),
    battery: 82,
    systemBrightness: 0.45,
  );
}

class _MemoryBookmarks extends ReaderBookmarkStore {
  @override
  Future<List<ReaderBookmark>> loadBook(String bookId) async => const [];

  @override
  Future<void> remove(String key) async {}
}

class _FakeUnderlineStore extends ReaderUnderlineStore {
  final Map<String, ReaderUnderline> paragraphStore = {};
  final Map<String, ReaderRangeUnderline> rangeStore = {};

  /// Runs after a load captured its snapshot, before it returns it. This
  /// simulates an old asynchronous read completing after a newer write.
  Future<void> Function(String bookId, String chapterId)? afterLoadSnapshot;
  Future<void> Function(String bookId, String chapterId)?
  afterLoadRangesSnapshot;

  @override
  Future<Map<String, ReaderUnderline>> load(
    String bookId,
    String chapterId,
  ) async {
    final snapshot = {
      for (final mark in paragraphStore.values)
        if (mark.bookId == bookId && mark.chapterId == chapterId)
          mark.key: mark,
    };
    await afterLoadSnapshot?.call(bookId, chapterId);
    return snapshot;
  }

  @override
  Future<List<ReaderRangeUnderline>> loadRanges(
    String bookId,
    String chapterId,
  ) async {
    final snapshot = [
      for (final mark in rangeStore.values)
        if (mark.bookId == bookId && mark.chapterId == chapterId) mark,
    ]..sort((a, b) => a.start.compareTo(b.start));
    await afterLoadRangesSnapshot?.call(bookId, chapterId);
    return snapshot;
  }

  @override
  Future<List<ReaderUnderline>> loadBook(String bookId) async => [
    for (final mark in paragraphStore.values)
      if (mark.bookId == bookId) mark,
  ];

  @override
  Future<List<ReaderRangeUnderline>> loadBookRanges(String bookId) async => [
    for (final mark in rangeStore.values)
      if (mark.bookId == bookId) mark,
  ];

  @override
  Future<void> add(ReaderUnderline underline) async {
    paragraphStore[underline.key] = underline;
    changes.value++;
  }

  @override
  Future<void> addRange(ReaderRangeUnderline underline) async {
    rangeStore[underline.key] = underline;
    changes.value++;
  }

  @override
  Future<void> updateParagraph(ReaderUnderline underline) async {
    if (!paragraphStore.containsKey(underline.key)) return;
    paragraphStore[underline.key] = underline;
    changes.value++;
  }

  @override
  Future<void> updateRange(ReaderRangeUnderline underline) async {
    if (!rangeStore.containsKey(underline.key)) return;
    rangeStore[underline.key] = underline;
    changes.value++;
  }

  @override
  Future<void> remove(String key) async {
    paragraphStore.remove(key);
    rangeStore.remove(key);
    changes.value++;
  }
}

ReaderLayoutSpec _spec(
  ReaderPreferences preferences, {
  Size viewport = const Size(360, 640),
}) => ReaderLayoutSpec(
  viewport: viewport,
  textScaler: TextScaler.noScaling,
  preferences: preferences,
  fontFamily: null,
);

ReaderChapterLayout _layout(
  ReaderPreferences preferences, {
  String title = '第一章 山间来信',
  List<ChapterBlock> blocks = const [
    ChapterParagraph('第一段正文。'),
    ChapterParagraph('第二段正文。'),
  ],
  Set<int> underlinedParagraphs = const {-1},
  Map<int, Color> paragraphUnderlineColors = const {},
  Color? defaultParagraphUnderlineColor,
}) => ReaderChapterLayout(
  title: title,
  content: ChapterContent(blocks: blocks),
  underlinedParagraphs: underlinedParagraphs,
  paragraphUnderlineColors: paragraphUnderlineColors,
  defaultParagraphUnderlineColor: defaultParagraphUnderlineColor,
  spec: _spec(preferences),
);

List<Chapter> _chapters([int count = 3]) => [
  for (var i = 0; i < count; i++)
    Chapter(itemId: 'c$i', title: '第${i + 1}章', volumeName: '正文'),
];

String _chapterText(
  Chapter chapter, {
  int paragraphs = 4,
  String keyword = '',
}) => List.generate(
  paragraphs,
  (index) => index == 0
      ? '${chapter.title} 第 0 段$keyword，用于验证划线、规则和排版刷新后的内容完整性。'
      : '${chapter.title} 第 $index 段，连续阅读需要完整保留正文与装饰。',
).join('\n\n');

(ReaderUnderline, ReaderContentBlock) _paragraphMarkFor(
  JoinedReaderChapter chapter,
  String chapterId, {
  int ordinal = 0,
  int? color,
  String note = '',
}) {
  final block = chapter.layout.blocks
      .where((item) => item.textId != null && !item.isTitle)
      .elementAt(ordinal);
  final textId = block.textId!;
  final mark = ReaderUnderline(
    bookId: _bookId,
    chapterId: chapterId,
    blockIndex: textId < 0 ? -textId - 1 : block.paraIndex ?? 0,
    paraIndex: block.paraIndex,
    text: block.text,
    color: color,
    note: note,
  );
  return (mark, block);
}

Future<void> _pumpJoinedReader(
  WidgetTester tester, {
  List<Chapter>? chapters,
  ChapterTextLoader? loader,
  ReaderUnderlineStore? underlineStore,
  MemoryReaderStore? readerStore,
}) async {
  SharedPreferences.setMockInitialValues(_joinedPreferences);
  tester.binding.handleAppLifecycleStateChanged(AppLifecycleState.resumed);
  await tester.binding.setSurfaceSize(const Size(400, 600));
  addTearDown(() async {
    await tester.pumpWidget(const SizedBox.shrink());
    await pumpReaderAndSettle(tester);
    await tester.binding.setSurfaceSize(null);
  });
  await pumpReaderWidget(
    tester,
    MaterialApp(
      theme: ThemeData(splashFactory: NoSplash.splashFactory),
      home: ReaderPage(
        bookId: _bookId,
        title: _bookTitle,
        startIndex: 0,
        chapters: chapters ?? _chapters(),
        readerStore: readerStore ?? MemoryReaderStore(),
        underlineStore: underlineStore,
        chapterCache: MemoryChapterCache(),
        chapterLoader: loader ?? (chapter) async => _chapterText(chapter),
      ),
    ),
  );
}

Future<ReaderJoinedScrollState> _mountJoined(
  WidgetTester tester, {
  List<Chapter>? chapters,
  ChapterTextLoader? loader,
  ReaderUnderlineStore? underlineStore,
  MemoryReaderStore? readerStore,
  bool settle = true,
}) async {
  await _pumpJoinedReader(
    tester,
    chapters: chapters,
    loader: loader,
    underlineStore: underlineStore,
    readerStore: readerStore,
  );
  if (settle) {
    await pumpReaderAndSettle(tester);
  } else {
    for (var pump = 0; pump < 120; pump++) {
      await tester.pump(const Duration(milliseconds: 16));
      if (find.byType(ReaderJoinedScroll).evaluate().isNotEmpty) break;
    }
  }
  return tester.state<ReaderJoinedScrollState>(find.byType(ReaderJoinedScroll));
}

Future<void> _mountStyledReader(
  WidgetTester tester,
  AppThemeStyleStore styleStore, {
  Map<String, Object> preferences = const {'reader_page_mode': 'scroll'},
  List<Chapter>? chapters,
  ChapterTextLoader? loader,
  Size size = const Size(390, 844),
}) async {
  SharedPreferences.setMockInitialValues(preferences);
  tester.binding.handleAppLifecycleStateChanged(AppLifecycleState.resumed);
  tester.view.physicalSize = size;
  tester.view.devicePixelRatio = 1;
  addTearDown(tester.view.resetPhysicalSize);
  addTearDown(tester.view.resetDevicePixelRatio);
  await pumpReaderWidget(
    tester,
    AppUiHost(
      store: styleStore,
      home: ReaderPage(
        bookId: _bookId,
        title: _bookTitle,
        startIndex: 0,
        chapters: chapters ?? _chapters(),
        readerDevice: _StubDevice(),
        readerStore: MemoryReaderStore(),
        chapterCache: MemoryChapterCache(),
        chapterLoader:
            loader ?? (chapter) async => _chapterText(chapter, paragraphs: 40),
      ),
    ),
  );
  await pumpReaderAndSettle(tester);
}

Future<void> _toggleMenu(WidgetTester tester) async {
  final center = tester
      .getRect(find.byKey(const ValueKey('reader-page-surface')))
      .center;
  await tester.tapAt(center);
  await pumpReaderAndSettle(tester);
}

Future<void> _wheelScroll(WidgetTester tester, double deltaY) async {
  final scrollable = tester.state<ScrollableState>(
    find
        .descendant(
          of: find.byKey(const ValueKey('reader-page-surface')),
          matching: find.byType(Scrollable),
        )
        .first,
  );
  final position = scrollable.position;
  final target = (position.pixels - deltaY).clamp(
    position.minScrollExtent,
    position.maxScrollExtent,
  );
  position.jumpTo(target);
  await tester.pump();
  await pumpReaderAndSettle(tester);
}

Slider _classicSlider(WidgetTester tester) => tester.widget<Slider>(
  find.byKey(const ValueKey('reader-page-progress-slider')),
);

ReaderContentBlock _bodyBlockWith(ReaderChapterLayout layout, String keyword) =>
    layout.blocks.firstWhere(
      (block) => block.textId != null && block.text.contains(keyword),
    );

Future<void> _runIoOp(
  WidgetTester tester,
  Future<void> Function() operation,
) async {
  var done = false;
  Object? error;
  StackTrace? stack;
  await tester.runAsync(() async {
    final future = operation().then<void>(
      (_) {
        done = true;
      },
      onError: (Object value, StackTrace trace) {
        error = value;
        stack = trace;
        done = true;
      },
    );
    while (!done) {
      await tester.pump();
      await Future<void>.delayed(Duration.zero);
    }
    await future;
  });
  if (error != null) Error.throwWithStackTrace(error!, stack!);
}

Future<void> _resetHighlightRules(WidgetTester tester) async {
  await prepareReaderPortTestConfiguration(tester);
  await _runIoOp(tester, () async {
    final store = ReaderHighlightRuleStore.instance;
    await store.load();
    for (final id in store.rules.map((rule) => rule.id).toList()) {
      await store.delete(id);
    }
  });
}

ReaderHighlightRule _rule(String pattern, {String id = 'review-rule'}) =>
    ReaderHighlightRule({
      'id': id,
      'name': '审查规则',
      'pattern': pattern,
      'enabled': true,
      'targetScope': 0,
      'textColor': 0xFF1E88E5,
      'bgColor': 0x221E88E5,
      'underlineMode': 1,
      'underlineColor': 0xFF1E88E5,
    });

Future<void> _waitForRuleRevision(WidgetTester tester, int before) async {
  final deadline = Stopwatch()..start();
  while (ReaderHighlightRuleStore.instance.revision <= before &&
      deadline.elapsed < const Duration(seconds: 5)) {
    await tester.runAsync(
      () => Future<void>.delayed(const Duration(milliseconds: 10)),
    );
    await tester.pump();
  }
  expect(ReaderHighlightRuleStore.instance.revision, greaterThan(before));
  await pumpReaderAndSettle(tester);
}

Future<void> _upsertRule(WidgetTester tester, ReaderHighlightRule rule) async {
  final before = ReaderHighlightRuleStore.instance.revision;
  await _runIoOp(tester, () => ReaderHighlightRuleStore.instance.upsert(rule));
  await _waitForRuleRevision(tester, before);
}

Future<void> _deleteRule(WidgetTester tester, String id) async {
  final before = ReaderHighlightRuleStore.instance.revision;
  await _runIoOp(tester, () => ReaderHighlightRuleStore.instance.delete(id));
  await _waitForRuleRevision(tester, before);
}

void main() {
  test(
    'background EPUB parsing preserves sanitized nodes and source offsets',
    () async {
      final source =
          '<html><body><!--${'x' * 34000}--><script>ignored()</script><p>第一段正文。</p><p>第二段正文。</p></body></html>';
      final layout = _layout(const ReaderPreferences());
      final expected = ReaderEpubProjection.build(
        html: source,
        layout: layout,
        sectionPath: 'chapter.xhtml',
      );
      final actual = await ReaderEpubProjection.prepare(
        html: source,
        layout: layout,
        sectionPath: 'chapter.xhtml',
      );
      expect(actual.html, expected.html);
      expect(actual.html, isNot(contains('ignored()')));
      expect(actual.toJson(), expected.toJson());
    },
  );

  TestWidgetsFlutterBinding.ensureInitialized();
  tearDownAll(disposeReaderPortTestConfiguration);

  setUp(() {
    SharedPreferences.setMockInitialValues({});
    TestDefaultBinaryMessengerBinding.instance.defaultBinaryMessenger
        .setMockMethodCallHandler(
          const MethodChannel('fqapp/native_player'),
          (_) async => null,
        );
  });

  group('R5 theme switch preserves explicit underline color provenance', () {
    const base = ReaderPreferences(
      fontSize: 18,
      titleSize: 20,
      themePreset: ReaderThemePreset.light,
    );
    final oldDefault = base.themePreset.selectionUnderlineColor;
    final nextPrefs = base.copyWith(themePreset: ReaderThemePreset.parchment);
    final nextDefault = nextPrefs.themePreset.selectionUnderlineColor;

    test('theme-follow underline still updates across theme switches', () {
      expect(nextDefault, isNot(oldDefault));
      final oldLayout = _layout(
        base,
        defaultParagraphUnderlineColor: oldDefault,
      );
      final oldBlock = oldLayout.blocks.singleWhere(
        (block) => block.textId == -1,
      );
      expect(oldBlock.underlineColor, oldDefault);

      final restyled = oldLayout.withVisualSpec(_spec(nextPrefs));
      final restyledBlock = restyled.blocks.singleWhere(
        (block) => block.textId == -1,
      );
      expect(restyledBlock.underlineColor, nextDefault);
      expect(restyledBlock.span.style?.decorationColor, nextDefault);

      final fresh = _layout(
        nextPrefs,
        defaultParagraphUnderlineColor: nextDefault,
      );
      final freshBlock = fresh.blocks.singleWhere(
        (block) => block.textId == -1,
      );
      expect(restyledBlock.underlineColor, freshBlock.underlineColor);
      expect(
        restyledBlock.span.style?.decorationColor,
        freshBlock.span.style?.decorationColor,
      );
    });

    test('explicit color equal to old theme default is preserved', () {
      final oldLayout = _layout(
        base,
        paragraphUnderlineColors: {-1: oldDefault},
      );
      final restyled = oldLayout.withVisualSpec(_spec(nextPrefs));
      final block = restyled.blocks.singleWhere((item) => item.textId == -1);
      expect(block.underlineColor, oldDefault);
      expect(block.span.style?.decorationColor, oldDefault);

      final fresh = _layout(
        nextPrefs,
        paragraphUnderlineColors: {-1: oldDefault},
      );
      final freshBlock = fresh.blocks.singleWhere((item) => item.textId == -1);
      expect(block.underlineColor, freshBlock.underlineColor);
      expect(
        block.span.style?.decorationColor,
        freshBlock.span.style?.decorationColor,
      );
      expect(block.height, freshBlock.height);
      expect(restyled.contentHeight, fresh.contentHeight);
      expect(restyled.pages.length, fresh.pages.length);
    });

    test(
      'custom color different from old default survives repeated switches',
      () {
        const custom = Color(0xFF00AA66);
        expect(custom, isNot(oldDefault));
        expect(custom, isNot(nextDefault));
        var layout = _layout(
          base,
          paragraphUnderlineColors: const {-1: custom},
        );
        for (final theme in [
          ReaderThemePreset.parchment,
          ReaderThemePreset.dark,
          ReaderThemePreset.light,
          ReaderThemePreset.eyeCare,
        ]) {
          final prefs = base.copyWith(themePreset: theme);
          layout = layout.withVisualSpec(_spec(prefs));
          final block = layout.blocks.singleWhere((item) => item.textId == -1);
          expect(block.underlineColor, custom);
          expect(block.span.style?.decorationColor, custom);
        }
        final fresh = _layout(
          base.copyWith(themePreset: ReaderThemePreset.eyeCare),
          paragraphUnderlineColors: const {-1: custom},
        );
        for (var index = 0; index < layout.blocks.length; index++) {
          expect(
            layout.blocks[index].underlineColor,
            fresh.blocks[index].underlineColor,
          );
          expect(
            layout.blocks[index].span.style?.decorationColor,
            fresh.blocks[index].span.style?.decorationColor,
          );
          expect(layout.blocks[index].height, fresh.blocks[index].height);
        }
      },
    );

    test('vertical underline layout keeps provenance after restyle', () {
      const vertical = ReaderPreferences(
        fontSize: 18,
        titleSize: 20,
        themePreset: ReaderThemePreset.light,
        textLayoutMode: ReaderTextLayoutMode.vertical,
      );
      final vDefault = vertical.themePreset.selectionUnderlineColor;
      final vNext = vertical.copyWith(themePreset: ReaderThemePreset.parchment);
      final explicit = _layout(
        vertical,
        paragraphUnderlineColors: const {-1: Color(0xFF123456)},
      );
      final explicitOldDefault = _layout(
        vertical,
        paragraphUnderlineColors: {-1: vDefault},
      );
      final themeFollow = _layout(
        vertical,
        defaultParagraphUnderlineColor: vDefault,
      );
      final explicitRestyled = explicit.withVisualSpec(_spec(vNext));
      final explicitOldDefaultRestyled = explicitOldDefault.withVisualSpec(
        _spec(vNext),
      );
      final themeRestyled = themeFollow.withVisualSpec(_spec(vNext));
      final explicitBlock = explicitRestyled.blocks.singleWhere(
        (item) => item.textId == -1,
      );
      final explicitOldDefaultBlock = explicitOldDefaultRestyled.blocks
          .singleWhere((item) => item.textId == -1);
      final themeBlock = themeRestyled.blocks.singleWhere(
        (item) => item.textId == -1,
      );
      expect(explicitBlock.underlineColor, const Color(0xFF123456));
      expect(
        explicitBlock.span.style?.decorationColor,
        const Color(0xFF123456),
      );
      expect(explicitOldDefaultBlock.underlineColor, vDefault);
      expect(explicitOldDefaultBlock.span.style?.decorationColor, vDefault);
      expect(
        themeBlock.underlineColor,
        vNext.themePreset.selectionUnderlineColor,
      );
    });

    test(
      'code blocks and multi-paragraph layouts compare cleanly after restyle',
      () {
        final oldLayout = _layout(
          base,
          blocks: const [
            ChapterParagraph('第一段正文。'),
            ChapterCodeBlock('final value = 1;'),
            ChapterParagraph('第二段正文。'),
          ],
          paragraphUnderlineColors: {-1: oldDefault},
        );
        final restyled = oldLayout.withVisualSpec(_spec(nextPrefs));
        final fresh = _layout(
          nextPrefs,
          blocks: const [
            ChapterParagraph('第一段正文。'),
            ChapterCodeBlock('final value = 1;'),
            ChapterParagraph('第二段正文。'),
          ],
          paragraphUnderlineColors: {-1: oldDefault},
        );
        expect(restyled.blocks.length, fresh.blocks.length);
        for (var index = 0; index < restyled.blocks.length; index++) {
          expect(
            restyled.blocks[index].underlineColor,
            fresh.blocks[index].underlineColor,
          );
          expect(
            restyled.blocks[index].span.style?.decorationColor,
            fresh.blocks[index].span.style?.decorationColor,
          );
        }
      },
    );
  });

  group('R1 joined sliced layout yields and cancels safely', () {
    testWidgets(
      'long preloaded neighbor measures across frames without dropping content',
      (tester) async {
        final gate = Completer<void>();
        const longParagraphs = 300;
        final chapters = _chapters(2);
        final state = await _mountJoined(
          tester,
          chapters: chapters,
          loader: (chapter) async {
            if (chapter.itemId == 'c1') {
              await gate.future;
              return _chapterText(
                chapter,
                paragraphs: longParagraphs,
                keyword: '长章标记',
              );
            }
            return _chapterText(chapter, paragraphs: 2);
          },
          settle: false,
        );
        expect(state.chapterAt(0), isNotNull);
        expect(state.chapterAt(1), isNull);
        gate.complete();
        var frames = 0;
        while (state.chapterAt(1) == null && frames < 400) {
          await tester.pump(const Duration(milliseconds: 16));
          frames++;
        }
        expect(state.chapterAt(1), isNotNull, reason: '长章应在有限帧内完成');
        expect(frames, greaterThan(1), reason: '长章必须跨帧切片，不能同步铺完');
        final layout = state.chapterAt(1)!.layout;
        expect(
          layout.blocks.where((block) => block.textId != null).length,
          longParagraphs,
        );
        expect(layout.contentHeight, greaterThan(0));
        expect(layout.textLength, greaterThan(0));
        expect(tester.takeException(), isNull);
      },
    );

    testWidgets('short preloaded neighbor finishes within the loading turn', (
      tester,
    ) async {
      final gate = Completer<void>();
      final state = await _mountJoined(
        tester,
        chapters: _chapters(2),
        loader: (chapter) async {
          if (chapter.itemId == 'c1') {
            await gate.future;
            return _chapterText(chapter, paragraphs: 2);
          }
          return _chapterText(chapter, paragraphs: 2);
        },
        settle: false,
      );
      expect(state.chapterAt(0), isNotNull);
      gate.complete();
      var frames = 0;
      while (state.chapterAt(1) == null && frames < 20) {
        await tester.pump(const Duration(milliseconds: 16));
        frames++;
      }
      expect(state.chapterAt(1), isNotNull);
      expect(frames, lessThanOrEqualTo(2));
      expect(tester.takeException(), isNull);
    });

    testWidgets('long active chapter also yields and completes', (
      tester,
    ) async {
      final gate = Completer<void>();
      await _pumpJoinedReader(
        tester,
        chapters: _chapters(2),
        loader: (chapter) async {
          if (chapter.itemId == 'c0') await gate.future;
          return _chapterText(
            chapter,
            paragraphs: chapter.itemId == 'c0' ? 240 : 2,
          );
        },
      );
      expect(find.byType(ReaderJoinedScroll), findsNothing);
      gate.complete();
      var frames = 0;
      while (find.byType(ReaderJoinedScroll).evaluate().isEmpty &&
          frames < 300) {
        await tester.pump(const Duration(milliseconds: 16));
        frames++;
      }
      expect(find.byType(ReaderJoinedScroll), findsOneWidget);
      expect(frames, greaterThan(0));
      final state = tester.state<ReaderJoinedScrollState>(
        find.byType(ReaderJoinedScroll),
      );
      expect(
        state
            .chapterAt(0)!
            .layout
            .blocks
            .where((block) => block.textId != null)
            .length,
        240,
      );
      expect(tester.takeException(), isNull);
    });

    testWidgets(
      'disposing during sliced neighbor layout causes no exceptions',
      (tester) async {
        final gate = Completer<void>();
        final state = await _mountJoined(
          tester,
          chapters: _chapters(2),
          loader: (chapter) async {
            if (chapter.itemId == 'c1') {
              await gate.future;
              return _chapterText(chapter, paragraphs: 180);
            }
            return _chapterText(chapter, paragraphs: 2);
          },
          settle: false,
        );
        expect(state.chapterAt(0), isNotNull);
        gate.complete();
        // Let the sliced measurement begin, then leave the page mid-layout.
        await tester.pump();
        await tester.pump(const Duration(milliseconds: 16));
        await tester.pumpWidget(const SizedBox.shrink());
        await tester.pump(const Duration(milliseconds: 16));
        await tester.pump(const Duration(milliseconds: 16));
        expect(tester.takeException(), isNull);
      },
    );
  });

  group('R2 underline changes refresh joined reader state and cache', () {
    testWidgets(
      'adding a paragraph underline to the active chapter updates it',
      (tester) async {
        final store = _FakeUnderlineStore();
        final state = await _mountJoined(tester, underlineStore: store);
        final activeBefore = state.chapterAt(0)!;
        final (mark, block) = _paragraphMarkFor(
          activeBefore,
          'c0',
          color: 0xFFCC3344,
        );
        final underline = ReaderUnderline(
          bookId: _bookId,
          chapterId: 'c0',
          paraIndex: mark.paraIndex,
          blockIndex: mark.blockIndex,
          text: mark.text,
          color: mark.color,
        );
        expect(block.underlined, isFalse);
        await store.add(underline);
        await pumpReaderAndSettle(tester);
        final activeAfter = state.chapterAt(0)!;
        expect(activeAfter.underlines, contains(block.textId));
        final updated = activeAfter.layout.blocks.firstWhere(
          (item) => item.textId == block.textId,
        );
        expect(updated.underlined, isTrue);
        expect(updated.underlineColor, const Color(0xFFCC3344));
        expect(tester.takeException(), isNull);
      },
    );

    testWidgets(
      'adding underline after neighbor preload refreshes cached chapter',
      (tester) async {
        final store = _FakeUnderlineStore();
        final state = await _mountJoined(tester, underlineStore: store);
        final neighborBefore = state.chapterAt(1)!;
        final (mark, block) = _paragraphMarkFor(neighborBefore, 'c1');
        expect(block.underlined, isFalse);
        final underline = ReaderUnderline(
          bookId: _bookId,
          chapterId: 'c1',
          paraIndex: mark.paraIndex,
          blockIndex: mark.blockIndex,
          text: mark.text,
        );
        await store.add(underline);
        await pumpReaderAndSettle(tester);
        final neighborAfter = state.chapterAt(1)!;
        expect(neighborAfter.underlines, contains(block.textId));
        final updated = neighborAfter.layout.blocks.firstWhere(
          (item) => item.textId == block.textId,
        );
        expect(updated.underlined, isTrue);
        expect(updated.underlineColor, isNotNull);
        expect(tester.takeException(), isNull);
      },
    );

    testWidgets(
      'deleting underline removes it everywhere without resurrection',
      (tester) async {
        final store = _FakeUnderlineStore();
        final state = await _mountJoined(tester, underlineStore: store);
        final neighbor = state.chapterAt(1)!;
        final (mark, block) = _paragraphMarkFor(neighbor, 'c1');
        final underline = ReaderUnderline(
          bookId: _bookId,
          chapterId: 'c1',
          paraIndex: mark.paraIndex,
          blockIndex: mark.blockIndex,
          text: mark.text,
        );
        await store.add(underline);
        await pumpReaderAndSettle(tester);
        expect(
          state
              .chapterAt(1)!
              .layout
              .blocks
              .firstWhere((item) => item.textId == block.textId)
              .underlined,
          isTrue,
        );
        await store.remove(underline.key);
        await pumpReaderAndSettle(tester);
        expect(state.chapterAt(1)!.underlines, isNot(contains(block.textId)));
        expect(
          state
              .chapterAt(1)!
              .layout
              .blocks
              .firstWhere((item) => item.textId == block.textId)
              .underlined,
          isFalse,
        );
        // Reload through scrolling away and back to make sure the cache has no
        // deleted record left behind.
        state.jumpToChapterOffset(1, 0);
        await pumpReaderAndSettle(tester);
        state.jumpToChapterOffset(0, 0);
        await pumpReaderAndSettle(tester);
        expect(
          state
              .chapterAt(1)!
              .layout
              .blocks
              .firstWhere((item) => item.textId == block.textId)
              .underlined,
          isFalse,
        );
        expect(tester.takeException(), isNull);
      },
    );

    testWidgets(
      'editing underline color refreshes active and neighbor layouts',
      (tester) async {
        final store = _FakeUnderlineStore();
        final state = await _mountJoined(tester, underlineStore: store);
        final neighbor = state.chapterAt(1)!;
        final (mark, block) = _paragraphMarkFor(neighbor, 'c1');
        final underline = ReaderUnderline(
          bookId: _bookId,
          chapterId: 'c1',
          paraIndex: mark.paraIndex,
          blockIndex: mark.blockIndex,
          text: mark.text,
          color: 0xFFAA0000,
        );
        await store.add(underline);
        await pumpReaderAndSettle(tester);
        expect(
          state
              .chapterAt(1)!
              .layout
              .blocks
              .firstWhere((item) => item.textId == block.textId)
              .underlineColor,
          const Color(0xFFAA0000),
        );
        await store.updateParagraph(
          ReaderUnderline(
            bookId: _bookId,
            chapterId: 'c1',
            paraIndex: mark.paraIndex,
            blockIndex: mark.blockIndex,
            text: mark.text,
            color: 0xFF0000AA,
            note: '修改备注',
          ),
        );
        await pumpReaderAndSettle(tester);
        final updated = state
            .chapterAt(1)!
            .layout
            .blocks
            .firstWhere((item) => item.textId == block.textId);
        expect(updated.underlined, isTrue);
        expect(updated.underlineColor, const Color(0xFF0000AA));
        expect(
          state.chapterAt(1)!.paragraphUnderlineColors[block.textId],
          const Color(0xFF0000AA),
        );
      },
    );

    testWidgets(
      'range underlines add and delete on active and neighbor chapters',
      (tester) async {
        final store = _FakeUnderlineStore();
        final state = await _mountJoined(tester, underlineStore: store);
        expect(state.widget.chapter.rangeUnderlines, isEmpty);
        expect(state.chapterAt(1)!.rangeUnderlines, isEmpty);
        final activeRange = ReaderRangeUnderline(
          bookId: _bookId,
          chapterId: 'c0',
          start: 0,
          end: 4,
          text: '第一段',
        );
        await store.addRange(activeRange);
        await pumpReaderAndSettle(tester);
        expect(state.widget.chapter.rangeUnderlines, [activeRange]);

        final neighborRange = ReaderRangeUnderline(
          bookId: _bookId,
          chapterId: 'c1',
          start: 1,
          end: 5,
          text: '第二段',
          color: 0xFF3355AA,
        );
        await store.addRange(neighborRange);
        await pumpReaderAndSettle(tester);
        expect(state.chapterAt(1)!.rangeUnderlines, [neighborRange]);

        await store.remove(neighborRange.key);
        await pumpReaderAndSettle(tester);
        expect(state.chapterAt(1)!.rangeUnderlines, isEmpty);
        await store.remove(activeRange.key);
        await pumpReaderAndSettle(tester);
        expect(state.widget.chapter.rangeUnderlines, isEmpty);
        expect(tester.takeException(), isNull);
      },
    );

    testWidgets('stale async underline read cannot overwrite newer marks', (
      tester,
    ) async {
      final store = _FakeUnderlineStore();
      final state = await _mountJoined(tester, underlineStore: store);
      final neighbor = state.chapterAt(1)!;
      final (mark, block) = _paragraphMarkFor(neighbor, 'c1');
      final underline = ReaderUnderline(
        bookId: _bookId,
        chapterId: 'c1',
        paraIndex: mark.paraIndex,
        blockIndex: mark.blockIndex,
        text: mark.text,
      );
      final (activeMark, activeBlock) = _paragraphMarkFor(
        state.chapterAt(0)!,
        'c0',
      );
      final activeUnderline = ReaderUnderline(
        bookId: _bookId,
        chapterId: 'c0',
        paraIndex: activeMark.paraIndex,
        blockIndex: activeMark.blockIndex,
        text: activeMark.text,
      );
      final gate = Completer<void>();
      var delayed = false;
      store.afterLoadSnapshot = (bookId, chapterId) async {
        if (!delayed && chapterId == 'c1') {
          delayed = true;
          await gate.future;
        }
      };
      // This write clears the cached empty snapshot for c1 and starts the
      // neighbor refresh, whose storage read is held on the gate.
      await store.add(activeUnderline);
      for (var i = 0; i < 40 && !delayed; i++) {
        await tester.pump();
      }
      expect(delayed, isTrue);
      // A newer write for c1 lands while the old empty snapshot is in flight.
      await store.add(underline);
      await tester.pump();
      gate.complete();
      await pumpReaderAndSettle(tester);
      for (
        var i = 0;
        i < 40 && state.chapterAt(1)?.underlines.contains(block.textId) != true;
        i++
      ) {
        await tester.pump(const Duration(milliseconds: 16));
      }
      expect(state.chapterAt(1)!.underlines, contains(block.textId));
      expect(
        state
            .chapterAt(1)!
            .layout
            .blocks
            .firstWhere((item) => item.textId == block.textId)
            .underlined,
        isTrue,
      );
      expect(
        state
            .chapterAt(0)!
            .layout
            .blocks
            .firstWhere((item) => item.textId == activeBlock.textId)
            .underlined,
        isTrue,
      );
      expect(tester.takeException(), isNull);
    });

    testWidgets('book notes panel edit then pop refreshes reader marks', (
      tester,
    ) async {
      final store = _FakeUnderlineStore();
      final state = await _mountJoined(tester, underlineStore: store);
      final neighbor = state.chapterAt(1)!;
      final (mark, block) = _paragraphMarkFor(neighbor, 'c1');
      final underline = ReaderUnderline(
        bookId: _bookId,
        chapterId: 'c1',
        paraIndex: mark.paraIndex,
        blockIndex: mark.blockIndex,
        text: mark.text,
      );
      await store.add(underline);
      await pumpReaderAndSettle(tester);
      final navigator = tester.state<NavigatorState>(find.byType(Navigator));
      unawaited(
        navigator.push(
          MaterialPageRoute<void>(
            builder: (_) => Scaffold(
              body: ReaderBookNotes(
                bookId: _bookId,
                chapters: _chapters(),
                preset: ReaderThemePreset.light,
                bookmarkStore: _MemoryBookmarks(),
                underlineStore: store,
                onBookmark: (_) {},
                onUnderline: (_) {},
                onRangeUnderline: (_) {},
                underlinesOnly: true,
              ),
            ),
          ),
        ),
      );
      await pumpReaderAndSettle(tester);
      await tester.tap(
        find.byKey(
          ValueKey('reader-book-notes-edit-underline:${underline.key}'),
        ),
      );
      await pumpReaderAndSettle(tester);
      await tester.tap(
        find.byKey(const ValueKey('reader-underline-color-${0xff1e88e5}')),
      );
      await tester.enterText(
        find.byKey(const ValueKey('reader-underline-note')),
        '面板修改',
      );
      await tester.tap(find.byKey(const ValueKey('reader-underline-save')));
      await pumpReaderAndSettle(tester);
      navigator.pop();
      await pumpReaderAndSettle(tester);
      final updated = state
          .chapterAt(1)!
          .layout
          .blocks
          .firstWhere((item) => item.textId == block.textId);
      expect(updated.underlined, isTrue);
      expect(updated.underlineColor, const Color(0xFF1E88E5));
      expect(store.paragraphStore[underline.key]!.note, '面板修改');
      expect(tester.takeException(), isNull);
    });
  });

  group('R3 classic scroll progress follows scrolling locally', () {
    for (final style in [
      AppThemeStyle.classic,
      AppThemeStyle.minimal,
      AppThemeStyle.study,
    ]) {
      testWidgets('${style.name} page slider and label follow wheel scroll', (
        tester,
      ) async {
        final styleStore = AppThemeStyleStore();
        addTearDown(styleStore.dispose);
        await styleStore.select(style);
        await _mountStyledReader(
          tester,
          styleStore,
          preferences: const {
            'reader_page_mode': 'scroll',
            'reader_scroll_chapter_mode': 'replace',
          },
        );
        await _toggleMenu(tester);
        final controlsBefore = tester.widget<ReaderClassicControls>(
          find.byType(ReaderClassicControls),
        );
        final sliderBefore = _classicSlider(tester);
        expect(sliderBefore.value, 0);
        final count = sliderBefore.max.round() + 1;
        expect(count, greaterThan(1));
        await _wheelScroll(tester, -900);
        final controlsAfter = tester.widget<ReaderClassicControls>(
          find.byType(ReaderClassicControls),
        );
        expect(
          identical(controlsBefore, controlsAfter),
          isTrue,
          reason: '滚动时不应重建外层 ReaderClassicControls',
        );
        final sliderAfter = _classicSlider(tester);
        expect(sliderAfter.value, greaterThan(0));
        final page = sliderAfter.value.round();
        expect(
          find.descendant(
            of: find.byType(ReaderClassicControls),
            matching: find.text('${page + 1}/$count'),
          ),
          findsOneWidget,
        );
        expect(tester.takeException(), isNull);
      });
    }

    testWidgets('archive modern controls follow wheel scroll locally', (
      tester,
    ) async {
      final styleStore = AppThemeStyleStore();
      addTearDown(styleStore.dispose);
      await styleStore.select(AppThemeStyle.archive);
      await _mountStyledReader(
        tester,
        styleStore,
        preferences: const {
          'reader_page_mode': 'scroll',
          'reader_scroll_chapter_mode': 'replace',
        },
      );
      await _toggleMenu(tester);
      final controlsBefore = tester.widget<ReaderControls>(
        find.byType(ReaderControls),
      );
      final finder = find.byKey(
        const ValueKey('reader-chrome-progress-slider'),
      );
      expect(finder, findsOneWidget);
      final before = tester.widget<AppGlassSlider>(finder).value;
      await _wheelScroll(tester, -900);
      final controlsAfter = tester.widget<ReaderControls>(
        find.byType(ReaderControls),
      );
      expect(identical(controlsBefore, controlsAfter), isTrue);
      expect(tester.widget<AppGlassSlider>(finder).value, greaterThan(before));
      expect(tester.takeException(), isNull);
    });

    testWidgets(
      'hidden classic controls pause updates and catch up when shown',
      (tester) async {
        final styleStore = AppThemeStyleStore();
        addTearDown(styleStore.dispose);
        await styleStore.select(AppThemeStyle.classic);
        await _mountStyledReader(
          tester,
          styleStore,
          preferences: const {
            'reader_page_mode': 'scroll',
            'reader_scroll_chapter_mode': 'replace',
          },
        );
        await _toggleMenu(tester);
        final initial = _classicSlider(tester).value;
        await _toggleMenu(tester); // hide controls
        expect(
          find.byKey(const ValueKey('reader-page-progress-slider')),
          findsNothing,
        );
        await _wheelScroll(tester, -900);
        await _toggleMenu(tester); // reopen controls
        final updated = _classicSlider(tester);
        expect(updated.value, greaterThan(initial));
        final page = updated.value.round();
        final count = updated.max.round() + 1;
        expect(
          find.descendant(
            of: find.byType(ReaderClassicControls),
            matching: find.text('${page + 1}/$count'),
          ),
          findsOneWidget,
        );
        expect(tester.takeException(), isNull);
      },
    );

    testWidgets(
      'dragging preview survives external scroll and commits locally',
      (tester) async {
        final styleStore = AppThemeStyleStore();
        addTearDown(styleStore.dispose);
        await styleStore.select(AppThemeStyle.classic);
        await _mountStyledReader(
          tester,
          styleStore,
          preferences: const {
            'reader_page_mode': 'scroll',
            'reader_scroll_chapter_mode': 'replace',
          },
        );
        await _toggleMenu(tester);
        final finder = find.byKey(
          const ValueKey('reader-page-progress-slider'),
        );
        var slider = tester.widget<Slider>(finder);
        final count = slider.max.round() + 1;
        final target = (count - 1).toDouble();
        slider.onChangeStart!(target);
        await tester.pump();
        slider = tester.widget<Slider>(finder);
        slider.onChanged!(target);
        await tester.pump();
        await tester.pump();
        expect(_classicSlider(tester).value, target);
        await _wheelScroll(tester, -300);
        expect(_classicSlider(tester).value, target, reason: '拖动预览不应被外部滚动通知覆盖');
        final sliderForEnd = tester.widget<Slider>(finder);
        sliderForEnd.onChangeEnd!(target);
        await pumpReaderAndSettle(tester);
        expect(_classicSlider(tester).value, target);
        expect(
          find.descendant(
            of: find.byType(ReaderClassicControls),
            matching: find.text('${target.round() + 1}/$count'),
          ),
          findsOneWidget,
        );
        expect(tester.takeException(), isNull);
      },
    );

    testWidgets('chapter switch updates classic page total and index', (
      tester,
    ) async {
      final styleStore = AppThemeStyleStore();
      addTearDown(styleStore.dispose);
      await styleStore.select(AppThemeStyle.classic);
      await _mountStyledReader(
        tester,
        styleStore,
        preferences: const {
          'reader_page_mode': 'scroll',
          'reader_scroll_chapter_mode': 'replace',
        },
        size: const Size(360, 600),
        loader: (chapter) async =>
            _chapterText(chapter, paragraphs: chapter.itemId == 'c0' ? 60 : 12),
      );
      await _toggleMenu(tester);
      final firstCount = _classicSlider(tester).max.round() + 1;
      await tester.tap(
        find.byKey(const ValueKey('reader-classic-next-chapter')),
      );
      await pumpReaderAndSettle(tester);
      final next = _classicSlider(tester);
      final secondCount = next.max.round() + 1;
      expect(secondCount, isNot(firstCount));
      expect(next.value, 0);
      expect(
        find.descendant(
          of: find.byType(ReaderClassicControls),
          matching: find.text('1/$secondCount'),
        ),
        findsOneWidget,
      );
      expect(tester.takeException(), isNull);
    });
  });

  group('R4 rule changes refresh active and preloaded chapters', () {
    testWidgets(
      'add, disable, edit and delete highlight rule refresh both chapters',
      (tester) async {
        await _resetHighlightRules(tester);
        final state = await _mountJoined(
          tester,
          chapters: _chapters(2),
          loader: (chapter) async => _chapterText(
            chapter,
            keyword: chapter.itemId == 'c0' ? '共振词' : '共振词 新词',
          ),
        );
        expect(
          _bodyBlockWith(state.chapterAt(0)!.layout, '共振词').ruleMatches,
          isEmpty,
        );
        expect(
          _bodyBlockWith(state.chapterAt(1)!.layout, '共振词').ruleMatches,
          isEmpty,
        );

        await _upsertRule(tester, _rule('共振词'));
        expect(
          _bodyBlockWith(
            state.chapterAt(0)!.layout,
            '共振词',
          ).ruleMatches.any((match) => match.rule.pattern == '共振词'),
          isTrue,
        );
        expect(
          _bodyBlockWith(
            state.chapterAt(1)!.layout,
            '共振词',
          ).ruleMatches.any((match) => match.rule.pattern == '共振词'),
          isTrue,
        );

        await _upsertRule(tester, _rule('共振词').copyWith({'enabled': false}));
        expect(
          _bodyBlockWith(state.chapterAt(1)!.layout, '共振词').ruleMatches,
          isEmpty,
        );
        expect(
          _bodyBlockWith(state.chapterAt(0)!.layout, '共振词').ruleMatches,
          isEmpty,
        );

        await _upsertRule(tester, _rule('新词').copyWith({'enabled': true}));
        expect(
          _bodyBlockWith(
            state.chapterAt(1)!.layout,
            '新词',
          ).ruleMatches.any((match) => match.rule.pattern == '新词'),
          isTrue,
        );
        expect(
          _bodyBlockWith(
            state.chapterAt(1)!.layout,
            '共振词',
          ).ruleMatches.any((match) => match.rule.pattern == '共振词'),
          isFalse,
        );

        await _deleteRule(tester, 'review-rule');
        expect(
          _bodyBlockWith(state.chapterAt(1)!.layout, '新词').ruleMatches,
          isEmpty,
        );
        expect(
          _bodyBlockWith(state.chapterAt(0)!.layout, '共振词').ruleMatches,
          isEmpty,
        );
        expect(tester.takeException(), isNull);
      },
    );

    testWidgets('rule reorder refreshes preloaded chapter rule precedence', (
      tester,
    ) async {
      await _resetHighlightRules(tester);
      final state = await _mountJoined(
        tester,
        chapters: _chapters(2),
        loader: (chapter) async => _chapterText(chapter, keyword: '共振词'),
      );
      await _upsertRule(tester, _rule('共振词', id: 'first'));
      await _upsertRule(tester, _rule('共振词', id: 'second'));
      List<String> orderAt(int index) => _bodyBlockWith(
        state.chapterAt(index)!.layout,
        '共振词',
      ).ruleMatches.map((match) => match.rule.id).toList();
      expect(orderAt(1), ['first', 'second']);
      final before = ReaderHighlightRuleStore.instance.revision;
      await _runIoOp(
        tester,
        () => ReaderHighlightRuleStore.instance.move('second', -1),
      );
      await _waitForRuleRevision(tester, before);
      expect(orderAt(1), ['second', 'first']);
      expect(orderAt(0), ['second', 'first']);
      expect(tester.takeException(), isNull);
    });

    testWidgets('character mark changes refresh active and neighbor chapters', (
      tester,
    ) async {
      await _resetHighlightRules(tester);
      await prepareReaderPortTestConfiguration(tester);
      final characterStore = ReaderCharacterStore.instance;
      late ReaderCharacter character;
      await _runIoOp(tester, () async {
        await characterStore.load();
        await characterStore.saveMarks(ReaderCharacterMarks({'mode': 'off'}));
        final profile = await characterStore.ensureProfile(
          bookName: _bookTitle,
          bookAuthor: '',
          latestBookUrl: _bookId,
        );
        characterStore.setActiveWork(profile.workKey);
        character = await characterStore.putCharacter(
          ReaderCharacter({
            'workKey': profile.workKey,
            'name': '林川',
            'enabled': true,
          }),
        );
      });
      final state = await _mountJoined(
        tester,
        chapters: _chapters(2),
        loader: (chapter) async => _chapterText(chapter, keyword: '林川'),
      );
      expect(
        _bodyBlockWith(state.chapterAt(1)!.layout, '林川').ruleMatches,
        isEmpty,
      );
      await _runIoOp(
        tester,
        () => characterStore.saveMarks(
          ReaderCharacterMarks({'mode': 'underline'}),
        ),
      );
      await pumpReaderAndSettle(tester);
      bool hasCharacterMatch(ReaderChapterLayout layout) =>
          _bodyBlockWith(layout, '林川').ruleMatches.any(
            (match) =>
                match.character && match.rule.id == 'character:${character.id}',
          );
      expect(hasCharacterMatch(state.chapterAt(0)!.layout), isTrue);
      expect(hasCharacterMatch(state.chapterAt(1)!.layout), isTrue);
      await _runIoOp(
        tester,
        () => characterStore.saveMarks(ReaderCharacterMarks({'mode': 'off'})),
      );
      await pumpReaderAndSettle(tester);
      expect(hasCharacterMatch(state.chapterAt(1)!.layout), isFalse);
      expect(hasCharacterMatch(state.chapterAt(0)!.layout), isFalse);
      expect(tester.takeException(), isNull);
    });

    testWidgets('paint-only rule edit reuses measured geometry and repaints', (
      tester,
    ) async {
      await _resetHighlightRules(tester);
      var loadCalls = 0;
      final state = await _mountJoined(
        tester,
        chapters: _chapters(2),
        loader: (chapter) async {
          loadCalls++;
          return _chapterText(chapter, keyword: '共振词');
        },
      );
      await _upsertRule(tester, _rule('共振词'));
      final before = state.chapterAt(0)!.layout;
      final beforeBlock = _bodyBlockWith(before, '共振词');
      final neighborBefore = _bodyBlockWith(state.chapterAt(1)!.layout, '共振词');
      final neighborLines = neighborBefore.lines;
      final callsBeforePaintEdit = loadCalls;
      expect(
        beforeBlock.ruleMatches.single.rule.config.integer('textColor'),
        0xFF1E88E5,
      );

      await _upsertRule(
        tester,
        _rule(
          '共振词',
        ).copyWith({'textColor': 0xFFD32F2F, 'underlineColor': 0xFFD32F2F}),
      );
      final after = state.chapterAt(0)!.layout;
      final afterBlock = _bodyBlockWith(after, '共振词');
      expect(identical(afterBlock.lines, beforeBlock.lines), isTrue);
      expect(loadCalls, callsBeforePaintEdit, reason: '纯样式规则编辑不应重读邻章正文');
      final neighborAfter = _bodyBlockWith(state.chapterAt(1)!.layout, '共振词');
      expect(identical(neighborAfter.lines, neighborLines), isTrue);
      expect(
        afterBlock.ruleMatches.single.rule.config.integer('textColor'),
        0xFFD32F2F,
      );
      Color? matchedColor(ReaderContentBlock block) {
        Color? result;
        void visit(InlineSpan span, TextStyle? inherited) {
          if (span is! TextSpan) return;
          final style = inherited?.merge(span.style) ?? span.style;
          if (span.text == '共振词') result = style?.color;
          for (final child in span.children ?? const <InlineSpan>[]) {
            visit(child, style);
          }
        }

        visit(block.span, null);
        return result;
      }

      expect(matchedColor(afterBlock), const Color(0xFFD32F2F));
      expect(
        matchedColor(_bodyBlockWith(state.chapterAt(1)!.layout, '共振词')),
        const Color(0xFFD32F2F),
      );
      expect(tester.takeException(), isNull);
    });

    testWidgets(
      'rule added while long neighbor is slicing discards stale layout',
      (tester) async {
        await _resetHighlightRules(tester);
        final state = await _mountJoined(
          tester,
          chapters: _chapters(2),
          loader: (chapter) async => _chapterText(
            chapter,
            paragraphs: chapter.itemId == 'c1' ? 220 : 2,
            keyword: chapter.itemId == 'c1' ? '共振词' : '',
          ),
          settle: false,
        );
        expect(state.chapterAt(0), isNotNull);
        var pumps = 0;
        while (state.chapterAt(1) == null && pumps < 2) {
          await tester.pump(const Duration(milliseconds: 16));
          pumps++;
        }
        final wasStillSlicing = state.chapterAt(1) == null;
        await _upsertRule(tester, _rule('共振词'));
        final layout = state.chapterAt(1)!.layout;
        expect(
          _bodyBlockWith(
            layout,
            '共振词',
          ).ruleMatches.any((match) => match.rule.pattern == '共振词'),
          isTrue,
          reason: wasStillSlicing ? '切片中的旧规则布局必须丢弃重建' : '预载章必须刷新规则',
        );
        expect(
          layout.blocks.where((block) => block.textId != null).length,
          220,
        );
        expect(tester.takeException(), isNull);
      },
    );
  });
}
