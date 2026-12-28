import 'package:flutter/foundation.dart';

import '../../models/audio_extra.dart' show RelatedWork;
import '../../models/playlet_comment.dart';
import '../../services/episode_source_cache.dart';
import '../../services/player_load_diagnostics.dart';
import 'playlet_danmaku_settings.dart';
import 'story_player_panel.dart' show EpisodeRelateBook;

/// 播放页剧集元信息与二级入口回调。
@immutable
class PlayerSeriesChromeMeta {
  const PlayerSeriesChromeMeta({
    this.seriesId = '',
    this.seriesTitle = '',
    this.seriesCover = '',
    this.episodeLabel = '',
    this.synopsis = '',
    this.seriesStatus,
    this.originalBook,
    this.onOpenOriginalBook,
    this.relateBook,
    this.onOpenRelateBook,
    this.onOpenSeriesDetail,
    this.onOpenRelatedSeries,
    this.aiGenerated = false,
  });

  final String seriesId;
  final String seriesTitle;
  final String seriesCover;
  final String episodeLabel;
  final String synopsis;
  final String? seriesStatus;
  final RelatedWork? originalBook;
  final VoidCallback? onOpenOriginalBook;
  final EpisodeRelateBook? relateBook;
  final VoidCallback? onOpenRelateBook;
  final VoidCallback? onOpenSeriesDetail;
  final VoidCallback? onOpenRelatedSeries;
  final bool aiGenerated;
}

/// 播放页弹幕时间轴、开关与设置绑定。
@immutable
class PlayerDanmakuChromeBinding {
  const PlayerDanmakuChromeBinding({
    this.entries = const [],
    this.changes,
    this.enabled = true,
    this.onToggle,
    this.settings = const DanmakuSettings(),
    this.onSettingsChanged,
  });

  final List<PlayletComment> entries;
  final Listenable? changes;
  final bool enabled;
  final VoidCallback? onToggle;
  final DanmakuSettings settings;
  final ValueChanged<DanmakuSettings>? onSettingsChanged;
}

/// 播放页评论与热评绑定。
@immutable
class PlayerCommunityChromeBinding {
  const PlayerCommunityChromeBinding({
    this.commentCount = 0,
    this.onOpenComments,
    this.hotComments = const [],
    this.onHotCommentTap,
  });

  final int commentCount;
  final VoidCallback? onOpenComments;
  final List<PlayletComment> hotComments;
  final ValueChanged<PlayletComment>? onHotCommentTap;
}

/// 播放页更多面板、画质/倍速/音量、听视频、离线缓存与诊断绑定。
@immutable
class PlayerPanelChromeBinding {
  const PlayerPanelChromeBinding({
    this.fillScreen = false,
    this.onFillScreenChanged,
    this.defaultMute = true,
    this.onDefaultMuteChanged,
    this.qualityVariants = const [],
    this.currentQualityUrl,
    this.onQualitySelected,
    this.onPlaybackRateChanged,
    this.onPlaybackVolumeChanged,
    this.onOpenListenMode,
    this.onOpenOfflineCache,
    this.loadSample,
  });

  final bool fillScreen;
  final ValueChanged<bool>? onFillScreenChanged;
  final bool defaultMute;
  final ValueChanged<bool>? onDefaultMuteChanged;
  final List<EpisodeVariant> qualityVariants;
  final String? currentQualityUrl;
  final ValueChanged<EpisodeVariant>? onQualitySelected;
  final Future<void> Function(double)? onPlaybackRateChanged;
  final Future<void> Function(double)? onPlaybackVolumeChanged;
  final VoidCallback? onOpenListenMode;
  final VoidCallback? onOpenOfflineCache;
  final PlayerLoadSample? Function()? loadSample;
}

/// 播放页外观与实验配置门。
@immutable
class PlayerStyleChromeFlags {
  const PlayerStyleChromeFlags({
    this.newPlayerBottomStyle = true,
    this.hasBanner = false,
    this.padNewBottomStyle = false,
    this.reverseClearScreen = false,
    this.landscapeLockEnabled = false,
  });

  final bool newPlayerBottomStyle;
  final bool hasBanner;
  final bool padNewBottomStyle;
  final bool reverseClearScreen;
  final bool landscapeLockEnabled;
}

/// Android 画中画（PiP）状态与动作绑定。
@immutable
class PlayerPipChromeBinding {
  const PlayerPipChromeBinding({
    this.mode,
    this.showButton = false,
    this.onEnter,
    this.onLayoutChanged,
  });

  final ValueListenable<bool>? mode;
  final bool showButton;
  final VoidCallback? onEnter;
  final VoidCallback? onLayoutChanged;
}
