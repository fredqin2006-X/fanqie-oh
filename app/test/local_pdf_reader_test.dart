import 'dart:convert';
import 'dart:ui' as ui;
import 'dart:io';
import 'dart:typed_data';

import 'package:flutter_test/flutter_test.dart';
import 'package:flutter/material.dart';

import 'package:fqapp/pages/pdf_reader_page.dart';
import 'package:fqapp/services/imported_book_store.dart';
import 'package:fqapp/services/local_pdf_document.dart';
import 'package:fqapp/services/reader_history.dart';

import 'support/fakes.dart';

Uint8List _minimalPdfBytes({
  int pages = 3,
  bool encrypted = false,
  String? title,
}) {
  final sb = StringBuffer()..writeln('%PDF-1.4');
  sb.writeln('1 0 obj << /Type /Catalog /Pages 2 0 R >> endobj');
  final kids = List.generate(pages, (i) => '${3 + i} 0 R').join(' ');
  sb.writeln('2 0 obj << /Type /Pages /Count $pages /Kids [$kids] >> endobj');
  for (var i = 0; i < pages; i++) {
    sb.writeln(
      '${3 + i} 0 obj << /Type /Page /Parent 2 0 R /MediaBox [0 0 595 842] >> endobj',
    );
  }
  if (title != null) {
    sb.writeln('${3 + pages} 0 obj << /Title ($title) >> endobj');
  }
  if (encrypted) {
    sb.writeln('trailer << /Root 1 0 R /Encrypt 99 0 R >>');
  } else {
    sb.writeln('trailer << /Root 1 0 R >>');
  }
  sb.writeln('%%EOF');
  return Uint8List.fromList(latin1.encode(sb.toString()));
}

// 1x1 valid transparent PNG for testing Image.memory rendering.
final Uint8List _validPng = Uint8List.fromList(const [
  0x89,
  0x50,
  0x4e,
  0x47,
  0x0d,
  0x0a,
  0x1a,
  0x0a,
  0x00,
  0x00,
  0x00,
  0x0d,
  0x49,
  0x48,
  0x44,
  0x52,
  0x00,
  0x00,
  0x00,
  0x01,
  0x00,
  0x00,
  0x00,
  0x01,
  0x08,
  0x06,
  0x00,
  0x00,
  0x00,
  0x1f,
  0x15,
  0xc4,
  0x89,
  0x00,
  0x00,
  0x00,
  0x0a,
  0x49,
  0x44,
  0x41,
  0x54,
  0x78,
  0x9c,
  0x63,
  0x00,
  0x01,
  0x00,
  0x00,
  0x05,
  0x00,
  0x01,
  0x0d,
  0x0a,
  0x2d,
  0xb4,
  0x00,
  0x00,
  0x00,
  0x00,
  0x49,
  0x45,
  0x4e,
  0x44,
  0xae,
  0x42,
  0x60,
  0x82,
]);

class _FakePdfRenderer implements LocalPdfRenderer {
  _FakePdfRenderer({required this.totalPages, this.error, this.raw});

  final int totalPages;
  final Object? error;
  final RenderedPdfPage? raw;
  final List<int> renderedPages = [];

  @override
  Future<int> pageCount(String path) async {
    if (error != null) throw error!;
    return totalPages;
  }

  @override
  Future<RenderedPdfPage> renderPage(
    String path, {
    required int pageIndex,
    required int targetWidth,
  }) async {
    if (error != null) throw error!;
    renderedPages.add(pageIndex);
    return raw ??
        RenderedPdfPage(
          bytes: _validPng,
          width: 600,
          height: 800,
          pageCount: totalPages,
        );
  }
}

void main() {
  TestWidgetsFlutterBinding.ensureInitialized();

  group('inspectPdfBytes', () {
    test(
      'parses valid multi-page PDF version, title, and physical page count',
      () {
        final bytes = _minimalPdfBytes(pages: 4, title: 'Sample Manual');
        final meta = inspectPdfBytes(bytes);
        expect(meta.version, '1.4');
        expect(meta.pageCount, 4);
        expect(meta.title, 'Sample Manual');
      },
    );

    test(
      'rejects encrypted PDF without DRM bypass and rejects non-PDF input',
      () {
        expect(
          () => inspectPdfBytes(_minimalPdfBytes(encrypted: true)),
          throwsA(
            isA<FormatException>().having(
              (e) => e.message,
              'message',
              contains('加密'),
            ),
          ),
        );
        expect(
          () => inspectPdfBytes(Uint8List.fromList(utf8.encode('not a pdf'))),
          throwsFormatException,
        );
      },
    );
  });

  group('ImportedBookStore PDF preservation', () {
    late Directory tempDir;
    late ImportedBookStore store;

    setUp(() async {
      tempDir = await Directory.systemTemp.createTemp('pdf_store_test_');
      store = ImportedBookStore(rootDirectoryProvider: () async => tempDir);
    });

    tearDown(() async {
      if (await tempDir.exists()) {
        await tempDir.delete(recursive: true);
      }
    });

    test(
      'imports PDF preserving untouched original source bytes alongside TXT',
      () async {
        final pdfBytes = _minimalPdfBytes(pages: 3, title: 'Physics Notes');
        final pdfBook = await store.importBytes(
          fileName: 'physics.pdf',
          bytes: pdfBytes,
        );
        expect(pdfBook.format, 'pdf');
        expect(pdfBook.chapters, hasLength(3));
        expect(pdfBook.chapters.first.title, '第 1 页');
        final sourceFile = await store.pdfSourceFile(pdfBook.id);
        expect(sourceFile, isNotNull);
        expect(await sourceFile!.readAsBytes(), pdfBytes);

        final txtBook = await store.importBytes(
          fileName: 'story.txt',
          bytes: Uint8List.fromList(utf8.encode('第一章 序幕\n这是普通文本书籍。')),
        );
        expect(txtBook.format, 'txt');
        expect(await store.pdfSourceFile(txtBook.id), isNull);
      },
    );
  });

  group('PdfReaderPage navigation, restore, and honest limitations', () {
    testWidgets(
      'renders pages, navigates, persists physical page, and explains limitations',
      (tester) async {
        final readerStore = MemoryReaderStore();
        final renderer = _FakePdfRenderer(totalPages: 3);

        await tester.pumpWidget(
          MaterialApp(
            home: PdfReaderPage(
              bookId: 'local_100_abc',
              title: '本地文档',
              filePath: '/tmp/sample.pdf',
              initialPageCount: 3,
              startPage: 0,
              readerStore: readerStore,
              renderer: renderer,
            ),
          ),
        );
        await tester.pumpAndSettle();

        expect(find.byKey(const ValueKey('pdf-page-image-0')), findsOneWidget);
        expect(find.textContaining('第 1 / 3 页'), findsOneWidget);
        expect(find.textContaining('不支持文本选区与检索'), findsOneWidget);

        // Navigate to page 2.
        await tester.tap(find.byKey(const ValueKey('pdf-next-page')));
        await tester.pumpAndSettle();
        expect(find.byKey(const ValueKey('pdf-page-image-1')), findsOneWidget);
        expect(find.textContaining('第 2 / 3 页'), findsOneWidget);

        // Check persisted physical page identity in ReaderHistory.
        final saved = await ReaderHistory(readerStore).load('local_100_abc');
        expect(saved, isNotNull);
        expect(saved!['episode'], 1);
        expect(saved['chapterId'], 'local_100_abc:page:1');

        // Open capability explanation dialog.
        await tester.tap(find.byKey(const ValueKey('pdf-capability-info')));
        await tester.pumpAndSettle();
        expect(find.text('本地 PDF 阅读说明'), findsOneWidget);
        expect(find.textContaining('不会生成假文本替代'), findsOneWidget);
      },
    );

    testWidgets('raw RGBA PDF pages preserve color and padded rows', (
      tester,
    ) async {
      final renderer = _FakePdfRenderer(
        totalPages: 1,
        raw: RenderedPdfPage(
          width: 1,
          height: 2,
          pageCount: 1,
          rgbaStride: 8,
          bytes: Uint8List.fromList([
            255,
            0,
            0,
            255,
            0,
            0,
            0,
            0,
            0,
            0,
            255,
            255,
            0,
            0,
            0,
            0,
          ]),
        ),
      );
      await tester.pumpWidget(
        MaterialApp(
          home: PdfReaderPage(
            bookId: 'rgba',
            title: 'PDF',
            filePath: 'sample.pdf',
            initialPageCount: 1,
            readerStore: MemoryReaderStore(),
            renderer: renderer,
          ),
        ),
      );
      final page = find.byKey(const ValueKey('pdf-page-image-0'));
      for (var i = 0; i < 40 && page.evaluate().isEmpty; i++) {
        await tester.runAsync(
          () => Future<void>.delayed(const Duration(milliseconds: 25)),
        );
        await tester.pump();
      }
      final image = tester.widget<RawImage>(page).image!;
      // Read the painted result. Raw codec storage can still contain row padding.
      final pixels = await tester.runAsync(() async {
        final recorder = ui.PictureRecorder();
        ui.Canvas(recorder).drawImage(image, Offset.zero, Paint());
        final picture = recorder.endRecording();
        try {
          final painted = await picture.toImage(1, 2);
          try {
            return await painted.toByteData(format: ui.ImageByteFormat.rawRgba);
          } finally {
            painted.dispose();
          }
        } finally {
          picture.dispose();
        }
      });
      expect(
        pixels!.buffer.asUint8List(pixels.offsetInBytes, pixels.lengthInBytes),
        [255, 0, 0, 255, 0, 0, 255, 255],
      );
      await tester.pumpWidget(const SizedBox());
    });

    testWidgets('slider previews locally and commits only the final page', (
      tester,
    ) async {
      final store = MemoryReaderStore();
      final renderer = _FakePdfRenderer(totalPages: 20);
      await tester.pumpWidget(
        MaterialApp(
          home: PdfReaderPage(
            bookId: 'slide',
            title: 'PDF',
            filePath: 'sample.pdf',
            initialPageCount: 20,
            readerStore: store,
            renderer: renderer,
          ),
        ),
      );
      await tester.pumpAndSettle();
      await tester.pump(const Duration(milliseconds: 200));
      expect(
        renderer.renderedPages,
        [0, 1],
        reason: 'only the immediate neighbor is prefetched',
      );
      renderer.renderedPages.clear();
      final slider = find.byKey(const ValueKey('pdf-page-slider'));
      final drag = await tester.startGesture(tester.getCenter(slider));
      await drag.moveBy(const Offset(100, 0));
      await tester.pump();
      await drag.moveBy(const Offset(50, 0));
      await tester.pump();
      final preview = tester.widget<Slider>(slider).value.round();
      expect(preview, greaterThan(1));
      expect(renderer.renderedPages, isEmpty);
      expect((await ReaderHistory(store).load('slide'))!['episode'], 0);
      await drag.up();
      await tester.pump();
      expect(renderer.renderedPages, [preview]);
      expect((await ReaderHistory(store).load('slide'))!['episode'], preview);
      await tester.pumpWidget(const SizedBox());
    });

    testWidgets('surfaces platform/encryption renderer error cleanly', (
      tester,
    ) async {
      final renderer = _FakePdfRenderer(
        totalPages: 1,
        error: const LocalPdfException(
          'PDF_ENCRYPTED',
          '此 PDF 已加密或受密码保护，暂不支持打开',
        ),
      );
      await tester.pumpWidget(
        MaterialApp(
          home: PdfReaderPage(
            bookId: 'local_101_def',
            title: '加密文档',
            filePath: '/tmp/enc.pdf',
            initialPageCount: 1,
            readerStore: MemoryReaderStore(),
            renderer: renderer,
          ),
        ),
      );
      await tester.pumpAndSettle();
      expect(find.byKey(const ValueKey('pdf-error-message')), findsOneWidget);
      expect(find.textContaining('已加密'), findsOneWidget);
    });
  });
}
