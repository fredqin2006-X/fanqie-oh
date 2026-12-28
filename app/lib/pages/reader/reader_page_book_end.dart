part of '../reader_page.dart';

/// End-of-book recommendation driven by the upstream reader strategy.
///
/// Official clients ask `reader/strategy/v` before drawing a recommendation
/// card after the last chapter; when the switch is off (or either request
/// fails) the reader keeps the plain「已是最后一章」message.
extension _ReaderPageBookEnd on _ReaderPageState {
  Future<void> _maybeOfferBookEndRecommendation() async {
    if (widget.localOnly || !_usesCore) {
      _showMessage('已是最后一章', pageBoundary: true);
      return;
    }
    final strategy = await ApiClient.instance.readerStrategy(widget.bookId);
    if (!mounted) return;
    if (!strategy.enableRecommend) {
      _showMessage('已是最后一章', pageBoundary: true);
      return;
    }
    final recommendation = await ApiClient.instance
        .readProgressRecommendation();
    if (!mounted) return;
    if (recommendation == null || recommendation.isEmpty) {
      _showMessage('已是最后一章', pageBoundary: true);
      return;
    }
    final preset = _effectivePreset;
    final palette = preset.paletteOf(context);
    await showModalBottomSheet<void>(
      context: context,
      useSafeArea: true,
      showDragHandle: false,
      backgroundColor: preset.sheetColor,
      barrierColor: einkModeNotifier.value
          ? Colors.transparent
          : Colors.black.withValues(alpha: 0.4),
      shape: const RoundedRectangleBorder(
        borderRadius: BorderRadius.vertical(top: Radius.circular(12)),
      ),
      clipBehavior: Clip.antiAlias,
      builder: (_) => BookEndRecommendationSheet(
        recommendation: recommendation,
        backgroundColor: preset.sheetColor,
        textColor: palette.textColor,
        mutedTextColor: palette.mutedTextColor,
        accentColor: palette.accentColor,
        onOpen: () =>
            unawaited(openBookDetail(context, recommendation.toMediaItem())),
      ),
    );
  }
}
