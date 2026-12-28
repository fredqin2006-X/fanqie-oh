import 'dart:convert';
import 'dart:typed_data';

import 'package:flutter_test/flutter_test.dart';
import 'package:fqapp/models/text_replacement_rule.dart';
import 'package:fqapp/pages/text_replacement_page.dart';
import 'package:fqapp/services/chapter_text_formatter.dart';
import 'package:fqapp/services/platform_channel.dart';
import 'package:fqapp/services/text_replacement_engine.dart';
import 'package:fqapp/services/text_replacement_store.dart';
import 'package:flutter/material.dart';
import 'package:shared_preferences/shared_preferences.dart';

void main() {
  TestWidgetsFlutterBinding.ensureInitialized();

  setUp(() {
    SharedPreferences.setMockInitialValues({});
    PlatformChannels.invoke = null;
  });

  tearDown(() {
    PlatformChannels.invoke = null;
  });

  test(
    'legacy v1 5-field rules load cleanly with compatible defaults',
    () async {
      SharedPreferences.setMockInitialValues({
        TextReplacementStore.preferenceKey: jsonEncode({
          'schemaVersion': 1,
          'enabled': true,
          'rules': [
            {
              'id': 'legacy-1',
              'pattern': '漂亮国',
              'replacement': '美国',
              'isRegex': false,
              'enabled': true,
            },
          ],
        }),
      });
      final store = TextReplacementStore();
      await store.load();
      expect(store.snapshot.enabled, isTrue);
      final rule = store.snapshot.rules.single;
      expect(rule.id, 'legacy-1');
      expect(rule.scopeContent, isTrue);
      expect(rule.scopeTitle, isFalse);
      expect(rule.scopeTts, isTrue);
      expect(rule.crossParagraph, isFalse);
      expect(rule.timeoutMillisecond, 3000);
    },
  );

  test(
    'Legado ReplaceRule JSON import/export preserves fields, numeric ids, order and handles >50 rules',
    () async {
      final legadoBatch = [
        {
          'id': 2002,
          'name': '标题清洗',
          'group': '净化',
          'pattern': r'(?i)\[vip\]',
          'replacement': '',
          'scope': '山间来信, fanqie',
          'excludeScope': '白名单书',
          'scopeTitle': true,
          'scopeContent': false,
          'isEnabled': true,
          'timeoutMillisecond': 5000,
          'order': 2,
        },
        {
          'id': 1001,
          'name': '去求票',
          'group': '广告',
          'pattern': '求月票',
          'replacement': '',
          'isRegex': false,
          'isEnabled': true,
          'scopeTitle': false,
          'scopeContent': true,
          'order': 1,
        },
        for (var i = 0; i < 65; i++)
          {
            'id': 3000 + i,
            'name': '批量规则$i',
            'group': '批量',
            'pattern': '词$i',
            'replacement': '替$i',
            'isRegex': false,
            'isEnabled': true,
            'order': 10 + i,
          },
      ];

      final store = TextReplacementStore();
      await store.load();
      final outcome = await store.importJson(
        '\uFEFF${jsonEncode(legadoBatch)}',
      );
      expect(outcome.imported, 67);
      expect(outcome.skipped, 0);
      expect(store.snapshot.rules.length, 67);
      // Sorted by Legado `order` ascending -> order 1 first, order 2 second.
      expect(store.snapshot.rules[0].name, '去求票');
      expect(store.snapshot.rules[1].name, '标题清洗');
      expect(store.snapshot.rules[1].isRegex, isTrue);
      expect(store.snapshot.rules[1].scopeTitle, isTrue);
      expect(store.snapshot.rules[1].scopeContent, isFalse);
      // Title-only Legado rule defaults scopeTts to scopeContent (false).
      expect(store.snapshot.rules[1].scopeTts, isFalse);

      // Export as Legado JSON and verify numeric ids + round-trip.
      final exported = store.exportLegadoJson();
      final decodedExport = jsonDecode(exported) as List<dynamic>;
      expect(decodedExport.length, 67);
      for (final item in decodedExport) {
        final map = item as Map<String, dynamic>;
        expect(map['id'], isA<int>());
        expect(map['isEnabled'], isA<bool>());
        expect(map.containsKey('scopeTitle'), isTrue);
        expect(map.containsKey('scopeContent'), isTrue);
      }

      // Reload from SharedPreferences confirms >50 rules persist cleanly.
      final reloaded = TextReplacementStore();
      await reloaded.load();
      expect(reloaded.snapshot.rules.length, 67);
    },
  );

  test(
    'engine honors scope/excludeScope, scopeTitle, scopeContent vs scopeTts, and inline regex flags',
    () async {
      final rules = [
        const TextReplacementRule(
          id: 'title-clean',
          name: '标题去前缀',
          pattern: r'(?i)^\[vip\]\s*',
          replacement: '',
          isRegex: true,
          scope: '山间来信',
          scopeTitle: true,
          scopeContent: false,
          scopeTts: false,
        ),
        const TextReplacementRule(
          id: 'tts-only',
          name: '朗读纠音',
          pattern: '重瞳',
          replacement: '虫瞳',
          scopeContent: false,
          scopeTts: true,
        ),
        const TextReplacementRule(
          id: 'body-only',
          name: '正文去符号',
          pattern: '【广告】',
          replacement: '',
          excludeScope: '排除书名',
          scopeContent: true,
          scopeTts: false,
        ),
      ];
      final snap = TextReplacementSnapshot(
        enabled: true,
        rules: rules,
        revision: 1,
      );
      final source = ChapterContent.fromPlainText('重瞳少年【广告】');

      // Matching book context: content replaces title & 【广告】, keeps 重瞳 on screen.
      const bookCtx = TextReplacementContext(
        bookId: 'b1',
        bookTitle: '山间来信',
        bookSource: 'fanqie',
      );
      final contentRes = await TextReplacementEngine.instance.transform(
        source: source,
        chapterTitle: '[VIP] 第一章',
        snapshot: snap,
        context: bookCtx,
        target: TextReplacementTarget.content,
      );
      expect(contentRes.displayTitle, '第一章');
      expect(
        (contentRes.content.blocks.single as ChapterParagraph).text,
        '重瞳少年',
      );

      // TTS target applies tts-only rule (重瞳 -> 虫瞳) and skips body-only rule.
      final ttsRes = await TextReplacementEngine.instance.transform(
        source: source,
        chapterTitle: '[VIP] 第一章',
        snapshot: snap,
        context: bookCtx,
        target: TextReplacementTarget.tts,
        includeTitle: false,
      );
      expect(
        (ttsRes.content.blocks.single as ChapterParagraph).text,
        '虫瞳少年【广告】',
      );

      // Excluded book skips body-only rule and non-matching scope skips title rule.
      const excludedCtx = TextReplacementContext(
        bookId: 'b2',
        bookTitle: '排除书名',
      );
      final excludedRes = await TextReplacementEngine.instance.transform(
        source: source,
        chapterTitle: '[VIP] 第一章',
        snapshot: snap,
        context: excludedCtx,
        target: TextReplacementTarget.content,
      );
      expect(excludedRes.displayTitle, isNull);
      expect(
        (excludedRes.content.blocks.single as ChapterParagraph).text,
        '重瞳少年【广告】',
      );
    },
  );

  test(
    'crossParagraph rule removes multi-paragraph ad while preserving block count and surviving paraIndex',
    () async {
      final source = ChapterContent(
        blocks: const [
          ChapterParagraph('广告开始', paraIndex: 0),
          ChapterParagraph('广告详情请点击', paraIndex: 1),
          ChapterParagraph('真正正文段落', paraIndex: 2),
        ],
      );
      final snap = TextReplacementSnapshot(
        enabled: true,
        revision: 1,
        rules: const [
          TextReplacementRule(
            id: 'cross-ad',
            name: '跨段去广告',
            pattern: r'(?s)广告开始\n广告详情请点击\n?',
            replacement: '',
            isRegex: true,
            crossParagraph: true,
          ),
        ],
      );

      final result = await TextReplacementEngine.instance.transform(
        source: source,
        chapterTitle: '',
        snapshot: snap,
      );
      expect(result.error, isNull);
      expect(result.content.blocks.length, source.blocks.length);
      final p0 = result.content.blocks[0] as ChapterParagraph;
      final p1 = result.content.blocks[1] as ChapterParagraph;
      final p2 = result.content.blocks[2] as ChapterParagraph;
      expect(p0.text, isEmpty);
      expect(p1.text, isEmpty);
      expect(p2.text, '真正正文段落');
      expect(p2.paraIndex, 2);
    },
  );

  testWidgets(
    'TextReplacementPage imports/exports Legado JSON, filters groups, and edits extended fields',
    (tester) async {
      Uint8List? savedBytes;
      String? savedName;
      PlatformChannels.invoke = (channel, method, arguments) async {
        if (channel == 'fqapp/library_backup' && method == 'saveBackup') {
          final map = arguments as Map;
          savedName = map['name'] as String;
          savedBytes = map['bytes'] as Uint8List;
          return true;
        }
        return null;
      };

      final store = TextReplacementStore();
      await store.load();
      await tester.pumpWidget(
        MaterialApp(home: TextReplacementPage(store: store)),
      );
      await tester.pumpAndSettle();

      // Import Legado JSON via paste dialog.
      await tester.tap(find.byKey(const ValueKey('replacement-import')));
      await tester.pumpAndSettle();
      await tester.tap(find.byKey(const ValueKey('replacement-import-paste')));
      await tester.pumpAndSettle();
      final payload = jsonEncode([
        {
          'id': 11,
          'name': '去水印',
          'group': '净化',
          'pattern': '水印',
          'replacement': '',
          'isRegex': false,
          'isEnabled': true,
          'scopeTitle': true,
          'scopeContent': true,
        },
        {
          'id': 12,
          'name': '改译名',
          'group': '译名',
          'pattern': '漂亮国',
          'replacement': '美国',
          'isRegex': false,
          'isEnabled': true,
        },
      ]);
      await tester.enterText(
        find.byKey(const ValueKey('replacement-import-json-input')),
        payload,
      );
      await tester.tap(
        find.byKey(const ValueKey('replacement-import-confirm')),
      );
      await tester.pumpAndSettle();

      expect(store.snapshot.rules.length, 2);
      expect(
        find.byKey(const ValueKey('replacement-group-净化')),
        findsOneWidget,
      );
      expect(
        find.byKey(const ValueKey('replacement-group-译名')),
        findsOneWidget,
      );

      // Filter by group '译名'.
      await tester.tap(find.byKey(const ValueKey('replacement-group-译名')));
      await tester.pumpAndSettle();
      expect(find.text('改译名'), findsOneWidget);
      expect(find.text('去水印'), findsNothing);

      // Export filtered group to Legado JSON file.
      await tester.tap(find.byKey(const ValueKey('replacement-export')));
      await tester.pumpAndSettle();
      await tester.tap(find.byKey(const ValueKey('replacement-export-file')));
      await tester.pumpAndSettle();
      expect(savedName, matches(r'^replaceRule-\d+\.json$'));
      final exportedList = jsonDecode(utf8.decode(savedBytes!)) as List;
      expect(exportedList.length, 1);
      expect((exportedList.single as Map)['name'], '改译名');
    },
  );
}
