import 'dart:async';
import 'dart:isolate';

import '../../models/library_backup.dart';
import 'sync_document.dart';
import 'sync_snapshot.dart';

typedef LocalSyncCapture = ({
  SyncSnapshot current,
  Map<String, Map<String, dynamic>?> changes,
});

/// Null means the merged records are already present in local storage.
Future<LibraryBackup?> prepareMergedSyncApply(
  SyncSnapshot desired,
  SyncSnapshot baseline,
) => Isolate.run(() {
  if (syncJson(desired.values) == syncJson(baseline.values)) return null;
  return desired.toBackup();
});

/// Keep full-library JSON conversion and comparison off the UI isolate.
Future<LocalSyncCapture> prepareLocalSyncCapture(
  LibraryBackup backup,
  SyncSnapshot baseline,
  Map<String, dynamic>? pending,
) => Isolate.run(
  () =>
      _diffLocalSyncCapture(SyncSnapshot.fromBackup(backup), baseline, pending),
);

Future<LocalSyncCapture> diffLocalSyncCapture(
  SyncSnapshot current,
  SyncSnapshot baseline,
  Map<String, dynamic>? pending, {
  Set<String> skippedPrefixes = const {},
}) => Isolate.run(
  () => _diffLocalSyncCapture(current, baseline, pending, skippedPrefixes),
);

LocalSyncCapture _diffLocalSyncCapture(
  SyncSnapshot current,
  SyncSnapshot baseline,
  Map<String, dynamic>? pending, [
  Set<String> skippedPrefixes = const {},
]) {
  bool isSkipped(String key) =>
      skippedPrefixes.isNotEmpty && skippedPrefixes.any(key.startsWith);

  final previous = Map<String, Map<String, dynamic>>.of(baseline.values);
  if (pending != null) {
    for (final key in {...previous.keys, ...pending.keys}) {
      if (isSkipped(key)) continue;
      if (syncJson(current.values[key]) == syncJson(pending[key])) {
        final value = pending[key];
        if (value == null) {
          previous.remove(key);
        } else {
          previous[key] = Map<String, dynamic>.from(value as Map);
        }
      }
    }
  }
  final effectiveCurrent = Map<String, Map<String, dynamic>>.of(current.values);
  if (skippedPrefixes.isNotEmpty) {
    effectiveCurrent.removeWhere((key, _) => isSkipped(key));
    for (final entry in previous.entries) {
      if (isSkipped(entry.key)) {
        effectiveCurrent[entry.key] = entry.value;
      }
    }
  }
  return (
    current: SyncSnapshot(effectiveCurrent),
    changes: <String, Map<String, dynamic>?>{
      for (final key in {...effectiveCurrent.keys, ...previous.keys})
        if (!isSkipped(key) &&
            syncJson(effectiveCurrent[key]) != syncJson(previous[key]))
          key: effectiveCurrent[key],
    },
  );
}

/// At most one queued scan and one dirty flag, regardless of event volume.
/// A follow-up goes to the back of the owner's serial queue so configuration,
/// explicit sync and shutdown cannot be starved by continuous progress writes.
class CoalescedSyncWork {
  CoalescedSyncWork({required this.enqueue, required this.run});
  final Future<void> Function(Future<void> Function()) enqueue;
  final Future<void> Function() run;
  Timer? _historyIdle;
  Timer? _historyDeadline;
  bool _queued = false;
  bool _dirty = false;

  // History is already saved in Hive. Batch the more expensive sync journal
  // scan after a pause, with a cap so continuous reading still syncs.
  void requestAfterHistoryIdle() {
    _historyDeadline ??= Timer(const Duration(seconds: 30), request);
    _historyIdle?.cancel();
    _historyIdle = Timer(const Duration(seconds: 3), request);
  }

  void cancelHistoryDelay() {
    _historyIdle?.cancel();
    _historyIdle = null;
    _historyDeadline?.cancel();
    _historyDeadline = null;
  }

  void request() {
    cancelHistoryDelay();
    _dirty = true;
    if (_queued) return;
    _queued = true;
    enqueue(
      () async {
        _dirty = false;
        try {
          await run();
        } finally {
          _queued = false;
          if (_dirty) request();
        }
      },
    ).ignore(); // The owner reports capture failures; notifications have no waiter.
  }
}
