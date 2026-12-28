import 'package:flutter/material.dart';

import '../models/category_front.dart';
import '../services/api_client.dart';
import '../services/plugin_manager.dart';
import 'search_page.dart';

const _genres = ['全部', '都市', '逆袭', '古装', '悬疑', '甜宠'];

class DramaDiscoverPage extends StatefulWidget {
  const DramaDiscoverPage({super.key, this.loader});

  final Future<CategoryFront> Function()? loader;

  @override
  State<DramaDiscoverPage> createState() => _DramaDiscoverPageState();
}

class _DramaDiscoverPageState extends State<DramaDiscoverPage> {
  String _genre = _genres.first;
  late Future<CategoryFront> _data = _load();

  Future<CategoryFront> _load() =>
      widget.loader?.call() ?? ApiClient.instance.categoryFront(tab: 6);

  @override
  Widget build(BuildContext context) => Scaffold(
    appBar: AppBar(title: const Text('短剧题材发现')),
    body: Column(
      children: [
        SingleChildScrollView(
          scrollDirection: Axis.horizontal,
          padding: const EdgeInsets.all(12),
          child: Row(
            spacing: 8,
            children: [
              for (final genre in _genres)
                ChoiceChip(
                  label: Text(genre),
                  selected: _genre == genre,
                  onSelected: (_) => setState(() => _genre = genre),
                ),
            ],
          ),
        ),
        Expanded(
          child: FutureBuilder<CategoryFront>(
            future: _data,
            builder: (context, snapshot) {
              if (snapshot.connectionState != ConnectionState.done) {
                return const Center(child: CircularProgressIndicator());
              }
              final front = snapshot.data;
              if (front == null || front.isEmpty) {
                return Center(
                  child: TextButton(
                    onPressed: () {
                      final retry = _load();
                      setState(() {
                        _data = retry;
                      });
                    },
                    child: const Text('题材加载失败，点击重试'),
                  ),
                );
              }
              final dimensions = {
                for (final dim in front.dims) dim.value: dim.name,
              };
              final tiles = front.tiles
                  .where(
                    (tile) =>
                        _genre == '全部' ||
                        tile.name.contains(_genre) ||
                        (dimensions[tile.dim]?.contains(_genre) ?? false),
                  )
                  .take(20)
                  .toList();
              if (tiles.isEmpty) return const Center(child: Text('暂无匹配题材'));
              return ListView.builder(
                itemCount: tiles.length,
                itemBuilder: (context, index) {
                  final tile = tiles[index];
                  return ListTile(
                    title: Text(tile.name),
                    subtitle: Text(dimensions[tile.dim] ?? '短剧'),
                    trailing: tile.hot ? const Chip(label: Text('热门')) : null,
                    onTap: () => Navigator.push<void>(
                      context,
                      SearchRoute.open<void>(
                        context,
                        builder: (_) => SearchPage(
                          initialTag: tile.name,
                          initialCategory: SearchCategory.video,
                        ),
                      ),
                    ),
                  );
                },
              );
            },
          ),
        ),
      ],
    ),
  );
}

/// 通用插件发现页：由已启用的书源插件 `discover` 接口提供题材数据，客户端统一渲染。
class PluginDiscoverPage extends StatefulWidget {
  const PluginDiscoverPage({super.key, required this.plugin});

  final InstalledPlugin plugin;

  @override
  State<PluginDiscoverPage> createState() => _PluginDiscoverPageState();
}

class _PluginDiscoverPageState extends State<PluginDiscoverPage> {
  String _selectedGenre = '全部';
  PluginDiscoverResult? _result;
  String? _error;
  bool _loading = true;

  @override
  void initState() {
    super.initState();
    _load();
  }

  Future<void> _load() async {
    setState(() {
      _loading = true;
      _error = null;
    });
    try {
      final res = await PluginManager.instance.discover(
        widget.plugin,
        genre: _selectedGenre,
        limit: 20,
      );
      if (!mounted) return;
      setState(() {
        _result = res;
        _loading = false;
      });
    } catch (e) {
      if (!mounted) return;
      setState(() {
        _error = e.toString();
        _loading = false;
      });
    }
  }

  @override
  Widget build(BuildContext context) {
    return Scaffold(
      appBar: AppBar(title: Text('${widget.plugin.name} · 题材发现')),
      body: Column(
        children: [
          Container(
            width: double.infinity,
            padding: const EdgeInsets.symmetric(horizontal: 12, vertical: 8),
            color: Theme.of(context).colorScheme.surfaceContainerHighest,
            child: Text(
              _result == null
                  ? '数据源：WASM 插件 ${widget.plugin.id} v${widget.plugin.version}'
                  : '数据源：${widget.plugin.name}（WASM 沙箱） · ${_result!.items.length} 条 · ${_result!.elapsedMs.toStringAsFixed(1)} ms · fuel ${_result!.fuel}',
              style: Theme.of(context).textTheme.bodySmall,
            ),
          ),
          SizedBox(
            height: 48,
            child: ListView.separated(
              padding: const EdgeInsets.symmetric(horizontal: 12, vertical: 6),
              scrollDirection: Axis.horizontal,
              itemCount: _genres.length,
              separatorBuilder: (_, _) => const SizedBox(width: 8),
              itemBuilder: (ctx, i) {
                final g = _genres[i];
                return ChoiceChip(
                  label: Text(g),
                  selected: g == _selectedGenre,
                  onSelected: (_) {
                    if (_selectedGenre != g) {
                      setState(() => _selectedGenre = g);
                      _load();
                    }
                  },
                );
              },
            ),
          ),
          Expanded(
            child: _loading
                ? const Center(child: CircularProgressIndicator())
                : _error != null
                ? Center(child: Text('加载失败：$_error'))
                : ListView.separated(
                    padding: const EdgeInsets.all(12),
                    itemCount: _result?.items.length ?? 0,
                    separatorBuilder: (_, _) => const SizedBox(height: 8),
                    itemBuilder: (ctx, i) {
                      final item = _result!.items[i];
                      return Card(
                        child: ListTile(
                          title: Text(item.title),
                          subtitle: Text(
                            '${item.category} · ${item.author} · ${item.latestChapter}\n${item.intro}',
                            maxLines: 2,
                            overflow: TextOverflow.ellipsis,
                          ),
                          isThreeLine: true,
                          trailing: Chip(
                            label: Text(
                              item.status == 'completed' ? '完结' : '连载',
                              style: const TextStyle(fontSize: 11),
                            ),
                            visualDensity: VisualDensity.compact,
                          ),
                        ),
                      );
                    },
                  ),
          ),
        ],
      ),
    );
  }
}
