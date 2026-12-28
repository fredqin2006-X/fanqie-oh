import 'dart:async';

import 'package:flutter/widgets.dart';

import '../../services/drama_orientation.dart';
import '../../services/reader_device.dart';
import '../../services/shell_visibility.dart';

/// 推荐流会随壳层保活。把路由和标签的可见性依赖留在这里，避免整页重建。
class DramaFeedOrientation extends StatefulWidget {
  const DramaFeedOrientation({
    super.key,
    required this.enabled,
    required this.shellIndex,
    required this.child,
  });

  final bool enabled;
  final int shellIndex;
  final Widget child;

  @override
  State<DramaFeedOrientation> createState() => _DramaFeedOrientationState();
}

class _DramaFeedOrientationState extends State<DramaFeedOrientation> {
  final _device = ReaderDevice();
  Animation<double>? _cover;
  bool _visible = false;

  @override
  void initState() {
    super.initState();
    shellVisibleTab.addListener(_sync);
    DramaOrientation.current.addListener(_sync);
  }

  @override
  void didChangeDependencies() {
    super.didChangeDependencies();
    final route = ModalRoute.of(context);
    _visible = TickerMode.valuesOf(context).enabled && route?.isActive != false;
    _cover?.removeStatusListener(_onCover);
    _cover = route?.secondaryAnimation;
    _cover?.addStatusListener(_onCover);
    _sync();
  }

  @override
  void didUpdateWidget(DramaFeedOrientation oldWidget) {
    super.didUpdateWidget(oldWidget);
    _sync();
  }

  void _onCover(AnimationStatus status) => _sync();

  void _sync() {
    final tab = shellVisibleTab.value;
    final active =
        widget.enabled &&
        _visible &&
        (_cover == null || _cover!.isDismissed) &&
        (tab == null || tab == widget.shellIndex);
    unawaited(
      _device.syncOrientation(
        active ? DramaOrientation.current.value.mode : null,
      ),
    );
  }

  @override
  void dispose() {
    shellVisibleTab.removeListener(_sync);
    DramaOrientation.current.removeListener(_sync);
    _cover?.removeStatusListener(_onCover);
    unawaited(_device.syncOrientation(null));
    super.dispose();
  }

  @override
  Widget build(BuildContext context) => widget.child;
}
