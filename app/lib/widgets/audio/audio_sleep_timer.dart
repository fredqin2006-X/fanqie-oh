import 'package:flutter_lucide/flutter_lucide.dart';
import 'package:flutter/material.dart';

import '../../services/audio_playback_choice.dart';
import '../home/home_design.dart';

class AudioSleepTimerOptions extends StatelessWidget {
  const AudioSleepTimerOptions({
    super.key,
    required this.current,
    required this.autoAdvance,
  });

  final SleepTimerChoice current;
  final bool autoAdvance;

  @override
  Widget build(BuildContext context) {
    final palette = HomePalette.of(context);
    final selectedFill = HomePalette.accentStrongOf(context);

    Widget option(
      String text,
      bool selected,
      VoidCallback onTap, {
      bool edit = false,
    }) {
      final color = selected ? palette.onAccent : palette.ink;
      return MergeSemantics(
        child: Semantics(
          selected: selected,
          child: TextButton(
            style: TextButton.styleFrom(
              minimumSize: const Size(0, 48),
              padding: const EdgeInsets.symmetric(horizontal: 8, vertical: 12),
              foregroundColor: color,
              backgroundColor: selected ? selectedFill : palette.soft,
              shape: RoundedRectangleBorder(
                borderRadius: BorderRadius.circular(palette.isArchive ? 6 : 12),
                side: palette.eink
                    ? BorderSide(color: palette.ink)
                    : BorderSide.none,
              ),
            ),
            onPressed: onTap,
            child: Row(
              mainAxisAlignment: MainAxisAlignment.center,
              children: [
                if (selected || edit) ...[
                  Icon(
                    edit ? LucideIcons.pencil : LucideIcons.check,
                    color: selected ? color : palette.muted,
                    size: 16,
                  ),
                  const SizedBox(width: 6),
                ],
                Flexible(child: Text(text, textAlign: TextAlign.center)),
              ],
            ),
          ),
        ),
      );
    }

    Widget group({required bool chapters}) {
      final values = chapters ? const [1, 2, 3] : const [15, 30, 60];
      final count = chapters ? current.chapters : current.minutes;
      final custom = count != null && !values.contains(count);
      String label(int n) =>
          chapters ? (n == 1 ? '听完本章' : '听完 $n 章') : '$n 分钟后';
      return Column(
        crossAxisAlignment: CrossAxisAlignment.start,
        children: [
          Row(
            children: [
              Icon(
                chapters ? LucideIcons.book_open : LucideIcons.clock,
                color: palette.muted,
                size: 17,
              ),
              const SizedBox(width: 7),
              Text(
                chapters ? '按章节' : '按时长',
                style: TextStyle(
                  color: palette.ink,
                  fontWeight: FontWeight.w600,
                ),
              ),
              if (chapters) ...[
                const SizedBox(width: 8),
                Flexible(
                  child: Text(
                    autoAdvance ? '含当前章' : '含当前章，未开启连播时每章暂停',
                    style: TextStyle(color: palette.muted, fontSize: 12),
                  ),
                ),
              ],
            ],
          ),
          const SizedBox(height: 10),
          LayoutBuilder(
            builder: (context, constraints) {
              final options = [
                for (final n in values)
                  option(
                    label(n),
                    count == n,
                    () => Navigator.pop(
                      context,
                      chapters
                          ? SleepTimerChoice.chapters(n)
                          : SleepTimerChoice.minutes(n),
                    ),
                  ),
                option(
                  custom ? label(count) : (chapters ? '自定义章数' : '自定义时长'),
                  custom,
                  () async {
                    final choice = await showCustomSleepTimer(
                      context,
                      chapters: chapters,
                      current: current,
                    );
                    if (context.mounted && choice != null) {
                      Navigator.pop(context, choice);
                    }
                  },
                  edit: true,
                ),
              ];
              final width = constraints.maxWidth;
              final single =
                  width < MediaQuery.textScalerOf(context).scale(138) * 2 + 10;
              return Wrap(
                spacing: 10,
                runSpacing: 8,
                children: [
                  for (final item in options)
                    SizedBox(
                      width: single ? width : (width - 10) / 2,
                      child: item,
                    ),
                ],
              );
            },
          ),
        ],
      );
    }

    return Column(
      crossAxisAlignment: CrossAxisAlignment.stretch,
      children: [
        group(chapters: true),
        const SizedBox(height: 20),
        group(chapters: false),
        const SizedBox(height: 20),
        option(
          '关闭定时',
          current.isOff,
          () => Navigator.pop(context, const SleepTimerChoice.off()),
        ),
      ],
    );
  }
}

/// 听书和朗读共用相同的输入范围。取消编辑时不改变正在运行的定时。
Future<SleepTimerChoice?> showCustomSleepTimer(
  BuildContext context, {
  required bool chapters,
  required SleepTimerChoice current,
}) => showDialog<SleepTimerChoice>(
  context: context,
  builder: (_) => _CustomTimerDialog(
    chapters: chapters,
    initial: chapters ? current.chapters ?? 5 : current.minutes ?? 45,
  ),
);

class _CustomTimerDialog extends StatefulWidget {
  const _CustomTimerDialog({required this.chapters, required this.initial});
  final bool chapters;
  final int initial;

  @override
  State<_CustomTimerDialog> createState() => _CustomTimerDialogState();
}

class _CustomTimerDialogState extends State<_CustomTimerDialog> {
  late final _input = TextEditingController(text: widget.initial.toString())
    ..selection = TextSelection(
      baseOffset: 0,
      extentOffset: widget.initial.toString().length,
    );

  @override
  void dispose() {
    _input.dispose();
    super.dispose();
  }

  void _step(int value) {
    _input.value = TextEditingValue(
      text: '$value',
      selection: TextSelection.collapsed(offset: '$value'.length),
    );
  }

  @override
  Widget build(BuildContext context) {
    final chapters = widget.chapters;
    final limit = chapters ? 999 : 1440;
    final unit = chapters ? '章' : '分钟';
    final title = chapters ? '自定义章数' : '自定义时长';
    final size = MediaQuery.sizeOf(context);
    final availableHeight =
        size.height - MediaQuery.viewInsetsOf(context).bottom;
    final compact = availableHeight < 240 && size.width >= 460;

    // 输入法可能在下一次 build 前送达完成动作。提交和按钮共用校验，
    // 始终从控制器读取最后一次编辑后的文本。
    int? parse(String text) {
      if (!RegExp(r'^[0-9]+$').hasMatch(text)) return null;
      final value = int.tryParse(text);
      return value != null && value >= 1 && value <= limit ? value : null;
    }

    void submit() {
      final count = parse(_input.text);
      if (count == null) return;
      Navigator.pop(
        context,
        chapters
            ? SleepTimerChoice.chapters(count)
            : SleepTimerChoice.minutes(count),
      );
    }

    return ValueListenableBuilder<TextEditingValue>(
      valueListenable: _input,
      builder: (context, value, _) {
        final n = parse(value.text);
        final valid = n != null;
        final field = TextField(
          key: const ValueKey('sleep_custom_value'),
          controller: _input,
          autofocus: true,
          keyboardType: TextInputType.number,
          textInputAction: TextInputAction.done,
          textAlign: TextAlign.center,
          style: const TextStyle(fontSize: 20, fontWeight: FontWeight.w600),
          onSubmitted: (_) => submit(),
          decoration: InputDecoration(
            border: OutlineInputBorder(borderRadius: BorderRadius.circular(12)),
            labelText: chapters ? '章数' : '分钟',
            helperMaxLines: 2,
            errorMaxLines: 2,
            helperText: chapters ? '1–999 章，含当前章' : '1–1440 分钟后停止播放',
            errorText: valid ? null : '请输入 1–$limit $unit',
            prefixIcon: IconButton(
              tooltip: '减少一$unit',
              onPressed: valid && n > 1 ? () => _step(n - 1) : null,
              icon: const Icon(LucideIcons.minus, size: 20),
            ),
            suffixIcon: IconButton(
              tooltip: '增加一$unit',
              onPressed: valid && n < limit ? () => _step(n + 1) : null,
              icon: const Icon(LucideIcons.plus, size: 20),
            ),
          ),
        );
        final actions = <Widget>[
          TextButton(
            onPressed: () => Navigator.pop(context),
            child: const Text('取消'),
          ),
          FilledButton(
            onPressed: valid ? submit : null,
            child: const Text('确定'),
          ),
        ];
        // 横屏键盘只留下很窄的一条空间时，让编辑框与操作并排。
        // 保持输入框在同一层级，键盘弹出或收起时不重建焦点。
        return AlertDialog(
          scrollable: true,
          semanticLabel: title,
          insetPadding: EdgeInsets.symmetric(
            horizontal: 20,
            vertical: compact ? 4 : 16,
          ),
          titlePadding: compact ? EdgeInsets.zero : null,
          title: compact ? const SizedBox.shrink() : Text(title),
          contentPadding: compact
              ? const EdgeInsets.symmetric(horizontal: 12, vertical: 8)
              : null,
          content: SizedBox(
            width: compact ? 480 : 232,
            child: Row(
              children: [
                Expanded(child: field),
                if (compact) ...[const SizedBox(width: 8), ...actions],
              ],
            ),
          ),
          actions: compact ? null : actions,
        );
      },
    );
  }
}
