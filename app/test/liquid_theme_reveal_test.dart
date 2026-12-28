import 'dart:async';
import 'dart:ui' as ui;

import 'package:flutter/rendering.dart';
import 'package:flutter_riverpod/flutter_riverpod.dart';
import 'package:flutter/material.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:fqapp/main.dart' as app;
import 'package:fqapp/services/app_theme.dart';
import 'package:fqapp/services/app_theme_style.dart';
import 'package:fqapp/widgets/liquid_theme_reveal.dart';
import 'package:fqapp/widgets/wenku/setting_menu.dart';

const snapshot = ValueKey('liquid-theme-snapshot');

class _Harness extends StatefulWidget {
  const _Harness({super.key, this.picker = false});

  final bool picker;

  @override
  State<_Harness> createState() => _HarnessState();
}

class _HarnessState extends State<_Harness> {
  Brightness brightness = Brightness.light;
  bool enabled = true;
  bool eink = false;
  final scroll = ScrollController();
  final text = TextEditingController();

  void change({Brightness? to, bool? animate, bool? ink}) => setState(() {
    brightness = to ?? brightness;
    enabled = animate ?? enabled;
    eink = ink ?? eink;
  });

  @override
  void dispose() {
    scroll.dispose();
    text.dispose();
    super.dispose();
  }

  @override
  Widget build(BuildContext context) => MaterialApp(
    theme: AppTheme.createTheme(brightness, style: AppThemeStyle.classic),
    themeAnimationDuration: Duration.zero,
    builder: (context, child) => LiquidThemeReveal(
      brightness: brightness,
      enabled: enabled,
      eink: eink,
      child: child!,
    ),
    home: Scaffold(
      body: ListView(
        controller: scroll,
        children: [
          if (widget.picker)
            Builder(
              builder: (context) => GlassSettingMenu<Brightness>(
                icon: Icons.palette_outlined,
                label: 'Theme',
                value: brightness,
                options: const {
                  Brightness.light: 'Light',
                  Brightness.dark: 'Dark',
                },
                reduceMotion: false,
                onChanged: (value) {
                  LiquidThemeReveal.setOrigin(context);
                  change(to: value);
                },
              ),
            ),
          TextField(controller: text),
          for (var i = 0; i < 40; i++)
            SizedBox(height: 60, child: Text('Row $i')),
        ],
      ),
    ),
  );
}

Future<List<Color>> _pixels(
  WidgetTester tester,
  GlobalKey key,
  List<Offset> positions,
) async => (await tester.runAsync(() async {
  final boundary = key.currentContext!.findRenderObject()!;
  final image = await (boundary as RenderRepaintBoundary).toImage();
  try {
    final bytes = (await image.toByteData(format: ui.ImageByteFormat.rawRgba))!;
    return [
      for (final point in positions)
        Color.fromARGB(
          bytes.getUint8(
            (point.dy.toInt() * image.width + point.dx.toInt()) * 4 + 3,
          ),
          bytes.getUint8(
            (point.dy.toInt() * image.width + point.dx.toInt()) * 4,
          ),
          bytes.getUint8(
            (point.dy.toInt() * image.width + point.dx.toInt()) * 4 + 1,
          ),
          bytes.getUint8(
            (point.dy.toInt() * image.width + point.dx.toInt()) * 4 + 2,
          ),
        ),
    ];
  } finally {
    image.dispose();
  }
}))!;

void main() {
  testWidgets(
    'brightness changes reveal in both directions without remounting pages',
    (tester) async {
      final key = GlobalKey<_HarnessState>();
      final frame = GlobalKey();
      await tester.pumpWidget(
        RepaintBoundary(
          key: frame,
          child: _Harness(key: key),
        ),
      );
      final state = key.currentState!;
      final navigator = tester.state(find.byType(Navigator));
      await tester.enterText(find.byType(TextField), 'Keep this input');
      FocusManager.instance.primaryFocus?.unfocus();
      await tester.pumpAndSettle();
      state.scroll.jumpTo(240);
      await tester.pump();
      expect(state.scroll.offset, 240);
      addTearDown(() => tester.binding.setSurfaceSize(null));
      for (final size in [const Size(390, 844), const Size(1280, 800)]) {
        await tester.binding.setSurfaceSize(size);
        await tester.pumpAndSettle();
        for (final to in [Brightness.dark, Brightness.light]) {
          state.change(to: to);
          await tester.pump();
          expect(find.byKey(snapshot), findsOneWidget);
          await tester.pump(const Duration(milliseconds: 650));
          expect(find.byKey(snapshot), findsOneWidget);
          expect(tester.state(find.byType(Navigator)), same(navigator));
          expect(state.scroll.offset, 240);
          expect(state.text.text, 'Keep this input');
          final colors = await _pixels(tester, frame, [
            Offset(size.width - 10, 20),
            Offset(size.width - 10, size.height - 20),
          ]);
          Color background(Brightness value) => AppTheme.createTheme(
            value,
            style: AppThemeStyle.classic,
          ).scaffoldBackgroundColor;
          expect(
            colors.first,
            background(
              to == Brightness.dark ? Brightness.light : Brightness.dark,
            ),
          );
          expect(colors.last, background(to));
          await tester.pumpAndSettle();
          expect(find.byKey(snapshot), findsNothing);
          expect(
            Theme.of(tester.element(find.byType(Scaffold))).brightness,
            to,
          );
        }
      }
    },
  );

  testWidgets('another switch during reveal settles to the newest theme', (
    tester,
  ) async {
    final key = GlobalKey<_HarnessState>();
    await tester.pumpWidget(_Harness(key: key));
    key.currentState!.change(to: Brightness.dark);
    await tester.pump();
    await tester.pump(const Duration(milliseconds: 350));
    expect(find.byKey(snapshot), findsOneWidget);
    key.currentState!.change(to: Brightness.light);
    await tester.pump();
    expect(find.byKey(snapshot), findsNothing);
    await tester.pumpAndSettle();
    expect(
      Theme.of(tester.element(find.byType(Scaffold))).brightness,
      Brightness.light,
    );
    key.currentState!.change(to: Brightness.dark);
    await tester.pump();
    expect(find.byKey(snapshot), findsOneWidget);
    await tester.pumpWidget(const SizedBox.shrink());
    await tester.pump();
    expect(tester.takeException(), isNull);

    final picker = GlobalKey<_HarnessState>();
    await tester.pumpWidget(_Harness(key: picker, picker: true));
    await tester.tap(find.text('Theme'));
    await tester.pumpAndSettle();
    await tester.tap(find.text('Dark'));
    await tester.pump();
    expect(find.byType(SimpleDialog), findsOneWidget);
    expect(picker.currentState!.brightness, Brightness.light);
    expect(find.byKey(snapshot), findsNothing);
    await tester.pump(const Duration(milliseconds: 250));
    await tester.pump();
    expect(find.byType(SimpleDialog), findsNothing);
    expect(picker.currentState!.brightness, Brightness.dark);
    expect(find.byKey(snapshot), findsOneWidget);
    await tester.pumpAndSettle();
    expect(tester.takeException(), isNull);
  });

  testWidgets(
    'disabled and e-ink changes use the original live tree without snapshot',
    (tester) async {
      final key = GlobalKey<_HarnessState>();
      await tester.pumpWidget(_Harness(key: key));
      final navigator = tester.state(find.byType(Navigator));
      key.currentState!.change(to: Brightness.dark, animate: false);
      await tester.pump();
      expect(find.byKey(snapshot), findsNothing);
      expect(
        Theme.of(tester.element(find.byType(Scaffold))).brightness,
        Brightness.dark,
      );
      expect(tester.state(find.byType(Navigator)), same(navigator));
      await tester.pumpAndSettle();
      expect(tester.binding.transientCallbackCount, 0);
      key.currentState!.change(to: Brightness.light, animate: true, ink: true);
      await tester.pump();
      expect(find.byKey(snapshot), findsNothing);
      await tester.pumpAndSettle();
      expect(tester.binding.transientCallbackCount, 0);
      expect(tester.takeException(), isNull);

      await tester.pumpWidget(const SizedBox.shrink());
      final startup = Completer<void>();
      themeTransitionEnabledNotifier.value = false;
      einkModeNotifier.value = true;
      themeModeNotifier.value = ThemeMode.light;
      addTearDown(() {
        themeTransitionEnabledNotifier.value = true;
        einkModeNotifier.value = false;
        themeModeNotifier.value = ThemeMode.system;
      });
      await tester.pumpWidget(
        ProviderScope(
          child: app.FqApp(
            initializer: () => startup.future,
            backendStarter: () async {},
          ),
        ),
      );
      Duration materialDuration() => tester
          .widget<MaterialApp>(find.byType(MaterialApp))
          .themeAnimationDuration;
      expect(materialDuration(), Duration.zero);
      einkModeNotifier.value = false;
      themeModeNotifier.value = ThemeMode.dark;
      await tester.pump();
      expect(materialDuration(), Duration.zero);
      expect(find.byKey(snapshot), findsNothing);
      themeModeNotifier.value = ThemeMode.light;
      await tester.pump();
      expect(materialDuration(), kThemeAnimationDuration);
      expect(find.byKey(snapshot), findsNothing);
      await tester.pumpWidget(const SizedBox.shrink());
      startup.complete();
      await tester.pump();
      expect(tester.takeException(), isNull);
    },
  );
}
