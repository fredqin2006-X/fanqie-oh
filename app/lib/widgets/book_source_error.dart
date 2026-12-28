import 'package:flutter/material.dart';

import '../services/user_facing_error.dart';

class BookSourceError extends StatelessWidget {
  const BookSourceError({
    super.key,
    required this.title,
    required this.error,
    required this.onRetry,
    this.onSwitchSource,
    this.bottomInset = 24,
  });

  final String title;
  final Object error;
  final VoidCallback onRetry;
  final VoidCallback? onSwitchSource;
  final double bottomInset;

  @override
  Widget build(BuildContext context) {
    final theme = Theme.of(context);
    return Center(
      child: SingleChildScrollView(
        padding: EdgeInsets.fromLTRB(16, 16, 16, bottomInset),
        child: Column(
          mainAxisSize: MainAxisSize.min,
          children: [
            Text(
              title,
              style: theme.textTheme.titleMedium,
              textAlign: TextAlign.center,
            ),
            const SizedBox(height: 6),
            Text(
              userFacingError(error),
              textAlign: TextAlign.center,
              style: theme.textTheme.bodyMedium?.copyWith(
                color: theme.colorScheme.onSurfaceVariant,
              ),
            ),
            const SizedBox(height: 12),
            Wrap(
              alignment: WrapAlignment.center,
              spacing: 8,
              children: [
                FilledButton.tonalIcon(
                  onPressed: onRetry,
                  icon: const Icon(Icons.refresh, size: 18),
                  label: const Text('重试'),
                ),
                if (onSwitchSource != null)
                  TextButton(
                    onPressed: onSwitchSource,
                    child: const Text('切换书源'),
                  ),
              ],
            ),
          ],
        ),
      ),
    );
  }
}
