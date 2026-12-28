import 'package:flutter/material.dart';

import '../../models/reading_stats.dart';

typedef ReadingRankRowBuilder =
    Widget Function(BuildContext context, int rank, ReadingRankItem item);

/// Search and sort controls shared by every reading-statistics presentation.
class ReadingRankControls extends StatefulWidget {
  const ReadingRankControls({
    super.key,
    required this.query,
    required this.sort,
    required this.resultCount,
    required this.onQueryChanged,
    required this.onSortChanged,
    this.padding = const EdgeInsets.symmetric(vertical: 12),
  });

  final String query;
  final ReadingRankSort sort;
  final int resultCount;
  final ValueChanged<String> onQueryChanged;
  final ValueChanged<ReadingRankSort> onSortChanged;
  final EdgeInsetsGeometry padding;

  @override
  State<ReadingRankControls> createState() => _ReadingRankControlsState();
}

class _ReadingRankControlsState extends State<ReadingRankControls> {
  late final TextEditingController _controller;

  @override
  void initState() {
    super.initState();
    _controller = TextEditingController(text: widget.query);
  }

  @override
  void didUpdateWidget(ReadingRankControls oldWidget) {
    super.didUpdateWidget(oldWidget);
    if (oldWidget.query != widget.query && _controller.text != widget.query) {
      _controller.value = TextEditingValue(
        text: widget.query,
        selection: TextSelection.collapsed(offset: widget.query.length),
      );
    }
  }

  @override
  void dispose() {
    _controller.dispose();
    super.dispose();
  }

  @override
  Widget build(BuildContext context) {
    final theme = Theme.of(context);
    return Padding(
      padding: widget.padding,
      child: Column(
        crossAxisAlignment: CrossAxisAlignment.stretch,
        children: [
          TextField(
            key: const ValueKey('reading-rank-search'),
            controller: _controller,
            textInputAction: TextInputAction.search,
            onChanged: widget.onQueryChanged,
            decoration: InputDecoration(
              hintText: '搜索书名、作者或来源',
              prefixIcon: const Icon(Icons.search, size: 19),
              suffixIcon: widget.query.isEmpty
                  ? null
                  : IconButton(
                      key: const ValueKey('reading-rank-search-clear'),
                      tooltip: '清除搜索',
                      onPressed: () {
                        _controller.clear();
                        widget.onQueryChanged('');
                      },
                      icon: const Icon(Icons.close, size: 18),
                    ),
              isDense: true,
              contentPadding: const EdgeInsets.symmetric(
                horizontal: 12,
                vertical: 10,
              ),
              border: OutlineInputBorder(
                borderRadius: BorderRadius.circular(10),
              ),
            ),
          ),
          const SizedBox(height: 4),
          Wrap(
            alignment: WrapAlignment.spaceBetween,
            crossAxisAlignment: WrapCrossAlignment.center,
            spacing: 8,
            runSpacing: 2,
            children: [
              Row(
                mainAxisSize: MainAxisSize.min,
                children: [
                  Text(
                    '排序',
                    style: TextStyle(
                      fontSize: 12,
                      color: theme.colorScheme.onSurfaceVariant,
                    ),
                  ),
                  const SizedBox(width: 4),
                  DropdownButtonHideUnderline(
                    child: DropdownButton<ReadingRankSort>(
                      key: const ValueKey('reading-rank-sort'),
                      value: widget.sort,
                      isDense: true,
                      borderRadius: BorderRadius.circular(10),
                      items: [
                        for (final option in ReadingRankSort.values)
                          DropdownMenuItem(
                            key: ValueKey(
                              'reading-rank-sort-option-${option.value}',
                            ),
                            value: option,
                            child: Text(option.label),
                          ),
                      ],
                      onChanged: (value) {
                        if (value != null) widget.onSortChanged(value);
                      },
                    ),
                  ),
                ],
              ),
              Text(
                '匹配 ${widget.resultCount} 本',
                style: TextStyle(
                  fontSize: 12,
                  color: theme.colorScheme.onSurfaceVariant,
                ),
              ),
            ],
          ),
        ],
      ),
    );
  }
}

/// Stateful full-list browser. It applies the same projection as the inline
/// preview and reports changes back so both entry points retain one selection.
class ReadingRankBrowser extends StatefulWidget {
  const ReadingRankBrowser({
    super.key,
    required this.rank,
    required this.query,
    required this.sort,
    this.onQueryChanged,
    this.onSortChanged,
    required this.rowBuilder,
    this.showControls = true,
  });

  final List<ReadingRankItem> rank;
  final String query;
  final ReadingRankSort sort;
  final ValueChanged<String>? onQueryChanged;
  final ValueChanged<ReadingRankSort>? onSortChanged;
  final ReadingRankRowBuilder rowBuilder;
  final bool showControls;

  @override
  State<ReadingRankBrowser> createState() => _ReadingRankBrowserState();
}

class _ReadingRankBrowserState extends State<ReadingRankBrowser> {
  late String _query;
  late ReadingRankSort _sort;

  @override
  void initState() {
    super.initState();
    _query = widget.query;
    _sort = widget.sort;
  }

  @override
  void didUpdateWidget(ReadingRankBrowser oldWidget) {
    super.didUpdateWidget(oldWidget);
    if (oldWidget.query != widget.query) _query = widget.query;
    if (oldWidget.sort != widget.sort) _sort = widget.sort;
  }

  void _setQuery(String value) {
    setState(() => _query = value);
    widget.onQueryChanged?.call(value);
  }

  void _setSort(ReadingRankSort value) {
    setState(() => _sort = value);
    widget.onSortChanged?.call(value);
  }

  @override
  Widget build(BuildContext context) {
    final visible = filterAndSortReadingRank(
      widget.rank,
      query: _query,
      sort: _sort,
    );
    return Column(
      crossAxisAlignment: CrossAxisAlignment.stretch,
      children: [
        if (widget.showControls)
          ReadingRankControls(
            query: _query,
            sort: _sort,
            resultCount: visible.length,
            onQueryChanged: _setQuery,
            onSortChanged: _setSort,
            padding: const EdgeInsets.fromLTRB(16, 8, 16, 8),
          ),
        if (visible.isEmpty)
          Padding(
            key: const ValueKey('reading-rank-empty'),
            padding: const EdgeInsets.fromLTRB(16, 8, 16, 24),
            child: Text(
              widget.rank.isEmpty ? '暂无阅读记录' : '没有匹配的阅读记录',
              style: TextStyle(
                color: Theme.of(context).colorScheme.onSurfaceVariant,
              ),
            ),
          )
        else
          for (var index = 0; index < visible.length; index++)
            widget.rowBuilder(context, index + 1, visible[index]),
      ],
    );
  }
}
