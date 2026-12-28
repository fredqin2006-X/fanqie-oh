import 'dart:async';
import 'dart:convert';

import 'package:flutter/material.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:fqapp/models/media_item.dart';
import 'package:fqapp/services/book_txt_export.dart';
import 'package:fqapp/services/reader_bookmark_store.dart';
import 'package:fqapp/services/reader_preferences.dart';
import 'package:fqapp/services/reader_underline_export.dart';
import 'package:fqapp/services/reader_underline_store.dart';
import 'package:fqapp/widgets/reader/reader_book_notes.dart';

const _bookmark = ReaderBookmark(
  bookId: 'book',
  chapterId: 'first',
  title: 'Old saved title',
  text: 'bookmark excerpt',
  sourceOffset: 47,
  createdAt: 1000,
);
const _paragraph = ReaderUnderline(
  bookId: 'book',
  chapterId: 'first',
  paraIndex: 71,
  blockIndex: 3,
  text: 'paragraph excerpt',
  createdAt: 3000,
);
const _range = ReaderRangeUnderline(
  bookId: 'book',
  chapterId: 'first',
  start: 83,
  end: 97,
  text: 'range excerpt',
  createdAt: 2000,
);
final _chapters = [
  Chapter(itemId: 'first', title: '第一章', volumeName: '上卷'),
  Chapter(itemId: 'second', title: '第二章', volumeName: '上卷'),
];

class _Bookmarks extends ReaderBookmarkStore {
  List<ReaderBookmark> records = [_bookmark];
  Future<List<ReaderBookmark>> Function(String)? loader;
  bool failRead = false;
  bool failDelete = false;
  final deleted = <String>[];
  int reads = 0;

  @override
  Future<List<ReaderBookmark>> loadBook(String bookId) async {
    reads++;
    if (loader != null) return loader!(bookId);
    if (failRead) throw StateError('read failed');
    return records.where((r) => r.bookId == bookId).toList();
  }

  @override
  Future<void> remove(String key) async {
    if (failDelete) throw StateError('delete failed');
    deleted.add(key);
    records.removeWhere((r) => r.key == key);
    changes.value++;
  }
}

class _Underlines extends ReaderUnderlineStore {
  List<ReaderUnderline> paragraphs = [_paragraph];
  List<ReaderRangeUnderline> ranges = [_range];
  bool failRead = false;
  bool failDelete = false;
  final deleted = <String>[];
  int paragraphReads = 0;
  int rangeReads = 0;

  @override
  Future<List<ReaderUnderline>> loadBook(String bookId) async {
    paragraphReads++;
    if (failRead) throw StateError('underline read failed');
    return paragraphs.where((r) => r.bookId == bookId).toList();
  }

  @override
  Future<List<ReaderRangeUnderline>> loadBookRanges(String bookId) async {
    rangeReads++;
    if (failRead) throw StateError('range read failed');
    return ranges.where((r) => r.bookId == bookId).toList();
  }

  @override
  Future<void> remove(String key) async {
    if (failDelete) throw StateError('underline delete failed');
    deleted.add(key);
    paragraphs.removeWhere((r) => r.key == key);
    ranges.removeWhere((r) => r.key == key);
    changes.value++;
  }

  @override
  Future<void> updateParagraph(ReaderUnderline underline) async {
    paragraphs = [
      for (final mark in paragraphs)
        if (mark.key == underline.key) underline else mark,
    ];
    changes.value++;
  }

  @override
  Future<void> updateRange(ReaderRangeUnderline underline) async {
    ranges = [
      for (final mark in ranges)
        if (mark.key == underline.key) underline else mark,
    ];
    changes.value++;
  }
}

class _CaptureSink implements TxtSink {
  final saved = <({String fileName, String text})>[];

  @override
  Future<ExportTarget> saveText({
    required String fileName,
    required String text,
  }) async {
    saved.add((fileName: fileName, text: text));
    return ExportTarget(path: fileName, isPublic: true);
  }
}

Widget _host(
  _Bookmarks bookmarks,
  _Underlines underlines, {
  String bookId = 'book',
  List<Chapter>? chapters,
  ReaderThemePreset preset = ReaderThemePreset.light,
  double scale = 1,
  bool underlinesOnly = false,
  String title = '',
  String author = '',
  TxtSink? exportSink,
  ValueChanged<ReaderBookmark>? onBookmark,
  ValueChanged<ReaderUnderline>? onUnderline,
  ValueChanged<ReaderRangeUnderline>? onRangeUnderline,
}) => MaterialApp(
  builder: (context, child) => MediaQuery(
    data: MediaQuery.of(context).copyWith(textScaler: TextScaler.linear(scale)),
    child: child!,
  ),
  home: Scaffold(
    body: ReaderBookNotes(
      bookId: bookId,
      chapters: chapters ?? _chapters,
      preset: preset,
      bookmarkStore: bookmarks,
      underlineStore: underlines,
      onBookmark: onBookmark ?? (_) {},
      onUnderline: onUnderline ?? (_) {},
      onRangeUnderline: onRangeUnderline ?? (_) {},
      title: title,
      author: author,
      exportSink: exportSink,
      underlinesOnly: underlinesOnly,
    ),
  ),
);

Finder _open(String type, String key) =>
    find.byKey(ValueKey('reader-book-notes-open-$type:$key'));
Finder _delete(String type, String key) =>
    find.byKey(ValueKey('reader-book-notes-delete-$type:$key'));

Future<void> _tap(WidgetTester tester, Finder finder) async {
  await tester.ensureVisible(finder);
  // Sliver scrolling updates the viewport before it lays out the revealed row.
  await tester.pumpAndSettle();
  expect(finder.hitTestable(), findsOneWidget);
  await tester.tap(finder);
  await tester.pumpAndSettle();
}

void main() {
  late _Bookmarks bookmarks;
  late _Underlines underlines;
  setUp(() {
    bookmarks = _Bookmarks();
    underlines = _Underlines();
  });
  tearDown(() {
    bookmarks.changes.dispose();
    underlines.changes.dispose();
  });

  testWidgets(
    'catalogue order, all record types and original navigation objects',
    (tester) async {
      const second = ReaderBookmark(
        bookId: 'book',
        chapterId: 'second',
        title: 'second',
        text: 'second excerpt',
        sourceOffset: 1,
        createdAt: 99999,
      );
      bookmarks.records.insert(0, second);
      Object? selected;
      await tester.pumpWidget(
        _host(
          bookmarks,
          underlines,
          onBookmark: (r) => selected = r,
          onUnderline: (r) => selected = r,
          onRangeUnderline: (r) => selected = r,
        ),
      );
      await tester.pumpAndSettle();
      expect(bookmarks.reads, 1);
      expect(underlines.paragraphReads, 1);
      expect(underlines.rangeReads, 1);
      expect(
        tester.getTopLeft(find.text('第一章')).dy,
        lessThan(tester.getTopLeft(find.text('第二章')).dy),
      );
      expect(find.text('书签'), findsNWidgets(3)); // Filter and two records.
      expect(find.text('段落划线'), findsOneWidget);
      expect(find.text('选文划线'), findsOneWidget);
      expect(find.textContaining('1970/'), findsWidgets);
      await _tap(tester, _open('bookmark', _bookmark.key));
      expect(selected, same(_bookmark));
      await _tap(tester, _open('underline', _paragraph.key));
      expect(selected, same(_paragraph));
      await _tap(tester, _open('underline', _range.key));
      expect(selected, same(_range));
      expect(tester.takeException(), isNull);
    },
  );

  testWidgets(
    'filters keep both underline formats and preserve outside-catalogue marks',
    (tester) async {
      const outside = ReaderBookmark(
        bookId: 'book',
        chapterId: 'missing',
        title: 'Misleading saved chapter',
        text: 'outside excerpt',
        sourceOffset: 4,
        createdAt: 0,
      );
      bookmarks.records.add(outside);
      await tester.pumpWidget(_host(bookmarks, underlines));
      await tester.pumpAndSettle();
      await _tap(
        tester,
        find.byKey(const ValueKey('reader-book-notes-filter-underlines')),
      );
      expect(find.text('bookmark excerpt'), findsNothing);
      expect(find.text('paragraph excerpt'), findsOneWidget);
      expect(find.text('range excerpt'), findsOneWidget);
      await _tap(
        tester,
        find.byKey(const ValueKey('reader-book-notes-filter-bookmarks')),
      );
      expect(find.text('paragraph excerpt'), findsNothing);
      expect(find.text('range excerpt'), findsNothing);
      expect(find.text('outside excerpt'), findsOneWidget);
      expect(find.text('目录外章节'), findsOneWidget);
      expect(find.text('Misleading saved chapter'), findsNothing);
      expect(find.text('时间未记录'), findsOneWidget);
    },
  );

  testWidgets('underline list edits color and note without changing identity', (
    tester,
  ) async {
    await tester.pumpWidget(_host(bookmarks, underlines, underlinesOnly: true));
    await tester.pumpAndSettle();

    final paragraphEdit = find.byKey(
      ValueKey('reader-book-notes-edit-underline:${_paragraph.key}'),
    );
    await _tap(tester, paragraphEdit);
    await tester.tap(
      find.byKey(ValueKey('reader-underline-color-${0xff1e88e5}')),
    );
    await tester.enterText(
      find.byKey(const ValueKey('reader-underline-note')),
      '伏笔备注',
    );
    await tester.tap(find.byKey(const ValueKey('reader-underline-save')));
    await tester.pumpAndSettle();

    expect(underlines.paragraphs.single.key, _paragraph.key);
    expect(underlines.paragraphs.single.color, 0xff1e88e5);
    expect(underlines.paragraphs.single.note, '伏笔备注');
    expect(find.text('备注：伏笔备注'), findsOneWidget);
    expect(find.text('自定义颜色'), findsOneWidget);
  });

  test('Markdown groups paragraph ordinals separately from range offsets', () {
    final output = ReaderUnderlineExport.toMarkdown(
      title: '书籍',
      author: '',
      chapterTitles: const {'first': '第一章'},
      paragraphs: const [
        ReaderUnderline(
          bookId: 'book',
          chapterId: 'first',
          blockIndex: 10,
          text: '后文段落',
        ),
        ReaderUnderline(
          bookId: 'book',
          chapterId: 'first',
          blockIndex: 1,
          text: '前文段落',
        ),
      ],
      ranges: const [
        ReaderRangeUnderline(
          bookId: 'book',
          chapterId: 'first',
          start: 5,
          end: 8,
          text: '前文选文',
        ),
        ReaderRangeUnderline(
          bookId: 'book',
          chapterId: 'first',
          start: 50,
          end: 53,
          text: '后文选文',
        ),
      ],
    );
    expect(output, contains('先列段落划线（按段落顺序）'));
    expect(output.indexOf('前文段落'), lessThan(output.indexOf('后文段落')));
    expect(output.indexOf('后文段落'), lessThan(output.indexOf('前文选文')));
    expect(output.indexOf('前文选文'), lessThan(output.indexOf('后文选文')));
  });

  testWidgets('underline list exports manual records as JSON and Markdown', (
    tester,
  ) async {
    const paragraph = ReaderUnderline(
      bookId: 'book',
      chapterId: 'first',
      paraIndex: 71,
      blockIndex: 3,
      text: 'paragraph excerpt',
      color: 0xff43a047,
      note: 'JSON and Markdown note',
    );
    const range = ReaderRangeUnderline(
      bookId: 'book',
      chapterId: 'first',
      start: 83,
      end: 97,
      text: 'range excerpt',
      color: 0xff1e88e5,
      note: 'range note',
    );
    underlines.paragraphs = [paragraph];
    underlines.ranges = [range];
    final sink = _CaptureSink();
    await tester.pumpWidget(
      _host(
        bookmarks,
        underlines,
        underlinesOnly: true,
        title: '星海漫游',
        author: '作者',
        exportSink: sink,
      ),
    );
    await tester.pumpAndSettle();

    await _tap(
      tester,
      find.byKey(const ValueKey('reader-underlines-export-json')),
    );
    expect(sink.saved, hasLength(1));
    expect(sink.saved.single.fileName, 'underlines-星海漫游.json');
    final json = jsonDecode(sink.saved.single.text) as Map<String, dynamic>;
    expect(json['format'], 'fqapp-reader-underlines');
    expect(json['bookId'], 'book');
    expect(json['paragraphs'], [paragraph.toMap()]);
    expect(json['ranges'], [range.toMap()]);
    expect(json.toString(), isNot(contains('bookmark excerpt')));

    await _tap(
      tester,
      find.byKey(const ValueKey('reader-underlines-export-markdown')),
    );
    expect(sink.saved, hasLength(2));
    expect(sink.saved.last.fileName, 'underlines-星海漫游.md');
    expect(sink.saved.last.text, contains('# 星海漫游 · 作者'));
    expect(sink.saved.last.text, contains('## 第一章'));
    expect(sink.saved.last.text, contains('paragraph excerpt'));
    expect(sink.saved.last.text, contains('选文划线 · #FF1E88E5'));
    expect(sink.saved.last.text, contains('备注：range note'));
    expect(sink.saved.last.text, contains('备注：JSON and Markdown note'));
    expect(sink.saved.last.text, isNot(contains('bookmark excerpt')));
  });

  testWidgets(
    'delete requires confirmation, cancellation and failed-delete retry preserve records',
    (tester) async {
      await tester.pumpWidget(_host(bookmarks, underlines));
      await tester.pumpAndSettle();
      await _tap(tester, _delete('bookmark', _bookmark.key));
      expect(bookmarks.deleted, isEmpty);
      await _tap(
        tester,
        find.byKey(const ValueKey('reader-book-notes-cancel-delete')),
      );
      expect(bookmarks.deleted, isEmpty);
      expect(
        find.byKey(const ValueKey('reader-book-notes-confirm-delete')),
        findsNothing,
      );
      await _tap(tester, _delete('bookmark', _bookmark.key));
      bookmarks.failDelete = true;
      await _tap(
        tester,
        find.byKey(const ValueKey('reader-book-notes-confirm-delete')),
      );
      expect(find.text('书签删除失败，记录仍保留'), findsOneWidget);
      expect(find.text('bookmark excerpt'), findsOneWidget);
      bookmarks.failDelete = false;
      await _tap(
        tester,
        find.byKey(const ValueKey('reader-book-notes-retry-delete')),
      );
      expect(bookmarks.deleted, [_bookmark.key]);
      expect(find.text('bookmark excerpt'), findsNothing);
      expect(underlines.deleted, isEmpty);
      for (final record in [_paragraph, _range]) {
        final key = record is ReaderUnderline
            ? record.key
            : (record as ReaderRangeUnderline).key;
        await _tap(tester, _delete('underline', key));
        await _tap(
          tester,
          find.byKey(const ValueKey('reader-book-notes-confirm-delete')),
        );
      }
      expect(underlines.deleted, [_paragraph.key, _range.key]);
      expect(find.text('本书还没有书签或划线'), findsOneWidget);
    },
  );

  testWidgets(
    'notifications reload both stores and failed reads never appear empty',
    (tester) async {
      bookmarks.failRead = true;
      await tester.pumpWidget(_host(bookmarks, underlines));
      await tester.pumpAndSettle();
      expect(find.text('阅读记录读取失败，请重试'), findsOneWidget);
      expect(find.text('本书还没有书签或划线'), findsNothing);
      bookmarks.failRead = false;
      await _tap(
        tester,
        find.byKey(const ValueKey('reader-book-notes-reload')),
      );
      expect(find.text('bookmark excerpt'), findsOneWidget);
      underlines.failRead = true;
      underlines.changes.value++;
      await tester.pumpAndSettle();
      expect(find.text('阅读记录读取失败，请重试'), findsOneWidget);
      expect(find.text('bookmark excerpt'), findsOneWidget);
      expect(find.text('paragraph excerpt'), findsOneWidget);
      underlines.failRead = false;
      bookmarks.records.clear();
      underlines.paragraphs.clear();
      underlines.ranges.clear();
      bookmarks.changes.value++;
      await tester.pumpAndSettle();
      expect(find.text('本书还没有书签或划线'), findsOneWidget);
      expect(find.text('阅读记录读取失败，请重试'), findsNothing);
    },
  );

  testWidgets(
    'old book reads cannot replace a new book and disposal ignores late completion',
    (tester) async {
      final oldRead = Completer<List<ReaderBookmark>>();
      bookmarks.loader = (bookId) =>
          bookId == 'book' ? oldRead.future : Future.value(const []);
      await tester.pumpWidget(_host(bookmarks, underlines));
      await tester.pump();
      await tester.pumpWidget(_host(bookmarks, underlines, bookId: 'new-book'));
      await tester.pumpAndSettle();
      oldRead.complete([_bookmark]);
      await tester.pumpAndSettle();
      expect(find.text('bookmark excerpt'), findsNothing);
      expect(find.text('本书还没有书签或划线'), findsOneWidget);
      final lateRead = Completer<List<ReaderBookmark>>();
      bookmarks.loader = (_) => lateRead.future;
      bookmarks.changes.value++;
      await tester.pump();
      await tester.pumpWidget(const MaterialApp(home: SizedBox()));
      lateRead.completeError(StateError('late error'));
      await tester.pumpAndSettle();
      expect(tester.takeException(), isNull);
    },
  );

  testWidgets('replacement detaches old store notifications', (tester) async {
    await tester.pumpWidget(_host(bookmarks, underlines));
    await tester.pumpAndSettle();
    final replacement = _Bookmarks()..records = [];
    addTearDown(replacement.changes.dispose);
    await tester.pumpWidget(_host(replacement, underlines));
    await tester.pumpAndSettle();
    final reads = replacement.reads;
    bookmarks.changes.value++;
    await tester.pumpAndSettle();
    expect(replacement.reads, reads);
    expect(find.text('bookmark excerpt'), findsNothing);
  });

  testWidgets(
    'narrow dark panel supports 2x text and scrolls inline confirmation',
    (tester) async {
      tester.view.physicalSize = const Size(280, 420);
      tester.view.devicePixelRatio = 1;
      addTearDown(tester.view.resetPhysicalSize);
      addTearDown(tester.view.resetDevicePixelRatio);
      await tester.pumpWidget(
        _host(bookmarks, underlines, preset: ReaderThemePreset.dark, scale: 2),
      );
      await tester.pumpAndSettle();
      await _tap(tester, _delete('underline', _paragraph.key));
      await _tap(
        tester,
        find.byKey(const ValueKey('reader-book-notes-cancel-delete')),
      );
      expect(
        find.byKey(const ValueKey('reader-book-notes-confirm-delete')),
        findsNothing,
      );
      expect(underlines.deleted, isEmpty);
      expect(underlines.paragraphs, contains(_paragraph));
      await _tap(tester, _open('underline', _range.key));
      expect(tester.takeException(), isNull);
      expect(find.byType(ReaderBookNotes), findsOneWidget);
      expect(
        find.byType(Scaffold),
        findsOneWidget,
      ); // Only the host owns a shell.
    },
  );
}
