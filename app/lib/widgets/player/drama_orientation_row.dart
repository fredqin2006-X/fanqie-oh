import 'package:flutter/material.dart';

import '../../services/drama_orientation.dart';
import 'player_toast.dart';

/// 推荐流、独立播放器及横屏侧栏共用同一个设置。横版全屏时仅修改竖屏偏好。
class DramaOrientationRow extends StatelessWidget {
  const DramaOrientationRow({super.key, this.dark = false});

  final bool dark;

  Future<void> _choose(BuildContext context) async {
    final selected = await showDialog<DramaOrientation>(
      context: context,
      builder: (context) => SimpleDialog(
        title: const Text('短剧屏幕方向'),
        children: [
          for (final option in DramaOrientation.values)
            ListTile(
              contentPadding: const EdgeInsets.symmetric(horizontal: 24),
              title: Text(option.label),
              subtitle: switch (option) {
                DramaOrientation.system => const Text('沿用播放器原有方向'),
                DramaOrientation.auto => const Text('随手机翻转 180°'),
                _ => null,
              },
              trailing: option == DramaOrientation.current.value
                  ? Icon(
                      Icons.check_rounded,
                      color: Theme.of(context).colorScheme.primary,
                    )
                  : null,
              selected: option == DramaOrientation.current.value,
              onTap: () => Navigator.pop(context, option),
            ),
          const Divider(),
          Padding(
            padding: const EdgeInsets.fromLTRB(24, 8, 24, 12),
            child: Text(
              '横版视频全屏时保持横屏。',
              style: Theme.of(context).textTheme.bodySmall,
            ),
          ),
        ],
      ),
    );
    if (selected == null || selected == DramaOrientation.current.value) return;
    if (!await selected.save() && context.mounted) {
      PlayerToast.show(context, '屏幕方向保存失败，请重试');
    }
  }

  @override
  Widget build(BuildContext context) {
    if (!DramaOrientation.supported) return const SizedBox.shrink();
    final ink = dark ? Colors.white : Theme.of(context).colorScheme.onSurface;
    final muted = ink.withValues(alpha: .6);
    return InkWell(
      key: const ValueKey('player-more-orientation'),
      onTap: () => _choose(context),
      child: ConstrainedBox(
        constraints: const BoxConstraints(minHeight: 48),
        child: Padding(
          padding: const EdgeInsets.symmetric(horizontal: 12, vertical: 10),
          child: Row(
            children: [
              Icon(Icons.screen_rotation_rounded, size: 22, color: ink),
              const SizedBox(width: 8),
              Expanded(
                child: Text(
                  '屏幕方向',
                  style: TextStyle(
                    fontSize: 16,
                    color: ink,
                    fontWeight: dark ? FontWeight.normal : FontWeight.bold,
                  ),
                ),
              ),
              Expanded(
                child: ValueListenableBuilder<DramaOrientation>(
                  valueListenable: DramaOrientation.current,
                  builder: (_, option, _) => Text(
                    option.label,
                    textAlign: TextAlign.end,
                    style: TextStyle(fontSize: 14, color: muted),
                  ),
                ),
              ),
              Icon(Icons.chevron_right, size: 22, color: muted),
            ],
          ),
        ),
      ),
    );
  }
}
