import 'dart:io' show Platform;
import 'dart:typed_data';

import 'package:flutter/material.dart';

import '../../services/chapter_cache_store.dart';
import '../../services/chapter_text_formatter.dart';
import '../../services/poster_cache.dart';
import '../../services/wic_heif_decoder.dart';
import 'heif_illustration_provider.dart';
import 'reader_illustration.dart';

/// Tries the downloaded copy before mounting the ordinary network provider.
class ReaderDownloadedIllustration extends StatefulWidget {
  const ReaderDownloadedIllustration({
    super.key,
    required this.image,
    required this.scope,
    @visibleForTesting this.cacheManager,
  });

  final ChapterImage image;
  final ChapterIllustrationScope scope;
  final PosterCache? cacheManager;

  @override
  State<ReaderDownloadedIllustration> createState() =>
      _ReaderDownloadedIllustrationState();
}

class _ReaderDownloadedIllustrationState
    extends State<ReaderDownloadedIllustration> {
  late Future<Uint8List?> _bytes = _read();
  Uint8List? _providerBytes;
  ReaderImageProviderFactory? _downloadedProvider;
  int _generation = 0;

  Future<Uint8List?> _read() => widget.scope.cache
      .offlineIllustration(
        widget.scope.bookId,
        widget.scope.chapterId,
        widget.image.url,
      )
      .timeout(const Duration(seconds: 3));

  @override
  void initState() {
    super.initState();
    widget.scope.cache.offlineImageChanges.addListener(_offlineChanged);
  }

  void _offlineChanged() {
    final event = widget.scope.cache.offlineImageChanges.value;
    if (event == null ||
        (event.bookId != null && event.bookId != widget.scope.bookId) ||
        (event.chapterId != null &&
            event.chapterId != widget.scope.chapterId) ||
        (event.url != null && _downloadedProvider != null)) {
      return;
    }
    setState(_reload);
  }

  void _reload() {
    ++_generation;
    _bytes = _read();
    _providerBytes = null;
    _downloadedProvider = null;
  }

  /// Drops a corrupt offline copy on user retry so [ReaderIllustration] can
  /// fall back to its ordinary network/disk-cache provider.
  Future<void> _dropCorruptOfflineCopy(
    ChapterIllustrationScope scope,
    String url,
    int generation,
  ) async {
    try {
      await scope.cache.removeOfflineIllustration(
        scope.bookId,
        scope.chapterId,
        url,
      );
    } catch (_) {
      // A store error must not block falling back to the network provider.
    }
    // The inline widget may already show another chapter while an old retry
    // (including one in its fullscreen route) is still deleting its source.
    if (!mounted || generation != _generation) return;
    setState(() {
      ++_generation;
      _bytes = Future<Uint8List?>.value(null);
      _providerBytes = null;
      _downloadedProvider = null;
    });
  }

  @override
  void didUpdateWidget(ReaderDownloadedIllustration oldWidget) {
    super.didUpdateWidget(oldWidget);
    if (oldWidget.scope.cache != widget.scope.cache) {
      oldWidget.scope.cache.offlineImageChanges.removeListener(_offlineChanged);
      widget.scope.cache.offlineImageChanges.addListener(_offlineChanged);
    }
    if (oldWidget.scope != widget.scope ||
        oldWidget.image.url != widget.image.url) {
      _reload();
    }
  }

  @override
  void dispose() {
    widget.scope.cache.offlineImageChanges.removeListener(_offlineChanged);
    super.dispose();
  }

  @override
  Widget build(BuildContext context) => FutureBuilder<Uint8List?>(
    future: _bytes,
    builder: (context, snapshot) {
      if (snapshot.connectionState != ConnectionState.done) {
        return const Center(child: CircularProgressIndicator.adaptive());
      }
      final bytes = snapshot.data;
      final scope = widget.scope;
      final url = widget.image.url;
      final generation = _generation;
      if (bytes != null && !identical(bytes, _providerBytes)) {
        _providerBytes = bytes;
        final ImageProvider<Object> provider =
            Platform.isWindows && looksLikeHeif(bytes)
            ? HeifIllustrationProvider(
                'offline:${widget.image.url}',
                loader: (_) async => bytes,
                maxWidth: 2048,
                maxHeight: 4096,
              )
            : ResizeImage(
                MemoryImage(bytes),
                width: 2048,
                height: 4096,
                policy: ResizeImagePolicy.fit,
              );
        _downloadedProvider = (_) => provider;
      }
      return ReaderIllustration(
        image: widget.image,
        providerFactory: _downloadedProvider,
        cacheManager: widget.cacheManager,
        onRetryProviderFailure: _downloadedProvider == null
            ? null
            : () => _dropCorruptOfflineCopy(scope, url, generation),
      );
    },
  );
}
