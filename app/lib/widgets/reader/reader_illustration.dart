import 'dart:async';
import 'dart:io';
import 'dart:ui' as ui;

import 'package:cached_network_image/cached_network_image.dart';
import 'package:flutter/services.dart';
import 'package:flutter/material.dart';
import 'package:flutter_lucide/flutter_lucide.dart';

import '../../services/app_theme.dart';
import '../../services/audio_floating_routes.dart';
import '../../services/chapter_text_formatter.dart';
import '../../services/comment_image_saver.dart';
import '../../services/desktop_platform.dart';
import '../../services/haptic_preferences.dart';
import '../../services/imported_book_store.dart';
import '../../services/poster_cache.dart';
import '../../services/wic_heif_decoder.dart';
import 'eink_image_provider.dart';
import 'heif_illustration_provider.dart';
import 'reader_illustration_diagnostics.dart';

typedef ReaderImageProviderFactory =
    ImageProvider<Object> Function(ChapterImage image);

class ReaderIllustrationBookScope extends InheritedWidget {
  const ReaderIllustrationBookScope({
    super.key,
    required this.bookId,
    required super.child,
  });

  final String bookId;

  static String? bookIdOf(BuildContext context) => context
      .dependOnInheritedWidgetOfExactType<ReaderIllustrationBookScope>()
      ?.bookId;

  @override
  bool updateShouldNotify(ReaderIllustrationBookScope oldWidget) =>
      oldWidget.bookId != bookId;
}

class ReaderIllustration extends StatefulWidget {
  final ChapterImage image;

  /// Siblings of the tapped thumbnail, scoped to one visible attachment group.
  final ({List<ChapterImage> images, int index})? gallery;
  final ReaderImageProviderFactory? providerFactory;
  final String? bookId;

  /// Overrides the ordinary image cache for isolated tests.
  final PosterCache? cacheManager;

  /// Optional cleanup hook run when the user retries a retryable failure while
  /// [providerFactory] supplies the image (e.g. dropping a corrupt offline
  /// copy so the parent falls back to the network provider).
  final Future<void> Function()? onRetryProviderFailure;
  final bool allowFullscreen;

  /// 默认在 Windows 上为地址路径以 .heic 或 .heif 结尾的插图启用 WIC 解码。
  /// 正文和评论配图共用此路径，评论缩略图沿用调用方指定的解码尺寸上限。
  final bool allowHeifBridge;

  /// Decode cap for the inline view. Defaults leave chapter illustrations at
  /// their native size; thumbnail callers (comment attachments) pass their
  /// box size so a 96dp image never decodes as a 2048×4096 bitmap.
  ///
  /// The fullscreen viewer builds a new instance without these caps, so
  /// tapping a thumbnail still opens the full-resolution image.
  final int? maxDecodeWidth;
  final int? maxDecodeHeight;

  /// Optional fit for a bounded thumbnail that sizes itself to its image.
  /// Chapter illustrations keep filling the box allocated by the text layout.
  final BoxFit? thumbnailFit;

  /// Enables long-press (and desktop right-click)「保存图片」plus a save action
  /// inside the fullscreen viewer. Used by comment & paragraph-idea images.
  final bool allowSave;

  /// Title shown in the fullscreen viewer AppBar.
  final String viewerTitle;

  /// Test seam for saving comment images without network or platform channels.
  final CommentImageSaver? imageSaver;

  const ReaderIllustration({
    super.key,
    required this.image,
    this.gallery,
    this.providerFactory,
    this.bookId,
    this.cacheManager,
    this.onRetryProviderFailure,
    this.allowFullscreen = true,
    this.allowHeifBridge = true,
    this.maxDecodeWidth,
    this.maxDecodeHeight,
    this.thumbnailFit,
    this.allowSave = false,
    this.viewerTitle = '插图',
    this.imageSaver,
  });

  @override
  State<ReaderIllustration> createState() => _ReaderIllustrationState();
}

class _ReaderIllustrationState extends State<ReaderIllustration> {
  /// A CDN connection can stall without completing or throwing, which left the
  /// placeholder spinning forever (#266). After this long without a first
  /// frame, offer the failure UI and a retry instead.
  static const _loadTimeout = Duration(seconds: 20);

  late ImageProvider<Object> _provider = _createProvider();
  int _attempt = 0;
  bool _retrying = false;
  bool _copying = false;
  bool _saving = false;
  bool _stalled = false;
  bool _frameReady = false;
  Timer? _loadTimer;
  Timer? _toastTimer;
  OverlayEntry? _toastEntry;
  String? _scopeBookId;

  /// Set when the last failure cannot be fixed by downloading again — no HEIF
  /// decoder on this system, bytes the decoder refuses, a closing window or a
  /// decode backlog. The next retry then re-reads the cached file instead of
  /// fetching it again, so a machine missing the HEIF extension does not keep
  /// pulling the same illustration.
  String? _permanentFailure;

  @override
  void didChangeDependencies() {
    super.didChangeDependencies();
    final bookId = ReaderIllustrationBookScope.bookIdOf(context);
    if (_scopeBookId != bookId) {
      final previous = _resourceBookId;
      _scopeBookId = bookId;
      if (previous != _resourceBookId && _isEpubResource) {
        _stalled = false;
        _permanentFailure = null;
        _provider = _createProvider();
        ++_attempt;
        _restartLoadTimer();
      }
    }
    if (!widget.allowFullscreen) {
      AudioFloatingRouteScope.configure(context, hidden: true);
    }
  }

  @override
  void initState() {
    super.initState();
    einkModeNotifier.addListener(_onEinkChanged);
    _restartLoadTimer();
  }

  @override
  void dispose() {
    _loadTimer?.cancel();
    _clearOverlayToast();
    einkModeNotifier.removeListener(_onEinkChanged);
    super.dispose();
  }

  void _clearOverlayToast() {
    _toastTimer?.cancel();
    _toastTimer = null;
    _toastEntry?.remove();
    _toastEntry = null;
  }

  CommentImageSaver get _effectiveSaver =>
      widget.imageSaver ??
      (widget.cacheManager != null
          ? CommentImageSaver(cacheManager: widget.cacheManager)
          : CommentImageSaver.instance);

  void _showSaveFeedback(String message) {
    if (!mounted) return;
    final route = ModalRoute.of(context);
    final overlay = route is PopupRoute
        ? Overlay.maybeOf(context, rootOverlay: true)
        : null;
    if (overlay != null) {
      _clearOverlayToast();
      final theme = Theme.of(context);
      final eink = einkModeNotifier.value;
      final bg = eink ? Colors.black : theme.colorScheme.inverseSurface;
      final fg = eink ? Colors.white : theme.colorScheme.onInverseSurface;
      final entry = OverlayEntry(
        builder: (overlayContext) => Positioned(
          left: 24,
          right: 24,
          bottom: MediaQuery.paddingOf(overlayContext).bottom + 28,
          child: IgnorePointer(
            child: Center(
              child: Material(
                color: bg,
                elevation: eink ? 0 : 4,
                borderRadius: BorderRadius.circular(10),
                child: Padding(
                  padding: const EdgeInsets.symmetric(
                    horizontal: 16,
                    vertical: 11,
                  ),
                  child: Text(
                    message,
                    key: const ValueKey('comment-image-save-feedback'),
                    textAlign: TextAlign.center,
                    style: TextStyle(color: fg, fontSize: 13.5),
                  ),
                ),
              ),
            ),
          ),
        ),
      );
      overlay.insert(entry);
      _toastEntry = entry;
      _toastTimer = Timer(const Duration(seconds: 2), _clearOverlayToast);
      return;
    }
    final messenger = ScaffoldMessenger.maybeOf(context);
    messenger?.hideCurrentSnackBar();
    messenger?.showSnackBar(
      SnackBar(
        content: Text(
          message,
          key: const ValueKey('comment-image-save-feedback'),
        ),
        behavior: SnackBarBehavior.floating,
      ),
    );
  }

  Future<void> _saveImage() async {
    if (!widget.allowSave || _saving) return;
    setState(() => _saving = true);
    String? message;
    try {
      final saved = await _effectiveSaver.saveUrl(widget.image.url);
      message = CommentImageSaver.feedbackMessage(saved);
    } on ImageSaveException catch (error) {
      if (!error.cancelled) {
        message = '保存失败：${error.message}';
      }
    } on Object {
      message = '保存图片失败，请重试';
    } finally {
      if (mounted) setState(() => _saving = false);
    }
    if (message != null && mounted) {
      _showSaveFeedback(message);
    }
  }

  Future<void> _showSaveSheet() async {
    if (!widget.allowSave || _saving) return;
    if (!isMediaDesktop && HapticPreferences.instance.value) {
      unawaited(HapticFeedback.mediumImpact());
    }
    final eink = einkModeNotifier.value;
    final confirmed = await showModalBottomSheet<bool>(
      context: context,
      useRootNavigator: true,
      showDragHandle: true,
      sheetAnimationStyle: eink ? AnimationStyle.noAnimation : null,
      builder: (sheetContext) => SafeArea(
        top: false,
        child: Column(
          mainAxisSize: MainAxisSize.min,
          children: [
            ListTile(
              key: const ValueKey('comment-image-save-action'),
              leading: const Icon(LucideIcons.download),
              title: const Text('保存图片'),
              onTap: () => Navigator.of(sheetContext).pop(true),
            ),
            const Divider(height: 1),
            ListTile(
              key: const ValueKey('comment-image-save-cancel'),
              title: const Text('取消', textAlign: TextAlign.center),
              onTap: () => Navigator.of(sheetContext).pop(false),
            ),
          ],
        ),
      ),
    );
    if (confirmed == true && mounted) {
      await _saveImage();
    }
  }

  /// Restarts the first-frame deadline. Called whenever the provider changes,
  /// so a retry gets a fresh window.
  void _restartLoadTimer() {
    _loadTimer?.cancel();
    _frameReady = false;
    _loadTimer = Timer(_loadTimeout, () {
      if (!mounted || _frameReady) return;
      setState(() => _stalled = true);
    });
  }

  void _onEinkChanged() {
    if (!mounted) return;
    setState(() {
      _stalled = false;
      _provider = _createProvider();
      ++_attempt;
    });
    _restartLoadTimer();
  }

  ImageProvider<Object> _createProvider() {
    final base =
        widget.providerFactory?.call(widget.image) ?? _defaultProvider();
    // 墨水屏：包一层灰度抖动处理，彩色插图不再靠屏幕自己量化。
    if (einkModeNotifier.value) return EinkImageProvider(base);
    return base;
  }

  /// 本地 file URI 直接读文件；网络插图默认走 CachedNetworkImageProvider。
  /// 只有 Windows 上、上游地址
  /// 明确是 .heic/.heif 的插图改走 WIC 桥（Flutter 在 Windows 没有 HEIF
  /// 解码器）。调用方显式关闭 [ReaderIllustration.allowHeifBridge] 时始终
  /// 沿用原路径。
  /// Whether this illustration goes through the WIC bridge.
  ///
  /// The same predicate [_defaultProvider] uses to pick the provider. It cannot
  /// be read back off [_provider]: in e-ink mode that field holds the
  /// [EinkImageProvider] wrapper, and a failed HEIF image would then be retried
  /// as an ordinary one.
  bool get _usesHeifBridge =>
      widget.providerFactory == null &&
      _fileUri == null &&
      !_isEpubResource &&
      widget.allowHeifBridge &&
      shouldUseHeifBridge(widget.image.url);

  Uri? get _fileUri {
    final uri = Uri.tryParse(widget.image.url);
    return uri?.scheme == 'file' ? uri : null;
  }

  bool get _isEpubResource =>
      Uri.tryParse(widget.image.url)?.scheme == 'epub-resource';

  String? get _resourceBookId => widget.bookId ?? _scopeBookId;

  PosterCache get _ordinaryCache => widget.cacheManager ?? PosterCache.instance;

  bool get _usesOrdinaryCache =>
      widget.providerFactory == null &&
      _fileUri == null &&
      !_isEpubResource &&
      !_usesHeifBridge;

  int get _decodeWidth => widget.maxDecodeWidth ?? 2048;
  int get _decodeHeight => widget.maxDecodeHeight ?? 4096;

  // Keep in sync with ImageCacheManager.getImageFile in flutter_cache_manager.
  String get _ordinaryResizedKey =>
      'resized_w${_decodeWidth}_h${_decodeHeight}_${widget.image.url}';

  ImageProvider<Object> _defaultProvider() {
    final url = widget.image.url;
    if (_isEpubResource) {
      return ResizeImage.resizeIfNeeded(
        _decodeWidth,
        _decodeHeight,
        _EpubResourceImageProvider(_resourceBookId, url),
      );
    }
    final fileUri = _fileUri;
    if (fileUri != null) {
      return ResizeImage.resizeIfNeeded(
        _decodeWidth,
        _decodeHeight,
        FileImage(File.fromUri(fileUri)),
      );
    }
    if (widget.allowHeifBridge && shouldUseHeifBridge(url)) {
      return HeifIllustrationProvider(
        url,
        maxWidth: _decodeWidth,
        maxHeight: _decodeHeight,
      );
    }
    return CachedNetworkImageProvider(
      url,
      maxWidth: _decodeWidth,
      maxHeight: _decodeHeight,
      // 与海报共用 PosterCache（2000 对象 / 256MiB）：默认的
      // DefaultCacheManager 只有 200 对象上限，插图更容易被挤出重下。
      cacheManager: _ordinaryCache,
    );
  }

  @override
  void didUpdateWidget(covariant ReaderIllustration oldWidget) {
    super.didUpdateWidget(oldWidget);
    if (oldWidget.image.url != widget.image.url ||
        oldWidget.providerFactory != widget.providerFactory ||
        oldWidget.bookId != widget.bookId ||
        oldWidget.cacheManager != widget.cacheManager ||
        oldWidget.allowHeifBridge != widget.allowHeifBridge ||
        oldWidget.maxDecodeWidth != widget.maxDecodeWidth ||
        oldWidget.maxDecodeHeight != widget.maxDecodeHeight) {
      _stalled = false;
      _permanentFailure = null;
      _provider = _createProvider();
      ++_attempt;
      _restartLoadTimer();
    }
  }

  Future<void> _retry() async {
    if (_retrying || _copying) return;
    // A failure the decoder itself cannot fix keeps its cached bytes:
    // re-downloading would only spend traffic to fail the same way. Reading the
    // cached file again still picks up a system that has since gained the
    // decoder, so the retry stays useful.
    final url = widget.image.url;
    final attempt = _attempt;
    // Match the Image dimensions below; EinkImageKey includes configuration.size.
    final configuration = createLocalImageConfiguration(
      context,
      size: widget.thumbnailFit == null ? Size.infinite : null,
    );
    setState(() => _retrying = true);
    try {
      // Injected providers own their own source; the original code left their
      // cache alone and so does this.
      await Future.wait<void>([
        if (_permanentFailure == null) ...[
          if (widget.providerFactory == null) ...[
            if (_usesHeifBridge)
              PosterCache.instance.removeFile(url)
            else if (_usesOrdinaryCache) ...[
              // The ordinary provider checks the sized entry first, then the
              // original. Both keys belong to the cache passed to the provider.
              _ordinaryCache.removeFile(url),
              _ordinaryCache.removeFile(_ordinaryResizedKey),
            ],
          ] else if (widget.onRetryProviderFailure != null)
            widget.onRetryProviderFailure!(),
        ],
        _provider.evict(configuration: configuration),
      ]);
    } catch (_) {
      // An unavailable cache must not prevent a fresh network attempt.
    }
    if (!mounted) return;
    final sameAttempt = _attempt == attempt;
    setState(() {
      _retrying = false;
      if (!sameAttempt) return;
      _stalled = false;
      _permanentFailure = null;
      _provider = _createProvider();
      ++_attempt;
    });
    if (sameAttempt) _restartLoadTimer();
  }

  bool get _providerUsesHeifBridge {
    final current = _provider;
    if (current is HeifIllustrationProvider) return true;
    return current is EinkImageProvider &&
        current.inner is HeifIllustrationProvider;
  }

  Future<void> _copyDiagnostics({required bool timedOut, Object? error}) async {
    if (_copying || _retrying) return;
    final usesBridge = _usesHeifBridge;
    final usesOrdinaryCache = _usesOrdinaryCache;
    setState(() => _copying = true);
    var message = '已复制诊断';
    try {
      final report = await illustrationDiagnostics(
        url: widget.image.url,
        error: error,
        timedOut: timedOut,
        attempt: _attempt + 1,
        heifBridge: usesBridge || _providerUsesHeifBridge,
        cache: usesBridge
            ? PosterCache.instance
            : usesOrdinaryCache
            ? _ordinaryCache
            : null,
        resizedKey: usesOrdinaryCache ? _ordinaryResizedKey : null,
      );
      if (!mounted) return;
      await Clipboard.setData(ClipboardData(text: report));
    } on Object {
      message = '复制失败，请重试';
    } finally {
      if (mounted) setState(() => _copying = false);
    }
    if (mounted) {
      ScaffoldMessenger.maybeOf(
        context,
      )?.showSnackBar(SnackBar(content: Text(message)));
    }
  }

  void _open() {
    final navigator = Navigator.of(context);
    navigator.push<void>(
      MaterialPageRoute(
        builder: (_) => _IllustrationFullscreenPage(
          image: widget.image,
          gallery: widget.gallery,
          providerFactory: widget.providerFactory,
          bookId: _resourceBookId,
          cacheManager: widget.cacheManager,
          allowHeifBridge: widget.allowHeifBridge,
          onRetryProviderFailure: widget.onRetryProviderFailure,
          allowSave: widget.allowSave,
          viewerTitle: widget.viewerTitle,
          imageSaver: widget.imageSaver,
        ),
      ),
    );
  }

  @override
  Widget build(BuildContext context) => Semantics(
    image: true,
    button: widget.allowFullscreen,
    label: widget.image.alt.isEmpty ? '小说插图' : widget.image.alt,
    child: GestureDetector(
      behavior: HitTestBehavior.opaque,
      onTap: widget.allowFullscreen ? _open : null,
      onLongPress: widget.allowSave ? _showSaveSheet : null,
      onSecondaryTap: widget.allowSave && isMediaDesktop
          ? _showSaveSheet
          : null,
      child: Image(
        key: ValueKey(_attempt),
        image: _provider,
        fit: widget.thumbnailFit ?? BoxFit.contain,
        width: widget.thumbnailFit == null ? double.infinity : null,
        height: widget.thumbnailFit == null ? double.infinity : null,
        excludeFromSemantics: true,
        frameBuilder: (context, child, frame, synchronous) {
          if (frame != null) {
            // A late frame after the deadline still wins; clear the stalled
            // flag so a later build without a new timer does not show it.
            _frameReady = true;
            _stalled = false;
            _permanentFailure = null;
          }
          if (frame == null) {
            return _message(context, failed: _stalled, timeout: _stalled);
          }
          return child;
        },
        errorBuilder: (context, error, stack) {
          _frameReady = true;
          // Remember failures a retry cannot fix so the next tap re-reads the
          // cached file instead of downloading it again. This is bookkeeping,
          // not UI state, so it does not schedule a rebuild.
          _permanentFailure = error is ReaderImageFailure && !error.retryable
              ? error.message
              : null;
          return _message(context, failed: true, error: error);
        },
      ),
    ),
  );

  Widget _message(
    BuildContext context, {
    required bool failed,
    bool timeout = false,
    Object? error,
  }) => ColoredBox(
    color: Theme.of(context).colorScheme.surfaceContainerLow,
    child: Center(
      child: Padding(
        padding: const EdgeInsets.all(8),
        child: FittedBox(
          fit: BoxFit.scaleDown,
          child: Column(
            mainAxisSize: MainAxisSize.min,
            children: [
              Icon(failed ? LucideIcons.image_off : LucideIcons.image),
              const SizedBox(height: 8),
              Text(
                timeout
                    ? '插图加载超时'
                    : failed
                    ? '插图加载失败'
                    : '正在加载插图',
              ),
              if (failed && _permanentFailure != null)
                Padding(
                  padding: const EdgeInsets.only(top: 4),
                  child: Text(
                    _permanentFailure!,
                    textAlign: TextAlign.center,
                    style: Theme.of(context).textTheme.bodySmall,
                  ),
                ),
              if (failed)
                TextButton.icon(
                  onPressed: _retrying || _copying ? null : _retry,
                  icon: const Icon(LucideIcons.rotate_ccw, size: 16),
                  label: Text(_retrying ? '正在重试' : '重试插图'),
                ),
              if (failed)
                TextButton.icon(
                  onPressed: _retrying || _copying
                      ? null
                      : () => _copyDiagnostics(timedOut: timeout, error: error),
                  icon: const Icon(LucideIcons.copy, size: 16),
                  label: const Text('复制诊断'),
                ),
            ],
          ),
        ),
      ),
    ),
  );
}

class _IllustrationFullscreenPage extends StatefulWidget {
  const _IllustrationFullscreenPage({
    required this.image,
    required this.gallery,
    required this.providerFactory,
    required this.bookId,
    required this.cacheManager,
    required this.allowHeifBridge,
    required this.onRetryProviderFailure,
    required this.allowSave,
    required this.viewerTitle,
    required this.imageSaver,
  });

  final ChapterImage image;
  final ({List<ChapterImage> images, int index})? gallery;
  final ReaderImageProviderFactory? providerFactory;
  final String? bookId;
  final PosterCache? cacheManager;
  final bool allowHeifBridge;
  final Future<void> Function()? onRetryProviderFailure;
  final bool allowSave;
  final String viewerTitle;
  final CommentImageSaver? imageSaver;

  @override
  State<_IllustrationFullscreenPage> createState() =>
      _IllustrationFullscreenPageState();
}

class _IllustrationFullscreenPageState
    extends State<_IllustrationFullscreenPage> {
  bool _saving = false;
  late ReaderImageProviderFactory? _providerFactory = widget.providerFactory;
  late int _index = widget.gallery?.index ?? 0;
  late TransformationController? _zoom = widget.gallery == null
      ? null
      : TransformationController();

  ChapterImage get _image => widget.gallery?.images[_index] ?? widget.image;

  @override
  void dispose() {
    _zoom?.dispose();
    super.dispose();
  }

  void _resetZoom() {
    // A pinch can keep writing to its controller after the fingers lift.
    // Detach both the animating viewer and its controller on every reset.
    final previous = _zoom;
    if (previous == null) return;
    setState(() => _zoom = TransformationController());
    WidgetsBinding.instance.addPostFrameCallback((_) => previous.dispose());
  }

  void _move(int step) {
    final next = _index + step;
    if (next < 0 || next >= widget.gallery!.images.length) return;
    _resetZoom();
    setState(() => _index = next);
  }

  Future<void> _retryProviderFailure() async {
    final callback = widget.onRetryProviderFailure;
    if (callback == null) return;
    await callback();
    if (mounted) setState(() => _providerFactory = null);
  }

  CommentImageSaver get _effectiveSaver =>
      widget.imageSaver ??
      (widget.cacheManager != null
          ? CommentImageSaver(cacheManager: widget.cacheManager)
          : CommentImageSaver.instance);

  Future<void> _save() async {
    if (!widget.allowSave || _saving) return;
    setState(() => _saving = true);
    String? message;
    try {
      final saved = await _effectiveSaver.saveUrl(_image.url);
      message = CommentImageSaver.feedbackMessage(saved);
    } on ImageSaveException catch (error) {
      if (!error.cancelled) {
        message = '保存失败：${error.message}';
      }
    } on Object {
      message = '保存图片失败，请重试';
    } finally {
      if (mounted) setState(() => _saving = false);
    }
    if (message != null && mounted) {
      final messenger = ScaffoldMessenger.maybeOf(context);
      messenger?.hideCurrentSnackBar();
      messenger?.showSnackBar(
        SnackBar(
          content: Text(
            message,
            key: const ValueKey('comment-image-save-feedback'),
          ),
          behavior: SnackBarBehavior.floating,
        ),
      );
    }
  }

  @override
  Widget build(BuildContext context) {
    // 墨水屏：查看器也用白底黑字，黑底在墨水屏上是大块反色残影。
    final eink = einkModeNotifier.value;
    final chrome = eink ? Colors.white : Colors.black;
    final onChrome = eink ? Colors.black : Colors.white;
    final count = widget.gallery?.images.length ?? 1;
    final page = Scaffold(
      backgroundColor: chrome,
      appBar: AppBar(
        backgroundColor: chrome,
        foregroundColor: onChrome,
        title: Text(widget.viewerTitle, style: TextStyle(color: onChrome)),
        leading: IconButton(
          tooltip: '关闭插图',
          onPressed: () => Navigator.of(context).pop(),
          icon: Icon(LucideIcons.x, color: onChrome),
        ),
        actions: [
          if (count > 1) ...[
            IconButton(
              key: const ValueKey('comment-gallery-previous'),
              tooltip: '上一张（←）',
              onPressed: _index > 0 ? () => _move(-1) : null,
              disabledColor: onChrome.withValues(alpha: .35),
              icon: const Icon(LucideIcons.chevron_left),
            ),
            Center(
              child: Text(
                '${_index + 1} / $count',
                style: TextStyle(
                  color: onChrome,
                  fontFeatures: const [FontFeature.tabularFigures()],
                ),
              ),
            ),
            IconButton(
              key: const ValueKey('comment-gallery-next'),
              tooltip: '下一张（→）',
              onPressed: _index + 1 < count ? () => _move(1) : null,
              disabledColor: onChrome.withValues(alpha: .35),
              icon: const Icon(LucideIcons.chevron_right),
            ),
          ],
          if (widget.allowSave)
            IconButton(
              key: const ValueKey('illustration-fullscreen-save'),
              tooltip: '保存图片',
              onPressed: _saving ? null : _save,
              icon: _saving
                  ? SizedBox(
                      width: 18,
                      height: 18,
                      child: CircularProgressIndicator(
                        strokeWidth: 2,
                        color: onChrome,
                      ),
                    )
                  : Icon(LucideIcons.download, color: onChrome),
            ),
        ],
      ),
      body: SafeArea(
        child: widget.gallery == null
            ? _viewer()
            : GestureDetector(
                onDoubleTap: _resetZoom,
                child: KeyedSubtree(key: ObjectKey(_zoom), child: _viewer()),
              ),
      ),
    );
    if (widget.gallery == null) return page;
    return CallbackShortcuts(
      bindings: {
        const SingleActivator(LogicalKeyboardKey.arrowLeft): () => _move(-1),
        const SingleActivator(LogicalKeyboardKey.arrowRight): () => _move(1),
        const SingleActivator(
          LogicalKeyboardKey.escape,
          includeRepeats: false,
        ): () =>
            Navigator.of(context).maybePop(),
      },
      child: Focus(autofocus: true, child: page),
    );
  }

  Widget _viewer() => InteractiveViewer(
    key: const ValueKey('reader-illustration-viewer'),
    transformationController: _zoom,
    minScale: 1,
    maxScale: 5,
    child: SizedBox.expand(
      child: ReaderIllustration(
        key: ValueKey(_index),
        image: _image,
        providerFactory: _providerFactory,
        bookId: widget.bookId,
        cacheManager: widget.cacheManager,
        allowFullscreen: false,
        allowHeifBridge: widget.allowHeifBridge,
        onRetryProviderFailure:
            _providerFactory == null || widget.onRetryProviderFailure == null
            ? null
            : _retryProviderFailure,
        allowSave: widget.allowSave,
        viewerTitle: widget.viewerTitle,
        imageSaver: widget.imageSaver,
      ),
    ),
  );
}

class _EpubResourceImageProvider
    extends ImageProvider<_EpubResourceImageProvider> {
  const _EpubResourceImageProvider(this.bookId, this.url);

  final String? bookId;
  final String url;

  @override
  Future<_EpubResourceImageProvider> obtainKey(
    ImageConfiguration configuration,
  ) => Future.value(this);

  @override
  ImageStreamCompleter loadImage(
    _EpubResourceImageProvider key,
    ImageDecoderCallback decode,
  ) => MultiFrameImageStreamCompleter(
    codec: _loadCodec(key, decode),
    scale: 1,
    debugLabel: key.url,
  );

  Future<ui.Codec> _loadCodec(
    _EpubResourceImageProvider key,
    ImageDecoderCallback decode,
  ) async {
    final id = key.bookId;
    if (id == null) {
      throw const ReaderImageFailure('缺少EPUB书籍资源上下文', retryable: false);
    }
    final file = await ImportedBookStore.instance.epubResourceFile(id, key.url);
    return decode(
      await ui.ImmutableBuffer.fromUint8List(await file.readAsBytes()),
    );
  }

  @override
  bool operator ==(Object other) =>
      other is _EpubResourceImageProvider &&
      other.bookId == bookId &&
      other.url == url;

  @override
  int get hashCode => Object.hash(bookId, url);
}
