import 'dart:io' show Platform;

import 'package:flutter/foundation.dart';
import 'package:flutter/services.dart';

/// Whether the current Android host lacks hardware OpenGL ES 2.0+ support
/// (`reqGlEsVersion < 0x20000`) and therefore executes Skia OpenGL ES through
/// a CPU software driver (such as SwiftShader).
///
/// On such devices, compiling and software-rasterizing custom glass fragment
/// shaders (`liquid_glass_easy`) and live `BackdropFilter` blurs can stall the
/// raster thread for minutes per frame. When true, the UI degrades to opaque
/// lightweight surfaces without live shaders, backdrop blurs, or continuous
/// animations while preserving the user's chosen theme.
final ValueNotifier<bool> softwareGpuRenderingNotifier = ValueNotifier(false);

bool get usesSoftwareGpuRendering => softwareGpuRenderingNotifier.value;

enum EffectsMode {
  auto('自动'),
  full('完整效果'),
  light('轻量模式');

  const EffectsMode(this.label);
  final String label;
}

const effectsModeKey = 'device_effects_mode';
final effectsMode = ValueNotifier(EffectsMode.auto);
final lowRamDevice = ValueNotifier(false);

bool get useLightEffects =>
    usesSoftwareGpuRendering ||
    effectsMode.value == EffectsMode.light ||
    (effectsMode.value == EffectsMode.auto && lowRamDevice.value);

Future<void> probeMemoryClass() async {
  if (kIsWeb || !Platform.isAndroid) return;
  try {
    lowRamDevice.value =
        await _rendererChannel
            .invokeMethod<bool>('isLowRamDevice')
            .timeout(rendererProbeTimeout) ??
        false;
  } catch (_) {
    // Unsupported hosts keep the normal preset.
  }
}

/// Upper bound for the optional startup capability probe so a silent platform
/// channel cannot keep startup waiting indefinitely.
const Duration rendererProbeTimeout = Duration(seconds: 2);

const MethodChannel _rendererChannel = MethodChannel('fqapp/renderer');
Future<void>? _probeInFlight;
bool _probeCompleted = false;
int _probeEpoch = 0;

/// Resets cached probe state for unit tests.
@visibleForTesting
void resetRendererCapabilitiesForTest() {
  _probeEpoch++;
  _probeInFlight = null;
  _probeCompleted = false;
  softwareGpuRenderingNotifier.value = false;
}

/// Queries Android's hardware GLES 2.0 capability once during startup.
///
/// Subsequent calls without a custom [queryHasHardwareGles2] reuse the in-flight
/// or completed probe result so both prewarm and local-data bootstrap can await
/// it without duplicating platform-channel calls. Failures and timeouts clear
/// the in-flight handle so a later retry can probe again.
///
/// Uses the real host OS ([Platform.isAndroid]) rather than
/// [defaultTargetPlatform], because `testWidgets` defaults
/// [defaultTargetPlatform] to Android on desktop hosts where the native
/// `fqapp/renderer` handler does not exist. Non-Android hosts, missing
/// handlers, timeouts, and errors conservatively leave
/// [softwareGpuRenderingNotifier] as `false`.
Future<void> probeRendererCapabilities({
  Future<bool?> Function()? queryHasHardwareGles2,
  Duration timeout = rendererProbeTimeout,
  @visibleForTesting bool? isAndroidHost,
}) {
  if (queryHasHardwareGles2 != null) {
    return _runProbe(queryHasHardwareGles2, timeout: timeout);
  }
  final androidHost = isAndroidHost ?? (!kIsWeb && Platform.isAndroid);
  if (!androidHost || _probeCompleted) {
    return Future<void>.value();
  }
  final existing = _probeInFlight;
  if (existing != null) {
    return existing;
  }
  late final Future<void> probe;
  probe =
      _runProbe(
        () => _rendererChannel.invokeMethod<bool>('hasHardwareGles2'),
        timeout: timeout,
        markCompletedOnSuccess: true,
      ).whenComplete(() {
        if (identical(_probeInFlight, probe)) {
          _probeInFlight = null;
        }
      });
  return _probeInFlight = probe;
}

Future<void> _runProbe(
  Future<bool?> Function() query, {
  required Duration timeout,
  bool markCompletedOnSuccess = false,
}) async {
  final epoch = _probeEpoch;
  try {
    final hasHardwareGles2 = await query().timeout(timeout);
    if (epoch != _probeEpoch) return;
    softwareGpuRenderingNotifier.value = hasHardwareGles2 == false;
    if (markCompletedOnSuccess) {
      _probeCompleted = true;
    }
  } catch (_) {
    // Missing channel, timeout, or platform failure: keep default hardware-GPU path.
  }
}
