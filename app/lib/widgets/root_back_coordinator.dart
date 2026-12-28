import 'package:flutter/widgets.dart';

/// Coordinates root-route system Back presses between [RootShell] and kept-alive
/// root tab children (such as [LibraryPage] edit mode) that share the same
/// [ModalRoute].
class RootBackCoordinatorController {
  final Set<bool Function()> _blockers = <bool Function()>{};

  void addBlocker(bool Function() blocker) => _blockers.add(blocker);

  void removeBlocker(bool Function() blocker) => _blockers.remove(blocker);

  /// Returns `true` when an active child tab will handle the Back press itself,
  /// so the root shell must NOT trigger double-back exit confirmation.
  bool shouldYield() {
    for (final blocker in _blockers) {
      if (blocker()) return true;
    }
    return false;
  }
}

class RootBackCoordinator extends InheritedWidget {
  const RootBackCoordinator({
    super.key,
    required this.controller,
    required super.child,
  });

  final RootBackCoordinatorController controller;

  static RootBackCoordinatorController? maybeOf(BuildContext context) =>
      context.getInheritedWidgetOfExactType<RootBackCoordinator>()?.controller;

  @override
  bool updateShouldNotify(RootBackCoordinator oldWidget) =>
      controller != oldWidget.controller;
}
