part of '../reader_page.dart';

typedef _ReaderSettingsAction = Future<void> Function();

String _desktopEngineLabel(ListenEngine value) => switch (value) {
  ListenEngine.smart => '智能朗读',
  ListenEngine.system => '系统朗读',
  ListenEngine.http => 'HTTP 朗读',
};

extension _DesktopReaderPreferences on _ReaderPageState {
  Future<void> _showDesktopQuickLayout(BuildContext anchor) {
    final target = anchor.findRenderObject();
    return _showDesktopPanel(
      anchor: target is RenderBox && target.hasSize
          // Dialog coordinates start below the Windows caption.
          ? target.localToGlobal(
              target.size.center(Offset.zero),
              ancestor: Navigator.of(
                anchor,
                rootNavigator: true,
              ).overlay?.context.findRenderObject(),
            )
          : Offset.zero,
    );
  }

  Future<void> _showDesktopSettings({int section = 0}) =>
      _showDesktopPanel(section: section);

  // Hand off to existing routes *after* the outer dialog releases ownership.
  // The quick panel stays over the reader while a slider previews a reflow.
  Future<void> _showDesktopPanel({Offset? anchor, int section = 0}) async {
    if (!_preferencesReady || !mounted || _readerPanelOpen) return;
    _pauseAutoTurn();
    _readerPanelOpen = true;
    _ReaderSettingsAction? next;
    try {
      next = await showDialog<_ReaderSettingsAction>(
        context: context,
        barrierColor: anchor == null ? Colors.black45 : Colors.transparent,
        builder: (_) => _DesktopSettingsPanel(
          reader: this,
          anchor: anchor,
          section: section,
        ),
      );
    } finally {
      if (mounted) {
        _setSettingsPreview(false);
        _releaseReaderPanelIfCurrent();
        _maybeEinkRefresh();
        await _savePreferences();
      }
    }
    if (mounted) {
      if (next != null) {
        _readerPanelOpen = false;
        await next();
      }
      if (mounted && _routeCurrent) _desktopFocusNode.requestFocus();
    }
  }

  ListenEngine? get _desktopListeningEngine {
    if (_defaultListenEngineIsHttp) return ListenEngine.http;
    if (_defaultListenEngineIsSystem) return ListenEngine.system;
    // A local file has no upstream recording. On desktops without a
    // system voice the user must explicitly opt into HTTP narration.
    return widget.localOnly ? null : ListenEngine.smart;
  }

  Future<void> _chooseDesktopListeningEngine() async {
    final current = _desktopListeningEngine;
    final preset = _effectivePreset;
    final ownPanel = !_readerPanelOpen;
    if (ownPanel) {
      _pauseAutoTurn();
      _readerPanelOpen = true;
    }
    try {
      final selection = await showDialog<ListenEngine>(
        context: context,
        builder: (context) => Theme(
          data: preset.theme(Theme.of(context)),
          child: SimpleDialog(
            title: const Text('听书方式'),
            children: [
              for (final engine in ListenEngine.values)
                if ((engine != ListenEngine.system || supportsSystemTts) &&
                    (engine != ListenEngine.smart || !widget.localOnly))
                  ListTile(
                    title: Text(_desktopEngineLabel(engine)),
                    subtitle: Text(switch (engine) {
                      ListenEngine.smart => '使用作品自带音频',
                      ListenEngine.system => '使用设备的朗读引擎',
                      ListenEngine.http => '使用自定义在线朗读规则',
                    }),
                    trailing: engine == current
                        ? const Icon(LucideIcons.check)
                        : null,
                    onTap: () => Navigator.of(context).pop(engine),
                  ),
            ],
          ),
        ),
      );
      if (selection == null || !mounted) return;
      await AudioPreferences.instance.setListenEngine(selection);
      if (mounted) _setState(() {});
    } finally {
      if (ownPanel) _releaseReaderPanelIfCurrent();
    }
  }
}

class _DesktopSettingsPanel extends StatefulWidget {
  const _DesktopSettingsPanel({
    required this.reader,
    required this.anchor,
    required this.section,
  });

  final _ReaderPageState reader;
  final Offset? anchor;
  final int section;

  @override
  State<_DesktopSettingsPanel> createState() => _DesktopSettingsPanelState();
}

class _DesktopSettingsPanelState extends State<_DesktopSettingsPanel> {
  static const _categories = [
    ('外观与排版', LucideIcons.type),
    ('翻页与操作', LucideIcons.mouse),
    ('阅读辅助', LucideIcons.headphones),
    ('正文处理', LucideIcons.file_text),
    ('工具栏自定义', LucideIcons.panels_top_left),
  ];
  static const _top = {
    'desktopSearch': ('全书搜索', true),
    'desktopDownload': ('下载', true),
    'desktopBubbles': ('段评气泡', true),
    'desktopShare': ('分享', false),
    'desktopMini': ('迷你窗', false),
  };
  static const _bottom = {
    'auto': '自动阅读',
    'listen': '听书',
    'style': 'Aa',
    'settings': '设置',
  };

  late int _section = widget.section;
  late final _ReaderPageState reader = widget.reader;
  ReaderPreferences get prefs => reader._preferences;
  ReaderMenuSettings get menu => reader._menuSettings;
  ReaderThemePreset get preset => reader._effectivePreset;
  ReaderThemePalette get palette => preset.paletteOf(context);
  bool get quick => widget.anchor != null;
  bool get alive => mounted && reader.mounted;
  bool get locked =>
      einkModeNotifier.value || oledActive() || ThemeColors.of(context) != null;

  void _refresh() {
    if (alive) setState(() {});
  }

  void _apply(ReaderPreferences value) {
    if (!alive) return;
    reader._previewPreferences(value);
    _refresh();
  }

  void _update(Map<String, dynamic> fields) {
    reader._changeMenuSettings(menu.update(fields));
    _refresh();
  }

  void _width(double value) {
    reader._setDesktopPageWidth(value);
    _refresh();
  }

  void _go(_ReaderSettingsAction action) => Navigator.of(context).pop(action);

  Future<void> _font() async {
    final selected = await showReaderFontPicker(
      context: context,
      preset: preset,
      currentPath: prefs.fontPath,
      currentName: prefs.fontName,
      onPickFont: reader._pickFont,
      currentBuiltinSerif: prefs.builtinSerifFont,
    );
    if (!alive || selected == null) return;
    _apply(
      prefs.copyWith(
        fontPath: selected.path,
        fontName: selected.name,
        builtinSerifFont: selected.builtinSerif,
      ),
    );
  }

  void _paper(ReaderThemePreset choice) {
    final suffix = choice.isDark
        ? 'Night'
        : choice.isEink
        ? 'EInk'
        : '';
    _apply(
      prefs.copyWith(
        themePreset: choice,
        clearCustomBackground: true,
        useCustomImage: false,
        style: prefs.style.remove(['textColor$suffix']).update({
          'bgType$suffix': 0,
          'bgStr$suffix':
              '#${choice.backgroundColor.toARGB32().toRadixString(16).padLeft(8, '0')}',
          'textAccentColor$suffix':
              '#${choice.accentColor.toARGB32().toRadixString(16).padLeft(8, '0')}',
        }),
      ),
    );
  }

  Future<void> _tapZones() async {
    final zones = await showReaderTapZoneEditor(
      context: context,
      initialZones: prefs.tapZones,
      preset: preset,
    );
    if (alive && zones != null) _apply(prefs.copyWith(tapZones: zones));
  }

  Future<void> _voice() async {
    final choice = await showDefaultVoicePicker(context: context);
    if (!alive || choice == null) return;
    try {
      await AudioPreferences.instance.setDefaultVoice(choice);
      _refresh();
    } catch (_) {
      if (alive) reader._showMessage('音色保存失败');
    }
  }

  Future<void> _replace(bool enabled) async {
    try {
      await ReaderStyleStore.instance.updateBook(reader.widget.bookId, {
        'useReplaceRule': enabled,
      });
      if (!alive) return;
      _refresh();
      await reader._reloadReaderContentSettings();
    } catch (_) {
      if (alive) reader._showMessage('替换规则更新失败');
    }
  }

  Future<void> _reset() async {
    final name = quick ? '快速排版' : _categories[_section].$1;
    final ok = await showDialog<bool>(
      context: context,
      builder: (context) => AlertDialog(
        title: Text('重置$name？'),
        content: Text(
          _section == 2
              ? '恢复自动阅读和朗读跟随的默认值，保留听书方式和音色。'
              : '仅恢复本面板的设置，保留已导入的资源和书籍数据。',
        ),
        actions: [
          TextButton(
            onPressed: () => Navigator.pop(context),
            child: const Text('取消'),
          ),
          FilledButton(
            onPressed: () => Navigator.pop(context, true),
            child: const Text('恢复默认'),
          ),
        ],
      ),
    );
    if (!alive || ok != true) return;
    const d = ReaderPreferences();
    switch (_section) {
      case 0:
        _apply(
          prefs.copyWith(
            fontPath: '',
            fontName: '',
            builtinSerifFont: d.builtinSerifFont,
            fontSize: d.fontSize,
            lineHeight: d.lineHeight,
            paragraphSpacing: d.paragraphSpacing,
            fontWeight: quick ? null : d.fontWeight,
            titleAlignment: quick ? null : d.titleAlignment,
            justifyText: quick ? null : d.justifyText,
            firstLineIndent: quick ? null : d.firstLineIndent,
            style: quick ? null : prefs.style.remove(['paragraphIndent']),
          ),
        );
        _width(1040);
        if (!locked) _paper(d.themePreset);
      case 1:
        _apply(
          prefs.copyWith(
            pageMode: d.pageMode,
            pageTurnStyle: d.pageTurnStyle,
            instantSwipeTurn: d.instantSwipeTurn,
            columnMode: d.columnMode,
            style: prefs.style.remove(['doubleHorizontalPage']),
            textLayoutMode: d.textLayoutMode,
            scrollChapterMode: d.scrollChapterMode,
            continuousReading: d.continuousReading,
            tapZones: d.tapZones,
          ),
        );
      case 2:
        _apply(
          prefs.copyWith(
            autoTurnSeconds: d.autoTurnSeconds,
            autoReadPageMode: d.autoReadPageMode,
            listeningFollow: d.listeningFollow,
            narrationHighlight: d.narrationHighlight,
          ),
        );
      case 3:
        _apply(
          prefs.copyWith(
            showParagraphBubbles: d.showParagraphBubbles,
            paragraphCommentCount: d.paragraphCommentCount,
            commentReplyBatchCount: d.commentReplyBatchCount,
            paragraphCommentImageMode: d.paragraphCommentImageMode,
          ),
        );
        await _replace(true);
      case 4:
        _update({
          for (final entry in _top.entries) entry.key: entry.value.$2,
          'desktopOrder': _bottom.keys.toList(),
          'desktopLabels': 'auto',
          'desktopAutoHide': true,
        });
    }
  }

  @override
  Widget build(BuildContext context) {
    if (!reader.mounted) return const SizedBox.shrink();
    final theme = preset.theme(Theme.of(context));
    return Theme(
      data: theme,
      child: LayoutBuilder(
        builder: (context, box) {
          final width = math.min(
            quick ? 414.0 : 980.0,
            math.max(1.0, box.maxWidth - 24),
          );
          final height = math.max(1.0, box.maxHeight - 24);
          final anchor = widget.anchor;
          final child = Material(
            key: ValueKey(
              quick ? 'desktop-quick-layout' : 'desktop-settings-center',
            ),
            elevation: 12,
            color: palette.panelColor,
            clipBehavior: Clip.antiAlias,
            shape: RoundedRectangleBorder(
              borderRadius: BorderRadius.circular(16),
              side: BorderSide(color: palette.borderColor),
            ),
            child: quick
                ? SingleChildScrollView(child: _quick())
                : _center(width),
          );
          if (anchor == null) {
            return Center(
              child: SizedBox(
                width: width,
                height: math.min(652.0, height),
                child: child,
              ),
            );
          }
          final bottom = anchor == Offset.zero
              ? 56.0
              : (box.maxHeight - anchor.dy + 34).clamp(
                  12.0,
                  math.max(12.0, box.maxHeight - 260),
                );
          final left = (anchor.dx - width * .76).clamp(
            12.0,
            math.max(12.0, box.maxWidth - width - 12),
          );
          return Stack(
            children: [
              Positioned(
                left: left.toDouble(),
                bottom: bottom.toDouble(),
                width: width,
                child: ConstrainedBox(
                  constraints: BoxConstraints(
                    maxHeight: math.max(1.0, box.maxHeight - bottom - 12),
                  ),
                  child: child,
                ),
              ),
            ],
          );
        },
      ),
    );
  }

  Widget _head(String name, {bool close = false}) => Row(
    children: [
      Expanded(
        child: Text(
          name,
          style: TextStyle(
            color: palette.textColor,
            fontSize: quick ? 18 : 19,
            fontWeight: FontWeight.w600,
          ),
        ),
      ),
      TextButton.icon(
        onPressed: _reset,
        style: TextButton.styleFrom(foregroundColor: palette.mutedTextColor),
        icon: const Icon(LucideIcons.rotate_ccw, size: 15),
        label: Text(quick ? '恢复默认' : '恢复本页默认'),
      ),
      if (close)
        IconButton(
          tooltip: '关闭阅读设置',
          onPressed: () => Navigator.pop(context),
          icon: const Icon(LucideIcons.x, size: 19),
        ),
    ],
  );

  Widget _center(double width) {
    final wide = width >= 720;
    final panel = switch (_section) {
      0 => _appearance(),
      1 => _turning(),
      2 => _assist(),
      3 => _content(),
      _ => _customize(),
    };
    return Row(
      crossAxisAlignment: CrossAxisAlignment.stretch,
      children: [
        if (wide)
          SizedBox(
            width: width >= 880 ? 218 : 178,
            child: Material(
              color: palette.backgroundColor,
              shape: Border(right: BorderSide(color: palette.borderColor)),
              child: ListView(
                padding: const EdgeInsets.all(14),
                children: [
                  Padding(
                    padding: const EdgeInsets.fromLTRB(14, 10, 0, 24),
                    child: Text(
                      '阅读设置',
                      style: TextStyle(
                        color: palette.textColor,
                        fontSize: 20,
                        fontWeight: FontWeight.w600,
                      ),
                    ),
                  ),
                  for (final (i, entry) in _categories.indexed)
                    ListTile(
                      dense: true,
                      selected: i == _section,
                      titleTextStyle: Theme.of(context).textTheme.bodyMedium,
                      shape: RoundedRectangleBorder(
                        borderRadius: BorderRadius.circular(9),
                      ),
                      selectedTileColor: palette.accentColor.withValues(
                        alpha: .14,
                      ),
                      selectedColor: palette.accentColor,
                      contentPadding: const EdgeInsets.symmetric(
                        horizontal: 12,
                      ),
                      minLeadingWidth: 18,
                      leading: Icon(entry.$2, size: 18),
                      title: Text(
                        entry.$1,
                        style: const TextStyle(fontSize: 15),
                      ),
                      onTap: () => setState(() => _section = i),
                    ),
                ],
              ),
            ),
          ),
        Expanded(
          child: Column(
            children: [
              Padding(
                padding: EdgeInsets.fromLTRB(wide ? 30 : 14, 12, 12, 10),
                child: _head(
                  wide ? _categories[_section].$1 : '阅读设置',
                  close: true,
                ),
              ),
              Divider(height: 1, color: palette.borderColor),
              Expanded(
                child: ListView(
                  key: ValueKey('desktop-settings-$_section'),
                  padding: EdgeInsets.symmetric(
                    horizontal: wide ? 30 : 16,
                    vertical: 14,
                  ),
                  children: [
                    if (!wide)
                      _select(_section, {
                        for (final (i, entry) in _categories.indexed)
                          i: entry.$1,
                      }, (v) => setState(() => _section = v)),
                    ...panel,
                  ],
                ),
              ),
            ],
          ),
        ),
      ],
    );
  }

  Widget _title(String title, IconData icon) => Padding(
    padding: const EdgeInsets.only(top: 12, bottom: 4),
    child: Row(
      children: [
        Icon(icon, size: 17, color: palette.accentColor),
        const SizedBox(width: 8),
        Expanded(
          child: Text(
            title,
            style: TextStyle(
              color: palette.accentColor,
              fontSize: 16,
              fontWeight: FontWeight.w600,
            ),
          ),
        ),
      ],
    ),
  );

  Widget _row(
    String title,
    Widget control, {
    String? hint,
    bool border = true,
  }) => Container(
    constraints: const BoxConstraints(minHeight: 58),
    decoration: BoxDecoration(
      border: border
          ? Border(bottom: BorderSide(width: .65, color: palette.borderColor))
          : null,
    ),
    padding: const EdgeInsets.symmetric(vertical: 8),
    child: LayoutBuilder(
      builder: (context, box) {
        final label = Column(
          mainAxisSize: MainAxisSize.min,
          crossAxisAlignment: CrossAxisAlignment.start,
          children: [
            Text(
              title,
              style: TextStyle(fontSize: 15, color: palette.textColor),
            ),
            if (hint != null)
              Text(
                hint,
                style: TextStyle(fontSize: 13, color: palette.mutedTextColor),
              ),
          ],
        );
        if (box.maxWidth < 400 && control is! Switch) {
          return Column(
            crossAxisAlignment: CrossAxisAlignment.start,
            children: [label, const SizedBox(height: 6), control],
          );
        }
        return Row(
          children: [
            Expanded(child: label),
            const SizedBox(width: 8),
            ConstrainedBox(
              constraints: BoxConstraints(maxWidth: box.maxWidth * .66),
              child: control,
            ),
          ],
        );
      },
    ),
  );

  Widget _select<T>(
    T value,
    Map<T, String> names,
    ValueChanged<T> change, {
    double width = 178,
  }) => Container(
    width: width,
    padding: const EdgeInsets.symmetric(horizontal: 12, vertical: 2),
    decoration: BoxDecoration(
      color: palette.fieldColor,
      borderRadius: BorderRadius.circular(7),
    ),
    child: DropdownButtonHideUnderline(
      child: DropdownButton<T>(
        value: names.containsKey(value) ? value : names.keys.first,
        isExpanded: true,
        isDense: true,
        icon: const Icon(LucideIcons.chevron_down, size: 15),
        dropdownColor: palette.panelColor,
        alignment: AlignmentDirectional.centerStart,
        style: Theme.of(context).textTheme.bodyMedium?.copyWith(
          color: palette.textColor,
          fontSize: 14,
        ),
        items: [
          for (final e in names.entries)
            DropdownMenuItem(
              value: e.key,
              child: Text(e.value, overflow: TextOverflow.ellipsis),
            ),
        ],
        onChanged: (v) {
          if (v != null) change(v);
        },
      ),
    ),
  );

  Widget _segments<T>(T value, Map<T, String> names, ValueChanged<T> change) =>
      Material(
        color: palette.fieldColor,
        borderRadius: BorderRadius.circular(8),
        child: Padding(
          padding: const EdgeInsets.all(3),
          child: Wrap(
            children: [
              for (final e in names.entries)
                TextButton(
                  onPressed: () => change(e.key),
                  style: TextButton.styleFrom(
                    minimumSize: const Size(54, 30),
                    tapTargetSize: MaterialTapTargetSize.shrinkWrap,
                    shape: RoundedRectangleBorder(
                      borderRadius: BorderRadius.circular(6),
                    ),
                    foregroundColor: e.key == value
                        ? palette.accentColor
                        : palette.textColor,
                    backgroundColor: e.key == value
                        ? palette.accentColor.withValues(alpha: .14)
                        : null,
                  ),
                  child: Text(e.value),
                ),
            ],
          ),
        ),
      );

  Widget _toggle(
    String title,
    bool value,
    ValueChanged<bool> change, {
    String? hint,
  }) => _row(
    title,
    Switch(
      value: value,
      onChanged: change,
      activeTrackColor: palette.accentColor,
    ),
    hint: hint,
  );

  Widget _link(String text, VoidCallback action) => TextButton(
    onPressed: action,
    style: TextButton.styleFrom(foregroundColor: palette.textColor),
    child: Row(
      mainAxisSize: MainAxisSize.min,
      children: [
        Flexible(child: Text(text, overflow: TextOverflow.ellipsis)),
        const SizedBox(width: 6),
        Icon(
          LucideIcons.chevron_right,
          size: 16,
          color: palette.mutedTextColor,
        ),
      ],
    ),
  );

  Widget _range(
    String name,
    double value,
    double min,
    double max,
    double step,
    String label,
    ValueChanged<double> change,
  ) {
    final divisions = ((max - min) / step).round();
    void move(double n) =>
        change((min + ((n - min) / step).round() * step).clamp(min, max));
    Widget button(bool plus) => IconButton(
      constraints: const BoxConstraints.tightFor(width: 32, height: 34),
      padding: EdgeInsets.zero,
      tooltip: plus ? '增大$name' : '减小$name',
      icon: Icon(plus ? LucideIcons.plus : LucideIcons.minus, size: 15),
      onPressed: (plus ? value >= max : value <= min)
          ? null
          : () => move(value + (plus ? step : -step)),
    );
    final count = Container(
      width: 126,
      decoration: BoxDecoration(
        color: palette.fieldColor,
        borderRadius: BorderRadius.circular(7),
      ),
      child: Row(
        children: [
          button(false),
          Expanded(
            child: Center(
              child: FittedBox(
                fit: BoxFit.scaleDown,
                child: Text(label, style: const TextStyle(fontSize: 14)),
              ),
            ),
          ),
          button(true),
        ],
      ),
    );
    if (!quick) return count;
    return SizedBox(
      height: 49,
      child: LayoutBuilder(
        builder: (context, box) => Row(
          children: [
            SizedBox(width: 52, child: Text(name)),
            if (box.maxWidth > 256) ...[
              Expanded(
                child: SliderTheme(
                  data: SliderTheme.of(context).copyWith(
                    padding: const EdgeInsets.symmetric(horizontal: 8),
                    trackHeight: 2.5,
                    showValueIndicator: ShowValueIndicator.never,
                    tickMarkShape: SliderTickMarkShape.noTickMark,
                    thumbShape: const RoundSliderThumbShape(
                      enabledThumbRadius: 6.5,
                      elevation: 0,
                    ),
                  ),
                  child: Slider(
                    key: ValueKey('desktop-slider-$name'),
                    value: value.clamp(min, max),
                    min: min,
                    max: max,
                    divisions: divisions,
                    onChangeStart: (_) => reader._setSettingsPreview(true),
                    onChanged: move,
                    onChangeEnd: (_) => reader._setSettingsPreview(false),
                  ),
                ),
              ),
              const SizedBox(width: 16),
            ] else
              const Spacer(),
            count,
          ],
        ),
      ),
    );
  }

  Widget _size() => _range(
    '字号',
    prefs.fontSize,
    ReaderPreferences.minFontSize,
    ReaderPreferences.maxFontSize,
    1,
    prefs.fontSize.round().toString(),
    (n) => _apply(prefs.copyWith(fontSize: n)),
  );
  Widget _line() => _range(
    '行距',
    prefs.lineHeight,
    0,
    2.5,
    .1,
    '${prefs.lineHeight.toStringAsFixed(1)} 倍',
    (n) => _apply(prefs.copyWith(lineHeight: n)),
  );
  // ReaderLayoutSpec measures paragraph spacing in tenths of the glyph height.
  Widget _paragraph() => _range(
    '段距',
    prefs.paragraphSpacing,
    0,
    20,
    1,
    '${(prefs.paragraphSpacing / 10).toStringAsFixed(1)} 字高',
    (n) => _apply(prefs.copyWith(paragraphSpacing: n)),
  );
  Widget _pageWidth() => _range(
    '行宽',
    reader._desktopPageWidth,
    480,
    1600,
    20,
    '${reader._desktopPageWidth.round()} px',
    _width,
  );

  Widget _fontButton() => Material(
    color: palette.fieldColor,
    borderRadius: BorderRadius.circular(7),
    child: InkWell(
      onTap: _font,
      borderRadius: BorderRadius.circular(7),
      child: Padding(
        padding: const EdgeInsets.symmetric(horizontal: 12, vertical: 8),
        child: Row(
          children: [
            Expanded(
              child: Text(
                prefs.builtinSerifFont
                    ? '内置宋体'
                    : prefs.fontName.isEmpty
                    ? '系统字体'
                    : prefs.fontName,
                overflow: TextOverflow.ellipsis,
              ),
            ),
            const Icon(LucideIcons.chevron_down, size: 15),
          ],
        ),
      ),
    ),
  );

  Widget _swatches() {
    if (locked) return const Text('背景跟随应用主题');
    final image =
        prefs.useCustomImage ||
        prefs.activeBackgroundType > 0 ||
        prefs.customBackgroundColor != null;
    return Wrap(
      spacing: 8,
      runSpacing: 5,
      crossAxisAlignment: WrapCrossAlignment.center,
      children: [
        for (final choice in [
          ReaderThemePreset.light,
          ReaderThemePreset.parchment,
          ReaderThemePreset.eyeCare,
          ReaderThemePreset.mistBlue,
          ReaderThemePreset.dark,
        ])
          Tooltip(
            message: choice.label,
            child: InkResponse(
              onTap: () => _paper(choice),
              child: Container(
                key: ValueKey('desktop-paper-${choice.name}'),
                width: 34,
                height: 34,
                padding: const EdgeInsets.all(2),
                decoration: BoxDecoration(
                  shape: BoxShape.circle,
                  border: Border.all(
                    color: !image && choice == preset
                        ? palette.accentColor
                        : Colors.transparent,
                    width: 1.6,
                  ),
                ),
                child: DecoratedBox(
                  decoration: BoxDecoration(
                    shape: BoxShape.circle,
                    color: choice.backgroundColor,
                    border: Border.all(color: palette.borderColor, width: .8),
                  ),
                  child: !image && choice == preset
                      ? Icon(
                          LucideIcons.check,
                          size: 15,
                          color: choice.textColor,
                        )
                      : null,
                ),
              ),
            ),
          ),
        IconButton(
          padding: EdgeInsets.zero,
          constraints: const BoxConstraints.tightFor(width: 34, height: 34),
          icon: const Icon(LucideIcons.image, size: 17),
          tooltip: '自定义背景和样式',
          onPressed: () => _go(
            () => reader._showAppearanceSettings(
              section: ReaderSettingsSection.appearance,
            ),
          ),
        ),
      ],
    );
  }

  Widget _quick() {
    Widget label(String name, Widget child) => Row(
      children: [
        SizedBox(width: 52, child: Text(name)),
        Expanded(child: child),
      ],
    );
    return Padding(
      padding: const EdgeInsets.fromLTRB(22, 12, 22, 10),
      child: DefaultTextStyle.merge(
        style: TextStyle(fontSize: 15, color: palette.textColor),
        child: Column(
          mainAxisSize: MainAxisSize.min,
          children: [
            _head('快速排版'),
            const SizedBox(height: 11),
            label('字体', _fontButton()),
            const SizedBox(height: 6),
            _size(),
            _line(),
            _paragraph(),
            _pageWidth(),
            const SizedBox(height: 7),
            label('背景', _swatches()),
            Divider(height: 23, color: palette.borderColor),
            TextButton(
              onPressed: () => _go(() => reader._showDesktopSettings()),
              child: Row(
                children: [
                  const Icon(LucideIcons.sliders_horizontal, size: 17),
                  const SizedBox(width: 9),
                  const Text('进阶排版'),
                  const Spacer(),
                  Text(
                    '外观与排版',
                    style: TextStyle(color: palette.mutedTextColor),
                  ),
                  const Icon(LucideIcons.chevron_right, size: 16),
                ],
              ),
            ),
          ],
        ),
      ),
    );
  }

  List<Widget> _appearance() => [
    _title('文字与段落', LucideIcons.type),
    _row('正文字体', SizedBox(width: 178, child: _fontButton())),
    _row(
      '字号与字重',
      Wrap(
        spacing: 14,
        runSpacing: 6,
        crossAxisAlignment: WrapCrossAlignment.center,
        children: [
          _size(),
          _select(
            prefs.fontWeight,
            {
              for (int i = 100; i <= 900; i += 100)
                i: switch (i) {
                  400 => '常规',
                  700 => '粗体',
                  _ => i.toString(),
                },
            },
            (v) => _apply(prefs.copyWith(fontWeight: v)),
            width: 118,
          ),
        ],
      ),
    ),
    _row(
      '行距与段距',
      Wrap(spacing: 14, runSpacing: 6, children: [_line(), _paragraph()]),
    ),
    _row(
      '首行缩进',
      _select(
        prefs.paragraphIndentCount,
        {for (int i = 0; i <= 4; i++) i: i == 0 ? '无' : '$i 字'},
        (v) => _apply(
          prefs.copyWith(
            firstLineIndent: v > 0,
            style: prefs.style.update({'paragraphIndent': '　' * v}),
          ),
        ),
      ),
    ),
    _toggle(
      '两端对齐',
      prefs.justifyText,
      (v) => _apply(prefs.copyWith(justifyText: v)),
    ),
    _title('页面与配色', LucideIcons.palette),
    _row('正文行宽', _pageWidth(), hint: '窗口变窄时保留字号，自动换行'),
    _row('背景', _swatches()),
    _row(
      '标题样式',
      _segments(prefs.titleAlignment, const {
        ReaderTitleAlignment.start: '左对齐',
        ReaderTitleAlignment.center: '居中',
        ReaderTitleAlignment.hidden: '隐藏',
      }, (v) => _apply(prefs.copyWith(titleAlignment: v))),
    ),
    _row(
      '高级样式',
      _link('编辑', () async {
        await showReaderAdvancedStyleSheet(
          context,
          preferences: reader._preferences,
          onChanged: _apply,
          onPickImage: reader._pickBackgroundImage,
          onPickFont: reader._pickFont,
        );
      }),
    ),
    _row(
      '阅读预设',
      _link('管理预设', () async {
        await showReaderPresetsSheet(
          context,
          bookId: reader.widget.bookId,
          preferences: reader._preferences,
          onChanged: _apply,
        );
      }),
    ),
    _row(
      '亮度、背景与文字颜色',
      _link(
        '调整外观',
        () => _go(
          () => reader._showAppearanceSettings(
            section: ReaderSettingsSection.appearance,
          ),
        ),
      ),
    ),
  ];

  List<Widget> _turning() {
    final columns = switch (prefs.style.integer('doubleHorizontalPage', -1)) {
      0 => ReaderColumnMode.single,
      1 => ReaderColumnMode.dual,
      2 || 3 => ReaderColumnMode.auto,
      _ => prefs.columnMode,
    };
    return [
      _title('页面', LucideIcons.book_open),
      _row(
        '阅读模式',
        _segments(prefs.pageMode, const {
          ReaderPageMode.paged: '翻页',
          ReaderPageMode.scroll: '滚动',
        }, (v) => _apply(prefs.copyWith(pageMode: v))),
      ),
      _row(
        '文字方向',
        _segments(prefs.textLayoutMode, const {
          ReaderTextLayoutMode.horizontal: '横排',
          ReaderTextLayoutMode.vertical: '竖排',
        }, (v) => _apply(prefs.copyWith(textLayoutMode: v))),
      ),
      if (prefs.pageMode == ReaderPageMode.paged) ...[
        if (prefs.textLayoutMode == ReaderTextLayoutMode.horizontal)
          _row(
            '分栏',
            _segments(
              columns,
              const {
                ReaderColumnMode.auto: '自动',
                ReaderColumnMode.single: '单栏',
                ReaderColumnMode.dual: '双栏',
              },
              (v) => _apply(
                prefs.copyWith(
                  columnMode: v,
                  style: prefs.style.remove(['doubleHorizontalPage']),
                ),
              ),
            ),
          ),
        _row(
          '翻页动画',
          _select(
            prefs.pageTurnStyle,
            {
              for (final style in ReaderPageTurnStyle.values)
                style: style.label,
            },
            (v) => _apply(
              prefs.copyWith(pageTurnStyle: v, instantSwipeTurn: false),
            ),
          ),
        ),
      ] else ...[
        _row(
          '章节衔接',
          _segments(
            prefs.scrollChapterMode,
            const {
              ReaderScrollChapterMode.joined: '拼接',
              ReaderScrollChapterMode.replace: '切章',
            },
            (v) => _apply(prefs.copyWith(scrollChapterMode: v)),
          ),
        ),
        _toggle(
          '连续阅读',
          prefs.continuousReading,
          (v) => _apply(prefs.copyWith(continuousReading: v)),
        ),
      ],
      _title('鼠标与键盘', LucideIcons.mouse),
      _row('点击区域', _link('调整', _tapZones)),
      _row('上一页 / 下一页', const Text('← / →    或    Page Up / Page Down')),
      _row('正文字号', const Text('Ctrl + 滚轮 或 Ctrl + 加减号，Ctrl + 0 重置')),
      _row('阅读位置后退 / 前进', const Text('Alt + ← / →    或    鼠标侧键')),
      _row('目录 / 迷你窗 / 全屏', const Text('Ctrl+B    /    Ctrl+M    /    F11')),
      _row('翻页与按键', _link('更多设置', () => _go(reader._showReaderPageTurning))),
      _row(
        '其他阅读操作',
        _link(
          '操作设置',
          () => _go(
            () => reader._showAppearanceSettings(
              section: ReaderSettingsSection.operations,
            ),
          ),
        ),
      ),
    ];
  }

  List<Widget> _assist() {
    final engine = reader._desktopListeningEngine;
    final voice = AudioPreferences.instance.defaultVoice.value;
    return [
      _title('自动阅读', LucideIcons.circle_play),
      _row(
        '阅读方式',
        _segments(
          prefs.autoReadPageMode,
          const {
            ReaderAutoReadPageMode.cover: '定时翻页',
            ReaderAutoReadPageMode.scroll: '连续滚动',
          },
          (v) => _apply(prefs.copyWith(autoReadPageMode: v)),
        ),
      ),
      _row(
        '每页时长',
        _select(prefs.autoTurnSeconds, {
          for (final n in readerAutoReadSpeedLevels) n: '$n 秒',
        }, (v) => _apply(prefs.copyWith(autoTurnSeconds: v))),
      ),
      _title('听书', LucideIcons.headphones),
      _row(
        '听书方式',
        _link(
          engine == null ? '选择朗读方式' : _desktopEngineLabel(engine),
          () async {
            await reader._chooseDesktopListeningEngine();
            _refresh();
          },
        ),
      ),
      if (engine == ListenEngine.smart)
        _row(
          '默认音色',
          _link(voice.isAutomatic ? '自动选择' : voice.normalizedTitle, _voice),
        )
      else if (engine != null)
        _row(
          '朗读服务',
          _link('配置', () async {
            await Navigator.of(context).push<void>(
              MaterialPageRoute(
                builder: (_) => engine == ListenEngine.http
                    ? const LegadoHttpTtsPage()
                    : const SystemTtsSettingsPage(),
              ),
            );
            _refresh();
          }),
        ),
      _toggle(
        '跟随朗读翻页',
        prefs.listeningFollow,
        (v) => _apply(prefs.copyWith(listeningFollow: v)),
      ),
      _toggle(
        '高亮朗读内容',
        prefs.narrationHighlight,
        (v) => _apply(prefs.copyWith(narrationHighlight: v)),
      ),
      _row(
        '朗读样式',
        _link(
          '更多设置',
          () => _go(
            () => reader._showAppearanceSettings(
              section: ReaderSettingsSection.listening,
            ),
          ),
        ),
      ),
    ];
  }

  List<Widget> _content() => [
    _title('正文', LucideIcons.file_text),
    _toggle(
      '本书启用正文替换',
      ReaderStyleStore.instance
          .book(reader.widget.bookId)
          .flag('useReplaceRule', true),
      _replace,
    ),
    _row('替换规则', _link('管理', () => _go(reader._showTextReplacement))),
    _row('AI 校对', _link('打开', () => _go(reader._showAiPanel))),
    _row(
      '正文处理',
      _link(
        '更多设置',
        () => _go(() => reader._selectReaderTool(ReaderBottomTool.content)),
      ),
    ),
    _title('段评与配图', LucideIcons.message_circle),
    _row(
      '评论展开方式',
      _segments(
        menu.flag('desktopDockComments'),
        const {false: '底部弹出', true: '右侧栏'},
        (docked) {
          if (!docked) reader._closeDesktopComments();
          _update({'desktopDockComments': docked});
        },
      ),
    ),
    _toggle(
      '正文显示段评气泡',
      prefs.showParagraphBubbles,
      (v) => _apply(prefs.copyWith(showParagraphBubbles: v)),
    ),
    _row(
      '头像和配图',
      _select(
        prefs.paragraphCommentImageMode,
        const {
          ReaderParagraphCommentImageMode.automatic: '自动',
          ReaderParagraphCommentImageMode.show: '显示',
          ReaderParagraphCommentImageMode.hide: '隐藏',
        },
        (v) => _apply(prefs.copyWith(paragraphCommentImageMode: v)),
      ),
    ),
    _row(
      '段评加载数量',
      _range(
        '段评加载数量',
        prefs.paragraphCommentCount.toDouble(),
        1,
        50,
        1,
        prefs.paragraphCommentCount.toString(),
        (v) => _apply(prefs.copyWith(paragraphCommentCount: v.round())),
      ),
    ),
    _row(
      '回复加载数量',
      _range(
        '回复加载数量',
        prefs.commentReplyBatchCount.toDouble(),
        1,
        50,
        1,
        prefs.commentReplyBatchCount.toString(),
        (v) => _apply(prefs.copyWith(commentReplyBatchCount: v.round())),
      ),
    ),
  ];

  List<Widget> _customize() {
    final order = {
      ...menu.strings('desktopOrder').where(_bottom.containsKey),
      ..._bottom.keys,
    }.toList();
    void move(int from, int to) {
      final next = [...order];
      next.insert(to, next.removeAt(from));
      _update({'desktopOrder': next});
    }

    return [
      _title('顶部工具栏', LucideIcons.panel_top),
      for (final e in _top.entries)
        _row(
          e.value.$1,
          _select(menu.flag(e.key, e.value.$2), const {
            true: '显示',
            false: '移入更多',
          }, (v) => _update({e.key: v})),
        ),
      _title('底部工具栏', LucideIcons.panel_bottom),
      _row(
        '进度条',
        _segments(
          menu.text('progressBarBehavior', 'page'),
          const {'page': '本章页码', 'chapter': '全书选章'},
          (v) => _update({'progressBarBehavior': v}),
        ),
      ),
      _row(
        '按钮文字',
        _segments(menu.text('desktopLabels', 'auto'), const {
          'auto': '自动',
          'always': '始终',
          'icons': '仅图标',
        }, (v) => _update({'desktopLabels': v})),
      ),
      _toggle(
        '阅读时自动隐藏',
        menu.flag('desktopAutoHide', true),
        (v) => _update({'desktopAutoHide': v}),
      ),
      _title('按钮顺序', LucideIcons.list),
      for (final (i, id) in order.indexed)
        _row(
          _bottom[id]!,
          Row(
            mainAxisSize: MainAxisSize.min,
            children: [
              IconButton(
                tooltip: '向前移',
                icon: const Icon(LucideIcons.arrow_up, size: 16),
                onPressed: i == 0 ? null : () => move(i, i - 1),
              ),
              IconButton(
                tooltip: '向后移',
                icon: const Icon(LucideIcons.arrow_down, size: 16),
                onPressed: i == order.length - 1 ? null : () => move(i, i + 1),
              ),
            ],
          ),
        ),
      _row(
        '其他菜单与交互',
        _link(
          '更多设置',
          () => _go(() => reader._selectReaderTool(ReaderBottomTool.more)),
        ),
      ),
    ];
  }
}
