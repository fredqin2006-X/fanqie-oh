import 'dart:async';

import 'package:flutter_test/flutter_test.dart';

Future<void> testExecutable(FutureOr<void> Function() testMain) async {
  // A passing interaction test must actually hit its intended widget. Tests
  // that intentionally tap disabled controls document their local exception.
  WidgetController.hitTestWarningShouldBeFatal = true;
  await testMain();
}
