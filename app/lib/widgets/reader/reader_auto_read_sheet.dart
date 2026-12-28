import 'package:flutter_lucide/flutter_lucide.dart';
import 'package:flutter/material.dart';

import '../../services/reader_auto_read_speed.dart';
import '../../services/reader_preferences.dart';
import '../wenku/wenku_ui.dart';
import 'reader_theme.dart';

/// Content for the automatic page-turning modal. The host owns its route.
class ReaderAutoReadSheet extends StatefulWidget {
  const ReaderAutoReadSheet({
    super.key,
    required this.preset,
    required this.secondsPerPage,
    required this.pageMode,
    required this.onStop,
    required this.onSpeedChanged,
    required this.onSpeedChangeEnd,
    required this.onPageModeChanged,
  });

  final ReaderThemePreset preset;
  final int secondsPerPage;
  final ReaderAutoReadPageMode pageMode;
  final VoidCallback onStop;
  final ValueChanged<int> onSpeedChanged;
  final ValueChanged<int> onSpeedChangeEnd;
  final ValueChanged<ReaderAutoReadPageMode> onPageModeChanged;

  @override
  State<ReaderAutoReadSheet> createState() => _ReaderAutoReadSheetState();
}

class _ReaderAutoReadSheetState extends State<ReaderAutoReadSheet> {
  late int _seconds = readerAutoReadSnapSeconds(widget.secondsPerPage);
  late ReaderAutoReadPageMode _pageMode = widget.pageMode;
  bool _dragging = false;

  @override
  void didUpdateWidget(ReaderAutoReadSheet oldWidget) {
    super.didUpdateWidget(oldWidget);
    if (!_dragging && oldWidget.secondsPerPage != widget.secondsPerPage) {
      _seconds = readerAutoReadSnapSeconds(widget.secondsPerPage);
    }
    if (oldWidget.pageMode != widget.pageMode) {
      _pageMode = widget.pageMode;
    }
  }

  void _speedChanged(double position) {
    final seconds = readerAutoReadSecondsAtPosition(position);
    if (seconds == _seconds) return;
    setState(() => _seconds = seconds);
    widget.onSpeedChanged(seconds);
  }

  void _speedChangeEnded(double position) {
    final seconds = readerAutoReadSecondsAtPosition(position);
    if (seconds != _seconds) {
      setState(() => _seconds = seconds);
      widget.onSpeedChanged(seconds);
    }
    _dragging = false;
    widget.onSpeedChangeEnd(seconds);
  }

  @override
  Widget build(BuildContext context) {
    final preset = widget.preset;
    return Theme(
      data: preset.theme(Theme.of(context)),
      child: Builder(
        builder: (context) => LiquidGlass(
          key: const ValueKey('reader-auto-read-sheet'),
          radius: 18,
          thickness: 16,
          shadowStrength: 0,
          tintColor: preset.paletteOf(context).panelColor,
          padding: const EdgeInsets.symmetric(horizontal: 16, vertical: 8),
          child: Column(
            mainAxisSize: MainAxisSize.min,
            crossAxisAlignment: CrossAxisAlignment.stretch,
            children: [
              _header(),
              Padding(
                padding: const EdgeInsets.symmetric(vertical: 4),
                child: Divider(
                  height: 0.8,
                  thickness: 0.8,
                  color: preset
                      .paletteOf(context)
                      .textColor
                      .withValues(alpha: 0.12),
                ),
              ),
              Text(
                '自动翻页速度',
                style: TextStyle(
                  color: preset.paletteOf(context).textColor,
                  fontSize: 14,
                ),
              ),
              _speedRow(context),
              _pageModeDock(),
            ],
          ),
        ),
      ),
    );
  }

  Widget _header() {
    final preset = widget.preset;
    return Row(
      children: [
        Expanded(
          child: Text(
            '自动翻页',
            maxLines: 1,
            overflow: TextOverflow.ellipsis,
            style: TextStyle(
              color: preset.paletteOf(context).textColor,
              fontSize: 17,
            ),
          ),
        ),
        Semantics(
          button: true,
          label: '停止自动翻页',
          child: Material(
            color: preset.paletteOf(context).panelColor.withValues(alpha: 0.76),
            shape: RoundedRectangleBorder(
              borderRadius: BorderRadius.circular(15),
              side: BorderSide(
                width: 0.8,
                color: preset
                    .paletteOf(context)
                    .accentColor
                    .withValues(alpha: 0.72),
              ),
            ),
            child: InkWell(
              key: const ValueKey('reader-auto-read-stop'),
              borderRadius: BorderRadius.circular(15),
              onTap: widget.onStop,
              child: Padding(
                padding: const EdgeInsets.symmetric(horizontal: 8, vertical: 6),
                child: Row(
                  mainAxisSize: MainAxisSize.min,
                  children: [
                    Icon(
                      LucideIcons.square,
                      size: 13,
                      color: preset.paletteOf(context).accentColor,
                    ),
                    const SizedBox(width: 5),
                    Text(
                      '停止',
                      style: TextStyle(
                        color: preset.paletteOf(context).accentColor,
                        fontSize: 13,
                        fontWeight: FontWeight.w500,
                      ),
                    ),
                  ],
                ),
              ),
            ),
          ),
        ),
      ],
    );
  }

  Widget _speedRow(BuildContext context) {
    final preset = widget.preset;
    final labelStyle = TextStyle(
      color: preset.paletteOf(context).accentColor,
      fontSize: 12,
    );
    return Row(
      children: [
        Text('慢', style: labelStyle),
        const SizedBox(width: 4),
        Expanded(
          child: Semantics(
            label: '自动翻页速度',
            child: GlassControls.slider(
              context,
              key: const ValueKey('reader-auto-read-speed'),
              value: readerAutoReadSpeedPosition(_seconds),
              min: 0,
              max: (readerAutoReadSpeedLevels.length - 1).toDouble(),
              divisions: readerAutoReadSpeedLevels.length - 1,
              compact: true,
              accentColor: preset.paletteOf(context).accentColor,
              trackColor: preset.paletteOf(context).borderColor,
              thumbColor: preset.paletteOf(context).panelColor,
              tint: preset.paletteOf(context).panelColor,
              semanticFormatter: (position) => '${position.round() + 1}档',
              onChanged: _speedChanged,
              onChangeStart: (_) => _dragging = true,
              onChangeEnd: _speedChangeEnded,
            ),
          ),
        ),
        const SizedBox(width: 4),
        Text('快', style: labelStyle),
      ],
    );
  }

  Widget _pageModeDock() {
    final preset = widget.preset;
    return Container(
      padding: const EdgeInsets.all(3),
      decoration: BoxDecoration(
        color: preset.paletteOf(context).fieldColor,
        borderRadius: BorderRadius.circular(12),
      ),
      child: Row(
        children: [
          _pageModeChoice(
            key: const ValueKey('reader-auto-read-mode-scroll'),
            label: '滚动',
            mode: ReaderAutoReadPageMode.scroll,
          ),
          _pageModeChoice(
            key: const ValueKey('reader-auto-read-mode-cover'),
            label: '覆盖',
            mode: ReaderAutoReadPageMode.cover,
          ),
        ],
      ),
    );
  }

  Widget _pageModeChoice({
    required Key key,
    required String label,
    required ReaderAutoReadPageMode mode,
  }) {
    final preset = widget.preset;
    final selected = _pageMode == mode;
    return Expanded(
      child: Semantics(
        button: true,
        selected: selected,
        label: '$label自动翻页方式',
        child: Material(
          type: MaterialType.transparency,
          child: InkWell(
            key: key,
            onTap: selected
                ? null
                : () {
                    setState(() => _pageMode = mode);
                    widget.onPageModeChanged(mode);
                  },
            borderRadius: BorderRadius.circular(10),
            child: Container(
              constraints: const BoxConstraints(minHeight: 34),
              alignment: Alignment.center,
              padding: const EdgeInsets.symmetric(horizontal: 8, vertical: 6),
              decoration: BoxDecoration(
                color: selected
                    ? preset.paletteOf(context).accentColor
                    : Colors.transparent,
                borderRadius: BorderRadius.circular(10),
              ),
              child: Text(
                label,
                maxLines: 1,
                textAlign: TextAlign.center,
                style: TextStyle(
                  color: selected
                      ? preset.isDark
                            ? preset.paletteOf(context).backgroundColor
                            : Colors.white
                      : preset.paletteOf(context).textColor,
                  fontSize: 13,
                  fontWeight: selected ? FontWeight.w500 : FontWeight.w400,
                ),
              ),
            ),
          ),
        ),
      ),
    );
  }
}
