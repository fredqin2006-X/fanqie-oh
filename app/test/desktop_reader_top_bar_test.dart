import 'dart:ui' show PointerDeviceKind;

import 'package:flutter_test/flutter_test.dart';
import 'package:flutter/material.dart';
import 'package:fqapp/widgets/desktop_shell_scope.dart';
import 'package:fqapp/widgets/reader/desktop_reader_top_bar.dart';

DesktopReaderChrome _chrome({
  required ValueChanged<DesktopReaderAction> onAction,
  bool pinMini = false,
  bool bubbles = true,
  bool inShelf = false,
  Set<DesktopReaderAction> pinned = const {
    DesktopReaderAction.search,
    DesktopReaderAction.download,
    DesktopReaderAction.bubbles,
  },
}) => DesktopReaderChrome(
  owner: _owner,
  title: '测试书名' * 30,
  isDark: true,
  isEink: false,
  barBackground: const Color(0xff1e1e1e),
  surface: const Color(0xff282828),
  hoverBackground: const Color(0x18ffffff),
  border: const Color(0x1fd2d2d2),
  ink: const Color(0xffd2d2d2),
  muted: const Color(0xa6d2d2d2),
  accent: const Color(0xffe9ad82),
  canToggleSidebar: true,
  onToggleSidebar: () {},
  canToggleFullscreen: true,
  canToggleMiniWindow: true,
  onToggleMiniWindow: () {},
  actions: DesktopReaderActions(
    available: DesktopReaderAction.values.toSet(),
    onAction: onAction,
    inShelf: inShelf,
    bubblesVisible: bubbles,
    pinned: pinned,
    pinMini: pinMini,
  ),
);

final _owner = Object();

Widget _frame(DesktopReaderChrome chrome, {Widget? home}) => MaterialApp(
  // Match the Windows caption's position above the app Navigator.
  builder: (context, child) => Overlay.wrap(
    child: Column(
      children: [
        DesktopReaderTopBar(
          chrome: chrome,
          onBack: () {},
          captionButtons: const SizedBox(width: 138),
        ),
        Expanded(child: child!),
      ],
    ),
  ),
  home: home ?? const SizedBox.expand(),
);

void main() {
  test('reader chrome only republishes visible action changes', () {
    final original = _chrome(onAction: (_) {});
    expect(_chrome(onAction: (_) {}), original);
    expect(_chrome(onAction: (_) {}).hashCode, original.hashCode);
    expect(_chrome(onAction: (_) {}, pinMini: true), isNot(original));
    expect(_chrome(onAction: (_) {}, inShelf: true), isNot(original));
    expect(_chrome(onAction: (_) {}, bubbles: false), isNot(original));
    expect(_chrome(onAction: (_) {}, pinned: const {}), isNot(original));
  });

  testWidgets('caption menu dispatches from outside Navigator and closes', (
    tester,
  ) async {
    await tester.binding.setSurfaceSize(const Size(1280, 820));
    addTearDown(() => tester.binding.setSurfaceSize(null));
    final invoked = <DesktopReaderAction>[];
    final readerFocus = FocusNode();
    addTearDown(readerFocus.dispose);
    late BuildContext page;
    await tester.pumpWidget(
      _frame(
        _chrome(
          onAction: (action) {
            invoked.add(action);
            if (action == DesktopReaderAction.find) {
              showDialog<void>(
                context: page,
                builder: (context) => AlertDialog(
                  actions: [
                    TextButton(
                      onPressed: () => Navigator.pop(context),
                      child: const Text('关闭查找'),
                    ),
                  ],
                ),
              );
            }
          },
        ),
        home: Builder(
          builder: (context) {
            page = context;
            return Focus(
              focusNode: readerFocus,
              autofocus: true,
              child: const SizedBox.expand(),
            );
          },
        ),
      ),
    );
    await tester.pumpAndSettle();
    expect(find.text('目录'), findsOneWidget);
    expect(find.text('搜索'), findsOneWidget);
    expect(readerFocus.hasFocus, isTrue);
    await tester.tap(find.byTooltip('全书搜索'), kind: PointerDeviceKind.mouse);
    await tester.pumpAndSettle();
    expect(readerFocus.hasFocus, isTrue);
    await tester.tap(find.byTooltip('切换到日间'));
    await tester.tap(find.byTooltip('隐藏段评气泡'));
    await tester.tap(find.byTooltip('更多'));
    await tester.pumpAndSettle();
    expect(find.text('刷新本章'), findsOneWidget);
    expect(find.text('迷你窗'), findsOneWidget);
    await tester.tap(find.text('本章查找'));
    await tester.pumpAndSettle();
    expect(invoked, [
      DesktopReaderAction.search,
      DesktopReaderAction.theme,
      DesktopReaderAction.bubbles,
      DesktopReaderAction.find,
    ]);
    expect(find.text('本章查找'), findsNothing);
    await tester.tap(find.text('关闭查找'));
    await tester.pumpAndSettle();
    expect(find.text('关闭查找'), findsNothing);
    expect(readerFocus.hasFocus, isTrue);
    await tester.tap(find.byTooltip('更多'));
    await tester.pumpAndSettle();
    // Flutter-OH 3.44.9 的 MenuAnchor 在菜单未获焦时不响应 Esc，这里再点一次关闭。
    await tester.tap(find.byTooltip('更多'));
    await tester.pumpAndSettle();
    expect(find.text('迷你窗'), findsNothing);
    expect(readerFocus.hasFocus, isTrue);
    expect(tester.takeException(), isNull);
  });

  testWidgets(
    'pinning and narrow caption put each action in exactly one place',
    (tester) async {
      addTearDown(() => tester.binding.setSurfaceSize(null));
      final actions = <DesktopReaderAction>[];
      await tester.pumpWidget(
        _frame(
          _chrome(
            onAction: actions.add,
            pinMini: true,
            bubbles: false,
            pinned: const {
              DesktopReaderAction.share,
              DesktopReaderAction.bubbles,
            },
          ),
        ),
      );
      for (final width in [1280, 960, 640, 480, 320]) {
        await tester.binding.setSurfaceSize(Size(width.toDouble(), 785));
        await tester.pumpAndSettle();
        expect(tester.takeException(), isNull);
        expect(find.text('目录'), width >= 1100 ? findsOneWidget : findsNothing);
        expect(find.byTooltip('全书搜索'), findsNothing);
        if (width >= 640) {
          expect(find.byTooltip('显示段评气泡'), findsOneWidget);
          expect(find.byTooltip('分享'), findsOneWidget);
          expect(find.byTooltip('迷你窗阅读 (Ctrl+M)'), findsOneWidget);
        }
        await tester.tap(find.byTooltip('更多'));
        await tester.pumpAndSettle();
        for (final item in DesktopReaderAction.values) {
          expect(
            find.byKey(Key('desktop-reader-${item.name}')),
            findsOneWidget,
          );
        }
        expect(
          find.byKey(const Key('desktop-reader-mini-window-toggle')),
          findsOneWidget,
        );
        await tester.tap(find.text('全书搜索'));
        await tester.pumpAndSettle();
        expect(actions.removeLast(), DesktopReaderAction.search);
        expect(tester.takeException(), isNull);
      }
    },
  );
}
