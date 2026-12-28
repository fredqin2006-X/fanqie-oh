import 'dart:io';

import 'package:flutter/material.dart';

import '../../services/reader_preferences.dart';

class ReaderCustomBackground extends StatefulWidget {
  const ReaderCustomBackground({
    super.key,
    required this.path,
    required this.fallbackColor,
    required this.overlayMode,
    required this.overlayOpacity,
    required this.lightText,
    required this.onError,
    this.isAsset = false,
    this.imageAlpha = 1,
  });

  final String path;
  final Color fallbackColor;
  final ReaderImageOverlayMode overlayMode;
  final double overlayOpacity;
  final bool lightText;
  final VoidCallback onError;
  final bool isAsset;
  final double imageAlpha;

  @override
  State<ReaderCustomBackground> createState() => _ReaderCustomBackgroundState();
}

class _ReaderCustomBackgroundState extends State<ReaderCustomBackground> {
  bool _failed = false;

  @override
  void didUpdateWidget(covariant ReaderCustomBackground oldWidget) {
    super.didUpdateWidget(oldWidget);
    if (oldWidget.path != widget.path || oldWidget.isAsset != widget.isAsset) {
      _failed = false;
    }
  }

  void _reportError() {
    if (_failed) return;
    _failed = true;
    WidgetsBinding.instance.addPostFrameCallback((_) {
      if (mounted) widget.onError();
    });
  }

  @override
  Widget build(BuildContext context) {
    final cacheWidth =
        (MediaQuery.sizeOf(context).width *
                MediaQuery.devicePixelRatioOf(context))
            .ceil()
            .clamp(1, 2048);
    final opacity = widget.imageAlpha == 1
        ? null
        : AlwaysStoppedAnimation(widget.imageAlpha);
    final overlayColor = switch (widget.overlayMode) {
      ReaderImageOverlayMode.black => Colors.black,
      ReaderImageOverlayMode.white => Colors.white,
      ReaderImageOverlayMode.followText =>
        widget.lightText ? Colors.black : Colors.white,
    };
    return Stack(
      fit: StackFit.expand,
      children: [
        ColoredBox(color: widget.fallbackColor),
        if (!_failed)
          Positioned.fill(
            child: widget.isAsset
                ? Image.asset(
                    widget.path,
                    key: ValueKey('reader-texture-background-${widget.path}'),
                    fit: BoxFit.cover,
                    cacheWidth: cacheWidth,
                    opacity: opacity,
                    excludeFromSemantics: true,
                    errorBuilder: (context, error, stackTrace) {
                      _reportError();
                      return const SizedBox.shrink();
                    },
                  )
                : Image.file(
                    File(widget.path),
                    key: ValueKey('reader-custom-background-${widget.path}'),
                    fit: BoxFit.cover,
                    cacheWidth: cacheWidth,
                    opacity: opacity,
                    errorBuilder: (context, error, stackTrace) {
                      _reportError();
                      return const SizedBox.shrink();
                    },
                  ),
          ),
        if (widget.overlayOpacity > 0)
          Positioned.fill(
            child: IgnorePointer(
              child: ColoredBox(
                color: overlayColor.withValues(alpha: widget.overlayOpacity),
              ),
            ),
          ),
      ],
    );
  }
}
