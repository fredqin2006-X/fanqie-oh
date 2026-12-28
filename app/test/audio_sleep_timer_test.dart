import 'dart:ui' show SemanticsAction, Tristate;

import 'package:flutter_test/flutter_test.dart';
import 'package:fqapp/services/app_theme.dart';
import 'package:fqapp/services/app_theme_style.dart';
import 'package:fqapp/services/audio_playback_choice.dart';
import 'package:fqapp/widgets/audio/audio_sleep_timer.dart';
import 'package:fqapp/widgets/home/home_sheet.dart';
import 'package:flutter/material.dart';

void main() {
  testWidgets('selected timer meets text contrast guidelines', (t) async {
    await t.pumpWidget(
      MaterialApp(
        theme: AppTheme.createTheme(
          Brightness.light,
          style: AppThemeStyle.classic,
        ),
        home: const Scaffold(
          body: AudioSleepTimerOptions(
            current: SleepTimerChoice.chapters(7),
            autoAdvance: true,
          ),
        ),
      ),
    );
    await t.pumpAndSettle();
    await expectLater(t, meetsGuideline(textContrastGuideline));
  });

  testWidgets('selection belongs to labelled timer button', (t) async {
    await t.pumpWidget(
      const MaterialApp(
        home: Scaffold(
          body: AudioSleepTimerOptions(
            current: SleepTimerChoice.chapters(7),
            autoAdvance: true,
          ),
        ),
      ),
    );
    await t.pumpAndSettle();
    final data = t.getSemantics(find.text('听完 7 章')).getSemanticsData();
    expect(data.hasAction(SemanticsAction.tap), isTrue);
    expect(data.flagsCollection.isSelected, Tristate.isTrue);
  });

  for (final entry in ['8', '0', '1441', '-9', '2.5', '1:30']) {
    testWidgets('IME done in same frame as input $entry', (tester) async {
      SleepTimerChoice? result;
      await tester.pumpWidget(
        MaterialApp(
          home: Scaffold(
            body: Builder(
              builder: (c) => TextButton(
                onPressed: () async {
                  result = await showCustomSleepTimer(
                    c,
                    chapters: false,
                    current: const SleepTimerChoice.off(),
                  );
                },
                child: const Text('Open'),
              ),
            ),
          ),
        ),
      );
      await tester.tap(find.text('Open'));
      await tester.pumpAndSettle();
      // 输入与完成动作之间刻意不 pump。
      tester.testTextInput.enterText(entry);
      expect(
        tester.widget<TextField>(find.byType(TextField)).controller!.text,
        entry,
      );
      await tester.testTextInput.receiveAction(TextInputAction.done);
      await tester.pumpAndSettle();
      if (entry == '8') {
        expect(result?.minutes, 8);
      } else {
        expect(result, isNull);
        expect(find.byType(TextField), findsOneWidget);
      }
    });
  }
  testWidgets('landscape keyboard above chapter sheet', (tester) async {
    tester.view.devicePixelRatio = 1;
    tester.view.physicalSize = const Size(700, 320);
    addTearDown(tester.view.reset);
    await tester.pumpWidget(
      MaterialApp(
        home: Scaffold(
          body: Builder(
            builder: (c) => TextButton(
              onPressed: () {
                showHomeSheet<SleepTimerChoice>(
                  context: c,
                  title: '定时关闭',
                  children: const [
                    AudioSleepTimerOptions(
                      current: SleepTimerChoice.off(),
                      autoAdvance: true,
                    ),
                  ],
                );
              },
              child: const Text('Open'),
            ),
          ),
        ),
      ),
    );
    await tester.tap(find.text('Open'));
    await tester.pumpAndSettle();
    await tester.ensureVisible(find.text('自定义章数'));
    await tester.pumpAndSettle();
    await tester.tap(find.text('自定义章数'));
    await tester.pumpAndSettle();
    expect(find.byType(TextField), findsOneWidget);
    tester.view.viewInsets = const FakeViewPadding(bottom: 204);
    await tester.pumpAndSettle();
    final editor = find.byType(EditableText);
    expect(editor.hitTestable(), findsOneWidget);
    expect(tester.widget<EditableText>(editor).focusNode.hasFocus, isTrue);
    expect(tester.getBottomRight(editor).dy, lessThanOrEqualTo(320 - 204));
    expect(find.text('确定').hitTestable(), findsOneWidget);
    await tester.tap(find.text('取消'));
    await tester.pumpAndSettle();
    expect(find.byType(TextField), findsNothing);
    tester.view.resetViewInsets();
    await tester.pumpAndSettle();
  });
}
