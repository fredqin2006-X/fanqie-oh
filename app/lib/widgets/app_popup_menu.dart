import 'dart:math' as math;
import 'dart:ui' show SemanticsRole;

import 'package:flutter/material.dart';

import '../services/app_theme.dart';
import '../services/theme_package.dart';

/// Route-backed menus keep the existing PopupMenuItem actions, back navigation
/// and keyboard focus. Placement uses the measured panel, including wrapped text.
class AppPopupMenuButton<T> extends StatefulWidget {
  const AppPopupMenuButton({
    super.key,
    required this.itemBuilder,
    required this.onSelected,
    this.onOpenChanged,
    this.tooltip,
    this.icon,
    this.child,
    this.iconColor,
    this.padding = const EdgeInsets.all(8),
    this.style,
    this.enabled = true,
    this.color,
    this.shape,
    this.width,
    this.eink = false,
  }) : assert(icon == null || child == null);

  final PopupMenuItemBuilder<T> itemBuilder;
  final ValueChanged<T> onSelected;
  final ValueChanged<bool>? onOpenChanged;
  final String? tooltip;
  final Widget? icon;
  final Widget? child;
  final Color? iconColor;
  final EdgeInsetsGeometry padding;
  final ButtonStyle? style;
  final bool enabled;
  final Color? color;
  final ShapeBorder? shape;
  final double? width;
  final bool eink;

  @override
  State<AppPopupMenuButton<T>> createState() => _AppPopupMenuButtonState<T>();
}

class _AppPopupMenuButtonState<T> extends State<AppPopupMenuButton<T>> {
  bool _open = false;

  Future<void> _show() async {
    if (_open) return;
    final items = widget.itemBuilder(context);
    if (items.isEmpty) return;
    setState(() => _open = true);
    final onOpenChanged = widget.onOpenChanged;
    try {
      onOpenChanged?.call(true);
      final value = await showAppMenu<T>(
        context: context,
        items: items,
        color: widget.color,
        shape: widget.shape,
        width: widget.width,
        eink: widget.eink,
      );
      if (mounted && value != null) widget.onSelected(value);
    } finally {
      if (mounted) setState(() => _open = false);
      onOpenChanged?.call(false);
    }
  }

  @override
  Widget build(BuildContext context) {
    final tooltip =
        widget.tooltip ?? MaterialLocalizations.of(context).showMenuTooltip;
    final onTap = widget.enabled ? _show : null;
    return Semantics(
      expanded: _open,
      button: true,
      enabled: widget.enabled,
      child: widget.child == null
          ? IconButton(
              tooltip: tooltip,
              padding: widget.padding,
              style: widget.style,
              color: widget.iconColor,
              onPressed: onTap,
              icon: widget.icon ?? Icon(Icons.adaptive.more),
            )
          : Tooltip(
              message: tooltip,
              child: InkWell(onTap: onTap, child: widget.child),
            ),
    );
  }
}

Future<T?> showAppMenu<T>({
  required BuildContext context,
  required List<PopupMenuEntry<T>> items,
  Color? color,
  ShapeBorder? shape,
  double? width,
  bool eink = false,
}) {
  final navigator = Navigator.of(context);
  final button = context.findRenderObject()! as RenderBox;
  final overlay = navigator.overlay!.context.findRenderObject()! as RenderBox;
  final themes = InheritedTheme.capture(from: context, to: navigator.context);
  final theme = Theme.of(context);
  final popup = PopupMenuTheme.of(context);
  final labels = MaterialLocalizations.of(context);
  final monochrome = eink || einkModeNotifier.value;
  final instant = monochrome || MediaQuery.disableAnimationsOf(context);
  Rect buttonBounds() => MatrixUtils.transformRect(
    button.getTransformTo(overlay),
    Offset.zero & button.size,
  );
  var anchor = buttonBounds();
  return navigator.push(
    _AppMenuRoute<T>(
      barrierLabel: labels.menuDismissLabel,
      transitionDuration: instant
          ? Duration.zero
          : const Duration(milliseconds: 140),
      builder: (context) {
        final media = MediaQuery.of(context);
        final panel = themes.wrap(
          Material(
            type: MaterialType.card,
            color: color ?? popup.color ?? theme.colorScheme.surface,
            surfaceTintColor: Colors.transparent,
            shape:
                shape ??
                popup.shape ??
                RoundedRectangleBorder(borderRadius: BorderRadius.circular(16)),
            clipBehavior: Clip.antiAlias,
            elevation: monochrome ? 0 : 6,
            shadowColor: Colors.black.withValues(
              alpha: theme.brightness == Brightness.dark ? .5 : .22,
            ),
            child: Semantics(
              role: SemanticsRole.menu,
              namesRoute: true,
              label: labels.popupMenuLabel,
              explicitChildNodes: true,
              child: ConstrainedBox(
                constraints: width == null
                    ? const BoxConstraints(minWidth: 160, maxWidth: 300)
                    : BoxConstraints.tightFor(width: width),
                child: IntrinsicWidth(
                  child: SingleChildScrollView(
                    padding: const EdgeInsets.symmetric(vertical: 4),
                    child: ListBody(children: items),
                  ),
                ),
              ),
            ),
          ),
        );
        return LayoutBuilder(
          builder: (context, constraints) {
            // A trigger may have disappeared while its route is closing.
            if (button.attached && button.hasSize && overlay.attached) {
              anchor = buttonBounds();
            }
            final area = _menuArea(
              media,
              overlay,
              constraints.biggest,
              anchor.center,
            );
            return CustomSingleChildLayout(
              delegate: _MenuPlacement(anchor, area),
              child: panel,
            );
          },
        );
      },
    ),
  );
}

// Keep display features, the trigger and the menu in overlay coordinates.
// The closest visible pane also handles a trigger straddling a hinge.
Rect _menuArea(
  MediaQueryData media,
  RenderBox overlay,
  Size size,
  Offset anchor,
) {
  final bounds = Offset.zero & size;
  final safe = (media.padding + media.viewInsets).deflateRect(bounds);
  final features = DisplayFeatureSubScreen.avoidBounds(media)
      .map(
        (rect) => Rect.fromPoints(
          overlay.globalToLocal(rect.topLeft),
          overlay.globalToLocal(rect.bottomRight),
        ),
      )
      .where(bounds.overlaps);
  var pane = bounds;
  var distance = double.infinity;
  for (final screen in DisplayFeatureSubScreen.subScreensInBounds(
    bounds,
    features,
  )) {
    final nearest = Offset(
      anchor.dx.clamp(screen.left, screen.right),
      anchor.dy.clamp(screen.top, screen.bottom),
    );
    final d = (nearest - anchor).distanceSquared;
    if (d < distance) {
      pane = screen;
      distance = d;
    }
  }
  return safe.intersect(pane).deflate(8);
}

// A dialog route adds its own sub-screen padding before laying out the menu.
// Use the full overlay for placement and keep keyboard focus inside the menu.
class _AppMenuRoute<T> extends PopupRoute<T> {
  _AppMenuRoute({
    required this.builder,
    required this.barrierLabel,
    required this.transitionDuration,
  }) : super(
         traversalEdgeBehavior: TraversalEdgeBehavior.closedLoop,
         directionalTraversalEdgeBehavior: TraversalEdgeBehavior.closedLoop,
       );

  final WidgetBuilder builder;
  @override
  final String barrierLabel;
  @override
  final Duration transitionDuration;
  @override
  bool get barrierDismissible => true;
  @override
  Color get barrierColor => Colors.transparent;

  @override
  Widget buildPage(
    BuildContext context,
    Animation<double> animation,
    Animation<double> secondaryAnimation,
  ) => Semantics(
    scopesRoute: true,
    explicitChildNodes: true,
    child: builder(context),
  );

  @override
  Widget buildTransitions(
    BuildContext context,
    Animation<double> animation,
    Animation<double> secondaryAnimation,
    Widget child,
  ) => FadeTransition(opacity: animation, child: child);
}

class _MenuPlacement extends SingleChildLayoutDelegate {
  const _MenuPlacement(this.anchor, this.area);

  final Rect anchor;
  final Rect area;

  double get _below => anchor.bottom + 4;
  double get _above => anchor.top - 4;

  @override
  BoxConstraints getConstraintsForChild(BoxConstraints constraints) {
    final room = math.max(area.bottom - _below, _above - area.top);
    return BoxConstraints(
      maxWidth: math.max(0, area.width),
      maxHeight: math.max(0, math.min(area.height, room)),
    );
  }

  @override
  Offset getPositionForChild(Size size, Size childSize) {
    final x = anchor.center.dx > area.center.dx
        ? anchor.right - childSize.width
        : anchor.left;
    // Compare with the exact constraint to avoid a rounding error at fractional DPR.
    final y = childSize.height <= area.bottom - _below
        ? _below
        : _above - childSize.height;
    return Offset(
      x.clamp(area.left, math.max(area.left, area.right - childSize.width)),
      y.clamp(area.top, math.max(area.top, area.bottom - childSize.height)),
    );
  }

  @override
  bool shouldRelayout(_MenuPlacement oldDelegate) =>
      anchor != oldDelegate.anchor || area != oldDelegate.area;
}

/// Preserve the accent when possible, including on custom menu surfaces.
Color menuForeground(
  Color preferred,
  Color surface,
  Color ink, {
  double minimum = 4.5,
}) {
  if (ThemeColors.contrast(preferred, surface) >= minimum) return preferred;
  if (ThemeColors.contrast(ink, surface) >= minimum) return ink;
  return ThemeColors.contrast(Colors.white, surface) >= minimum
      ? Colors.white
      : Colors.black;
}

/// Selected items can be disabled because the choice is already active.
class AppMenuLabel extends StatelessWidget {
  const AppMenuLabel(
    this.icon,
    this.label, {
    super.key,
    this.selected,
    this.destructive = false,
  });

  final IconData icon;
  final String label;
  final bool? selected;
  final bool destructive;

  @override
  Widget build(BuildContext context) {
    final colors = Theme.of(context).colorScheme;
    final color = selected == true || destructive
        ? menuForeground(
            selected == true ? colors.primary : colors.error,
            context.findAncestorWidgetOfExactType<Material>()?.color ??
                colors.surface,
            colors.onSurface,
          )
        : null;
    final item = Semantics(
      selected: selected,
      child: Padding(
        padding: const EdgeInsets.symmetric(vertical: 8),
        child: Row(
          children: [
            Icon(icon, size: 18, color: color),
            const SizedBox(width: 10),
            Expanded(
              child: Text(
                label,
                style: TextStyle(
                  fontSize: 14,
                  fontWeight: FontWeight.w500,
                  color: color,
                ),
              ),
            ),
            if (selected == true) ...[
              const SizedBox(width: 8),
              Icon(Icons.check, size: 18, color: color),
            ],
          ],
        ),
      ),
    );
    // Keep the current choice and its check readable even when the menu
    // disables re-selecting it. Other disabled actions retain their dimming.
    return selected == true
        ? IconTheme.merge(data: const IconThemeData(opacity: 1), child: item)
        : item;
  }
}
