import 'dart:async';
import 'dart:ffi';
import 'dart:isolate';

import 'package:ffi/ffi.dart';

/// Read-only Core Audio snapshot. The runner exports this only on Windows.
String readWindowsAudioSession(DynamicLibrary runner) {
  final snapshot = runner
      .lookupFunction<
        Int32 Function(Pointer<Utf16>, Uint32),
        int Function(Pointer<Utf16>, int)
      >('FqAudioSnapshot');
  const capacity = 4096;
  final buffer = calloc<Uint16>(capacity).cast<Utf16>();
  try {
    final hr = snapshot(buffer, capacity);
    return hr == 0
        ? buffer.toDartString()
        : 'coreAudioError=0x${hr.toUnsigned(32).toRadixString(16)}';
  } finally {
    calloc.free(buffer);
  }
}

// Keep the player (and its native handles) out of the isolate closure.
Future<String> _sample() =>
    Isolate.run(() => readWindowsAudioSession(DynamicLibrary.executable()));

/// One scheduler per player. A session meter covers the process, not a track.
class WindowsAudioDiagnostics {
  WindowsAudioDiagnostics({
    required this.id,
    required this.readProperty,
    required this.log,
    this.sample = _sample,
  });

  final int id;
  final Future<String> Function(String) readProperty;
  final void Function(String) log;
  final Future<String> Function() sample;
  double? requestedVolume;
  Timer? _timer;
  int _generation = 0;

  void cancel() {
    _timer?.cancel();
    _timer = null;
    _generation++;
  }

  void schedule(String reason, {double? slider}) {
    cancel();
    final generation = _generation;
    // Let WASAPI attach after starting/seeking and coalesce slider drags.
    _timer = Timer(
      slider == null ? const Duration(milliseconds: 1200) : Duration.zero,
      () => unawaited(_capture(generation, reason, slider)),
    );
  }

  Future<void> _capture(int generation, String reason, double? slider) async {
    final fields = <String>[
      'id=$id',
      'reason=$reason',
      if (slider != null) 'slider=${(slider * 100).toStringAsFixed(1)}',
      'requested=${requestedVolume?.toStringAsFixed(1) ?? "?"}',
    ];
    // Fixed mpv properties only. Never read filenames, stream URLs or titles.
    for (final key in const [
      'time-pos',
      'volume',
      'mute',
      'aid',
      'audio-codec-name',
      'audio-params/channels',
      'audio-params/samplerate',
      'audio-out-params/channels',
      'current-ao',
    ]) {
      if (_generation != generation) return;
      try {
        final value = await readProperty(key);
        fields.add('$key=${value.isEmpty ? "?" : value}');
      } catch (_) {
        fields.add('$key=?');
      }
    }
    if (_generation != generation) return;
    try {
      fields.add(await sample());
    } catch (_) {
      // A missing runner export or an unavailable device must not stop playback.
      fields.add('coreAudio=unavailable');
    }
    if (_generation == generation) log(fields.join(' '));
  }
}
