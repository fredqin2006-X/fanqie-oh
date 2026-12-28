import 'package:flutter/material.dart';

import '../../services/drama_feature_preferences.dart';
import '../home/home_chip.dart';

/// Shared type chips for the bookshelf and its cached-content list.
class ShelfKindFilter extends StatelessWidget {
  const ShelfKindFilter({
    super.key,
    required this.selected,
    required this.onChanged,
    this.includeHiddenKinds = false,
    this.scrollable = false,
  });

  final String? selected;
  final ValueChanged<String?> onChanged;

  /// Downloaded content stays accessible even when online drama is hidden.
  final bool includeHiddenKinds;

  /// Renders the chips as a single horizontally scrollable row instead of
  /// wrapping into a two-row grid.
  final bool scrollable;

  static const labels = <String?, String>{
    null: '全部',
    'book': '小说',
    'manga': '漫画',
    'video': '短剧',
    'manju': '漫剧',
    'audio': '听书',
  };

  @override
  Widget build(BuildContext context) {
    final kinds = [
      for (final kind in labels.entries)
        if (includeHiddenKinds || DramaFeaturePreferences.allowsKind(kind.key))
          kind,
    ];
    if (scrollable) {
      return SingleChildScrollView(
        scrollDirection: Axis.horizontal,
        child: Row(
          children: [
            for (var i = 0; i < kinds.length; i++) ...[
              if (i > 0) const SizedBox(width: 6),
              HomeChip(
                key: Key('library-shelf-kind-${kinds[i].key ?? 'all'}'),
                label: kinds[i].value,
                horizontalPadding: 11,
                selected: selected == kinds[i].key,
                onTap: () => onChanged(kinds[i].key),
              ),
            ],
          ],
        ),
      );
    }
    return LayoutBuilder(
      builder: (context, constraints) {
        const gap = 6.0;
        const padding = 9.0;
        final labelWidth = MediaQuery.textScalerOf(context).scale(13) * 2;
        final minimum = (labelWidth + padding * 2).clamp(
          HomeChip.minTapTarget,
          double.infinity,
        );
        final available = constraints.maxWidth;
        final capacity = ((available + gap) / (minimum + gap)).floor().clamp(
          1,
          kinds.length,
        );
        final rows = (kinds.length / capacity).ceil();
        final columns = (kinds.length / rows).ceil();
        final width = ((available - gap * (columns - 1)) / columns)
            .floorToDouble()
            .clamp(0.0, rows == 1 ? minimum + 12 : available);
        return Wrap(
          spacing: gap,
          runSpacing: gap,
          children: [
            for (final kind in kinds)
              SizedBox(
                width: width,
                child: HomeChip(
                  key: Key('library-shelf-kind-${kind.key ?? 'all'}'),
                  label: kind.value,
                  horizontalPadding: padding,
                  selected: selected == kind.key,
                  onTap: () => onChanged(kind.key),
                ),
              ),
          ],
        );
      },
    );
  }
}
