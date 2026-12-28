import 'dart:async';

import 'package:flutter/material.dart';

import '../../services/desktop_listening_volume.dart';
import '../desktop_volume_control.dart';

class DesktopListeningVolumeButton extends StatelessWidget {
  const DesktopListeningVolumeButton({
    super.key,
    required this.apply,
    this.color,
  });

  final Future<void> Function() apply;
  final Color? color;

  @override
  Widget build(BuildContext context) => ValueListenableBuilder<double>(
    valueListenable: DesktopListeningVolume.level,
    builder: (_, level, _) => DesktopVolumeControl(
      autofocus: true,
      color: color,
      value: level,
      unmute: DesktopListeningVolume.unmute,
      onChanged: (value) {
        DesktopListeningVolume.select(value);
        unawaited(apply());
      },
    ),
  );
}
