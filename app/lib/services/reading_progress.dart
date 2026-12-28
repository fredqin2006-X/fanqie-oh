/// Unified cross-channel reading/listening/watching progress calculation.
///
/// Storage compatibility contract:
/// - `book` and `manga` persist whole-work progress (`0..1`) in
///   `history['progress']`.
/// - `video`, `manju`, and `audio` keep persisting within-unit playback ratio
///   (`position / duration`, `0..1`) in `history['progress']` so existing Hive
///   records, backups/WebDAV sync with older builds, and `loadRecentListen()`
///   in `audio_floating_capsule.dart` remain compatible.
///
/// Every UI consumer (bookshelf cards, archive shelf, home continue row, and
/// detail page directory progress) projects history through
/// [computeReadingProgress] so all five channels share identical whole-work
/// percentages, completion rules, units, and verbs.
library;

/// Reaching at least 95% of the final episode/chapter counts as completed.
const double kReadingCompletionThreshold = 0.95;
const double _kThresholdEpsilon = 1e-9;

/// Channels whose persisted `history['progress']` is a within-unit playback
/// ratio (`position / duration`) rather than a whole-work ratio.
bool isUnitScopedProgressKind(String kind) =>
    kind == 'video' || kind == 'manju' || kind == 'audio';

/// Detects local PDF history entries written by `PdfReaderPage`.
bool isPdfHistory(Map<String, dynamic>? history) {
  final chapterId = history?['chapterId']?.toString() ?? '';
  return chapterId.contains(':page:');
}

/// Unit noun for a media kind: 集 / 话 / 页 / 章.
String progressUnitFor(String kind, {bool isPdf = false}) => switch (kind) {
  'video' || 'manju' => '集',
  'manga' => '话',
  _ => isPdf ? '页' : '章',
};

/// Past-participle verb for progress summaries: 已看 / 已听 / 已读.
String progressVerbFor(String kind) => switch (kind) {
  'video' || 'manju' => '已看',
  'audio' => '已听',
  _ => '已读',
};

/// Completed state label: 已看完 / 已听完 / 已读完.
String finishedLabelFor(String kind) => switch (kind) {
  'video' || 'manju' => '已看完',
  'audio' => '已听完',
  _ => '已读完',
};

/// Unstarted state label for archive shelf info panes.
String notStartedLabelFor(String kind) => switch (kind) {
  'video' || 'manju' => '尚未开始观看',
  'audio' => '尚未开始收听',
  _ => '尚未开始阅读',
};

/// Current-row badge label on classic detail directory rows.
String currentRowLabelFor(String kind) => switch (kind) {
  'video' || 'manju' => '看到这里',
  'audio' => '听到这里',
  _ => '读到这里',
};

/// Semantic / archive inline label for the saved resume row.
String lastActionLabelFor(String kind) => switch (kind) {
  'video' || 'manju' => '上次观看',
  'audio' => '上次收听',
  _ => '上次阅读',
};

final RegExp _purePositiveInt = RegExp(r'^[0-9]+$');
final RegExp _explicitTotalPattern = RegExp(
  r'^(?:(?:已?完结|连载中?)\s*[·\s]*)?(?:全|共|更新至)\s*([0-9]+)\s*[集章话页]$',
);
final RegExp _bareUnitCountPattern = RegExp(r'^([0-9]+)\s*[集话]$');

/// Parses an explicit total episode/chapter count from `MediaItem.ep`.
///
/// Accepts bare digits (`93`), total wrappers (`全66集`, `共 93 集`,
/// `完结 共93集`, `更新至66集`), and bare episode counts (`93集`, `50话`), while
/// rejecting current-chapter labels (`第 12 章`, `第100章 风起`), dates, and
/// popularity strings.
int? parseTotalUnitCount(String? raw) {
  final text = raw?.trim() ?? '';
  if (text.isEmpty) return null;
  String? digits;
  if (_purePositiveInt.hasMatch(text)) {
    digits = text;
  } else {
    digits =
        _explicitTotalPattern.firstMatch(text)?.group(1) ??
        _bareUnitCountPattern.firstMatch(text)?.group(1);
  }
  if (digits == null) return null;
  final parsed = int.tryParse(digits);
  return parsed != null && parsed > 0 ? parsed : null;
}

/// Unified whole-work progress projection shared by bookshelf and detail views.
class ReadingProgressSnapshot {
  const ReadingProgressSnapshot({
    required this.kind,
    required this.episode,
    required this.total,
    required this.wholeFraction,
    required this.percent,
    required this.finished,
    required this.isPdf,
  });

  final String kind;

  /// Zero-based episode/chapter index, if known.
  final int? episode;

  /// Total episode/chapter count, if known.
  final int? total;

  /// Whole-work progress in `0..1`, or null when no reliable whole-work
  /// progress can be computed (e.g. legacy video/audio record without total).
  final double? wholeFraction;

  /// Whole-work integer percentage `0..100`, or null when [wholeFraction] is
  /// null. Always `100` when [finished] is true, and capped at `99` otherwise.
  final int? percent;

  /// True only on the last unit once completed (`completed == true` or
  /// within-unit progress `>= 0.95`).
  final bool finished;

  final bool isPdf;

  String get unit => progressUnitFor(kind, isPdf: isPdf);
  String get verb => progressVerbFor(kind);
  String get finishedLabel => finishedLabelFor(kind);
}

/// Projects raw persisted history into a unified whole-work
/// [ReadingProgressSnapshot].
ReadingProgressSnapshot computeReadingProgress({
  required String kind,
  required Map<String, dynamic>? history,
  int? episodeOverride,
  int? totalUnits,
  int? fallbackEpTotal,
  bool? isPdf,
}) {
  final pdf = isPdf ?? isPdfHistory(history);
  final savedEpisode = _episodeOf(history);
  final episode = episodeOverride ?? savedEpisode;
  final savedTotal = _chapterCountOf(history);

  int? total;
  if (totalUnits != null && totalUnits > 0) {
    total = totalUnits;
  } else if (savedTotal != null) {
    total = savedTotal;
  } else if (fallbackEpTotal != null &&
      fallbackEpTotal > 0 &&
      (episode == null || fallbackEpTotal > episode)) {
    total = fallbackEpTotal;
  }

  final completedFlag = history?['completed'] == true;
  final rawProgress = _rawProgressOf(history);
  final unitScoped = isUnitScopedProgressKind(kind);

  if (episode != null && episode >= 0 && total != null && total > 0) {
    final clampedIndex = episode.clamp(0, total - 1);
    final isLastUnit = episode >= total - 1;
    final intra = unitScoped
        ? _unitScopedIntra(history, rawProgress)
        : _wholeWorkIntra(
            rawProgress: rawProgress,
            clampedIndex: clampedIndex,
            total: total,
            savedEpisode: savedEpisode,
            savedTotal: savedTotal,
            isLastUnit: isLastUnit,
          );
    final finished =
        isLastUnit &&
        (completedFlag ||
            (intra != null &&
                intra + _kThresholdEpsilon >= kReadingCompletionThreshold));
    if (finished) {
      return ReadingProgressSnapshot(
        kind: kind,
        episode: episode,
        total: total,
        wholeFraction: 1.0,
        percent: 100,
        finished: true,
        isPdf: pdf,
      );
    }
    final rawWhole = ((clampedIndex + (intra ?? 0.0)) / total).clamp(0.0, 1.0);
    final percent = (rawWhole * 100).round().clamp(0, 99);
    final wholeFraction = rawWhole > 0.99 ? 0.99 : rawWhole;
    return ReadingProgressSnapshot(
      kind: kind,
      episode: episode,
      total: total,
      wholeFraction: wholeFraction,
      percent: percent,
      finished: false,
      isPdf: pdf,
    );
  }

  // No total unit count available (legacy record without chapterCount or ep).
  if (unitScoped) {
    // Never treat within-episode/chapter playback ratio as whole-work progress.
    return ReadingProgressSnapshot(
      kind: kind,
      episode: episode,
      total: null,
      wholeFraction: null,
      percent: null,
      finished: false,
      isPdf: pdf,
    );
  }

  if (rawProgress == null || rawProgress <= 0) {
    return ReadingProgressSnapshot(
      kind: kind,
      episode: episode,
      total: null,
      wholeFraction: null,
      percent: null,
      finished: false,
      isPdf: pdf,
    );
  }

  final finished = completedFlag;
  final percent = finished ? 100 : (rawProgress * 100).round().clamp(0, 99);
  final wholeFraction = finished
      ? 1.0
      : (rawProgress > 0.99 ? 0.99 : rawProgress);
  return ReadingProgressSnapshot(
    kind: kind,
    episode: episode,
    total: null,
    wholeFraction: wholeFraction,
    percent: percent,
    finished: finished,
    isPdf: pdf,
  );
}

double? _unitScopedIntra(Map<String, dynamic>? history, double? rawProgress) {
  if (rawProgress != null && rawProgress > 0) return rawProgress;
  final pos = _nonNegDouble(history?['position']);
  final dur = _nonNegDouble(history?['duration']);
  if (dur != null && dur > 0 && pos != null) {
    return (pos / dur).clamp(0.0, 1.0);
  }
  return rawProgress;
}

double? _wholeWorkIntra({
  required double? rawProgress,
  required int clampedIndex,
  required int total,
  required int? savedEpisode,
  required int? savedTotal,
  required bool isLastUnit,
}) {
  if (rawProgress == null) return null;
  if (savedTotal != null && savedTotal > 0) {
    final refIndex = savedEpisode ?? clampedIndex;
    if (refIndex >= 0 && refIndex < savedTotal) {
      final lower = refIndex / savedTotal - 1e-6;
      final upper = (refIndex + 1) / savedTotal + 1e-6;
      if (rawProgress >= lower && rawProgress <= upper) {
        return (rawProgress * savedTotal - refIndex).clamp(0.0, 1.0);
      }
    }
  }
  final lower = clampedIndex / total - 1e-6;
  final upper = (clampedIndex + 1) / total + 1e-6;
  if (rawProgress >= lower && rawProgress <= upper) {
    return (rawProgress * total - clampedIndex).clamp(0.0, 1.0);
  }
  if (isLastUnit && rawProgress >= 1.0 - 1e-6) {
    return 1.0;
  }
  return 0.0;
}

double? _rawProgressOf(Map<String, dynamic>? history) {
  final value = history?['progress'];
  if (value is! num || !value.isFinite || value < 0) return null;
  return value.toDouble().clamp(0.0, 1.0);
}

double? _nonNegDouble(Object? value) {
  if (value is! num || !value.isFinite || value < 0) return null;
  return value.toDouble();
}

int? _episodeOf(Map<String, dynamic>? history) {
  final value = history?['episode'];
  return value is num && value.isFinite && value >= 0 ? value.toInt() : null;
}

int? _chapterCountOf(Map<String, dynamic>? history) {
  final value = history?['chapterCount'];
  return value is num && value.isFinite && value > 0 ? value.toInt() : null;
}
