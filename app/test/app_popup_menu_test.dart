import 'dart:ui'
    show Tristate, DisplayFeature, DisplayFeatureType, DisplayFeatureState;

import 'package:flutter/services.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:flutter/material.dart';

import 'package:fqapp/services/app_theme.dart';
import 'package:fqapp/services/theme_package.dart';
import 'package:fqapp/widgets/app_popup_menu.dart';

final _trigger = find.byType(AppPopupMenuButton<int>);
final _panel = find.byWidgetPredicate(
  (widget) => widget is Material && widget.type == MaterialType.card,
);

Future<void> _open(
  WidgetTester tester, {
  required Alignment alignment,
  int count = 3,
  bool eink = false,
  ValueChanged<int>? onSelected,
}) async {
  await tester.pumpWidget(
    MaterialApp(
      theme: AppTheme.createTheme(Brightness.light, einkMode: eink),
      home: Scaffold(
        body: Align(
          alignment: alignment,
          child: AppPopupMenuButton<int>(
            tooltip: '菜单',
            eink: eink,
            onSelected: onSelected ?? (_) {},
            itemBuilder: (_) => [
              for (var i = 0; i < count; i++)
                PopupMenuItem(
                  value: i,
                  enabled: i != 0,
                  child: AppMenuLabel(Icons.book, '选项 $i', selected: i == 0),
                ),
            ],
          ),
        ),
      ),
    ),
  );
  await tester.tap(_trigger);
  await tester.pumpAndSettle();
}

void main() {
  testWidgets('顶部菜单保留触发按钮，标识当前值并忽略禁用项', (tester) async {
    final values = <int>[];
    await _open(tester, alignment: Alignment.topRight, onSelected: values.add);
    expect(
      tester.getRect(_panel).top,
      greaterThan(tester.getRect(_trigger).bottom),
    );
    expect(find.byIcon(Icons.check), findsOneWidget);
    expect(
      tester.getSemantics(find.text('选项 0')).flagsCollection.isSelected,
      Tristate.isTrue,
    );
    await tester.tap(find.text('选项 0'));
    await tester.pumpAndSettle();
    expect(_panel, findsOneWidget);
    expect(values, isEmpty);
    await tester.tap(find.text('选项 1'));
    await tester.pumpAndSettle();
    expect(values, [1]);
    expect(_panel, findsNothing);
  });

  testWidgets('底部菜单向上展开，点击外部和 Esc 均可取消', (tester) async {
    final values = <int>[];
    await _open(
      tester,
      alignment: Alignment.bottomRight,
      onSelected: values.add,
    );
    expect(
      tester.getRect(_panel).bottom,
      lessThan(tester.getRect(_trigger).top),
    );
    await tester.tapAt(const Offset(20, 20));
    await tester.pumpAndSettle();
    expect(_panel, findsNothing);
    await tester.tap(_trigger);
    await tester.pumpAndSettle();
    await tester.sendKeyEvent(LogicalKeyboardKey.escape);
    await tester.pumpAndSettle();
    expect(_panel, findsNothing);
    expect(values, isEmpty);
  });

  testWidgets('窄屏大字号长菜单在可用区域滚动，末项可点击', (tester) async {
    tester.view.devicePixelRatio = 1;
    tester.view.physicalSize = const Size(280, 480);
    tester.view.padding = const FakeViewPadding(top: 24, bottom: 16);
    tester.platformDispatcher.textScaleFactorTestValue = 2;
    addTearDown(tester.view.reset);
    addTearDown(tester.platformDispatcher.clearTextScaleFactorTestValue);
    final values = <int>[];
    await _open(
      tester,
      alignment: Alignment.centerRight,
      count: 12,
      onSelected: values.add,
    );
    final rect = tester.getRect(_panel);
    expect(rect.overlaps(tester.getRect(_trigger)), isFalse);
    expect(rect.top, greaterThanOrEqualTo(24));
    expect(rect.bottom, lessThanOrEqualTo(464));
    expect(rect.left, greaterThanOrEqualTo(0));
    expect(rect.right, lessThanOrEqualTo(280));
    final last = find.text('选项 11');
    await tester.ensureVisible(last);
    await tester.pumpAndSettle();
    await tester.tap(last);
    await tester.pumpAndSettle();
    expect(values, [11]);
    expect(tester.takeException(), isNull);
  });

  testWidgets('窗口尺寸变化和键盘弹出后仍避开触发按钮', (tester) async {
    tester.view.devicePixelRatio = 1;
    tester.view.physicalSize = const Size(400, 800);
    addTearDown(tester.view.reset);
    await _open(tester, alignment: const Alignment(1, .35));
    expect(
      tester.getRect(_panel).top,
      greaterThan(tester.getRect(_trigger).bottom),
    );
    tester.view.physicalSize = const Size(500, 350);
    tester.view.viewInsets = const FakeViewPadding(bottom: 90);
    await tester.pumpAndSettle();
    final panel = tester.getRect(_panel);
    expect(panel.bottom, lessThan(tester.getRect(_trigger).top));
    expect(panel.bottom, lessThanOrEqualTo(260));
    expect(panel.top, greaterThanOrEqualTo(8));
    expect(panel.height, greaterThan(48));
  });

  testWidgets('嵌套导航器以自己的浮层为坐标系，关闭菜单不退出页面', (tester) async {
    await tester.pumpWidget(
      MaterialApp(
        home: Scaffold(
          body: Center(
            child: SizedBox(
              width: 300,
              height: 350,
              child: Navigator(
                onGenerateRoute: (_) => MaterialPageRoute<void>(
                  builder: (_) => Scaffold(
                    body: Align(
                      alignment: Alignment.topRight,
                      child: AppPopupMenuButton<int>(
                        tooltip: '菜单',
                        itemBuilder: (_) => const [
                          PopupMenuItem(value: 1, child: Text('确认')),
                        ],
                        onSelected: (_) {},
                      ),
                    ),
                  ),
                ),
              ),
            ),
          ),
        ),
      ),
    );
    await tester.tap(_trigger);
    await tester.pumpAndSettle();
    final rect = tester.getRect(_panel);
    final button = tester.getRect(_trigger);
    expect(rect.top, closeTo(button.bottom + 4, 0.1));
    expect(rect.right, lessThanOrEqualTo(button.right));
    await tester.tap(find.text('确认'));
    await tester.pumpAndSettle();
    expect(_trigger, findsOneWidget);
    expect(_panel, findsNothing);
  });

  testWidgets('墨水屏菜单无阴影，系统返回关闭菜单', (tester) async {
    await _open(tester, alignment: Alignment.topLeft, eink: true);
    final card = tester.widget<Material>(_panel);
    expect(card.elevation, 0);
    expect(card.color, Colors.white);
    await tester.binding.handlePopRoute();
    await tester.pumpAndSettle();
    expect(_panel, findsNothing);
    expect(_trigger, findsOneWidget);
  });

  testWidgets('横屏小数像素比下长菜单仍向下展开', (tester) async {
    tester.view.devicePixelRatio = 2.5625;
    tester.view.physicalSize = const Size(2712, 1220);
    tester.view.viewPadding = tester.view.padding = const FakeViewPadding(
      top: 72,
      bottom: 62,
    );
    addTearDown(tester.view.reset);
    await tester.pumpWidget(
      MaterialApp(
        home: Scaffold(
          body: SafeArea(
            child: Align(
              alignment: Alignment.topRight,
              child: AppPopupMenuButton<int>(
                itemBuilder: (_) => [
                  for (var i = 0; i < 10; i++)
                    PopupMenuItem(value: i, child: Text('选项 $i')),
                ],
                onSelected: (_) {},
              ),
            ),
          ),
        ),
      ),
    );
    await tester.tap(_trigger);
    await tester.pumpAndSettle();
    final panel = tester.getRect(_panel);
    expect(panel.top, closeTo(tester.getRect(_trigger).bottom + 4, .01));
    expect(panel.bottom, closeTo((1220 - 62) / 2.5625 - 8, .01));
  });

  for (final horizontal in [true, false]) {
    testWidgets('折叠屏${horizontal ? "下" : "右"}半屏菜单保持相对按钮的位置', (tester) async {
      tester.view.devicePixelRatio = 1;
      tester.view.physicalSize = const Size(800, 800);
      tester.view.displayFeatures = [
        DisplayFeature(
          bounds: horizontal
              ? const Rect.fromLTWH(0, 390, 800, 20)
              : const Rect.fromLTWH(390, 0, 20, 800),
          type: DisplayFeatureType.hinge,
          state: DisplayFeatureState.postureHalfOpened,
        ),
      ];
      addTearDown(tester.view.reset);
      await _open(
        tester,
        alignment: horizontal
            ? const Alignment(.9, .8)
            : const Alignment(.2, 0),
      );
      final panel = tester.getRect(_panel);
      final button = tester.getRect(_trigger);
      expect(panel.overlaps(button), isFalse);
      if (horizontal) {
        expect(panel.bottom, closeTo(button.top - 4, .01));
        expect(panel.top, greaterThanOrEqualTo(418));
      } else {
        expect(panel.left, closeTo(button.left, .01));
        expect(panel.right, lessThanOrEqualTo(792));
      }
    });
  }

  testWidgets('嵌套导航器的菜单内正向和反向 Tab 都不会触发外部按钮', (tester) async {
    final values = <int>[];
    await tester.pumpWidget(
      MaterialApp(
        home: Scaffold(
          body: Row(
            children: [
              TextButton(
                onPressed: () => values.add(-1),
                child: const Text('外部'),
              ),
              Expanded(
                child: Navigator(
                  onGenerateRoute: (_) => MaterialPageRoute<void>(
                    builder: (_) => Scaffold(
                      body: Center(
                        child: AppPopupMenuButton<int>(
                          onSelected: values.add,
                          itemBuilder: (_) => [
                            for (var i = 1; i <= 3; i++)
                              PopupMenuItem(value: i, child: Text('选项 $i')),
                          ],
                        ),
                      ),
                    ),
                  ),
                ),
              ),
            ],
          ),
        ),
      ),
    );
    for (final reverse in [false, true]) {
      await tester.tap(_trigger);
      await tester.pumpAndSettle();
      if (reverse) await tester.sendKeyDownEvent(LogicalKeyboardKey.shiftLeft);
      for (var i = 0; i < 4; i++) {
        await tester.sendKeyEvent(LogicalKeyboardKey.tab);
        await tester.pumpAndSettle();
      }
      if (reverse) await tester.sendKeyUpEvent(LogicalKeyboardKey.shiftLeft);
      await tester.sendKeyEvent(LogicalKeyboardKey.enter);
      await tester.pumpAndSettle();
      expect(values.last, reverse ? 3 : 1);
      expect(_panel, findsNothing);
    }
  });

  for (final selected in [true, false]) {
    testWidgets('自定义主题的${selected ? "选中" : "删除"}项与菜单底色有足够对比度', (tester) async {
      final base = AppTheme.createTheme(Brightness.light);
      final card = selected ? Colors.white : base.colorScheme.error;
      final ink = selected ? Colors.black : Colors.white;
      final colors = ThemeColors(
        accent: Colors.white,
        card: card,
        background: card,
        text: ink,
        muted: ink,
      );
      final icon = selected ? Icons.grid_view : Icons.delete;
      final label = selected ? '切换为宫格' : '删除';
      await tester.pumpWidget(
        MaterialApp(
          theme: colors.apply(base),
          home: Scaffold(
            body: AppPopupMenuButton<int>(
              onSelected: (_) {},
              itemBuilder: (_) => [
                PopupMenuItem(
                  value: 1,
                  enabled: !selected,
                  child: AppMenuLabel(
                    icon,
                    label,
                    selected: selected,
                    destructive: !selected,
                  ),
                ),
              ],
            ),
          ),
        ),
      );
      await tester.tap(_trigger);
      await tester.pumpAndSettle();
      final rich = tester.widget<RichText>(
        find.descendant(of: find.text(label), matching: find.byType(RichText)),
      );
      final surface = tester.widget<Material>(_panel).color!;
      expect(
        ThemeColors.contrast(surface, rich.text.style!.color!),
        greaterThanOrEqualTo(4.5),
      );
      for (final glyph in [icon, if (selected) Icons.check]) {
        final rendered = tester.widget<RichText>(
          find.descendant(
            of: find.byIcon(glyph),
            matching: find.byType(RichText),
          ),
        );
        final color = Color.alphaBlend(rendered.text.style!.color!, surface);
        expect(ThemeColors.contrast(surface, color), greaterThanOrEqualTo(3));
      }
    });
  }
}
