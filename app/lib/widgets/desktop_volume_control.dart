import 'dart:async';
import 'dart:math' as math;

import 'package:flutter/gestures.dart';
import 'package:flutter/services.dart';
import 'package:flutter/material.dart';

import '../services/player_panel_preferences.dart';

/// Desktop volume affects only the active player. The popup lives outside
/// the transport so it stays usable inside clipped bars and mini windows.
class DesktopVolumeControl extends StatefulWidget {
  const DesktopVolumeControl({
    super.key,
    required this.value,
    required this.onChanged,
    required this.unmute,
    this.color,
    this.size = 40,
    this.autofocus = false,
    this.onOpenChanged,
  });

  final double value;
  final ValueChanged<double> onChanged;
  final double Function() unmute;
  final Color? color;
  final double size;
  final bool autofocus;
  final ValueChanged<bool>? onOpenChanged;

  static double step(double from, bool up) =>
      ((from * 100).round() + (up ? 5 : -5)).clamp(0, 100) / 100;

  static KeyEventResult handleArrow(KeyEvent event, ValueChanged<bool> step) {
    final keyboard = HardwareKeyboard.instance;
    if (event is KeyUpEvent ||
        keyboard.isControlPressed ||
        keyboard.isAltPressed ||
        keyboard.isMetaPressed ||
        keyboard.isShiftPressed) {
      return KeyEventResult.ignored;
    }
    final key = event.logicalKey;
    if (key != LogicalKeyboardKey.arrowUp &&
        key != LogicalKeyboardKey.arrowDown) {
      return KeyEventResult.ignored;
    }
    step(key == LogicalKeyboardKey.arrowUp);
    return KeyEventResult.handled;
  }

  @override
  State<DesktopVolumeControl> createState() => _DesktopVolumeControlState();
}

class _DesktopVolumeControlState extends State<DesktopVolumeControl> {
  final _popup = OverlayPortalController();
  Timer? _close;
  bool _hovered = false;
  bool _dragging = false;
  // OverlayPortal detaches its controller before this State is disposed.
  bool _shown = false;
  // Wheel/key events can arrive faster than the parent rebuilds.
  late double _input = widget.value;

  @override
  void didUpdateWidget(DesktopVolumeControl oldWidget) {
    super.didUpdateWidget(oldWidget);
    _input = widget.value;
  }

  void _change(double value) {
    _input = value;
    widget.onChanged(value);
  }

  @override
  void dispose() {
    _close?.cancel();
    if (_shown) {
      final notify = widget.onOpenChanged;
      WidgetsBinding.instance.addPostFrameCallback((_) => notify?.call(false));
    }
    super.dispose();
  }

  void _open() {
    _close?.cancel();
    if (_shown) return;
    _shown = true;
    _popup.show();
    widget.onOpenChanged?.call(true);
  }

  void _scheduleClose() {
    _close?.cancel();
    if (_hovered || _dragging) return;
    _close = Timer(const Duration(milliseconds: 260), _hide);
  }

  void _hide() {
    if (!_shown) return;
    _close?.cancel();
    _shown = false;
    _popup.hide();
    widget.onOpenChanged?.call(false);
  }

  void _step(bool up) {
    _change(DesktopVolumeControl.step(_input, up));
  }

  Widget _region(Widget child, {bool anchor = false}) => TapRegion(
    groupId: _popup,
    onTapOutside: anchor
        ? (_) {
            if (!_dragging) _hide();
          }
        : null,
    child: MouseRegion(
      onEnter: (_) {
        _hovered = true;
        _open();
      },
      onExit: (_) {
        _hovered = false;
        _scheduleClose();
      },
      child: Listener(
        behavior: HitTestBehavior.opaque,
        onPointerSignal: (event) {
          if (event is! PointerScrollEvent || event.scrollDelta.dy == 0) return;
          // Claim just the wheel events on the speaker or slider, never the
          // surrounding episode pager or chapter list.
          GestureBinding.instance.pointerSignalResolver.register(event, (_) {
            _step(event.scrollDelta.dy < 0);
          });
        },
        child: child,
      ),
    ),
  );

  Widget _panel(BuildContext context, OverlayChildLayoutInfo info) {
    final anchor = MatrixUtils.transformRect(
      info.childPaintTransform,
      Offset.zero & info.childSize,
    );
    final space = info.overlaySize;
    final above = anchor.top >= space.height - anchor.bottom;
    final height = math.min(
      164.0,
      math.max(0.0, (above ? anchor.top : space.height - anchor.bottom) - 6),
    );
    final left = (anchor.center.dx - 27).clamp(
      0.0,
      math.max(0.0, space.width - 54),
    );
    return Positioned(
      left: left.toDouble(),
      top: above ? anchor.top - height - 3 : anchor.bottom + 3,
      width: 54,
      height: height,
      child: _region(
        Material(
          key: const ValueKey('desktop-volume-popup'),
          elevation: 3,
          shadowColor: Colors.black26,
          color: const Color(0xf5252529),
          shape: RoundedRectangleBorder(
            borderRadius: BorderRadius.circular(14),
            side: const BorderSide(color: Colors.white12),
          ),
          child: Column(
            children: [
              if (height >= 76)
                SizedBox(
                  height: 32,
                  child: Center(
                    child: FittedBox(
                      fit: BoxFit.scaleDown,
                      child: Text(
                        '${(widget.value * 100).round()}%',
                        style: const TextStyle(
                          fontSize: 12,
                          fontWeight: FontWeight.w600,
                          color: Colors.white,
                        ),
                      ),
                    ),
                  ),
                ),
              Expanded(
                child: RotatedBox(
                  quarterTurns: 3,
                  child: ExcludeFocus(
                    child: SliderTheme(
                      data: SliderTheme.of(context).copyWith(
                        trackHeight: 4,
                        thumbShape: const RoundSliderThumbShape(
                          enabledThumbRadius: 6,
                        ),
                        overlayShape: const RoundSliderOverlayShape(
                          overlayRadius: 14,
                        ),
                      ),
                      child: Slider(
                        key: const ValueKey('desktop-volume-slider'),
                        activeColor: Colors.white,
                        inactiveColor: Colors.white24,
                        padding: const EdgeInsets.symmetric(horizontal: 14),
                        value: widget.value,
                        onChangeStart: (_) {
                          _dragging = true;
                          _close?.cancel();
                        },
                        onChanged: (value) =>
                            _change((value * 100).round() / 100),
                        onChangeEnd: (_) {
                          _dragging = false;
                          _scheduleClose();
                        },
                      ),
                    ),
                  ),
                ),
              ),
            ],
          ),
        ),
      ),
    );
  }

  @override
  Widget build(BuildContext context) {
    final muted = widget.value == 0;
    return OverlayPortal.overlayChildLayoutBuilder(
      controller: _popup,
      overlayChildBuilder: _panel,
      child: _region(
        Focus(
          skipTraversal: true,
          onKeyEvent: (_, event) =>
              DesktopVolumeControl.handleArrow(event, _step),
          child: SizedBox.square(
            dimension: widget.size,
            child: Semantics(
              label: muted ? '取消静音' : '静音',
              hint: '长按打开音量条，滚轮或上下键调节音量',
              value: '${(widget.value * 100).round()}%',
              increasedValue:
                  '${(DesktopVolumeControl.step(widget.value, true) * 100).round()}%',
              decreasedValue:
                  '${(DesktopVolumeControl.step(widget.value, false) * 100).round()}%',
              onIncrease: () => _step(true),
              onDecrease: () => _step(false),
              child: IconButton(
                key: const ValueKey('desktop-volume-button'),
                padding: EdgeInsets.zero,
                iconSize: widget.size <= 34 ? 18 : 21,
                color: widget.color,
                autofocus: widget.autofocus,
                onLongPress: _open,
                onPressed: () => _change(_input == 0 ? widget.unmute() : 0),
                icon: Icon(
                  muted
                      ? Icons.volume_off
                      : widget.value < .5
                      ? Icons.volume_down
                      : Icons.volume_up,
                ),
              ),
            ),
          ),
        ),
        anchor: true,
      ),
    );
  }
}

/// Inline feed volume, independent of the full player transport.
class DesktopVideoVolumeButton extends StatefulWidget {
  const DesktopVideoVolumeButton({
    super.key,
    required this.muted,
    required this.onChanged,
    this.onOpenChanged,
  });

  final bool muted;
  final Future<void> Function(double) onChanged;
  final ValueChanged<bool>? onOpenChanged;

  @override
  State<DesktopVideoVolumeButton> createState() =>
      _DesktopVideoVolumeButtonState();
}

class _DesktopVideoVolumeButtonState extends State<DesktopVideoVolumeButton> {
  late double _value = widget.muted
      ? 0
      : PlayerPanelPreferences.sessionVolumeLevel;

  @override
  void didUpdateWidget(DesktopVideoVolumeButton oldWidget) {
    super.didUpdateWidget(oldWidget);
    if (widget.muted != oldWidget.muted && widget.muted != (_value == 0)) {
      _value = widget.muted ? 0 : PlayerPanelPreferences.sessionVolumeLevel;
    }
  }

  @override
  Widget build(BuildContext context) => DesktopVolumeControl(
    value: _value,
    color: Colors.white,
    autofocus: true,
    unmute: PlayerPanelPreferences.takeUnmuteLevel,
    onOpenChanged: widget.onOpenChanged,
    onChanged: (value) {
      setState(() => _value = value);
      unawaited(widget.onChanged(value).catchError((Object _) {}));
    },
  );
}
