/// `package:flutter_test` for the Flutter-OH toolchain.
///
/// Upstream tests reset debug overrides, players and timers in `addTearDown`.
/// Flutter-OH 3.44.9 checks its invariants before those callbacks run, so such
/// tests fail after their body passed. Here a successful body unmounts the
/// tree and runs the callbacks first; everything else is re-exported as is.
library;

import 'dart:async';

import 'package:flutter/widgets.dart';
import 'package:flutter_test/flutter_test.dart' as ft;

export 'package:flutter_test/flutter_test.dart' hide addTearDown, testWidgets;

List<FutureOr<void> Function()>? _tearDowns;

void addTearDown(FutureOr<void> Function() callback) {
  final pending = _tearDowns;
  if (pending == null) {
    ft.addTearDown(callback);
  } else {
    pending.add(callback);
  }
}

void testWidgets(
  String description,
  ft.WidgetTesterCallback callback, {
  bool? skip,
  ft.Timeout? timeout,
  bool semanticsEnabled = true,
  ft.TestVariant<Object?> variant = const ft.DefaultTestVariant(),
  dynamic tags,
  int? retry,
}) {
  ft.testWidgets(
    description,
    (tester) async {
      final pending = _tearDowns = [];
      Future<void> drain() async {
        while (pending.isNotEmpty) {
          await pending.removeLast()();
        }
      }

      // Still runs whatever is left when the body throws.
      ft.addTearDown(() async {
        _tearDowns = null;
        await drain();
      });
      await callback(tester);
      if (pending.isEmpty) return;
      await tester.pumpWidget(SizedBox(key: UniqueKey()));
      // In the test zone, because callbacks may pump or call runAsync. Tests
      // that await real I/O here must wrap it in tester.runAsync.
      await drain();
    },
    skip: skip,
    timeout: timeout,
    semanticsEnabled: semanticsEnabled,
    variant: variant,
    tags: tags,
    retry: retry,
  );
}
