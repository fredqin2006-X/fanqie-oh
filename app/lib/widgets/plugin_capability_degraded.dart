import 'package:flutter/material.dart';

import '../services/legado_source_store.dart';
import '../services/plugin_manager.dart';

/// Explicit degradation view displayed when the active plugin book source does
/// not declare a required capability (e.g. home, search, categories, rankings,
/// or comments).
class PluginCapabilityDegradedView extends StatelessWidget {
  const PluginCapabilityDegradedView({
    super.key,
    required this.plugin,
    required this.capabilityLabel,
    this.onSwitchSource,
    this.compact = false,
  });

  final InstalledPlugin plugin;
  final String capabilityLabel;
  final VoidCallback? onSwitchSource;
  final bool compact;

  @override
  Widget build(BuildContext context) {
    final cs = Theme.of(context).colorScheme;
    final declared = plugin.capabilityLabels.isEmpty
        ? '无'
        : plugin.capabilityLabels.join(' / ');

    if (compact) {
      return Container(
        margin: const EdgeInsets.symmetric(horizontal: 16, vertical: 8),
        padding: const EdgeInsets.all(12),
        decoration: BoxDecoration(
          color: cs.surfaceContainerHighest.withValues(alpha: 0.6),
          borderRadius: BorderRadius.circular(12),
          border: Border.all(color: cs.outlineVariant),
        ),
        child: Row(
          children: [
            Icon(Icons.info_outline, size: 18, color: cs.onSurfaceVariant),
            const SizedBox(width: 10),
            Expanded(
              child: Text(
                '当前书源「${plugin.name}」未声明「$capabilityLabel」能力，已明确降级。',
                style: Theme.of(
                  context,
                ).textTheme.bodySmall?.copyWith(color: cs.onSurfaceVariant),
              ),
            ),
          ],
        ),
      );
    }

    return Center(
      child: Padding(
        padding: const EdgeInsets.all(24),
        child: ConstrainedBox(
          constraints: const BoxConstraints(maxWidth: 360),
          child: Column(
            mainAxisSize: MainAxisSize.min,
            children: [
              Icon(
                Icons.extension_off_outlined,
                size: 48,
                color: cs.onSurfaceVariant,
              ),
              const SizedBox(height: 12),
              Text(
                '当前书源不支持「$capabilityLabel」',
                style: Theme.of(context).textTheme.titleMedium,
                textAlign: TextAlign.center,
              ),
              const SizedBox(height: 8),
              Text(
                '书源「${plugin.name}」（v${plugin.version}）未声明「$capabilityLabel」能力。\n'
                '已声明能力：$declared',
                style: Theme.of(
                  context,
                ).textTheme.bodyMedium?.copyWith(color: cs.onSurfaceVariant),
                textAlign: TextAlign.center,
              ),
              const SizedBox(height: 20),
              Wrap(
                spacing: 12,
                runSpacing: 8,
                alignment: WrapAlignment.center,
                children: [
                  FilledButton.tonalIcon(
                    onPressed: () async {
                      await PluginManager.instance.setActiveSource(null);
                      await LegadoSourceStore.instance.setActiveSource(null);
                      if (context.mounted && Navigator.canPop(context)) {
                        Navigator.pop(context);
                      }
                    },
                    icon: const Icon(Icons.restore),
                    label: const Text('切回内置默认'),
                  ),
                  if (onSwitchSource != null)
                    OutlinedButton.icon(
                      onPressed: onSwitchSource,
                      icon: const Icon(Icons.swap_horiz),
                      label: const Text('切换其他书源'),
                    ),
                ],
              ),
            ],
          ),
        ),
      ),
    );
  }
}
