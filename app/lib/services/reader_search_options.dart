import 'package:flutter/material.dart';

/// Shared query semantics for chapter and full-book reader search.
@immutable
class ReaderSearchOptions {
  const ReaderSearchOptions({
    this.regularExpression = false,
    this.caseSensitive = false,
  });

  final bool regularExpression;
  final bool caseSensitive;

  @override
  bool operator ==(Object other) =>
      other is ReaderSearchOptions &&
      other.regularExpression == regularExpression &&
      other.caseSensitive == caseSensitive;

  @override
  int get hashCode => Object.hash(regularExpression, caseSensitive);
}

RegExp compileReaderSearchPattern(String query, ReaderSearchOptions options) =>
    RegExp(
      options.regularExpression ? query : RegExp.escape(query),
      caseSensitive: options.caseSensitive,
      unicode: true,
    );

class ReaderSearchOptionControls extends StatelessWidget {
  const ReaderSearchOptionControls({
    super.key,
    required this.value,
    required this.onChanged,
  });
  final ReaderSearchOptions value;
  final ValueChanged<ReaderSearchOptions> onChanged;

  @override
  Widget build(BuildContext context) => Material(
    type: MaterialType.transparency,
    child: Wrap(
      spacing: 8,
      children: [
        _OptionButton(
          key: const ValueKey('reader-search-regex'),
          label: '正则',
          selected: value.regularExpression,
          onTap: () => onChanged(
            ReaderSearchOptions(
              regularExpression: !value.regularExpression,
              caseSensitive: value.caseSensitive,
            ),
          ),
        ),
        _OptionButton(
          key: const ValueKey('reader-search-case'),
          label: '区分大小写',
          selected: value.caseSensitive,
          onTap: () => onChanged(
            ReaderSearchOptions(
              regularExpression: value.regularExpression,
              caseSensitive: !value.caseSensitive,
            ),
          ),
        ),
      ],
    ),
  );
}

class _OptionButton extends StatelessWidget {
  const _OptionButton({
    super.key,
    required this.label,
    required this.selected,
    required this.onTap,
  });

  final String label;
  final bool selected;
  final VoidCallback onTap;

  @override
  Widget build(BuildContext context) => Material(
    color: selected
        ? Theme.of(context).colorScheme.secondaryContainer
        : Theme.of(context).colorScheme.surfaceContainerHighest,
    borderRadius: BorderRadius.circular(18),
    child: InkWell(
      borderRadius: BorderRadius.circular(18),
      onTap: onTap,
      child: Padding(
        padding: const EdgeInsets.symmetric(horizontal: 12, vertical: 7),
        child: Text(label),
      ),
    ),
  );
}

class ReaderSearchSessionBar extends StatelessWidget {
  const ReaderSearchSessionBar({
    super.key,
    required this.query,
    required this.index,
    required this.count,
    required this.onPrevious,
    required this.onNext,
    required this.onResults,
    required this.onClose,
  });

  final String query;
  final int index;
  final int count;
  final VoidCallback onPrevious;
  final VoidCallback onNext;
  final VoidCallback onResults;
  final VoidCallback onClose;

  @override
  Widget build(BuildContext context) => Material(
    color: Theme.of(context).colorScheme.surface.withValues(alpha: 0.94),
    borderRadius: BorderRadius.circular(28),
    elevation: 4,
    child: Padding(
      padding: const EdgeInsets.symmetric(horizontal: 6, vertical: 4),
      child: Row(
        mainAxisSize: MainAxisSize.min,
        children: [
          IconButton(
            key: const ValueKey('reader-search-previous'),
            tooltip: '上一个匹配项',
            visualDensity: VisualDensity.compact,
            onPressed: count > 1 ? onPrevious : null,
            icon: const Icon(Icons.keyboard_arrow_up, size: 18),
          ),
          Flexible(
            child: Text(
              '$query  ${count == 0 ? '0' : index + 1}/$count',
              key: const ValueKey('reader-search-session-status'),
              maxLines: 1,
              overflow: TextOverflow.ellipsis,
              style: Theme.of(context).textTheme.labelMedium,
            ),
          ),
          IconButton(
            key: const ValueKey('reader-search-next'),
            tooltip: '下一个匹配项',
            visualDensity: VisualDensity.compact,
            onPressed: count > 1 ? onNext : null,
            icon: const Icon(Icons.keyboard_arrow_down, size: 18),
          ),
          IconButton(
            key: const ValueKey('reader-search-results'),
            tooltip: '查看查找结果',
            visualDensity: VisualDensity.compact,
            onPressed: onResults,
            icon: const Icon(Icons.list, size: 18),
          ),
          IconButton(
            key: const ValueKey('reader-search-close'),
            tooltip: '结束查找',
            visualDensity: VisualDensity.compact,
            onPressed: onClose,
            icon: const Icon(Icons.close, size: 18),
          ),
        ],
      ),
    ),
  );
}
