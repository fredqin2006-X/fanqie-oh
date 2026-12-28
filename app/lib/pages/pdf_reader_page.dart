import 'dart:async';
import 'dart:ui' as ui;
import 'dart:typed_data';

import 'package:flutter/material.dart';

import '../services/library_store.dart';
import '../services/local_pdf_document.dart';
import '../services/reader_history.dart';
import '../services/renderer_capabilities.dart';

/// Dedicated local PDF viewer preserving physical page identity and progress.
///
/// Renders rasterized native pages without fabricating text selection or
/// full-text search; unsupported text interactions are explained explicitly.
class PdfReaderPage extends StatefulWidget {
  const PdfReaderPage({
    super.key,
    required this.bookId,
    required this.title,
    required this.filePath,
    required this.initialPageCount,
    this.startPage = 0,
    this.readerStore,
    this.renderer,
  });

  final String bookId;
  final String title;
  final String filePath;
  final int initialPageCount;
  final int startPage;
  final ReaderStore? readerStore;
  final LocalPdfRenderer? renderer;

  @override
  State<PdfReaderPage> createState() => _PdfReaderPageState();
}

class _PdfReaderPageState extends State<PdfReaderPage> {
  late final LocalPdfRenderer _renderer =
      widget.renderer ?? const MethodChannelLocalPdfRenderer();
  late final ReaderHistory _history = ReaderHistory(
    widget.readerStore ?? LibraryStore.instance,
  );
  final TransformationController _transform = TransformationController();
  final Map<int, _PdfSurface> _pageCache = {};
  int get _cacheBudget => (lowRamDevice.value ? 24 : 48) * 1024 * 1024;
  int? _preview;
  int? _visiblePage;
  Future<void>? _worker;
  Timer? _prefetch;
  bool _inspected = false;

  late int _pageCount = widget.initialPageCount.clamp(1, 20000);
  late int _currentPage = widget.startPage.clamp(0, _pageCount - 1);
  bool _loading = true;
  bool _chromeVisible = true;
  String? _error;
  int _renderGeneration = 0;

  @override
  void initState() {
    super.initState();
    unawaited(_openAndRender(_currentPage));
  }

  @override
  void dispose() {
    ++_renderGeneration;
    _prefetch?.cancel();
    for (final surface in _pageCache.values) {
      surface.dispose();
    }
    final renderer = _renderer;
    if (renderer is MethodChannelLocalPdfRenderer) {
      unawaited(renderer.close(widget.filePath));
    }
    _transform.dispose();
    super.dispose();
  }

  int _targetWidthFor(BuildContext context) {
    final px =
        MediaQuery.sizeOf(context).width *
        MediaQuery.devicePixelRatioOf(context);
    return px.round().clamp(600, 1800);
  }

  Future<void> _openAndRender(int pageIndex) async {
    final generation = ++_renderGeneration;
    setState(() {
      _loading = true;
      _error = null;
    });
    try {
      final realCount = await _renderer.pageCount(widget.filePath);
      if (!mounted || generation != _renderGeneration) return;
      _pageCount = realCount.clamp(1, 20000);
      _inspected = true;
      await _goToPage(pageIndex);
    } catch (error) {
      _fail(generation, error);
    }
  }

  void _fail(int generation, Object error) {
    if (!mounted || generation != _renderGeneration) return;
    setState(() {
      _loading = false;
      _error = error is LocalPdfException ? error.message : 'PDF 渲染失败：$error';
    });
  }

  Future<void> _goToPage(int target) async {
    final page = target.clamp(0, _pageCount - 1);
    _prefetch?.cancel();
    final generation = ++_renderGeneration;
    _transform.value = Matrix4.identity();
    setState(() {
      _preview = null;
      _currentPage = page;
      _loading = !_pageCache.containsKey(page);
      _error = null;
    });
    try {
      if (_loading) await _ensurePage(page, generation);
      if (!mounted || generation != _renderGeneration) return;
      final previous = _visiblePage;
      setState(() {
        _visiblePage = page;
        _loading = false;
      });
      final neighbor = page + (previous != null && previous > page ? -1 : 1);
      if (neighbor >= 0 &&
          neighbor < _pageCount &&
          !_pageCache.containsKey(neighbor) &&
          (_pageCache[page]?.cost ?? 0) <= _cacheBudget ~/ 2) {
        _prefetch = Timer(const Duration(milliseconds: 180), () async {
          if (!mounted || generation != _renderGeneration || _preview != null) {
            return;
          }
          try {
            await _ensurePage(neighbor, generation);
          } catch (_) {
            // A speculative failure must never replace a readable page.
          }
        });
      }
      await _persistPage(page, _pageCount);
    } catch (error) {
      _fail(generation, error);
    }
  }

  // Only one bitmap may be in flight. After it completes only the latest
  // selection may enter the native queue, even if it was a cache hit.
  Future<void> _ensurePage(int page, int generation) async {
    while (_worker != null) {
      await _worker;
      if (!mounted || generation != _renderGeneration) return;
    }
    if (_pageCache.containsKey(page)) return;
    final done = Completer<void>();
    _worker = done.future;
    try {
      final rendered = await _renderer.renderPage(
        widget.filePath,
        pageIndex: page,
        targetWidth: _targetWidthFor(context),
      );
      if (!mounted || generation != _renderGeneration) return;
      final surface = await _PdfSurface.create(rendered);
      if (!mounted || generation != _renderGeneration) {
        surface.dispose();
        return;
      }
      _pageCache[page] = surface;
      // Native pages have their own decoded cache, outside Flutter ImageCache.
      // Keep the visible page and its nearest neighbors under a byte budget.
      while (_pageCache.length > 1 &&
          (_pageCache.length > 5 ||
              _pageCache.values.fold<int>(0, (sum, item) => sum + item.cost) >
                  _cacheBudget)) {
        final farthest = _pageCache.keys
            .where((key) => key != _currentPage)
            .reduce(
              (a, b) =>
                  (a - _currentPage).abs() >= (b - _currentPage).abs() ? a : b,
            );
        _pageCache.remove(farthest)!.dispose();
      }
    } finally {
      _worker = null;
      done.complete();
    }
  }

  Future<void> _persistPage(int pageIndex, int totalPages) async {
    try {
      await _history.save({
        'id': widget.bookId,
        'bookId': widget.bookId,
        'kind': 'book',
        'title': widget.title,
        'chapterId': '${widget.bookId}:page:$pageIndex',
        'episode': pageIndex,
        'chapterCount': totalPages,
        'ep': '第 ${pageIndex + 1} 页',
        'progress': totalPages <= 0 ? 0.0 : (pageIndex + 1) / totalPages,
        'time': DateTime.now().millisecondsSinceEpoch,
      });
    } catch (_) {
      // History persistence failure must not block reading.
    }
  }

  void _showCapabilityInfo() {
    showDialog<void>(
      context: context,
      builder: (dialogContext) => AlertDialog(
        title: const Text('本地 PDF 阅读说明'),
        content: const Text(
          '当前以本地原版面方式渲染 PDF 并保留物理页码与进度。\n'
          '暂不支持 PDF 文本划词选区、划线与全文搜索，也不会生成假文本替代。',
        ),
        actions: [
          TextButton(
            onPressed: () => Navigator.pop(dialogContext),
            child: const Text('知道了'),
          ),
        ],
      ),
    );
  }

  Future<void> _showJumpDialog() async {
    final controller = TextEditingController(text: '${_currentPage + 1}');
    final picked = await showDialog<int>(
      context: context,
      builder: (dialogContext) => AlertDialog(
        title: const Text('跳转到物理页码'),
        content: TextField(
          key: const ValueKey('pdf-jump-input'),
          controller: controller,
          keyboardType: TextInputType.number,
          autofocus: true,
          decoration: InputDecoration(
            labelText: '页码（1 - $_pageCount）',
            border: const OutlineInputBorder(),
          ),
        ),
        actions: [
          TextButton(
            onPressed: () => Navigator.pop(dialogContext),
            child: const Text('取消'),
          ),
          FilledButton(
            key: const ValueKey('pdf-jump-confirm'),
            onPressed: () {
              final value = int.tryParse(controller.text.trim());
              if (value != null && value >= 1 && value <= _pageCount) {
                Navigator.pop(dialogContext, value - 1);
              }
            },
            child: const Text('跳转'),
          ),
        ],
      ),
    );
    controller.dispose();
    if (picked != null && mounted) {
      await _goToPage(picked);
    }
  }

  @override
  Widget build(BuildContext context) {
    final rendered = _pageCache[_visiblePage];
    return Scaffold(
      backgroundColor: const Color(0xFF1F2124),
      appBar: _chromeVisible
          ? AppBar(
              title: Text(
                widget.title,
                maxLines: 1,
                overflow: TextOverflow.ellipsis,
              ),
              actions: [
                IconButton(
                  key: const ValueKey('pdf-jump-button'),
                  tooltip: '跳转页码',
                  icon: const Icon(Icons.pin_outlined),
                  onPressed: _inspected ? _showJumpDialog : null,
                ),
                IconButton(
                  key: const ValueKey('pdf-capability-info'),
                  tooltip: 'PDF 阅读说明',
                  icon: const Icon(Icons.info_outline),
                  onPressed: _showCapabilityInfo,
                ),
              ],
            )
          : null,
      body: GestureDetector(
        behavior: HitTestBehavior.opaque,
        onTap: () => setState(() => _chromeVisible = !_chromeVisible),
        child: Center(
          child: _error != null
              ? Padding(
                  padding: const EdgeInsets.all(24),
                  child: Column(
                    mainAxisSize: MainAxisSize.min,
                    children: [
                      const Icon(
                        Icons.picture_as_pdf_outlined,
                        size: 48,
                        color: Colors.white70,
                      ),
                      const SizedBox(height: 12),
                      Text(
                        _error!,
                        key: const ValueKey('pdf-error-message'),
                        textAlign: TextAlign.center,
                        style: const TextStyle(color: Colors.white),
                      ),
                      const SizedBox(height: 16),
                      OutlinedButton(
                        key: const ValueKey('pdf-retry-button'),
                        onPressed: () =>
                            unawaited(_openAndRender(_currentPage)),
                        child: const Text('重试'),
                      ),
                    ],
                  ),
                )
              : _loading && rendered == null
              ? const CircularProgressIndicator()
              : rendered == null
              ? const SizedBox.shrink()
              : InteractiveViewer(
                  transformationController: _transform,
                  minScale: 1.0,
                  maxScale: 4.0,
                  child: rendered.widget(
                    ValueKey('pdf-page-image-$_visiblePage'),
                  ),
                ),
        ),
      ),
      bottomNavigationBar: _chromeVisible
          ? SafeArea(
              top: false,
              child: Material(
                color: Theme.of(context).colorScheme.surface,
                child: Padding(
                  padding: const EdgeInsets.symmetric(
                    horizontal: 12,
                    vertical: 6,
                  ),
                  child: Column(
                    mainAxisSize: MainAxisSize.min,
                    children: [
                      Row(
                        children: [
                          IconButton(
                            key: const ValueKey('pdf-prev-page'),
                            tooltip: '上一页',
                            onPressed: _inspected && _currentPage > 0
                                ? () => unawaited(_goToPage(_currentPage - 1))
                                : null,
                            icon: const Icon(Icons.chevron_left),
                          ),
                          Expanded(
                            child: _pageCount > 1
                                ? Slider(
                                    key: const ValueKey('pdf-page-slider'),
                                    value: (_preview ?? _currentPage)
                                        .toDouble(),
                                    min: 0,
                                    max: (_pageCount - 1).toDouble(),
                                    divisions: _pageCount - 1,
                                    onChanged: _inspected
                                        ? (value) => setState(
                                            () => _preview = value.round(),
                                          )
                                        : null,
                                    onChangeEnd: (value) =>
                                        unawaited(_goToPage(value.round())),
                                  )
                                : const SizedBox.shrink(),
                          ),
                          IconButton(
                            key: const ValueKey('pdf-next-page'),
                            tooltip: '下一页',
                            onPressed:
                                _inspected && _currentPage + 1 < _pageCount
                                ? () => unawaited(_goToPage(_currentPage + 1))
                                : null,
                            icon: const Icon(Icons.chevron_right),
                          ),
                        ],
                      ),
                      Text(
                        '第 ${(_preview ?? _currentPage) + 1} / $_pageCount 页 · 原版面 PDF（不支持文本选区与检索）',
                        key: const ValueKey('pdf-page-indicator'),
                        style: Theme.of(context).textTheme.bodySmall,
                      ),
                    ],
                  ),
                ),
              ),
            )
          : null,
    );
  }
}

class _PdfSurface {
  const _PdfSurface(this.image, this.encoded, this.cost);
  final ui.Image? image;
  final Uint8List? encoded;
  final int cost;

  static Future<_PdfSurface> create(RenderedPdfPage page) async {
    final stride = page.rgbaStride;
    if (stride == null) {
      return _PdfSurface(null, page.bytes, page.width * page.height * 4);
    }
    final buffer = await ui.ImmutableBuffer.fromUint8List(page.bytes);
    try {
      final descriptor = ui.ImageDescriptor.raw(
        buffer,
        width: page.width,
        height: page.height,
        rowBytes: stride,
        pixelFormat: ui.PixelFormat.rgba8888,
      );
      try {
        final codec = await descriptor.instantiateCodec();
        try {
          return _PdfSurface(
            (await codec.getNextFrame()).image,
            null,
            page.height * stride,
          );
        } finally {
          codec.dispose();
        }
      } finally {
        descriptor.dispose();
      }
    } finally {
      buffer.dispose();
    }
  }

  Widget widget(Key key) => image != null
      ? RawImage(key: key, image: image, fit: BoxFit.contain)
      : Image.memory(encoded!, key: key, fit: BoxFit.contain);

  void dispose() {
    image?.dispose();
    if (encoded != null) unawaited(MemoryImage(encoded!).evict());
  }
}
