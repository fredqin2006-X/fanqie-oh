import 'package:flutter/cupertino.dart';
import 'package:flutter_lucide/flutter_lucide.dart';
import 'package:flutter/material.dart';

import '../app_ui/app_ui_scope.dart';
import '../copyable_text.dart';
import '../home/home_design.dart';
import '../home/home_shelf.dart';
import '../wenku/wenku_ui.dart';
import 'detail_states.dart';

/// `简介` block: the section heading, the clamped summary and an inline
/// expand/collapse control.
///
/// The heading is a plain `简介` on every kind: the old `书籍简介` read as
/// nonsense on audio and manga. 档案 keeps the `01 / SYNOPSIS` archive heading;
/// 经典 uses the old 15sp text header, so the classic phone detail page and the
/// Windows desktop column follow the selected style.
class DetailDescription extends StatefulWidget {
  final String text;
  final bool desktop;
  final String title;
  final bool showHeader;
  final bool card;

  /// Controlled expansion when non-null: the detail page owns the value so a
  /// layout swap (经典 ⇄ 档案) cannot fold the synopsis back to three lines.
  final bool? expanded;
  final ValueChanged<bool>? onExpandedChanged;

  const DetailDescription({
    super.key,
    required this.text,
    this.desktop = false,
    this.title = '简介',
    this.showHeader = true,
    this.card = false,
    this.expanded,
    this.onExpandedChanged,
  });

  @override
  State<DetailDescription> createState() => _DetailDescriptionState();
}

class _DetailDescriptionState extends State<DetailDescription> {
  bool _expanded = false;

  bool get _isExpanded => widget.expanded ?? _expanded;

  @override
  void didUpdateWidget(DetailDescription oldWidget) {
    super.didUpdateWidget(oldWidget);
    // Uncontrolled callers keep the original reset-on-new-text behaviour.
    if (widget.expanded == null && oldWidget.text != widget.text) {
      _expanded = false;
    }
  }

  void _toggle() {
    final next = !_isExpanded;
    if (widget.expanded == null) setState(() => _expanded = next);
    widget.onExpandedChanged?.call(next);
  }

  @override
  Widget build(BuildContext context) {
    final classic = AppUiScope.isClassic(context);
    final palette = HomePalette.of(context);
    final scheme = Theme.of(context).colorScheme;
    final bodyColor = classic ? palette.ink : scheme.onSurface;
    final style = TextStyle(
      color: bodyColor,
      fontSize: widget.desktop
          ? 15
          : widget.card
          ? 13.5
          : 13,
      height: widget.desktop
          ? 1.65
          : widget.card
          ? 1.65
          : 1.5,
    );
    final defaultTextStyle = DefaultTextStyle.of(context);
    final effectiveStyle = MediaQuery.boldTextOf(context)
        ? defaultTextStyle.style
              .merge(style)
              .merge(const TextStyle(fontWeight: FontWeight.bold))
        : defaultTextStyle.style.merge(style);
    // 经典窄屏手机才加 48dp 触摸目标;桌面/档案/经典平板保持原样。
    final classicPhone =
        classic && !widget.desktop && MediaQuery.sizeOf(context).width < 600;
    final toggle = JellyTapSurface(
      key: const Key('detail_description_toggle'),
      onTap: _toggle,
      child: Padding(
        padding: EdgeInsets.symmetric(vertical: widget.card ? 6 : 8),
        child: Row(
          mainAxisSize: MainAxisSize.min,
          children: [
            AppText(
              _isExpanded ? '收起' : '展开全部',
              style: TextStyle(
                color: classic ? palette.muted : scheme.onSurfaceVariant,
                fontSize: widget.card ? 12.5 : 13,
                height: 1.4,
              ),
            ),
            const SizedBox(width: 4),
            AnimatedRotation(
              turns: _isExpanded ? .5 : 0,
              duration: MediaQuery.disableAnimationsOf(context)
                  ? Duration.zero
                  : WenkuMotion.enter,
              curve: WenkuMotion.ease,
              child: widget.card
                  ? Icon(
                      LucideIcons.chevron_down,
                      size: 14,
                      color: palette.muted,
                    )
                  : const ArchiveIcon(CupertinoIcons.chevron_down, size: 12),
            ),
          ],
        ),
      ),
    );
    final horizontal = widget.card ? 0.0 : homeGutter;
    return Column(
      crossAxisAlignment: CrossAxisAlignment.start,
      children: [
        if (widget.showHeader)
          if (widget.card)
            Padding(
              padding: const EdgeInsets.only(bottom: 8),
              child: Text(
                widget.title,
                style: TextStyle(
                  fontSize: 15,
                  height: 1.3,
                  fontWeight: FontWeight.w600,
                  color: palette.ink,
                ),
              ),
            )
          else if (classic)
            DetailSectionHeader(title: widget.title)
          else
            Padding(
              padding: const EdgeInsets.symmetric(horizontal: homeGutter),
              child: sectionHeader(context, widget.title, ''),
            ),
        Padding(
          padding: EdgeInsets.symmetric(horizontal: horizontal),
          child: widget.text.isEmpty
              ? Text(
                  '暂无简介',
                  style: style.copyWith(
                    color: classic ? palette.muted : scheme.onSurfaceVariant,
                  ),
                )
              : LayoutBuilder(
                  builder: (context, constraints) {
                    final measure = TextPainter(
                      text: TextSpan(text: widget.text, style: effectiveStyle),
                      textDirection: Directionality.of(context),
                      textScaler: MediaQuery.textScalerOf(context),
                      maxLines: 3,
                    )..layout(maxWidth: constraints.maxWidth);
                    final canExpand = measure.didExceedMaxLines;
                    measure.dispose();
                    return Column(
                      crossAxisAlignment: CrossAxisAlignment.start,
                      children: [
                        // #477：长按简介复制全文（折叠态复制的是完整简介，不是截断的三行；
                        // 取舍见 CopyableText）。AnimatedSize 与省略号都不受影响。
                        AnimatedSize(
                          duration: MediaQuery.disableAnimationsOf(context)
                              ? Duration.zero
                              : WenkuMotion.enter,
                          curve: WenkuMotion.ease,
                          alignment: Alignment.topCenter,
                          child: CopyableText(
                            widget.text,
                            textKey: const Key('detail_description_text'),
                            maxLines: _isExpanded ? null : 3,
                            overflow: _isExpanded
                                ? TextOverflow.visible
                                : TextOverflow.ellipsis,
                            style: style,
                          ),
                        ),
                        if (canExpand)
                          classicPhone
                              ? ConstrainedBox(
                                  constraints: const BoxConstraints(
                                    minHeight: 48,
                                  ),
                                  child: toggle,
                                )
                              : toggle,
                      ],
                    );
                  },
                ),
        ),
      ],
    );
  }
}
