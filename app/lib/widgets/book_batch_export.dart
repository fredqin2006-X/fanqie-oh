part of 'book_export_dialog.dart';

/// Resolve catalogues one at a time so the queue never retains whole books.
typedef BatchExportBook = ({
  String title,
  Future<bool> Function() hasCache,
  Future<BookExportCatalog> Function(BookExportRange range) loadCatalog,
});

/// Returns false if the user closed setup without starting the batch.
Future<bool> showBatchBookExportFlow(
  BuildContext context, {
  required List<BatchExportBook> books,
  bool preferCached = false,
  List<MediaExportItem> media = const [],
  CachedLibrary? library,
  BookExportFlowHooks? hooks,
}) async {
  final total = books.length + media.length;
  if (total == 0 || (_activeExportNavigator?.mounted ?? false)) return false;
  final navigator = Navigator.of(context, rootNavigator: true);
  _activeExportNavigator = navigator;
  try {
    await ExportDirectoryPreferences.instance.load();
    if (!context.mounted) return false;
    final palette = HomePalette.of(context);
    final config = await showModalBottomSheet<_BookExportConfig>(
      context: context,
      isScrollControlled: true,
      useSafeArea: true,
      backgroundColor: homeSheetColor(palette),
      clipBehavior: Clip.antiAlias,
      shape: homeSheetShape(palette, top: 24),
      builder: (_) => _BookExportConfigSheet(
        books: books,
        library: library,
        media: media,
        preferCached: preferCached,
        hooks: hooks,
      ),
    );
    if (config == null || !context.mounted) return false;
    await showDialog<void>(
      context: context,
      barrierDismissible: false,
      builder: (_) => _BatchExportDialog(
        books: books,
        media: media,
        library: library,
        config: config,
        hooks: hooks,
      ),
    );
    return true;
  } finally {
    if (identical(_activeExportNavigator, navigator)) {
      _activeExportNavigator = null;
    }
  }
}

class _BatchExportDialog extends StatefulWidget {
  const _BatchExportDialog({
    required this.books,
    required this.media,
    this.library,
    required this.config,
    this.hooks,
  });
  final List<BatchExportBook> books;
  final List<MediaExportItem> media;
  final CachedLibrary? library;
  final _BookExportConfig config;
  final BookExportFlowHooks? hooks;

  @override
  State<_BatchExportDialog> createState() => _BatchExportDialogState();
}

class _BatchExportDialogState extends State<_BatchExportDialog> {
  final _results =
      <({String title, bool saved, bool partial, String detail})>[];
  final _names = <String>{};
  final _stop = Completer<void>();
  BookExportRunner? _runner;
  bool _done = false;
  int _cancelledItems = 0;
  String _status = '正在读取缓存…';
  int get _total => widget.books.length + widget.media.length;
  bool get _singleMedia => _total == 1 && widget.media.isNotEmpty;
  String _title(int i) {
    if (i < widget.books.length) return widget.books[i].title;
    final media = widget.media[i - widget.books.length];
    final tone = media.cached?.toneId;
    return tone == null ? media.item.title : '${media.item.title} · 音色 $tone';
  }

  @override
  void initState() {
    super.initState();
    unawaited(_run());
  }

  String _reserveName(String name) {
    final dot = name.lastIndexOf('.');
    var candidate = name;
    for (var n = 2; !_names.add(candidate.toLowerCase()); n++) {
      candidate = '${name.substring(0, dot)} ($n)${name.substring(dot)}';
    }
    return candidate;
  }

  Future<void> _run() async {
    final config = widget.config;
    late final exporter = MediaExporter(
      widget.library ?? CachedLibrary(),
      config.directory,
      config.comicFormat,
    );
    for (var i = 0; i < _total; i++) {
      if (!mounted || _stop.isCompleted) break;
      final title = _title(i);
      try {
        final reason = config.skipped[i];
        if (reason != null) {
          _results.add((
            title: title,
            saved: false,
            partial: false,
            detail: reason,
          ));
          continue;
        }
        if (i >= widget.books.length) {
          _status = '正在读取缓存…';
          final result = await exporter.export(
            widget.media[i - widget.books.length],
            stopped: () => !mounted || _stop.isCompleted,
            progress: (text) {
              if (mounted && !_stop.isCompleted) setState(() => _status = text);
            },
          );
          if (!mounted || (_stop.isCompleted && !result.saved)) break;
          if (result.cancelled) _cancelledItems++;
          _results.add((
            title: title,
            saved: result.saved,
            partial:
                result.saved &&
                (result.failures.isNotEmpty || _stop.isCompleted),
            detail: result.detail,
          ));
          if (mounted) setState(() {});
          continue;
        }
        final book = widget.books[i];
        setState(() {});
        final catalog = await Future.any<BookExportCatalog?>([
          book.loadCatalog(config.range),
          _stop.future.then((_) => null),
        ]);
        if (!mounted || catalog == null || _stop.isCompleted) break;
        if (config.range.mode == BookExportRangeMode.all &&
            catalog.offlineFallback) {
          throw Exception('未能获取最新目录，请联网重试或选择已缓存');
        }
        final runner = BookExportRunner(
          txtSinkFactory: widget.hooks?.txtSinkFactory,
          epubSinkFactory: widget.hooks?.epubSinkFactory,
          coverLoader: widget.hooks?.coverLoader,
        );
        setState(() => _runner = runner);
        final result = await runner.run(
          catalog: catalog,
          format: config.format,
          range: config.range,
          directory: config.directory,
          txtOptions: config.txtOptions,
          reserveFileName: _reserveName,
        );
        if (!mounted || (result.cancelled && _stop.isCompleted)) break;
        if (result.cancelled) _cancelledItems++;
        final failed = result.failedChapters.length;
        _results.add((
          title: title,
          saved: result.succeeded,
          partial: result.succeeded && failed > 0,
          detail: result.succeeded
              ? '${result.target!.path}${failed > 0 ? '\n$failed 章导出失败' : ''}'
              : result.message,
        ));
      } catch (error) {
        _results.add((
          title: title,
          saved: false,
          partial: false,
          detail: formatExportFailureReason(error),
        ));
      } finally {
        _runner?.dispose();
        _runner = null;
      }
      if (mounted) setState(() {});
    }
    if (mounted) setState(() => _done = true);
  }

  void _cancel() {
    if (_stop.isCompleted) return;
    _stop.complete();
    _runner?.cancel();
    setState(() {});
  }

  @override
  void dispose() {
    if (!_stop.isCompleted) _stop.complete();
    _runner?.dispose();
    _runner = null;
    super.dispose();
  }

  @override
  Widget build(BuildContext context) {
    final total = _total;
    final unit = widget.media.isEmpty ? '本' : '项';
    final action = _singleMedia ? '导出' : '批量导出';
    final count = _results.length;
    final saved = _results.where((r) => r.saved && !r.partial).length;
    final partial = _results.where((r) => r.partial).length;
    final skipped = widget.config.skipped.keys.where((i) => i < count).length;
    final runner = _runner;
    return PopScope(
      canPop: _done,
      child: AlertDialog(
        title: Text(
          _done
              ? (_stop.isCompleted
                    ? '已停止导出'
                    : _cancelledItems == total
                    ? '已取消导出'
                    : '$action完成')
              : '$action · ${count + 1}/$total',
        ),
        content: SizedBox(
          width: 380,
          child: _done
              ? Column(
                  mainAxisSize: MainAxisSize.min,
                  children: [
                    Text(
                      '成功 $saved $unit${partial > 0 ? ' · 部分完成 $partial $unit' : ''} · 失败 ${count - saved - partial - _cancelledItems - skipped} $unit${skipped > 0 ? ' · 已跳过 $skipped $unit' : ''}${_cancelledItems > 0 ? ' · 已取消 $_cancelledItems $unit' : ''}${total > count ? ' · 未完成 ${total - count} $unit' : ''}',
                    ),
                    const SizedBox(height: 12),
                    Flexible(
                      child: ListView.builder(
                        shrinkWrap: true,
                        itemCount: count,
                        itemBuilder: (_, i) {
                          final row = _results[i];
                          return ListTile(
                            contentPadding: EdgeInsets.zero,
                            leading: Icon(
                              row.partial
                                  ? Icons.info_outline
                                  : row.saved
                                  ? Icons.check_circle_outline
                                  : Icons.error_outline,
                            ),
                            title: Text(row.title),
                            subtitle: SelectableText(row.detail),
                          );
                        },
                      ),
                    ),
                  ],
                )
              : Column(
                  mainAxisSize: MainAxisSize.min,
                  crossAxisAlignment: CrossAxisAlignment.start,
                  children: [
                    Text(
                      _title(count),
                      maxLines: 2,
                      overflow: TextOverflow.ellipsis,
                    ),
                    const SizedBox(height: 12),
                    if (runner == null)
                      Text(count < widget.books.length ? '正在读取目录…' : _status)
                    else
                      ValueListenableBuilder<BookExportProgress>(
                        valueListenable: runner,
                        builder: (_, progress, _) => Column(
                          crossAxisAlignment: CrossAxisAlignment.start,
                          children: [
                            LinearProgressIndicator(
                              value: progress.total == 0
                                  ? null
                                  : progress.fraction,
                            ),
                            const SizedBox(height: 8),
                            Text(
                              progress.writing
                                  ? '正在保存文件…'
                                  : progress.building
                                  ? '正在打包 EPUB…'
                                  : progress.total > 0
                                  ? '已处理 ${progress.completed} / ${progress.total} 章'
                                  : '正在准备导出…',
                            ),
                          ],
                        ),
                      ),
                  ],
                ),
        ),
        actions: [
          if (_done)
            TextButton(
              onPressed: () => Navigator.pop(context),
              child: const Text('完成'),
            )
          else
            TextButton(
              onPressed: _stop.isCompleted ? null : _cancel,
              child: Text(_stop.isCompleted ? '正在停止…' : '取消$action'),
            ),
        ],
      ),
    );
  }
}
