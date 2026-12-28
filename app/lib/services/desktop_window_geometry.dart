import 'dart:convert';
import 'dart:math' as math;
import 'dart:ui' show Offset, Rect, Size;

import 'package:flutter/foundation.dart';
import 'package:screen_retriever/screen_retriever.dart';
import 'package:shared_preferences/shared_preferences.dart';

/// Active single-window mini mode on desktop.
enum DesktopMiniWindowMode { none, player, reader }

/// Persisted logical-pixel window geometry.
@immutable
class SavedWindowBounds {
  const SavedWindowBounds({
    required this.x,
    required this.y,
    required this.width,
    required this.height,
    this.maximized = false,
  });

  factory SavedWindowBounds.fromRect(Rect rect, {bool maximized = false}) =>
      SavedWindowBounds(
        x: rect.left,
        y: rect.top,
        width: rect.width,
        height: rect.height,
        maximized: maximized,
      );

  final double x;
  final double y;
  final double width;
  final double height;
  final bool maximized;

  Rect get rect => Rect.fromLTWH(x, y, width, height);
  Offset get position => Offset(x, y);
  Size get size => Size(width, height);

  /// Rejects corrupted, empty, or Win32 minimized sentinel coordinates
  /// (e.g. `-32000, -32000`).
  bool get isValid =>
      x.isFinite &&
      y.isFinite &&
      width.isFinite &&
      height.isFinite &&
      width >= 120 &&
      height >= 120 &&
      x > -20000 &&
      y > -20000;

  SavedWindowBounds copyWith({
    double? x,
    double? y,
    double? width,
    double? height,
    bool? maximized,
  }) => SavedWindowBounds(
    x: x ?? this.x,
    y: y ?? this.y,
    width: width ?? this.width,
    height: height ?? this.height,
    maximized: maximized ?? this.maximized,
  );

  Map<String, dynamic> toJson() => <String, dynamic>{
    'x': x,
    'y': y,
    'width': width,
    'height': height,
    'maximized': maximized,
  };

  String encode() => jsonEncode(toJson());

  static SavedWindowBounds? tryFromJson(Object? raw) {
    if (raw is! Map) return null;
    final x = raw['x'];
    final y = raw['y'];
    final width = raw['width'];
    final height = raw['height'];
    if (x is! num || y is! num || width is! num || height is! num) return null;
    final maximized = raw['maximized'] is bool
        ? raw['maximized'] as bool
        : false;
    final bounds = SavedWindowBounds(
      x: x.toDouble(),
      y: y.toDouble(),
      width: width.toDouble(),
      height: height.toDouble(),
      maximized: maximized,
    );
    return bounds.isValid ? bounds : null;
  }

  static SavedWindowBounds? tryDecode(String? raw) {
    if (raw == null || raw.isEmpty) return null;
    try {
      return tryFromJson(jsonDecode(raw));
    } catch (_) {
      return null;
    }
  }

  @override
  bool operator ==(Object other) =>
      identical(this, other) ||
      other is SavedWindowBounds &&
          x == other.x &&
          y == other.y &&
          width == other.width &&
          height == other.height &&
          maximized == other.maximized;

  @override
  int get hashCode => Object.hash(x, y, width, height, maximized);
}

/// Startup window geometry after clamping against available displays.
@immutable
class ResolvedWindowBounds {
  const ResolvedWindowBounds({
    required this.size,
    required this.position,
    required this.maximized,
  });

  final Size size;

  /// Null means no valid saved position matched an active display; center on
  /// the primary display instead.
  final Offset? position;
  final bool maximized;

  Rect? get rect => position == null ? null : position! & size;
}

/// Returns a display's usable work area in logical pixels.
Rect desktopDisplayWorkArea(Display display) {
  final origin = display.visiblePosition ?? Offset.zero;
  final size = display.visibleSize ?? display.size;
  if (!origin.dx.isFinite ||
      !origin.dy.isFinite ||
      !size.width.isFinite ||
      !size.height.isFinite ||
      size.width <= 0 ||
      size.height <= 0) {
    return const Rect.fromLTWH(0, 0, 1280, 800);
  }
  return origin & size;
}

Size normalDesktopDefaultSize(Rect primaryWorkArea) => Size(
  math.min(1280.0, primaryWorkArea.width),
  math.min(800.0, primaryWorkArea.height),
);

Size normalDesktopMinSize(Rect primaryWorkArea) => Size(
  math.min(800.0, primaryWorkArea.width),
  math.min(440.0, primaryWorkArea.height),
);

Size miniDesktopMinSize(DesktopMiniWindowMode mode, Rect workArea) =>
    switch (mode) {
      DesktopMiniWindowMode.player => Size(
        math.min(220.0, workArea.width),
        math.min(220.0, workArea.height),
      ),
      DesktopMiniWindowMode.reader => Size(
        math.min(280.0, workArea.width),
        math.min(240.0, workArea.height),
      ),
      DesktopMiniWindowMode.none => normalDesktopMinSize(workArea),
    };

/// Resolves persisted normal bounds against the currently connected displays.
///
/// If the previously occupied display is no longer present or the saved window
/// would be unreachable off-screen, preserves the clamped size and falls back
/// to centering on [primaryWorkArea].
ResolvedWindowBounds resolveRestoredWindowBounds({
  required SavedWindowBounds? saved,
  required List<Rect> workAreas,
  required Rect primaryWorkArea,
  required Size defaultSize,
  required Size minSize,
}) {
  if (saved == null || !saved.isValid) {
    return ResolvedWindowBounds(
      size: defaultSize,
      position: null,
      maximized: false,
    );
  }

  final candidates = workAreas.isEmpty ? <Rect>[primaryWorkArea] : workAreas;
  Rect? bestArea;
  double bestOverlap = 0;

  for (final area in candidates) {
    final intersection = saved.rect.intersect(area);
    if (intersection.width <= 0 || intersection.height <= 0) continue;
    final minVisibleW = math.min(64.0, saved.width * 0.25);
    final minVisibleH = math.min(44.0, saved.height * 0.25);
    if (intersection.width < minVisibleW || intersection.height < minVisibleH) {
      continue;
    }
    // Keep the top caption / drag strip reachable.
    if (saved.y < area.top - 48 || saved.y > area.bottom - 44) continue;
    final overlap = intersection.width * intersection.height;
    if (overlap > bestOverlap) {
      bestOverlap = overlap;
      bestArea = area;
    }
  }

  if (bestArea == null) {
    final clampedSize = _clampSize(saved.size, minSize, primaryWorkArea.size);
    return ResolvedWindowBounds(
      size: clampedSize,
      position: null,
      maximized: saved.maximized,
    );
  }

  final clampedSize = _clampSize(saved.size, minSize, bestArea.size);
  final maxX = math.max(bestArea.left, bestArea.right - clampedSize.width);
  final maxY = math.max(bestArea.top, bestArea.bottom - clampedSize.height);
  final x = saved.x.clamp(bestArea.left, maxX).toDouble();
  final y = saved.y.clamp(bestArea.top, maxY).toDouble();

  return ResolvedWindowBounds(
    size: clampedSize,
    position: Offset(x, y),
    maximized: saved.maximized,
  );
}

/// Computes the target mini-window rect, reusing valid saved mini bounds or
/// anchoring a compact default in the bottom-right corner of the active screen.
Rect resolveMiniWindowBounds({
  required DesktopMiniWindowMode mode,
  required SavedWindowBounds? saved,
  required List<Rect> workAreas,
  required Rect primaryWorkArea,
  Rect? anchorWindowBounds,
  double? aspectRatio,
}) {
  assert(mode != DesktopMiniWindowMode.none);
  final candidates = workAreas.isEmpty ? <Rect>[primaryWorkArea] : workAreas;
  final anchorArea = _pickAnchorWorkArea(
    anchorWindowBounds,
    candidates,
    primaryWorkArea,
  );
  final minSize = miniDesktopMinSize(mode, anchorArea);

  if (saved != null && saved.isValid) {
    final restored = resolveRestoredWindowBounds(
      saved: saved.copyWith(maximized: false),
      workAreas: candidates,
      primaryWorkArea: anchorArea,
      defaultSize: saved.size,
      minSize: minSize,
    );
    if (restored.rect != null) return restored.rect!;
    return _bottomRightIn(anchorArea, restored.size);
  }

  final defaultSize = _defaultMiniSize(
    mode: mode,
    workArea: anchorArea,
    minSize: minSize,
    aspectRatio: aspectRatio,
  );
  return _bottomRightIn(anchorArea, defaultSize);
}

Rect _pickAnchorWorkArea(
  Rect? anchorWindowBounds,
  List<Rect> workAreas,
  Rect primaryWorkArea,
) {
  if (anchorWindowBounds == null) return primaryWorkArea;
  final center = anchorWindowBounds.center;
  for (final area in workAreas) {
    if (area.contains(center)) return area;
  }
  Rect? best;
  double bestOverlap = 0;
  for (final area in workAreas) {
    final inter = anchorWindowBounds.intersect(area);
    if (inter.width > 0 && inter.height > 0) {
      final overlap = inter.width * inter.height;
      if (overlap > bestOverlap) {
        bestOverlap = overlap;
        best = area;
      }
    }
  }
  return best ?? primaryWorkArea;
}

Size _defaultMiniSize({
  required DesktopMiniWindowMode mode,
  required Rect workArea,
  required Size minSize,
  double? aspectRatio,
}) {
  final maxW = math.max(minSize.width, workArea.width - 32);
  final maxH = math.max(minSize.height, workArea.height - 48);
  if (mode == DesktopMiniWindowMode.reader) {
    return Size(
      math.min(380.0, maxW).clamp(minSize.width, maxW).toDouble(),
      math.min(520.0, maxH).clamp(minSize.height, maxH).toDouble(),
    );
  }
  final ratio =
      (aspectRatio != null &&
          aspectRatio.isFinite &&
          aspectRatio > 0.25 &&
          aspectRatio < 4.0)
      ? aspectRatio
      : (9 / 16);
  if (ratio < 1.0) {
    var height = math
        .min(534.0, workArea.height * 0.72)
        .clamp(minSize.height, maxH)
        .toDouble();
    final width = (height * ratio).clamp(minSize.width, maxW).toDouble();
    height = (width / ratio).clamp(minSize.height, maxH).toDouble();
    return Size(width.roundToDouble(), height.roundToDouble());
  }
  final width = math
      .min(480.0, workArea.width * 0.45)
      .clamp(minSize.width, maxW)
      .toDouble();
  final height = (width / ratio).clamp(minSize.height, maxH).toDouble();
  return Size(width.roundToDouble(), height.roundToDouble());
}

Rect _bottomRightIn(Rect workArea, Size size) {
  const margin = 24.0;
  final clamped = _clampSize(size, const Size(120, 120), workArea.size);
  final maxX = math.max(workArea.left, workArea.right - clamped.width);
  final maxY = math.max(workArea.top, workArea.bottom - clamped.height);
  final x = (workArea.right - clamped.width - margin)
      .clamp(workArea.left, maxX)
      .toDouble();
  final y = (workArea.bottom - clamped.height - margin)
      .clamp(workArea.top, maxY)
      .toDouble();
  return Rect.fromLTWH(x, y, clamped.width, clamped.height);
}

Size _clampSize(Size raw, Size minSize, Size maxSize) {
  final effectiveMinW = math.min(minSize.width, maxSize.width);
  final effectiveMinH = math.min(minSize.height, maxSize.height);
  return Size(
    raw.width.clamp(effectiveMinW, maxSize.width).toDouble(),
    raw.height.clamp(effectiveMinH, maxSize.height).toDouble(),
  );
}

/// SharedPreferences store for desktop normal and mini-window bounds.
class DesktopWindowBoundsStore {
  DesktopWindowBoundsStore._();

  static final instance = DesktopWindowBoundsStore._();

  static const normalBoundsKey = 'desktop_window_normal_bounds_v1';
  static const playerMiniBoundsKey = 'desktop_window_player_mini_bounds_v1';
  static const readerMiniBoundsKey = 'desktop_window_reader_mini_bounds_v1';

  String? _keyForMini(DesktopMiniWindowMode mode) => switch (mode) {
    DesktopMiniWindowMode.player => playerMiniBoundsKey,
    DesktopMiniWindowMode.reader => readerMiniBoundsKey,
    DesktopMiniWindowMode.none => null,
  };

  Future<SavedWindowBounds?> loadNormal() async {
    try {
      final sp = await SharedPreferences.getInstance();
      return SavedWindowBounds.tryDecode(sp.getString(normalBoundsKey));
    } catch (_) {
      return null;
    }
  }

  Future<void> saveNormal(SavedWindowBounds bounds) async {
    if (!bounds.isValid) return;
    try {
      final sp = await SharedPreferences.getInstance();
      await sp.setString(normalBoundsKey, bounds.encode());
    } catch (_) {
      // Optional desktop preference: never block window lifecycle.
    }
  }

  Future<SavedWindowBounds?> loadMini(DesktopMiniWindowMode mode) async {
    final key = _keyForMini(mode);
    if (key == null) return null;
    try {
      final sp = await SharedPreferences.getInstance();
      return SavedWindowBounds.tryDecode(sp.getString(key));
    } catch (_) {
      return null;
    }
  }

  Future<void> saveMini(
    DesktopMiniWindowMode mode,
    SavedWindowBounds bounds,
  ) async {
    final key = _keyForMini(mode);
    if (key == null || !bounds.isValid) return;
    try {
      final sp = await SharedPreferences.getInstance();
      await sp.setString(key, bounds.copyWith(maximized: false).encode());
    } catch (_) {
      // Optional desktop preference: never block window lifecycle.
    }
  }
}
