import 'package:flutter/material.dart';

import '../../models/media_item.dart';
import '../../services/reading_progress.dart';
import '../home/home_design.dart';

/// One row of the 目录 preview.
///
/// Mockup: 9dp vertical padding, a 1px separator, 13dp text, `已读/已看/已听`
/// on muted rows before the saved chapter and `读到这里/看到这里/听到这里` on
/// the accent current row.
class DetailChapterRow extends StatelessWidget {
  final Chapter chapter;
  final bool current;

  /// A chapter the reader has already finished (before the current one).
  final bool read;
  final String kind;
  final bool divider;
  final bool cardStyle;
  final VoidCallback onTap;

  const DetailChapterRow({
    super.key,
    required this.chapter,
    required this.onTap,
    this.current = false,
    this.read = false,
    this.kind = 'book',
    this.divider = true,
    this.cardStyle = false,
  });

  @override
  Widget build(BuildContext context) {
    final palette = HomePalette.of(context);
    final label = current
        ? currentRowLabelFor(kind)
        : (read ? progressVerbFor(kind) : null);
    final lastAction = lastActionLabelFor(kind);
    if (cardStyle) {
      return Semantics(
        selected: current,
        button: true,
        label: '${chapter.title}${current ? '，$lastAction' : ''}',
        child: Material(
          color: Colors.transparent,
          child: InkWell(
            onTap: onTap,
            splashColor: palette.accentText.withValues(alpha: 0.08),
            child: ExcludeSemantics(
              child: Column(
                mainAxisSize: MainAxisSize.min,
                children: [
                  ConstrainedBox(
                    constraints: const BoxConstraints(minHeight: 48),
                    child: Padding(
                      padding: const EdgeInsets.symmetric(
                        horizontal: 16,
                        vertical: 12,
                      ),
                      child: Row(
                        children: [
                          if (current) ...[
                            Container(
                              width: 6,
                              height: 6,
                              decoration: BoxDecoration(
                                color: palette.accentText,
                                shape: BoxShape.circle,
                              ),
                            ),
                            const SizedBox(width: 8),
                          ],
                          Expanded(
                            child: Text(
                              chapter.title,
                              maxLines: 1,
                              overflow: TextOverflow.ellipsis,
                              style: TextStyle(
                                color: read ? palette.muted : palette.ink,
                                fontSize: 14,
                                fontWeight: current
                                    ? FontWeight.w600
                                    : FontWeight.w400,
                                height: 1.35,
                              ),
                            ),
                          ),
                          if (label != null) ...[
                            const SizedBox(width: 12),
                            if (current)
                              Container(
                                padding: const EdgeInsets.symmetric(
                                  horizontal: 8,
                                  vertical: 2,
                                ),
                                decoration: BoxDecoration(
                                  color: palette.eink
                                      ? palette.surface
                                      : palette.accentText.withValues(
                                          alpha: palette.dark ? 0.16 : 0.08,
                                        ),
                                  borderRadius: BorderRadius.circular(8),
                                  border: palette.eink
                                      ? Border.all(
                                          color: palette.ink,
                                          width: 0.6,
                                        )
                                      : null,
                                ),
                                child: Text(
                                  label,
                                  style: TextStyle(
                                    color: palette.accentText,
                                    fontSize: 11.5,
                                    fontWeight: FontWeight.w500,
                                    height: 1.35,
                                  ),
                                ),
                              )
                            else
                              Text(
                                label,
                                style: TextStyle(
                                  color: palette.muted,
                                  fontSize: 12,
                                  height: 1.35,
                                ),
                              ),
                          ],
                        ],
                      ),
                    ),
                  ),
                  if (divider)
                    Divider(
                      height: 1,
                      indent: 16,
                      endIndent: 16,
                      color: palette.line,
                    ),
                ],
              ),
            ),
          ),
        ),
      );
    }
    return Semantics(
      selected: current,
      child: HomePressable(
        semanticLabel: '${chapter.title}${current ? '，$lastAction' : ''}',
        onTap: onTap,
        borderRadius: BorderRadius.circular(4),
        child: ExcludeSemantics(
          child: Container(
            padding: const EdgeInsets.symmetric(vertical: 9),
            decoration: BoxDecoration(
              border: divider
                  ? Border(bottom: BorderSide(color: palette.line))
                  : null,
            ),
            child: Row(
              children: [
                Expanded(
                  child: Text(
                    chapter.title,
                    maxLines: 1,
                    overflow: TextOverflow.ellipsis,
                    style: TextStyle(
                      color: current ? palette.accentText : palette.ink,
                      fontSize: 13,
                      fontWeight: current ? FontWeight.w500 : FontWeight.w400,
                      height: 1.5,
                    ),
                  ),
                ),
                if (label != null) ...[
                  const SizedBox(width: 12),
                  Text(
                    label,
                    style: TextStyle(
                      color: current ? palette.accentText : palette.muted,
                      fontSize: 13,
                      fontWeight: current ? FontWeight.w500 : FontWeight.w400,
                      height: 1.5,
                    ),
                  ),
                ],
              ],
            ),
          ),
        ),
      ),
    );
  }
}
