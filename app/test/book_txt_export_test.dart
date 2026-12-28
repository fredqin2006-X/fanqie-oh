import 'dart:async';
import 'dart:convert';

import 'package:flutter/services.dart';
import 'package:flutter_test/flutter_test.dart';

import 'package:fqapp/models/media_item.dart';
import 'package:fqapp/services/book_txt_export.dart';
import 'package:fqapp/services/chapter_text_formatter.dart';
import 'package:fqapp/services/txt_text_pipeline.dart';

void main() {
  TestWidgetsFlutterBinding.ensureInitialized();

  Chapter chapter(String id, String title) =>
      Chapter(itemId: id, title: title, volumeName: '');

  group('exportFileName', () {
    test('keeps the title and appends .txt', () {
      expect(exportFileName('番茄小说'), '番茄小说.txt');
    });

    test('folds path separators and other reserved characters', () {
      expect(exportFileName(r'a/b\c:d*e?f"g<h>i|j'), 'a_b_c_d_e_f_g_h_i_j.txt');
    });

    test('drops control characters and edge dots', () {
      expect(exportFileName('  ..名字\u0000\n.x  '), '名字.x.txt');
    });

    test('falls back for a whitespace-only title', () {
      expect(exportFileName('   '), 'book.txt');
    });

    test('caps a long stem without splitting a surrogate pair', () {
      expect(exportFileName('书' * 200), '${'书' * 80}.txt');
      expect(exportFileName('🎉' * 100), '${'🎉' * 80}.txt');
    });
  });

  group('PlatformTxtSink', () {
    const channel = MethodChannel('fqapp/downloads');

    test(
      'speaks the fqapp/downloads channel and reports the public path',
      () async {
        final calls = <MethodCall>[];
        TestDefaultBinaryMessengerBinding.instance.defaultBinaryMessenger
            .setMockMethodCallHandler(channel, (call) async {
              calls.add(call);
              return <String, Object?>{
                'path': '/storage/emulated/0/Download/书.txt',
                'public': true,
              };
            });
        addTearDown(
          () => TestDefaultBinaryMessengerBinding
              .instance
              .defaultBinaryMessenger
              .setMockMethodCallHandler(channel, null),
        );

        final target = await const PlatformTxtSink().saveText(
          fileName: '书.txt',
          text: '正文',
        );

        expect(calls.single.method, 'saveText');
        expect(calls.single.arguments, {'fileName': '书.txt', 'text': '正文'});
        expect(target.path, '/storage/emulated/0/Download/书.txt');
        expect(target.isPublic, isTrue);
      },
    );

    test('never reports success without a path from the platform', () async {
      TestDefaultBinaryMessengerBinding.instance.defaultBinaryMessenger
          .setMockMethodCallHandler(
            channel,
            (call) async => <String, Object?>{},
          );
      addTearDown(
        () => TestDefaultBinaryMessengerBinding.instance.defaultBinaryMessenger
            .setMockMethodCallHandler(channel, null),
      );

      await expectLater(
        const PlatformTxtSink().saveText(fileName: 'a.txt', text: 'x'),
        throwsA(isA<ExportWriteException>()),
      );
    });

    test('writes caller-supplied bytes without a String re-encode', () async {
      const channel = MethodChannel('fqapp/downloads');
      final calls = <MethodCall>[];
      TestDefaultBinaryMessengerBinding.instance.defaultBinaryMessenger
          .setMockMethodCallHandler(channel, (call) async {
            calls.add(call);
            return <String, Object?>{
              'path': '/downloads/book.txt',
              'public': true,
            };
          });
      addTearDown(
        () => TestDefaultBinaryMessengerBinding.instance.defaultBinaryMessenger
            .setMockMethodCallHandler(channel, null),
      );
      final bytes = Uint8List.fromList([0xff, 0xfe, 0x41, 0x00]);

      await const PlatformTxtSink().saveBytes(
        fileName: 'book.txt',
        bytes: bytes,
      );

      expect(calls.single.arguments, {'fileName': 'book.txt', 'bytes': bytes});
    });
  });

  group('BookTxtExport', () {
    test('normalizes leading titles and blank lines in directory order', () async {
      final sink = _RecordingSink();
      final export = BookTxtExport(
        directoryLoader: (bookId) async => [
          chapter('1', '第一章 开端'),
          chapter('2', '第二章 继续'),
        ],
        chapterLoader: (chapter) async => chapter.itemId == '1'
            ? '\uFEFF\r\n　第一章 开端\r\n\r\n第一段\r\n\u200B \u200B \u200B\r\n第二段\r\n字面 <tag> &amp;\r\n \u200B \u00A0 \u200B \u00A0 \u200B \r\n'
            : '第二章 继续\n\n正文二\n第二章 继续\n引用结束\n\n',
        sink: sink,
      );

      await export.start(bookId: 'book-1', title: '测试书');

      expect(sink.calls.single.fileName, '测试书.txt');
      expect(
        sink.calls.single.text,
        '# 第一章 开端\n第一段\n第二段\n字面 <tag> &amp;\n\n# 第二章 继续\n正文二\n第二章 继续\n引用结束\n\n',
      );
      expect(export.value.running, isFalse);
      expect(export.value.completed, 2);
      expect(export.value.failed, 0);
      expect(export.value.target?.isPublic, isTrue);
      expect(export.value.message, contains('/sdcard/Download/测试书.txt'));
    });

    test('one dead chapter keeps its heading and is reported', () async {
      final sink = _RecordingSink();
      final export = BookTxtExport(
        directoryLoader: (bookId) async => [
          chapter('1', '第一章'),
          chapter('2', '第二章'),
          chapter('3', '第三章'),
        ],
        chapterLoader: (chapter) async {
          if (chapter.itemId == '2') throw StateError('章节取文失败');
          if (chapter.itemId == '3') return '第三章\n\n　\u200B\n';
          return '正文一';
        },
        sink: sink,
      );

      await export.start(bookId: 'book-1', title: '书');

      expect(sink.calls.single.text, '# 第一章\n正文一\n\n# 第二章\n\n# 第三章\n\n');
      expect(export.value.completed, 3);
      expect(export.value.failed, 2);
      expect(export.value.message, contains('2 章取文失败'));
    });

    test('bounds prefetch and reports chapter progress in order', () async {
      final gate = Completer<void>();
      final seen = <String>[];
      final requested = <String>[];
      final sink = _RecordingSink();
      final export = BookTxtExport(
        directoryLoader: (bookId) async => [
          for (var i = 1; i <= 5; i++) chapter('$i', '第$i章'),
        ],
        chapterLoader: (chapter) async {
          requested.add(chapter.itemId);
          if (chapter.itemId == '1') await gate.future;
          return '正文${chapter.itemId}';
        },
        sink: sink,
      );
      export.addListener(() {
        final state = export.value;
        if (state.running && state.total > 0) {
          seen.add('${state.completed}/${state.total}');
        }
      });

      final run = export.start(bookId: 'book-1', title: '书');
      await Future<void>.delayed(Duration.zero);
      expect(export.value.running, isTrue);
      expect(requested, ['1', '2', '3']);
      expect(export.value.completed, 0);
      expect(sink.calls, isEmpty);
      gate.complete();
      await run;

      expect(requested, ['1', '2', '3', '4', '5']);
      expect(seen, ['0/5', '1/5', '2/5', '3/5', '4/5', '5/5']);
      expect(
        sink.calls.single.text,
        [for (var i = 1; i <= 5; i++) '# 第$i章\n正文$i\n\n'].join(),
      );
    });

    test('cancelling writes nothing and says so', () async {
      final gate = Completer<void>();
      final sink = _RecordingSink();
      final requested = <String>[];
      final export = BookTxtExport(
        directoryLoader: (bookId) async => [
          for (var i = 1; i <= 5; i++) chapter('$i', '第$i章'),
        ],
        chapterLoader: (chapter) async {
          requested.add(chapter.itemId);
          if (chapter.itemId != '1') throw StateError('后章取文失败');
          await gate.future;
          return '正文';
        },
        sink: sink,
      );

      final run = export.start(bookId: 'book-1', title: '书');
      await Future<void>.delayed(Duration.zero);
      expect(export.value.running, isTrue);
      export.cancel();
      gate.complete();
      await run;

      expect(sink.calls, isEmpty);
      expect(requested, ['1', '2', '3']);
      expect(export.value.running, isFalse);
      expect(export.value.message, contains('已取消导出'));
    });

    test('a second start is ignored while one export runs', () async {
      final gate = Completer<void>();
      final sink = _RecordingSink();
      final export = BookTxtExport(
        directoryLoader: (bookId) async => [chapter('1', '一')],
        chapterLoader: (chapter) async {
          await gate.future;
          return '正文';
        },
        sink: sink,
      );

      final run = export.start(bookId: 'book-1', title: '书');
      await Future<void>.delayed(Duration.zero);
      await export.start(bookId: 'book-2', title: '另一本');
      gate.complete();
      await run;

      expect(sink.calls.length, 1);
      expect(sink.calls.single.fileName, '书.txt');
    });

    test('a failed directory fetch stops before writing', () async {
      final sink = _RecordingSink();
      final export = BookTxtExport(
        directoryLoader: (bookId) async => throw StateError('offline'),
        chapterLoader: (chapter) async => '正文',
        sink: sink,
      );

      await export.start(bookId: 'book-1', title: '书');

      expect(sink.calls, isEmpty);
      expect(export.value.target, isNull);
      expect(export.value.message, contains('目录获取失败'));
    });

    test('an empty directory is reported instead of an empty file', () async {
      final sink = _RecordingSink();
      final export = BookTxtExport(
        directoryLoader: (bookId) async => const <Chapter>[],
        chapterLoader: (chapter) async => '正文',
        sink: sink,
      );

      await export.start(bookId: 'book-1', title: '书');

      expect(sink.calls, isEmpty);
      expect(export.value.message, contains('没有可导出的章节'));
    });

    test('a sink failure is reported and no target is claimed', () async {
      final sink = _RecordingSink()..error = const ExportWriteException('磁盘已满');
      final export = BookTxtExport(
        directoryLoader: (bookId) async => [chapter('1', '一')],
        chapterLoader: (chapter) async => '正文',
        sink: sink,
      );

      await export.start(bookId: 'book-1', title: '书');

      expect(sink.calls, isEmpty);
      expect(export.value.running, isFalse);
      expect(export.value.target, isNull);
      expect(export.value.message, contains('文件写入失败'));
    });

    test('a private target is labelled as such', () async {
      final sink = _RecordingSink()
        ..overrideTarget = const ExportTarget(
          path:
              '/storage/emulated/0/Android/data/com.fqapp.fqapp/files/Download/书.txt',
          isPublic: false,
        );
      final export = BookTxtExport(
        directoryLoader: (bookId) async => [chapter('1', '一')],
        chapterLoader: (chapter) async => '正文',
        sink: sink,
      );

      await export.start(bookId: 'book-1', title: '书');

      expect(export.value.message, contains('应用私有目录'));
    });

    test(
      'encodes special characters after ordered cross-chapter assembly',
      () async {
        final sink = _ByteRecordingSink();
        final export = BookTxtExport(
          directoryLoader: (bookId) async => [
            chapter('1', '第一章 · 😀'),
            chapter('2', '第二章 & <尾声>'),
          ],
          chapterLoader: (chapter) async => chapter.itemId == '1'
              ? '第一章 · 😀\r\n正文「甲」\u0001乙'
              : '第二章 & <尾声>\n正文：Café',
          sink: sink,
        );

        await export.start(
          bookId: 'book-1',
          title: '特殊字符',
          options: const TxtExportOptions(encoding: TxtEncoding.utf8Bom),
        );

        expect(sink.byteCalls, hasLength(1));
        expect(sink.byteCalls.single.take(3), [0xef, 0xbb, 0xbf]);
        expect(
          decodeTxtBytes(
            sink.byteCalls.single,
            encoding: TxtEncoding.utf8Bom,
          ),
          '# 第一章 · 😀\n正文「甲」乙\n\n# 第二章 & <尾声>\n正文：Café\n\n',
        );
        expect(export.value.failed, 0);
      },
    );

    test('reports an unrepresentable encoding without writing bytes', () async {
      final sink = _ByteRecordingSink();
      final export = BookTxtExport(
        directoryLoader: (bookId) async => [chapter('1', '第一章')],
        chapterLoader: (chapter) async => '正文 😀',
        sink: sink,
      );

      await export.start(
        bookId: 'book-1',
        title: '书',
        options: const TxtExportOptions(encoding: TxtEncoding.gbk),
      );

      expect(sink.byteCalls, isEmpty);
      expect(sink.calls, isEmpty);
      expect(export.value.message, contains('无法完整表示'));
      expect(export.value.message, contains('未写入文件'));
    });

    test(
      'reading export uses transformed body while original mode stays raw',
      () async {
        final sink = _ByteRecordingSink();
        final export = BookTxtExport(
          directoryLoader: (bookId) async => [chapter('1', '第一章')],
          chapterLoader: (chapter) async => '原始正文',
          readingBodyTransformer: (chapter, rawText) async =>
              ChapterContent.fromPlainText(rawText.replaceAll('原始', '阅读')),
          sink: sink,
        );

        await export.start(
          bookId: 'book-1',
          title: '书',
          options: const TxtExportOptions(body: TxtExportBody.reading),
        );

        expect(sink.calls.single.text, '# 第一章\n阅读正文\n\n');
      },
    );
  });
}

class _RecordingSink implements TxtSink {
  final List<({String fileName, String text})> calls = [];

  /// 平台回报的落点；缺省按写进公共「下载」目录回报。
  ExportTarget? overrideTarget;
  Object? error;

  @override
  Future<ExportTarget> saveText({
    required String fileName,
    required String text,
  }) async {
    final failure = error;
    if (failure != null) throw failure;
    calls.add((fileName: fileName, text: text));
    return overrideTarget ??
        ExportTarget(path: '/sdcard/Download/$fileName', isPublic: true);
  }
}

class _ByteRecordingSink extends _RecordingSink implements ByteTxtSink {
  final List<Uint8List> byteCalls = [];

  @override
  Future<ExportTarget> saveBytes({
    required String fileName,
    required Uint8List bytes,
  }) async {
    byteCalls.add(bytes);
    calls.add(
      (
        fileName: fileName,
        text: utf8.decode(bytes).replaceFirst('\uFEFF', ''),
      ),
    );
    return overrideTarget ??
        ExportTarget(path: '/sdcard/Download/$fileName', isPublic: true);
  }
}
