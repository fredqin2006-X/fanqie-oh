import 'package:flutter_lucide/flutter_lucide.dart';
import 'package:flutter/material.dart';

import '../../services/audio_playback_choice.dart';
import '../home/home_design.dart';
import '../home/home_sheet.dart';
import '../settings/settings_presentation.dart';
import '../settings/settings_widgets.dart';
import 'audio_quick_rows.dart';

/// 播放设置面板里的「跳过片头 / 跳过片尾」两行。
///
/// 官方 `du`/`dq` 是「跳过片头 / 跳过片尾」，`e8`/`e9`/`e_` 是设置成功的提示，
/// 说明这是**按书**保存的偏好。默认 0 秒（不跳）。
class AudioSkipPointsRows extends StatelessWidget {
  final AudioSkipPoints points;
  final ValueChanged<AudioSkipPoints> onChanged;

  const AudioSkipPointsRows({
    super.key,
    required this.points,
    required this.onChanged,
  });

  /// 可选秒数档位。
  static const options = <int>[0, 10, 15, 20, 30];
  static const _maxSeconds = 24 * 60 * 60;

  @override
  Widget build(BuildContext context) {
    final palette = HomePalette.of(context);
    return Column(
      mainAxisSize: MainAxisSize.min,
      children: [
        _row(
          context: context,
          palette: palette,
          key: const Key('audio_skip_intro'),
          icon: LucideIcons.skip_forward,
          title: '跳过片头',
          seconds: points.introSeconds,
          onPicked: (value) => onChanged(
            AudioSkipPoints(
              introSeconds: value,
              outroSeconds: points.outroSeconds,
            ),
          ),
        ),
        Divider(
          height: 1,
          indent: 48,
          endIndent: 16,
          color: palette.line.withValues(alpha: palette.eink ? 0.9 : 0.55),
        ),
        _row(
          context: context,
          palette: palette,
          key: const Key('audio_skip_outro'),
          icon: LucideIcons.skip_back,
          title: '跳过片尾',
          seconds: points.outroSeconds,
          onPicked: (value) => onChanged(
            AudioSkipPoints(
              introSeconds: points.introSeconds,
              outroSeconds: value,
            ),
          ),
        ),
      ],
    );
  }

  Widget _row({
    required BuildContext context,
    required HomePalette palette,
    required Key key,
    required IconData icon,
    required String title,
    required int seconds,
    required ValueChanged<int> onPicked,
  }) {
    final active = seconds > 0;
    return SettingsRow(
      key: key,
      icon: icon,
      title: title,
      trailing: Row(
        mainAxisSize: MainAxisSize.min,
        children: [
          Text(
            active ? '$seconds 秒' : '关闭',
            style: TextStyle(
              fontSize: 13,
              fontWeight: active ? FontWeight.w600 : FontWeight.w400,
              color: active ? palette.accentText : palette.muted,
              fontFeatures: const [FontFeature.tabularFigures()],
            ),
          ),
          const SizedBox(width: 4),
          Icon(
            LucideIcons.chevron_right,
            size: 18,
            color: palette.eink
                ? palette.ink
                : palette.muted.withValues(alpha: 0.7),
          ),
        ],
      ),
      onTap: () => _pick(context, title, seconds, onPicked),
    );
  }

  Future<void> _pick(
    BuildContext context,
    String title,
    int current,
    ValueChanged<int> onPicked,
  ) async {
    var picked = await showHomeSheet<int>(
      context: context,
      title: title,
      contentPadding: const EdgeInsets.fromLTRB(16, 8, 16, 20),
      children: [
        Builder(
          builder: (sheetContext) {
            final palette = HomePalette.of(sheetContext);
            final radius = AudioQuickRows.cardRadiusOf(sheetContext, palette);
            final dividerColor = palette.line.withValues(
              alpha: palette.eink ? 0.9 : 0.55,
            );
            final rows = <Widget>[
              for (final value in options)
                SettingsRow(
                  title: value == 0 ? '关闭（不跳过）' : '$value 秒',
                  trailing: value == current
                      ? Icon(
                          LucideIcons.check,
                          size: 18,
                          color: palette.accentText,
                        )
                      : null,
                  showChevron: false,
                  onTap: () => Navigator.pop(sheetContext, value),
                ),
              SettingsRow(
                title: '自定义秒数',
                subtitle: options.contains(current) ? null : '$current 秒',
                trailing: options.contains(current)
                    ? null
                    : Icon(
                        LucideIcons.check,
                        size: 18,
                        color: palette.accentText,
                      ),
                showChevron: false,
                onTap: () => Navigator.pop(sheetContext, -1),
              ),
            ];
            return SettingsPresentation(
              child: Material(
                color: homeSheetCardColor(palette),
                clipBehavior: Clip.antiAlias,
                shape: RoundedRectangleBorder(
                  borderRadius: BorderRadius.circular(radius),
                  side: BorderSide(
                    color: palette.eink
                        ? Colors.black
                        : palette.line.withValues(alpha: 0.7),
                    width: 0.8,
                  ),
                ),
                child: Column(
                  mainAxisSize: MainAxisSize.min,
                  children: [
                    for (var i = 0; i < rows.length; i++) ...[
                      if (i > 0)
                        Divider(
                          height: 1,
                          indent: 16,
                          endIndent: 16,
                          color: dividerColor,
                        ),
                      rows[i],
                    ],
                  ],
                ),
              ),
            );
          },
        ),
      ],
    );
    if (picked == -1) {
      if (!context.mounted) return;
      picked = await _customSeconds(context, title, current);
    }
    if (picked == null) return;
    onPicked(picked);
  }

  Future<int?> _customSeconds(BuildContext context, String title, int current) {
    final formKey = GlobalKey<FormState>();
    var input = '$current';
    return showDialog<int>(
      context: context,
      builder: (context) {
        void submit() {
          if (formKey.currentState!.validate()) {
            Navigator.pop(context, int.parse(input.trim()));
          }
        }

        return AlertDialog(
          title: Text('$title（秒）'),
          scrollable: true,
          content: Form(
            key: formKey,
            child: TextFormField(
              initialValue: input,
              autofocus: true,
              keyboardType: TextInputType.number,
              textInputAction: TextInputAction.done,
              decoration: const InputDecoration(
                labelText: '秒数',
                helperText: '0–$_maxSeconds 秒，0 表示不跳过',
                suffixText: '秒',
              ),
              onChanged: (value) => input = value,
              validator: (value) {
                final seconds = int.tryParse(value?.trim() ?? '');
                if (seconds == null || seconds < 0 || seconds > _maxSeconds) {
                  return '请输入 0–$_maxSeconds 的整数';
                }
                return null;
              },
              onFieldSubmitted: (_) => submit(),
            ),
          ),
          actions: [
            TextButton(
              onPressed: () => Navigator.pop(context),
              child: const Text('取消'),
            ),
            TextButton(onPressed: submit, child: const Text('确定')),
          ],
        );
      },
    );
  }
}
