import 'dart:async';

import 'package:flutter/material.dart';

/// Buttons, repeat presses and typed values use the same clamped step.
class ReaderNumericControl extends StatefulWidget {
  const ReaderNumericControl({
    super.key,
    required this.label,
    required this.value,
    required this.min,
    required this.max,
    required this.step,
    required this.format,
    required this.onChanged,
  });
  final String label;
  final double value, min, max, step;
  final String Function(double) format;
  final ValueChanged<double> onChanged;
  @override
  State<ReaderNumericControl> createState() => _ReaderNumericControlState();
}

class _ReaderNumericControlState extends State<ReaderNumericControl> {
  Timer? _repeat;
  double? _repeatingValue;
  void _change(int direction) {
    final raw = (_repeatingValue ?? widget.value) + direction * widget.step;
    final value =
        (widget.min + ((raw - widget.min) / widget.step).round() * widget.step)
            .clamp(widget.min, widget.max);
    _repeatingValue = _repeat == null ? null : value;
    widget.onChanged(value);
  }

  void _stop() {
    _repeat?.cancel();
    _repeat = null;
    _repeatingValue = null;
  }

  Widget _button(int direction) => GestureDetector(
    onLongPressStart: (_) {
      _repeatingValue = widget.value;
      _repeat = Timer.periodic(
        const Duration(milliseconds: 90),
        (_) => _change(direction),
      );
      _change(direction);
    },
    onLongPressEnd: (_) => _stop(),
    onLongPressCancel: _stop,
    child: IconButton(
      tooltip: direction < 0 ? '减少${widget.label}' : '增加${widget.label}',
      onPressed: () => _change(direction),
      icon: Icon(direction < 0 ? Icons.remove : Icons.add),
      visualDensity: VisualDensity.compact,
    ),
  );
  Future<void> _input() async {
    final decimals = widget.step >= 1
        ? 0
        : widget.step >= .1
        ? 1
        : 2;
    final controller = TextEditingController(
      text: widget.value.toStringAsFixed(decimals),
    );
    final next = await showDialog<double>(
      context: context,
      builder: (context) => AlertDialog(
        title: Text(widget.label),
        content: TextField(
          controller: controller,
          autofocus: true,
          keyboardType: const TextInputType.numberWithOptions(
            decimal: true,
            signed: true,
          ),
          decoration: InputDecoration(
            helperText:
                '${widget.min} – ${widget.max}，步进 ${widget.step.toStringAsFixed(decimals)}',
          ),
        ),
        actions: [
          TextButton(
            onPressed: () => Navigator.pop(context),
            child: const Text('取消'),
          ),
          TextButton(
            onPressed: () {
              final number = double.tryParse(controller.text.trim());
              if (number != null && number.isFinite) {
                Navigator.pop(context, number);
              }
            },
            child: const Text('确定'),
          ),
        ],
      ),
    );
    controller.dispose();
    if (next != null) {
      widget.onChanged(
        (widget.min + ((next - widget.min) / widget.step).round() * widget.step)
            .clamp(widget.min, widget.max),
      );
    }
  }

  @override
  void dispose() {
    _stop();
    super.dispose();
  }

  @override
  Widget build(BuildContext context) => Wrap(
    alignment: WrapAlignment.end,
    crossAxisAlignment: WrapCrossAlignment.center,
    children: [
      _button(-1),
      TextButton(onPressed: _input, child: Text(widget.format(widget.value))),
      _button(1),
    ],
  );
}
