import 'dart:async';
import 'dart:convert';
import 'dart:io';

import 'package:flutter/foundation.dart';
import 'package:flutter/services.dart';
import 'package:flutter_svg/flutter_svg.dart';
import 'package:flutter/material.dart';

import '../../services/reader_config_values.dart';
import '../../services/reader_content_config.dart';
import '../../services/reader_ai_features.dart';
import '../../services/reader_epub_document.dart';
import '../../services/reader_preferences.dart';
import 'reader_theme.dart';

@immutable
class ReaderEpubPosition {
  const ReaderEpubPosition({
    required this.sectionIndex,
    required this.textOffset,
    required this.pageIndex,
    required this.pageCount,
    required this.textLength,
    this.endOffset = 0,
    this.scroll = 0,
    this.maxScroll = 0,
    this.viewportHeight = 0,
    this.moving = false,
    this.viewportY = 0,
  });
  final int sectionIndex, textOffset, pageIndex, pageCount, textLength;
  final int endOffset;
  final double scroll, maxScroll, viewportHeight, viewportY;
  final bool moving;
  factory ReaderEpubPosition.fromJson(Map raw) => ReaderEpubPosition(
    sectionIndex: (raw['section'] as num?)?.toInt() ?? 0,
    textOffset: (raw['offset'] as num?)?.toInt() ?? 0,
    pageIndex: (raw['pageIndex'] as num?)?.toInt() ?? 0,
    pageCount: (raw['pageCount'] as num?)?.toInt() ?? 1,
    textLength: (raw['textLength'] as num?)?.toInt() ?? 0,
    endOffset: (raw['endOffset'] as num?)?.toInt() ?? 0,
    scroll: (raw['scroll'] as num?)?.toDouble() ?? 0,
    maxScroll: (raw['maxScroll'] as num?)?.toDouble() ?? 0,
    viewportHeight: (raw['viewportHeight'] as num?)?.toDouble() ?? 0,
    moving: raw['moving'] == true,
    viewportY: (raw['viewportY'] as num?)?.toDouble() ?? 0,
  );
}

@immutable
class ReaderEpubSelection {
  const ReaderEpubSelection({
    required this.text,
    required this.start,
    required this.end,
  });
  final String text;
  final int start, end;
}

class ReaderEpubController {
  MethodChannel? _channel;
  String _docKey = '';
  int _contentRevision = 0;
  final _readyRevisions = <String, int>{};
  final _readyWaiters = <String, Completer<void>>{};

  Future<void> waitUntilReady(String docKey) {
    if (_channel != null && _readyRevisions.containsKey(docKey)) {
      return Future.value();
    }
    return (_readyWaiters[docKey] ??= Completer<void>()).future.timeout(
      const Duration(seconds: 20),
    );
  }

  void _pending(String key, int revision) {
    if (_readyRevisions[key] != revision) _readyRevisions.remove(key);
  }

  void _ready(String key, int revision) {
    _readyRevisions[key] = revision;
    _readyWaiters.remove(key)?.complete();
  }

  Future<void> command(String name, [Map<String, dynamic> values = const {}]) =>
      _command(name, values);
  Future<void> _command(
    String name, [
    Map<String, dynamic> values = const {},
  ]) async {
    await _channel?.invokeMethod<void>('command', {
      'name': name,
      'docKey': _docKey,
      'contentRevision': _contentRevision,
      ...values,
    });
  }

  Future<void> nextPage() => _command('next');
  Future<void> previousPage() => _command('previous');
  Future<void> goTo(int sectionIndex, {int textOffset = 0}) =>
      _command('goTo', {'section': sectionIndex, 'offset': textOffset});
  Future<void> clearSelection() => _command('clearSelection');
  Future<void> refresh() => _command('refresh');
}

class ReaderEpubSurface extends StatefulWidget {
  const ReaderEpubSurface({
    super.key,
    required this.document,
    required this.preferences,
    required this.features,
    required this.onPosition,
    required this.docKey,
    required this.contentRevision,
    required this.preparedHtml,
    required this.projection,
    this.privateAssets = const [],
    this.onEvent,
    this.decorations = const [],
    this.animationDurationMs = 300,
    this.layoutOptions = const {},
    this.windowDocuments = const [],
    this.hasPrevious = false,
    this.hasNext = false,
    this.controller,
    this.sectionIndex = 0,
    this.initialTextOffset = 0,
    this.initialViewportY = 0,
    this.onSelection,
    this.onMenu,
    this.onImageTap,
    this.onError,
    this.imageClick = true,
  });
  final ReaderEpubDocument document;
  final ReaderPreferences preferences;
  final ReaderConfigValues features;
  final ReaderEpubController? controller;
  final int sectionIndex, initialTextOffset;
  final double initialViewportY;
  final ValueChanged<ReaderEpubPosition> onPosition;
  final ValueChanged<ReaderEpubSelection>? onSelection;
  final VoidCallback? onMenu;
  final ValueChanged<String>? onImageTap;
  final ValueChanged<String>? onError;
  final bool imageClick;
  final String docKey, preparedHtml;
  final int contentRevision, animationDurationMs;
  final Map<String, dynamic> projection;
  final List<String> privateAssets;
  final List<Map<String, dynamic>> decorations;
  final ValueChanged<Map<String, dynamic>>? onEvent;
  final Map<String, dynamic> layoutOptions;
  final List<Map<String, dynamic>> windowDocuments;
  final bool hasPrevious, hasNext;
  @override
  State<ReaderEpubSurface> createState() => _ReaderEpubSurfaceState();
}

class _ReaderEpubSurfaceState extends State<ReaderEpubSurface> {
  MethodChannel? _channel;
  String _lastOptions = '';
  String _lastPreparation = '';
  String _lastDecorations = '';
  int _lastLayoutRevision = -1;
  Future<void> _updates = Future.value();
  String _color(Color value) {
    final argb = value.toARGB32();
    final alpha = argb >> 24 & 255;
    if (alpha == 255) {
      return '#${(argb & 0xffffff).toRadixString(16).padLeft(6, '0')}';
    }
    return 'rgba(${argb >> 16 & 255},${argb >> 8 & 255},${argb & 255},${alpha / 255})';
  }

  Map<String, dynamic> _options(Size size) {
    final p = widget.preferences;
    return {
      'fontSize': p.fontSize,
      'fontWeight': p.fontWeight,
      'fontPath': p.fontPath,
      'titleFontPath': p.style.text('titleFont'),
      'fontFamily': p.builtinSerifFont ? 'serif' : 'sans-serif',
      'lineHeight': p.lineHeight,
      'letterSpacing': p.letterSpacing * p.fontSize,
      'titleLetterSpacing': p.letterSpacing * p.titleSize,
      'paragraphSpacing': p.fontSize * p.paragraphSpacing / 10,
      'paragraphSpacingPx': p.fontSize * p.paragraphSpacing / 10,
      'indent': p.paragraphIndentCount,
      'justify': p.justifyText,
      'color': _color(p.effectiveTextColor),
      'forceColor': p.hasCustomTextColor,
      'accentColor': _color(p.effectiveAccentColor),
      'background': _color(p.effectiveBackgroundColor),
      'paddingLeft': p.paddingLeft,
      'paddingRight': p.paddingRight,
      'paddingTop': p.paddingTop,
      'paddingBottom': p.paddingBottom,
      'paged': p.pageMode == ReaderPageMode.paged,
      'columns': p.columnsFor(size),
      'titleSize': p.titleSize,
      'titleColor': _color(p.effectiveTitleColor),
      'titleWeight': p.style.integer('titleBold', 400) == 0
          ? 400
          : p.style.integer('titleBold', 400),
      'titleLineHeight': p.style.number('titleLineSpacingExtra', 12) / 10,
      'titleTop': p.style.number('titleTopSpacing'),
      'titleBottom': p.style.number('titleBottomSpacing'),
      'titleHidden': p.titleAlignment == ReaderTitleAlignment.hidden,
      'titleAlign': p.titleAlignment == ReaderTitleAlignment.center
          ? 'center'
          : 'start',
      'features': {
        for (final key in [
          'publisher',
          'font',
          'size',
          'color',
          'decoration',
          'paragraph',
          'title',
          'initial',
        ])
          key: widget.features.flag(
            key,
            ReaderEpubLayoutPreferences.defaultFlag(key),
          ),
      },
      'imageClick': widget.imageClick,
      'animation': p.instantSwipeTurn ? 'none' : p.pageTurnStyle.name,
      'animationDurationMs': widget.animationDurationMs,
      ...widget.layoutOptions,
    };
  }

  void _sync(Size size) {
    final options = _options(size);
    final optionsKey = jsonEncode(options);
    final joined = widget.windowDocuments.isNotEmpty;
    final preparationKey = jsonEncode([
      if (joined)
        for (final item in widget.windowDocuments)
          [item['docKey'], item['contentRevision']]
      else
        [widget.docKey, widget.contentRevision],
      widget.privateAssets,
    ]);
    final decorationsKey = jsonEncode(
      joined
          ? [
              for (final item in widget.windowDocuments)
                [item['docKey'], item['decorations']],
            ]
          : widget.decorations,
    );
    if (_channel == null ||
        (optionsKey == _lastOptions &&
            preparationKey == _lastPreparation &&
            decorationsKey == _lastDecorations)) {
      return;
    }
    final channel = _channel!;
    final prepare = preparationKey != _lastPreparation;
    final apply = optionsKey != _lastOptions;
    final decorate = decorationsKey != _lastDecorations || prepare;
    _lastOptions = optionsKey;
    _lastPreparation = preparationKey;
    _lastDecorations = decorationsKey;
    final key = widget.docKey;
    final revision = widget.contentRevision;
    final preparation = <String, dynamic>{
      'name': joined ? 'prepareWindow' : 'prepare',
      'docKey': key,
      'contentRevision': revision,
      'section': widget.sectionIndex,
      'html': widget.preparedHtml,
      'projection': widget.projection,
      'privateAssets': widget.privateAssets,
      'sourceLength': widget.projection['sourceLength'],
      'offset': widget.initialTextOffset,
      if (joined) ...{
        'activeDocKey': key,
        'anchor': {
          'docKey': key,
          'offset': widget.initialTextOffset,
          'viewportY': widget.initialViewportY,
        },
        'documents': widget.windowDocuments,
        'hasPrevious': widget.hasPrevious,
        'hasNext': widget.hasNext,
      },
    };
    if (prepare) {
      if (joined) {
        for (final item in widget.windowDocuments) {
          widget.controller?._pending(
            item['docKey'] as String,
            item['contentRevision'] as int,
          );
        }
      } else {
        widget.controller?._pending(key, revision);
      }
    }
    final marks = widget.decorations;
    _updates = _updates
        .catchError((Object _) {})
        .then((_) async {
          if (!mounted || !identical(_channel, channel)) return;
          if (apply) await channel.invokeMethod<void>('apply', options);
          if (prepare) {
            _lastLayoutRevision = -1;
            await channel.invokeMethod<void>('command', preparation);
          }
          if (decorate) {
            final documents = joined
                ? preparation['documents'] as List<Map<String, dynamic>>
                : [
                    {
                      'docKey': key,
                      'contentRevision': revision,
                      'decorations': marks,
                    },
                  ];
            for (final item in documents) {
              await channel.invokeMethod<void>('command', {
                'name': 'decorations',
                'docKey': item['docKey'],
                'contentRevision': item['contentRevision'],
                'ranges': item['decorations'],
              });
            }
          }
        })
        .catchError((Object error) {
          _lastPreparation = '';
          _lastOptions = '';
          _lastDecorations = '';
          if (mounted) widget.onError?.call('EPUB 更新失败：$error');
        });
  }

  Future<void> _created(int id, Size size) async {
    final channel = MethodChannel('fqapp/reader_epub/$id');
    _channel = channel;
    widget.controller?._channel = channel;
    widget.controller?._docKey = widget.docKey;
    widget.controller?._contentRevision = widget.contentRevision;
    channel.setMethodCallHandler((call) async {
      if (!mounted || call.method != 'event') return;
      final data = call.arguments is String
          ? jsonDecode(call.arguments as String)
          : call.arguments;
      if (data is! Map) return;
      final accepted = widget.windowDocuments.isEmpty
          ? data['docKey'] == widget.docKey &&
                data['contentRevision'] == widget.contentRevision
          : widget.windowDocuments.any(
              (item) =>
                  item['docKey'] == data['docKey'] &&
                  item['contentRevision'] == data['contentRevision'],
            );
      if (!accepted) return;
      final layoutRevision = (data['layoutRevision'] as num?)?.toInt() ?? 0;
      if (layoutRevision < _lastLayoutRevision) return;
      _lastLayoutRevision = layoutRevision;
      widget.onEvent?.call(Map<String, dynamic>.from(data));
      switch (data['type']) {
        case 'position':
          widget.onPosition(ReaderEpubPosition.fromJson(data));
          widget.controller?._ready(
            data['docKey'] as String,
            (data['contentRevision'] as num).toInt(),
          );
        case 'selection':
          widget.onSelection?.call(
            ReaderEpubSelection(
              text: data['text']?.toString() ?? '',
              start: (data['start'] as num?)?.toInt() ?? 0,
              end: (data['end'] as num?)?.toInt() ?? 0,
            ),
          );
        case 'menu':
          widget.onMenu?.call();
        case 'image':
          if ((data['actionUrl']?.toString() ?? '').isNotEmpty) return;
          final url = data['url']?.toString() ?? '';
          if (widget.onImageTap != null) {
            widget.onImageTap!(url);
          } else {
            _showImage(url, svg: data['svg']?.toString());
          }
        case 'error':
          widget.onError?.call(data['message']?.toString() ?? 'EPUB排版失败');
      }
    });
    _sync(size);
  }

  void _showImage(String url, {String? svg}) {
    final uri = Uri.tryParse(url);
    if (uri == null) return;
    final Widget preview;
    if (uri.scheme == 'data' &&
        url.startsWith('data:image/svg+xml;') &&
        svg != null &&
        svg.isNotEmpty) {
      preview = SvgPicture.string(svg, fit: BoxFit.contain);
    } else {
      if (uri.host != 'reader.fqapp.invalid') return;
      final root = Directory(widget.document.directory).absolute.path;
      final privateAsset = uri.pathSegments.firstOrNull == '__reader_asset';
      final image = privateAsset
          ? File(uri.pathSegments.skip(1).join('/')).absolute
          : File(
              '$root${Platform.pathSeparator}${uri.pathSegments.join(Platform.pathSeparator)}',
            ).absolute;
      if (privateAsset) {
        if (!ReaderAiFeaturesStore.instance
            .scenesFor(widget.document.bookId)
            .any((scene) => File(scene.path).absolute.path == image.path)) {
          return;
        }
      } else if (!image.path.startsWith('$root${Platform.pathSeparator}') ||
          uri.pathSegments.contains('..')) {
        return;
      }
      preview = image.path.toLowerCase().endsWith('.svg')
          ? SvgPicture.file(image, fit: BoxFit.contain)
          : Image.file(image, fit: BoxFit.contain);
    }
    showDialog<void>(
      context: context,
      builder: (context) => Dialog.fullscreen(
        child: Stack(
          children: [
            Positioned.fill(
              child: InteractiveViewer(
                minScale: .5,
                maxScale: 5,
                child: preview,
              ),
            ),
            Positioned(
              top: 16,
              right: 16,
              child: SafeArea(
                child: IconButton(
                  onPressed: () => Navigator.pop(context),
                  icon: const Icon(Icons.close),
                ),
              ),
            ),
          ],
        ),
      ),
    );
  }

  @override
  void didUpdateWidget(ReaderEpubSurface oldWidget) {
    super.didUpdateWidget(oldWidget);
    if (oldWidget.controller != widget.controller) {
      if (identical(oldWidget.controller?._channel, _channel)) {
        oldWidget.controller?._channel = null;
      }
      widget.controller?._channel = _channel;
    }
    widget.controller?._docKey = widget.docKey;
    widget.controller?._contentRevision = widget.contentRevision;
  }

  @override
  void dispose() {
    if (identical(widget.controller?._channel, _channel)) {
      widget.controller?._channel = null;
      widget.controller?._readyRevisions.clear();
    }
    _channel?.setMethodCallHandler(null);
    super.dispose();
  }

  @override
  Widget build(BuildContext context) {
    if (kIsWeb || defaultTargetPlatform != TargetPlatform.android) {
      return const Center(child: Text('原书排版目前由 Android 阅读引擎提供'));
    }
    return LayoutBuilder(
      builder: (context, constraints) {
        final size = constraints.biggest;
        final options = _options(size);
        _sync(size);
        return AndroidView(
          viewType: 'fqapp/reader_epub',
          creationParamsCodec: const StandardMessageCodec(),
          creationParams: {
            ...widget.document.toJson(),
            'privateAssets': widget.privateAssets,
            'section': widget.sectionIndex,
            'offset': widget.initialTextOffset,
            'options': options,
            'docKey': widget.docKey,
            'contentRevision': widget.contentRevision,
          },
          onPlatformViewCreated: (id) => _created(id, size),
        );
      },
    );
  }
}
