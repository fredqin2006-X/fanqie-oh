import 'package:flutter/material.dart';
import 'package:flutter_lucide/flutter_lucide.dart';

import '../home/home_design.dart';
import 'shelf_design.dart';

/// Collapsible in-shelf search bar. Renders zero height when closed so existing
/// shelf header geometry is completely untouched until invoked.
class ShelfSearchBar extends StatelessWidget {
  const ShelfSearchBar({
    super.key,
    required this.visible,
    required this.controller,
    required this.focusNode,
    required this.onChanged,
    required this.onClear,
    required this.onClose,
  });

  final bool visible;
  final TextEditingController controller;
  final FocusNode focusNode;
  final ValueChanged<String> onChanged;
  final VoidCallback onClear;
  final VoidCallback onClose;

  @override
  Widget build(BuildContext context) {
    if (!visible) return const SizedBox.shrink();
    final palette = HomePalette.of(context);
    return Padding(
      key: const Key('shelf-search-bar'),
      padding: const EdgeInsets.only(top: 6),
      child: Container(
        decoration: BoxDecoration(
          color: palette.soft,
          borderRadius: BorderRadius.circular(ShelfTokens.radiusButton),
          border: Border.all(color: palette.line, width: 0.8),
        ),
        padding: const EdgeInsets.symmetric(horizontal: 10),
        child: Row(
          children: [
            Icon(Icons.manage_search, size: 17, color: palette.muted),
            const SizedBox(width: 8),
            Expanded(
              child: TextField(
                key: const Key('shelf-search-input'),
                controller: controller,
                focusNode: focusNode,
                textInputAction: TextInputAction.search,
                onChanged: onChanged,
                style: TextStyle(fontSize: 13.5, color: palette.ink),
                decoration: InputDecoration(
                  isDense: true,
                  border: InputBorder.none,
                  contentPadding: const EdgeInsets.symmetric(vertical: 9),
                  hintText: '搜书名、作者、分组、标签或备注',
                  hintStyle: TextStyle(fontSize: 13, color: palette.muted),
                ),
              ),
            ),
            if (controller.text.isNotEmpty)
              IconButton(
                key: const Key('shelf-search-clear'),
                tooltip: '清空搜索',
                visualDensity: VisualDensity.compact,
                constraints: const BoxConstraints(minWidth: 32, minHeight: 32),
                padding: EdgeInsets.zero,
                onPressed: onClear,
                icon: Icon(LucideIcons.x, size: 15, color: palette.muted),
              ),
            TextButton(
              key: const Key('shelf-search-close'),
              onPressed: onClose,
              style: TextButton.styleFrom(
                foregroundColor: palette.muted,
                minimumSize: const Size(36, 32),
                padding: const EdgeInsets.symmetric(horizontal: 6),
                tapTargetSize: MaterialTapTargetSize.shrinkWrap,
              ),
              child: const Text('收起', style: TextStyle(fontSize: 12.5)),
            ),
          ],
        ),
      ),
    );
  }
}
