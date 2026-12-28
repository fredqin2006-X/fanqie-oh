import 'dart:ui' as ui;

import 'package:flutter/rendering.dart';
import 'package:flutter/widgets.dart';

import 'app_locale_service.dart';
import 'reader_content_config.dart';

/// Walks the Flutter render tree to convert [RenderParagraph] spans to
/// Traditional Chinese when [AppLocaleService.instance.isTraditionalChinese] is
/// active, and cleanly restores the original spans when switched back.
///
/// [RenderEditable] (editable text fields) is intentionally skipped so user
/// input, URLs, regular expressions, and API keys are never mutated.
class TraditionalChineseRenderConverter {
  TraditionalChineseRenderConverter._();

  static final TraditionalChineseRenderConverter instance =
      TraditionalChineseRenderConverter._();

  final Expando<InlineSpan> _convertedSpans = Expando<InlineSpan>(
    'tcConvertedSpan',
  );
  final Expando<InlineSpan> _originalSpans = Expando<InlineSpan>(
    'tcOriginalSpan',
  );

  bool _hasConvertedAny = false;

  bool get hasConvertedAny => _hasConvertedAny;

  /// Converts or restores all [RenderParagraph] nodes under [roots].
  /// Returns `true` if at least one [RenderParagraph] span was updated.
  bool syncRenderViews(Iterable<RenderObject> roots) {
    final isTraditional = AppLocaleService.instance.isTraditionalChinese;
    if (isTraditional) {
      if (!ReaderChineseConverter.isLoaded) return false;
      var changed = false;
      for (final root in roots) {
        if (_convertSubtree(root)) changed = true;
      }
      return changed;
    }

    if (!_hasConvertedAny) return false;
    var changed = false;
    for (final root in roots) {
      if (_restoreSubtree(root)) changed = true;
    }
    _hasConvertedAny = false;
    return changed;
  }

  /// Convenience wrapper for a single render tree root (used in tests).
  bool syncRenderTree(RenderObject root) => syncRenderViews([root]);

  bool _convertSubtree(RenderObject root) {
    var changed = false;
    void visit(RenderObject object) {
      if (!object.attached) return;
      if (object is RenderEditable) return;
      if (object is RenderParagraph) {
        final current = object.text;
        if (!identical(current, _convertedSpans[object])) {
          final converted = AppLocaleService.instance.convertSpan(current);
          if (!identical(converted, current)) {
            _originalSpans[object] = current;
            _convertedSpans[object] = converted;
            object.text = converted;
            _hasConvertedAny = true;
            changed = true;
          } else {
            _originalSpans[object] = null;
            _convertedSpans[object] = current;
          }
        }
      }
      object.visitChildren(visit);
    }

    visit(root);
    return changed;
  }

  bool _restoreSubtree(RenderObject root) {
    var changed = false;
    void visit(RenderObject object) {
      if (!object.attached) return;
      if (object is RenderEditable) return;
      if (object is RenderParagraph) {
        if (identical(object.text, _convertedSpans[object])) {
          final original = _originalSpans[object];
          if (original != null) {
            object.text = original;
            changed = true;
          }
        }
        _originalSpans[object] = null;
        _convertedSpans[object] = null;
      }
      object.visitChildren(visit);
    }

    visit(root);
    return changed;
  }
}

/// Root [PipelineOwner] that converts/restores [RenderParagraph] spans both
/// before the initial layout pass and immediately after layout (to catch
/// lazily-built [SliverList] / [LayoutBuilder] children before paint).
///
/// 空闲帧（整棵 PipelineOwner 树都没有待布局节点）直接跳过转换扫描：
/// drawFrame 每帧都会调用 [flushLayout]，没有布局工作时无需做两次全树 DFS。
/// 注意 [RenderView] 挂在子 [PipelineOwner] 上，它们自己的
/// [nodesNeedingLayout] 不会汇总到根节点的列表里，必须沿
/// [visitChildren] 逐层检查。
///
/// 转换状态也会脱离布局独立变化（繁中字典异步加载完成、语言切换），这些
/// 只发通知、不一定产生布局脏节点；[conversionInvalidation] 变化后即使没有
/// 待布局节点也要再扫描一次，避免界面停留在未转换的文案上。
final class TraditionalChineseRootPipelineOwner extends PipelineOwner {
  TraditionalChineseRootPipelineOwner(
    this._syncRenderViews, {
    this.conversionInvalidation,
  }) : super(onSemanticsUpdate: _onSemanticsUpdate) {
    conversionInvalidation?.addListener(_onConversionInvalidated);
  }

  final bool Function() _syncRenderViews;
  final Listenable? conversionInvalidation;
  bool _conversionDirty = false;

  void _onConversionInvalidated() {
    _conversionDirty = true;
  }

  @override
  void dispose() {
    conversionInvalidation?.removeListener(_onConversionInvalidated);
    super.dispose();
  }

  bool _hasPendingLayout() {
    if (nodesNeedingLayout.isNotEmpty) return true;
    var pending = false;
    void visit(PipelineOwner child) {
      if (pending) return;
      if (child.nodesNeedingLayout.isNotEmpty) {
        pending = true;
        return;
      }
      child.visitChildren(visit);
    }

    visitChildren(visit);
    return pending;
  }

  @override
  void flushLayout() {
    final needsSync = _conversionDirty || _hasPendingLayout();
    if (!needsSync) {
      super.flushLayout();
      return;
    }
    _conversionDirty = false;
    // 先转换已有段落，使其按繁体文本只布局一次。
    _syncRenderViews();
    super.flushLayout();
    // 布局期间懒构建的段落再补扫一次；有变更才重新布局，避免闪烁。
    if (_syncRenderViews()) {
      super.flushLayout();
    }
  }

  static void _onSemanticsUpdate(ui.SemanticsUpdate _) {
    assert(false);
  }
}

/// Production [WidgetsFlutterBinding] that runs
/// [TraditionalChineseRenderConverter] inside the layout phase before paint so
/// static, rebuilt, and lazily-built UI renders in Traditional Chinese on the
/// very first frame without flicker.
class AppWidgetsFlutterBinding extends WidgetsFlutterBinding {
  static WidgetsBinding ensureInitialized() {
    try {
      return WidgetsBinding.instance;
    } catch (_) {
      AppWidgetsFlutterBinding();
      return WidgetsBinding.instance;
    }
  }

  @override
  PipelineOwner createRootPipelineOwner() {
    return TraditionalChineseRootPipelineOwner(
      () => TraditionalChineseRenderConverter.instance.syncRenderViews(
        renderViews,
      ),
      conversionInvalidation: Listenable.merge([
        AppLocaleService.instance.preference,
        AppLocaleService.instance.dictionaryRevision,
      ]),
    );
  }
}
