import 'dart:async';
import 'dart:isolate';

typedef ReaderSearchIsolateEntry = Object? Function(Object? input);

/// A cancellable task whose worker is forcibly stopped at [deadline].
class ReaderSearchCancellation {
  bool _cancelled = false;
  final Set<void Function()> _listeners = {};

  bool get cancelled => _cancelled;

  void cancel() {
    if (_cancelled) return;
    _cancelled = true;
    for (final listener in List.of(_listeners)) {
      listener();
    }
    _listeners.clear();
  }

  void _listen(void Function() listener) {
    if (_cancelled) {
      listener();
    } else {
      _listeners.add(listener);
    }
  }

  void _remove(void Function() listener) => _listeners.remove(listener);
}

void _readerSearchIsolateEntry(List<Object?> message) {
  final sendPort = message[0] as SendPort;
  final entry = message[1] as ReaderSearchIsolateEntry;
  final input = message[2];
  try {
    sendPort.send({
      'ok': true,
      'value': Function.apply(entry, [input]),
    });
  } catch (error, stack) {
    sendPort.send({
      'ok': false,
      'error': error.toString(),
      'stack': stack.toString(),
    });
  }
}

Future<T> runReaderSearchBounded<T>(
  ReaderSearchIsolateEntry entry,
  Object? input, {
  required Duration deadline,
  ReaderSearchCancellation? cancellation,
}) async {
  if (cancellation?.cancelled ?? false) {
    throw StateError('Search cancelled');
  }
  final port = ReceivePort();
  Isolate? worker;
  final completer = Completer<T>();
  // Cancellation may occur while Isolate.spawn is still awaiting; attach the
  // error observer now so that early cancellation cannot become unhandled.
  unawaited(
    completer.future.then<void>(
      (_) {},
      onError: (Object error, StackTrace stackTrace) {},
    ),
  );
  Timer? timer;
  void stop([Object? error]) {
    worker?.kill(priority: Isolate.immediate);
    if (!completer.isCompleted && error != null) completer.completeError(error);
  }

  void cancelWorker() => stop(StateError('Search cancelled'));
  cancellation?._listen(cancelWorker);
  try {
    worker = await Isolate.spawn<List<Object?>>(_readerSearchIsolateEntry, [
      port.sendPort,
      entry,
      input,
    ], errorsAreFatal: false);
    timer = Timer(
      deadline,
      () => stop(TimeoutException('Search timed out', deadline)),
    );
    port.listen((message) {
      if (completer.isCompleted) return;
      final result = message as Map;
      if (result['ok'] == true) {
        completer.complete(result['value'] as T);
      } else {
        completer.completeError(StateError(result['error'] ?? 'Search failed'));
      }
    });
    return await completer.future;
  } finally {
    timer?.cancel();
    cancellation?._remove(cancelWorker);
    worker?.kill(priority: Isolate.immediate);
    port.close();
  }
}
