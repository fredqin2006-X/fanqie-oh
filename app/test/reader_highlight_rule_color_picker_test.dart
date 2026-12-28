import 'dart:io';

import 'package:flutter/services.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:flutter/material.dart';

import 'package:fqapp/services/reader_highlight_rules.dart';
import 'package:fqapp/services/reader_preferences.dart';
import 'package:fqapp/widgets/reader/reader_advanced_style_sheet.dart';
import 'package:fqapp/widgets/reader/reader_rule_rendering.dart';
import 'package:fqapp/widgets/reader/settings/reader_text_color_picker.dart';

void main() {
  TestWidgetsFlutterBinding.ensureInitialized();

  late Directory tempDir;

  Future<void> clearRules() async {
    await ReaderHighlightRuleStore.instance.load();
    final ids = ReaderHighlightRuleStore.instance.rules
        .map((rule) => rule.id)
        .toList();
    for (final id in ids) {
      await ReaderHighlightRuleStore.instance.delete(id);
    }
  }

  setUpAll(() async {
    tempDir = await Directory.systemTemp.createTemp(
      'fqapp-highlight-color-picker-test-',
    );
    TestDefaultBinaryMessengerBinding.instance.defaultBinaryMessenger
        .setMockMethodCallHandler(
          const MethodChannel('plugins.flutter.io/path_provider'),
          (call) async => switch (call.method) {
            'getApplicationSupportDirectory' ||
            'getApplicationDocumentsDirectory' ||
            'getTemporaryDirectory' => tempDir.path,
            _ => null,
          },
        );
    await ReaderHighlightRuleStore.instance.load();
  });

  setUp(() async {
    await clearRules();
  });

  tearDownAll(() async {
    await clearRules();
    TestDefaultBinaryMessengerBinding.instance.defaultBinaryMessenger
        .setMockMethodCallHandler(
          const MethodChannel('plugins.flutter.io/path_provider'),
          null,
        );
    if (tempDir.existsSync()) {
      await tempDir.delete(recursive: true);
    }
  });

  Future<void> openAdvancedStyleSheet(
    WidgetTester tester, {
    ReaderPreferences preferences = const ReaderPreferences(),
    ValueChanged<ReaderPreferences>? onChanged,
  }) async {
    await tester.pumpWidget(
      MaterialApp(
        home: Scaffold(
          body: Builder(
            builder: (context) => Center(
              child: FilledButton(
                onPressed: () => showReaderAdvancedStyleSheet(
                  context,
                  preferences: preferences,
                  onChanged: onChanged ?? (_) {},
                  onPickImage: () async => null,
                  onPickFont: () async => null,
                ),
                child: const Text('打开高级样式'),
              ),
            ),
          ),
        ),
      ),
    );
    await tester.tap(find.text('打开高级样式'));
    await tester.pump();
    await tester.runAsync(() => Future<void>.delayed(Duration.zero));
    await tester.pumpAndSettle();
  }

  Future<void> openRuleEditor(
    WidgetTester tester, {
    ReaderHighlightRule? existing,
  }) async {
    if (existing != null) {
      await tester.runAsync(
        () => ReaderHighlightRuleStore.instance.upsert(existing),
      );
    }
    await openAdvancedStyleSheet(tester);

    await tester.tap(find.text('高亮规则'));
    await tester.pumpAndSettle();

    if (existing != null) {
      await tester.tap(find.text(existing.name));
    } else {
      await tester.tap(find.text('新建规则'));
    }
    await tester.pumpAndSettle();
  }

  Future<void> scrollToAndTap(WidgetTester tester, Finder finder) async {
    final listView = find.descendant(
      of: find.byType(BottomSheet).last,
      matching: find.byType(Scrollable),
    );
    await tester.scrollUntilVisible(finder, 160, scrollable: listView.first);
    await tester.pumpAndSettle();
    await tester.tap(finder);
    await tester.pumpAndSettle();
  }

  Future<void> clearRulesInTest(WidgetTester tester) async {
    final ids = ReaderHighlightRuleStore.instance.rules
        .map((rule) => rule.id)
        .toList();
    for (final id in ids) {
      var done = false;
      Object? error;
      StackTrace? stack;
      await tester.runAsync(() async {
        final op = ReaderHighlightRuleStore.instance
            .delete(id)
            .then<void>(
              (_) => done = true,
              onError: (Object e, StackTrace s) {
                error = e;
                stack = s;
                done = true;
              },
            );
        while (!done) {
          await tester.pump();
          await Future<void>.delayed(Duration.zero);
        }
        await op;
      });
      if (error != null) Error.throwWithStackTrace(error!, stack!);
    }
  }

  Future<void> saveRuleAndFlush(WidgetTester tester) async {
    final beforeRevision = ReaderHighlightRuleStore.instance.revision;
    await tester.tap(find.text('保存'));
    await tester.pumpAndSettle();
    final deadline = Stopwatch()..start();
    while (ReaderHighlightRuleStore.instance.revision <= beforeRevision &&
        deadline.elapsed < const Duration(seconds: 5)) {
      await tester.runAsync(
        () => Future<void>.delayed(const Duration(milliseconds: 10)),
      );
      await tester.pump();
    }
    expect(
      ReaderHighlightRuleStore.instance.revision,
      greaterThan(beforeRevision),
    );
    await tester.pumpAndSettle();
  }

  testWidgets(
    'day highlight rule colors open color picker on swatch tap and save exact palette/2D-board picks',
    (tester) async {
      await tester.binding.setSurfaceSize(const Size(430, 900));
      addTearDown(() => tester.binding.setSurfaceSize(null));

      try {
        await openRuleEditor(tester);

        await tester.enterText(find.byKey(const ValueKey('name')), '重点句');
        await tester.enterText(find.byKey(const ValueKey('pattern')), '剑光');
        await tester.pumpAndSettle();

        // 1. Text color: tap swatch -> pick first day swatch (#C62828) -> apply
        await scrollToAndTap(
          tester,
          find.byKey(
            const ValueKey('highlight-rule-color-swatch-day-textColor'),
          ),
        );
        expect(find.text('日间 · 文字颜色'), findsOneWidget);
        expect(find.text('日间效果预览'), findsOneWidget);
        expect(
          find.byKey(const ValueKey('reader-color-picker-board')),
          findsOneWidget,
        );
        expect(
          find.byKey(const ValueKey('reader-color-picker-alpha')),
          findsOneWidget,
        );
        expect(
          find.byKey(const ValueKey('reader-color-picker-hex')),
          findsOneWidget,
        );

        await tester.tap(
          find.byKey(const ValueKey('reader-color-picker-swatch-0')),
        );
        await tester.pumpAndSettle();
        final textHexField = tester.widget<TextField>(
          find.byKey(const ValueKey('reader-color-picker-hex')),
        );
        expect(textHexField.controller?.text, '#C62828');

        await tester.tap(
          find.byKey(const ValueKey('reader-color-picker-apply')),
        );
        await tester.pumpAndSettle();
        expect(find.text('#C62828'), findsOneWidget);

        // 2. Background color: tap swatch -> pick translucent swatch (#55FFF176)
        await scrollToAndTap(
          tester,
          find.byKey(const ValueKey('highlight-rule-color-swatch-day-bgColor')),
        );
        expect(find.text('日间 · 背景颜色'), findsOneWidget);
        await tester.tap(
          find.byKey(const ValueKey('reader-color-picker-swatch-0')),
        );
        await tester.pumpAndSettle();
        final bgHexField = tester.widget<TextField>(
          find.byKey(const ValueKey('reader-color-picker-hex')),
        );
        expect(bgHexField.controller?.text, '#55FFF176');

        await tester.tap(
          find.byKey(const ValueKey('reader-color-picker-apply')),
        );
        await tester.pumpAndSettle();
        expect(find.text('#55FFF176'), findsOneWidget);

        // 3. Underline color: tap swatch -> pick directly on 2D SV palette board
        await scrollToAndTap(
          tester,
          find.byKey(
            const ValueKey('highlight-rule-color-swatch-day-underlineColor'),
          ),
        );
        expect(find.text('日间 · 下划线颜色'), findsOneWidget);
        final board = find.byKey(const ValueKey('reader-color-picker-board'));
        final boardRect = tester.getRect(board);
        await tester.tapAt(
          Offset(boardRect.left + boardRect.width * 0.1, boardRect.top + 8),
        );
        await tester.pumpAndSettle();
        final underlineHexText = tester
            .widget<TextField>(
              find.byKey(const ValueKey('reader-color-picker-hex')),
            )
            .controller!
            .text;
        expect(underlineHexText, isNot('#C62828'));
        expect(RegExp(r'^#[0-9A-F]{6}$').hasMatch(underlineHexText), isTrue);
        final expectedUnderlineArgb = readerRuleColor(
          underlineHexText,
          Colors.black,
        ).toARGB32();

        await tester.tap(
          find.byKey(const ValueKey('reader-color-picker-apply')),
        );
        await tester.pumpAndSettle();

        // Save rule and verify persisted values match exact selections.
        await saveRuleAndFlush(tester);

        expect(ReaderHighlightRuleStore.instance.rules, hasLength(1));
        final saved = ReaderHighlightRuleStore.instance.rules.single;
        expect(saved.color('textColor', false), 0xFFC62828);
        expect(saved.color('bgColor', false), 0x55FFF176);
        expect(saved.color('underlineColor', false), expectedUnderlineArgb);
      } finally {
        await clearRulesInTest(tester);
      }
    },
  );

  testWidgets(
    'manual HEX entry supports 6-digit RGB, 8-digit ARGB, 0x prefix, cancel, and day reset',
    (tester) async {
      await tester.binding.setSurfaceSize(const Size(430, 900));
      addTearDown(() => tester.binding.setSurfaceSize(null));

      try {
        await openRuleEditor(tester);

        await tester.enterText(find.byKey(const ValueKey('name')), '手输色号');
        await tester.enterText(find.byKey(const ValueKey('pattern')), '星辰');
        await tester.pumpAndSettle();

        // Text color: invalid hexes disable apply; valid 6-digit RGB enables apply
        await scrollToAndTap(
          tester,
          find.byKey(
            const ValueKey('highlight-rule-color-swatch-day-textColor'),
          ),
        );
        for (final invalid in [
          '#1234',
          '123#456',
          '123456#',
          'Color(0x1F3552)',
        ]) {
          await tester.enterText(
            find.byKey(const ValueKey('reader-color-picker-hex')),
            invalid,
          );
          await tester.pumpAndSettle();
          expect(find.text('请输入 6 位 RGB 或 8 位 ARGB 色号'), findsOneWidget);
          final disabledApply = tester.widget<FilledButton>(
            find.byKey(const ValueKey('reader-color-picker-apply')),
          );
          expect(disabledApply.onPressed, isNull);
        }

        await tester.enterText(
          find.byKey(const ValueKey('reader-color-picker-hex')),
          '0x1F3552',
        );
        await tester.pumpAndSettle();
        await tester.tap(
          find.byKey(const ValueKey('reader-color-picker-apply')),
        );
        await tester.pumpAndSettle();
        expect(find.text('#1F3552'), findsOneWidget);

        // Cancel inside picker keeps #1F3552 unchanged.
        await scrollToAndTap(
          tester,
          find.byKey(
            const ValueKey('highlight-rule-color-swatch-day-textColor'),
          ),
        );
        await tester.enterText(
          find.byKey(const ValueKey('reader-color-picker-hex')),
          '#00FF00',
        );
        await tester.pumpAndSettle();
        await tester.tap(find.text('取消'));
        await tester.pumpAndSettle();
        expect(find.text('#1F3552'), findsOneWidget);

        // Background color: valid 8-digit ARGB preserves alpha
        await scrollToAndTap(
          tester,
          find.byKey(const ValueKey('highlight-rule-color-swatch-day-bgColor')),
        );
        await tester.enterText(
          find.byKey(const ValueKey('reader-color-picker-hex')),
          '#6680DEEA',
        );
        await tester.pumpAndSettle();
        await tester.tap(
          find.byKey(const ValueKey('reader-color-picker-apply')),
        );
        await tester.pumpAndSettle();
        expect(find.text('#6680DEEA'), findsOneWidget);

        // Underline color: set then reset via picker 恢复默认
        await scrollToAndTap(
          tester,
          find.byKey(
            const ValueKey('highlight-rule-color-swatch-day-underlineColor'),
          ),
        );
        await tester.enterText(
          find.byKey(const ValueKey('reader-color-picker-hex')),
          '#1565C0',
        );
        await tester.pumpAndSettle();
        await tester.tap(
          find.byKey(const ValueKey('reader-color-picker-apply')),
        );
        await tester.pumpAndSettle();
        expect(find.text('#1565C0'), findsOneWidget);

        await scrollToAndTap(
          tester,
          find.byKey(
            const ValueKey('highlight-rule-color-swatch-day-underlineColor'),
          ),
        );
        await tester.tap(
          find.byKey(const ValueKey('reader-color-picker-reset')),
        );
        await tester.pumpAndSettle();
        expect(find.text('#1565C0'), findsNothing);

        await saveRuleAndFlush(tester);

        final saved = ReaderHighlightRuleStore.instance.rules.single;
        expect(saved.color('textColor', false), 0xFF1F3552);
        expect(saved.color('bgColor', false), 0x6680DEEA);
        expect(saved.color('underlineColor', false), isNull);
      } finally {
        await clearRulesInTest(tester);
      }
    },
  );

  testWidgets(
    'night highlight rule colors support independent swatch picking for all 3 colors, ARGB hex, and reset',
    (tester) async {
      await tester.binding.setSurfaceSize(const Size(430, 900));
      addTearDown(() => tester.binding.setSurfaceSize(null));

      final initialRule = ReaderHighlightRule({
        'id': 'rule-day-night',
        'name': '日夜配色测试',
        'pattern': '月光',
        'textColor': 0xFFC62828,
        'bgColor': 0x55FFF176,
        'underlineColor': 0xFF1565C0,
      });

      try {
        await openRuleEditor(tester, existing: initialRule);

        // Switch 编辑配色 from 日间 to 夜间
        await scrollToAndTap(tester, find.text('日间'));
        await tester.tap(find.text('夜间').last);
        await tester.pumpAndSettle();

        // Disable 夜间跟随日间配色 so independent night color swatches appear
        await scrollToAndTap(tester, find.text('夜间跟随日间配色'));

        // 1. Night text color: pick first night swatch (#FF8A80)
        await scrollToAndTap(
          tester,
          find.byKey(
            const ValueKey('highlight-rule-color-swatch-night-textColor'),
          ),
        );
        expect(find.text('夜间 · 文字颜色'), findsOneWidget);
        expect(find.text('夜间效果预览'), findsOneWidget);
        await tester.tap(
          find.byKey(const ValueKey('reader-color-picker-swatch-0')),
        );
        await tester.pumpAndSettle();
        await tester.tap(
          find.byKey(const ValueKey('reader-color-picker-apply')),
        );
        await tester.pumpAndSettle();
        expect(find.text('#FF8A80'), findsOneWidget);

        // 2. Night background color: manual 8-digit ARGB hex (#4080DEEA)
        await scrollToAndTap(
          tester,
          find.byKey(
            const ValueKey('highlight-rule-color-swatch-night-bgColor'),
          ),
        );
        expect(find.text('夜间 · 背景颜色'), findsOneWidget);
        await tester.enterText(
          find.byKey(const ValueKey('reader-color-picker-hex')),
          '#4080DEEA',
        );
        await tester.pumpAndSettle();
        await tester.tap(
          find.byKey(const ValueKey('reader-color-picker-apply')),
        );
        await tester.pumpAndSettle();
        expect(find.text('#4080DEEA'), findsOneWidget);

        // 3. Night underline color: pick swatch (#FFD54F, index 2), verify, then reset to 不设置
        await scrollToAndTap(
          tester,
          find.byKey(
            const ValueKey('highlight-rule-color-swatch-night-underlineColor'),
          ),
        );
        expect(find.text('夜间 · 下划线颜色'), findsOneWidget);
        await tester.tap(
          find.byKey(const ValueKey('reader-color-picker-swatch-2')),
        );
        await tester.pumpAndSettle();
        await tester.tap(
          find.byKey(const ValueKey('reader-color-picker-apply')),
        );
        await tester.pumpAndSettle();
        expect(find.text('#FFD54F'), findsOneWidget);

        await scrollToAndTap(
          tester,
          find.byKey(
            const ValueKey('highlight-rule-color-swatch-night-underlineColor'),
          ),
        );
        await tester.tap(
          find.byKey(const ValueKey('reader-color-picker-reset')),
        );
        await tester.pumpAndSettle();
        expect(
          find.byKey(
            const ValueKey('highlight-rule-color-swatch-night-underlineColor'),
          ),
          findsNothing,
        );

        await saveRuleAndFlush(tester);

        final saved = ReaderHighlightRuleStore.instance.rules.single;
        // Day colors remain untouched.
        expect(saved.color('textColor', false), 0xFFC62828);
        expect(saved.color('bgColor', false), 0x55FFF176);
        expect(saved.color('underlineColor', false), 0xFF1565C0);
        // Night colors reflect picker selections & reset.
        expect(saved.followsDayAtNight, isFalse);
        expect(saved.color('textColor', true), 0xFFFF8A80);
        expect(saved.color('bgColor', true), 0x4080DEEA);
        expect(saved.nightColorMode('underlineColor'), 2);
        expect(saved.color('underlineColor', true), isNull);
      } finally {
        await clearRulesInTest(tester);
      }
    },
  );

  testWidgets(
    '2D palette vertical drag adjusts brightness without dismissing bottom sheet, preserves hue from gray, and adjusts alpha',
    (tester) async {
      await tester.binding.setSurfaceSize(const Size(430, 900));
      addTearDown(() => tester.binding.setSurfaceSize(null));

      ReaderColorPickerResult? picked;
      await tester.pumpWidget(
        MaterialApp(
          home: Scaffold(
            body: Builder(
              builder: (context) => Center(
                child: FilledButton(
                  onPressed: () async {
                    picked = await showReaderColorPickerSheet(
                      context,
                      title: '透明度与色相测试',
                      initialColor: const Color(0xFF333333),
                      allowAlpha: true,
                    );
                  },
                  child: const Text('打开取色盘'),
                ),
              ),
            ),
          ),
        ),
      );

      await tester.tap(find.text('打开取色盘'));
      await tester.pumpAndSettle();

      // Drag hue slider to midpoint (~180°, cyan) while starting from gray.
      final hueSlider = find.byKey(const ValueKey('reader-color-picker-hue'));
      final hueRect = tester.getRect(hueSlider);
      await tester.tapAt(Offset(hueRect.center.dx, hueRect.center.dy));
      await tester.pumpAndSettle();

      // Drag vertically downward on 2D palette board from top-right towards bottom-right:
      // sheet must NOT dismiss and value must decrease while keeping cyan hue!
      final board = find.byKey(const ValueKey('reader-color-picker-board'));
      final boardRect = tester.getRect(board);
      await tester.dragFrom(
        Offset(boardRect.right - 6, boardRect.top + 8),
        const Offset(0, 72),
      );
      await tester.pumpAndSettle();
      // Sheet is still open and board is still visible.
      expect(board, findsOneWidget);

      // Tap back near top-right so cyan RGB channels are bright and clear.
      await tester.tapAt(Offset(boardRect.right - 4, boardRect.top + 4));
      await tester.pumpAndSettle();

      // Drag alpha slider to midpoint (~50% opacity).
      final alphaSlider = find.byKey(
        const ValueKey('reader-color-picker-alpha'),
      );
      final alphaRect = tester.getRect(alphaSlider);
      await tester.tapAt(Offset(alphaRect.center.dx, alphaRect.center.dy));
      await tester.pumpAndSettle();

      final hexText = tester
          .widget<TextField>(
            find.byKey(const ValueKey('reader-color-picker-hex')),
          )
          .controller!
          .text;
      expect(RegExp(r'^#[0-9A-F]{8}$').hasMatch(hexText), isTrue);

      await tester.tap(find.byKey(const ValueKey('reader-color-picker-apply')));
      await tester.pumpAndSettle();

      expect(picked, isNotNull);
      expect(picked!.resetToDefault, isFalse);
      final argb = picked!.color!.toARGB32();
      final a = (argb >> 24) & 0xff;
      final r = (argb >> 16) & 0xff;
      final g = (argb >> 8) & 0xff;
      final b = argb & 0xff;
      expect(a, inInclusiveRange(90, 170));
      expect(r, lessThan(80));
      expect(g, greaterThan(180));
      expect(b, greaterThan(180));
    },
  );

  testWidgets(
    'tips sentinelDefaults color tile disables alpha picker and rejects 8-digit ARGB without silently truncating',
    (tester) async {
      await tester.binding.setSurfaceSize(const Size(430, 900));
      addTearDown(() => tester.binding.setSurfaceSize(null));

      ReaderPreferences updated = const ReaderPreferences();
      await openAdvancedStyleSheet(
        tester,
        preferences: updated,
        onChanged: (next) => updated = next,
      );

      // Default tab is 页眉 (_tips). Scroll to 信息文字颜色（页眉页脚共用）.
      await scrollToAndTap(tester, find.text('信息文字颜色（页眉页脚共用）'));

      // sentinelDefaults: true must hide alpha slider so #00000000 cannot collide with sentinel 0.
      expect(
        find.byKey(const ValueKey('reader-color-picker-alpha')),
        findsNothing,
      );

      // Pasting 8-digit ARGB must be rejected (NOT truncated to #FF1F35).
      await tester.enterText(
        find.byKey(const ValueKey('reader-color-picker-hex')),
        '#FF1F3552',
      );
      await tester.pumpAndSettle();
      expect(
        tester
            .widget<FilledButton>(
              find.byKey(const ValueKey('reader-color-picker-apply')),
            )
            .onPressed,
        isNull,
      );

      // Valid 6-digit RGB applies cleanly.
      await tester.enterText(
        find.byKey(const ValueKey('reader-color-picker-hex')),
        '#1F3552',
      );
      await tester.pumpAndSettle();
      await tester.tap(find.byKey(const ValueKey('reader-color-picker-apply')));
      await tester.pumpAndSettle();

      expect(updated.style.values['tipColor'], 0xFF1F3552);
    },
  );

  testWidgets(
    'color picker with 2D board and alpha slider renders without overflow on narrow screen at 2x textScale',
    (tester) async {
      await tester.binding.setSurfaceSize(const Size(280, 600));
      addTearDown(() => tester.binding.setSurfaceSize(null));

      await tester.pumpWidget(
        MaterialApp(
          builder: (context, child) => MediaQuery(
            data: MediaQuery.of(
              context,
            ).copyWith(textScaler: const TextScaler.linear(2.0)),
            child: child!,
          ),
          home: Scaffold(
            body: Builder(
              builder: (context) => Center(
                child: FilledButton(
                  onPressed: () => showReaderColorPickerSheet(
                    context,
                    title: '日间 · 背景颜色',
                    initialColor: const Color(0x55FFF176),
                    allowAlpha: true,
                  ),
                  child: const Text('打开'),
                ),
              ),
            ),
          ),
        ),
      );

      await tester.tap(find.text('打开'));
      await tester.pumpAndSettle();

      expect(
        find.byKey(const ValueKey('reader-color-picker-board')),
        findsOneWidget,
      );
      expect(
        find.byKey(const ValueKey('reader-color-picker-alpha')),
        findsOneWidget,
      );
      expect(
        find.byKey(const ValueKey('reader-color-picker-apply')),
        findsOneWidget,
      );
      expect(tester.takeException(), isNull);
    },
  );
}
