import 'package:flutter/material.dart';

import '../../../services/reader_preferences.dart';
import '../../../services/reader_device.dart';
import '../reader_numeric_control.dart';
import 'reader_style_colors.dart';
import '../reader_theme.dart';
import '../reader_value_slider.dart';
import 'reader_settings_widgets.dart';

enum ReaderTypographyCategory { all, font, paragraph, page }

typedef ReaderTypographySliderBuilder =
    Widget Function({
      required String id,
      required String label,
      required double current,
      required double min,
      required double max,
      required int divisions,
      required String Function(double) format,
      required ReaderPreferences Function(ReaderPreferences, double) apply,
    });

/// fqapp's typography limits and persistence with Wenku8 value controls.
/// The host decorates individual controls, keeping their layout during preview.
class ReaderTypographySettings extends StatelessWidget {
  const ReaderTypographySettings({
    super.key,
    required this.value,
    required this.onChanged,
    required this.backgroundLocked,
    this.category = ReaderTypographyCategory.all,
    this.sliderBuilder,
    this.decorate,
    this.onPickTitleFont,
  });

  final ReaderPreferences value;
  final ValueChanged<ReaderPreferences> onChanged;
  final bool backgroundLocked;
  final ReaderTypographyCategory category;
  final ReaderTypographySliderBuilder? sliderBuilder;
  final Widget Function(Widget)? decorate;
  final Future<ReaderFont?> Function()? onPickTitleFont;

  void _apply(ReaderPreferences Function(ReaderPreferences) change) =>
      onChanged(change(value));

  Widget _item(Widget child) => decorate?.call(child) ?? child;

  Widget _slider({
    required String id,
    required String label,
    required double current,
    required double min,
    required double max,
    required int divisions,
    required String Function(double) format,
    required ReaderPreferences Function(ReaderPreferences, double) apply,
  }) {
    Widget control;
    if (sliderBuilder case final builder?) {
      control = builder(
        id: id,
        label: label,
        current: current,
        min: min,
        max: max,
        divisions: divisions,
        format: format,
        apply: apply,
      );
    } else {
      control = Builder(
        builder: (context) {
          final compact = ReaderSettingsFormLayout.isCompact(context);
          final slider = ReaderValueSlider(
            sliderKey: ValueKey(id),
            label: label,
            value: current,
            min: min,
            max: max,
            divisions: divisions,
            format: format,
            inline: compact,
            leading: compact
                ? Text(
                    label,
                    style: TextStyle(
                      fontSize: 14,
                      color: ReaderSettingsTheme.of(context).textColor,
                    ),
                  )
                : null,
            preset: compact ? ReaderSettingsTheme.of(context) : null,
            onPreview: compact
                ? (next) => _apply((prefs) => apply(prefs, next))
                : null,
            onCommitted: (next) => _apply((prefs) => apply(prefs, next)),
          );
          return compact
              ? Padding(
                  padding: EdgeInsets.symmetric(
                    horizontal: ReaderSettingsFormLayout.gutterOf(context),
                    vertical: 2,
                  ),
                  child: slider,
                )
              : Padding(
                  padding: const EdgeInsets.symmetric(horizontal: 12),
                  child: slider,
                );
        },
      );
    }
    return Column(
      children: [
        control,
        _item(
          ReaderNumericControl(
            label: label,
            value: current,
            min: min,
            max: max,
            step: (max - min) / divisions,
            format: format,
            onChanged: (next) => _apply((prefs) => apply(prefs, next)),
          ),
        ),
      ],
    );
  }

  bool _shows(ReaderTypographyCategory target) =>
      category == ReaderTypographyCategory.all || category == target;

  @override
  Widget build(BuildContext context) {
    final compact = ReaderSettingsFormLayout.isCompact(context);
    return Column(
      crossAxisAlignment: CrossAxisAlignment.stretch,
      children: [
        if (_shows(ReaderTypographyCategory.font)) ...[
          if (compact) const ReaderSettingsSectionHeader(title: '文字与标题'),
          _slider(
            id: 'reader-font-size',
            label: '字号',
            current: value.fontSize,
            min: 5,
            max: 50,
            divisions: 45,
            format: (n) => '${n.round()} pt',
            apply: (prefs, n) => prefs.copyWith(fontSize: n),
          ),
          _item(_weightPresets()),
          _item(_weightRow()),
          _slider(
            id: 'reader-letter-spacing',
            label: '字距',
            current: value.letterSpacing,
            min: -0.5,
            max: .5,
            divisions: 100,
            format: (n) => '${n.toStringAsFixed(2)} em',
            apply: (prefs, n) => prefs.copyWith(letterSpacing: n),
          ),
          _slider(
            id: 'reader-title-size',
            label: '标题字号',
            current: value.titleSize - value.fontSize,
            min: 0,
            max: 20,
            divisions: 20,
            format: (n) => '+${n.round()} pt',
            apply: (prefs, n) => prefs.copyWith(titleSize: prefs.fontSize + n),
          ),
          _item(_titleAlignmentRow()),
          if (onPickTitleFont != null)
            _item(
              ListTile(
                title: const Text('标题字体'),
                subtitle: Text(
                  value.style.text('titleFont').isEmpty
                      ? '跟随正文字体'
                      : value.style
                            .text('titleFont')
                            .split(RegExp(r'[/\\]'))
                            .last,
                ),
                trailing: IconButton(
                  icon: const Icon(Icons.restore),
                  tooltip: '跟随正文',
                  onPressed: () => _apply(
                    (p) => p.copyWith(
                      style: p.style.update({
                        'titleFont': '',
                        'titleFontFamily': '',
                      }),
                    ),
                  ),
                ),
                onTap: () async {
                  final font = await onPickTitleFont!();
                  if (font != null) {
                    _apply(
                      (p) => p.copyWith(
                        style: p.style.update({
                          'titleFont': font.path,
                          'titleFontFamily': '',
                        }),
                      ),
                    );
                  }
                },
              ),
            ),
          _styleSlider(
            'titleBold',
            '标题字重',
            value.style.number('titleBold', 400) == 0
                ? 400
                : value.style.number('titleBold', 400),
            100,
            900,
            8,
          ),
          _styleSlider(
            'titleTopSpacing',
            '标题上间距',
            value.style.number('titleTopSpacing'),
            0,
            100,
            100,
          ),
          _styleSlider(
            'titleBottomSpacing',
            '标题下间距',
            value.style.number('titleBottomSpacing'),
            0,
            100,
            100,
          ),
          _styleSlider(
            'titleLineSpacingExtra',
            '标题行距',
            value.style.number('titleLineSpacingExtra', 12),
            0,
            100,
            100,
            ticks: true,
          ),
          _item(
            ReaderStyleColorRow(
              label: '标题日间颜色',
              raw: value.style.values['titleColor'],
              allowFollow: true,
              onChanged: (color) => _apply(
                (p) => p.copyWith(
                  style: p.style.update({
                    'titleColor': color is int
                        ? color
                        : readerStyleColor(color)!.toARGB32(),
                  }),
                ),
              ),
            ),
          ),
          _item(
            ReaderStyleColorRow(
              label: '标题夜间颜色',
              raw: value.style.values['titleColorNight'],
              allowFollow: true,
              onChanged: (color) => _apply(
                (p) => p.copyWith(
                  style: p.style.update({
                    'titleColorNight': color is int
                        ? color
                        : readerStyleColor(color)!.toARGB32(),
                  }),
                ),
              ),
            ),
          ),
          _item(_segmentationRow()),
          if (value.style.integer('titleSegType') != 0) ...[
            _styleSlider(
              'titleSegScaling',
              '副标题缩放',
              value.style.number('titleSegScaling', 1) * 100,
              10,
              200,
              190,
              percent: true,
            ),
            _styleSlider(
              'titleLineSpacingSub',
              '分段间距',
              value.style.number('titleLineSpacingSub', 12),
              0,
              100,
              100,
              ticks: true,
            ),
            if (value.style.integer('titleSegType') == 1)
              _styleSlider(
                'titleSegDistance',
                '首段字数',
                value.style.number('titleSegDistance', 4),
                1,
                100,
                99,
              ),
            if ([2, 3].contains(value.style.integer('titleSegType')))
              _item(
                ListTile(
                  title: Text(
                    value.style.integer('titleSegType') == 2
                        ? '分隔符（逗号分开）'
                        : '分段正则表达式',
                  ),
                  subtitle: Text(value.style.text('titleSegFlag')),
                  onTap: () => _editSegFlag(context),
                ),
              ),
          ],
        ],
        if (_shows(ReaderTypographyCategory.paragraph)) ...[
          if (compact) ...[
            const ReaderSettingsDivider(),
            const ReaderSettingsSectionHeader(title: '段落间距'),
          ],
          _slider(
            id: 'paragraph-indent-count',
            label: '段落缩进',
            current: value.paragraphIndentCount.toDouble(),
            min: 0,
            max: 4,
            divisions: 4,
            format: (n) => '${n.round()} 字',
            apply: (p, n) => p.copyWith(
              firstLineIndent: n > 0,
              style: p.style.update({'paragraphIndent': '　' * n.round()}),
            ),
          ),
          _slider(
            id: 'reader-line-height',
            label: '行距',
            current: value.lineHeight - 1,
            min: -1,
            max: 1.5,
            divisions: 25,
            format: (n) => n.toStringAsFixed(1),
            apply: (prefs, n) => prefs.copyWith(lineHeight: n + 1),
          ),
          _slider(
            id: 'reader-paragraph-spacing',
            label: '段距',
            current: value.paragraphSpacing / 10,
            min: 0,
            max: 2,
            divisions: 20,
            format: (n) => '${n.toStringAsFixed(1)} 字高',
            apply: (prefs, n) => prefs.copyWith(paragraphSpacing: n * 10),
          ),
        ],
        if (_shows(ReaderTypographyCategory.page)) ...[
          if (compact) ...[
            const ReaderSettingsDivider(),
            const ReaderSettingsSectionHeader(title: '页面留白'),
          ],
          _slider(
            id: 'reader-vertical-padding',
            label: '上下边距',
            current: value.verticalPadding,
            min: 0,
            max: 100,
            divisions: 100,
            format: (n) => '${n.round()} px',
            apply: (prefs, n) => prefs.copyWith(
              verticalPadding: n,
              style: prefs.style.update({'paddingTop': n, 'paddingBottom': n}),
            ),
          ),
          _item(
            ReaderSettingsRow(
              label: '双页模式',
              child: ReaderSettingsChipRow(
                children: [
                  for (final mode in const {
                    0: '单页',
                    1: '双页',
                    2: '横屏双页',
                    3: '平板或横屏',
                  }.entries)
                    ReaderSettingsChip(
                      label: mode.value,
                      selected:
                          value.style.integer(
                            'doubleHorizontalPage',
                            value.columnMode == ReaderColumnMode.single
                                ? 0
                                : value.columnMode == ReaderColumnMode.dual
                                ? 1
                                : 3,
                          ) ==
                          mode.key,
                      onTap: () => _apply(
                        (p) => p.copyWith(
                          style: p.style.update({
                            'doubleHorizontalPage': mode.key,
                          }),
                        ),
                      ),
                    ),
                ],
              ),
            ),
          ),
          for (final entry in const {
            'paddingTop': '上边距',
            'paddingBottom': '下边距',
            'paddingLeft': '左边距',
            'paddingRight': '右边距',
          }.entries)
            _styleSlider(
              entry.key,
              entry.value,
              switch (entry.key) {
                'paddingTop' => value.paddingTop,
                'paddingBottom' => value.paddingBottom,
                'paddingLeft' => value.paddingLeft,
                _ => value.paddingRight,
              },
              0,
              entry.key == 'paddingTop' ? 200 : 100,
              entry.key == 'paddingTop' ? 200 : 100,
            ),
        ],
        if (_shows(ReaderTypographyCategory.font))
          _item(_restoreButton(context)),
      ],
    );
  }

  Widget _styleSlider(
    String key,
    String label,
    double current,
    double min,
    double max,
    int divisions, {
    bool ticks = false,
    bool percent = false,
  }) => _slider(
    id: 'reader-$key',
    label: label,
    current: (ticks ? current / 10 : current).clamp(
      ticks ? min / 10 : min,
      ticks ? max / 10 : max,
    ),
    min: ticks ? min / 10 : min,
    max: ticks ? max / 10 : max,
    divisions: divisions,
    format: (n) => ticks
        ? n.toStringAsFixed(1)
        : percent
        ? '${n.round()}%'
        : n.round().toString(),
    apply: (p, n) => p.copyWith(
      style: p.style.update({
        key: percent
            ? n / 100
            : ticks
            ? n * 10
            : n,
      }),
    ),
  );

  Widget _segmentationRow() => ReaderSettingsRow(
    label: '标题分段',
    child: ReaderSettingsChipRow(
      children: [
        for (final entry in const {
          0: '不分段',
          4: '章节序号',
          1: '字数',
          2: '分隔符',
          3: '正则',
        }.entries)
          ReaderSettingsChip(
            label: entry.value,
            selected: value.style.integer('titleSegType') == entry.key,
            onTap: () => _apply(
              (p) => p.copyWith(
                style: p.style.update({'titleSegType': entry.key}),
              ),
            ),
          ),
      ],
    ),
  );

  Future<void> _editSegFlag(BuildContext context) async {
    final controller = TextEditingController(
      text: value.style.text('titleSegFlag'),
    );
    final result = await showDialog<String>(
      context: context,
      builder: (context) => AlertDialog(
        title: const Text('标题分段规则'),
        content: TextField(controller: controller, autofocus: true),
        actions: [
          TextButton(
            onPressed: () => Navigator.pop(context),
            child: const Text('取消'),
          ),
          TextButton(
            onPressed: () {
              if (value.style.integer('titleSegType') == 3) {
                try {
                  RegExp(controller.text);
                } on FormatException {
                  return;
                }
              }
              Navigator.pop(context, controller.text);
            },
            child: const Text('确定'),
          ),
        ],
      ),
    );
    controller.dispose();
    if (result != null) {
      _apply(
        (p) => p.copyWith(style: p.style.update({'titleSegFlag': result})),
      );
    }
  }

  Widget _weightPresets() => ReaderSettingsRow(
    label: '字重',
    child: ReaderSettingsChipRow(
      children: [
        for (final entry in const {
          300: '细',
          400: '适中',
          500: '偏粗',
          700: '粗',
        }.entries)
          ReaderSettingsChip(
            label: entry.value,
            selected: value.fontWeight == entry.key,
            onTap: () =>
                _apply((prefs) => prefs.copyWith(fontWeight: entry.key)),
          ),
      ],
    ),
  );

  Widget _weightRow() => ReaderSettingsRow(
    label: '精细字重',
    child: ReaderSettingsChipRow(
      children: [
        for (final entry in const {
          100: '100',
          200: '200',
          300: '300',
          400: '400',
          500: '500',
          600: '600',
          700: '700',
          800: '800',
          900: '900',
        }.entries)
          ReaderSettingsChip(
            key: ValueKey('reader-font-weight-${entry.key}'),
            label: entry.value,
            selected: value.fontWeight == entry.key,
            onTap: () =>
                _apply((prefs) => prefs.copyWith(fontWeight: entry.key)),
          ),
      ],
    ),
  );

  Widget _titleAlignmentRow() => ReaderSettingsRow(
    label: '标题对齐',
    child: ReaderSettingsChipRow(
      children: [
        for (final alignment in ReaderTitleAlignment.values)
          ReaderSettingsChip(
            key: ValueKey('reader-title-alignment-${alignment.name}'),
            label: switch (alignment) {
              ReaderTitleAlignment.start => '居左',
              ReaderTitleAlignment.center => '居中',
              ReaderTitleAlignment.hidden => '隐藏',
            },
            selected: value.titleAlignment == alignment,
            onTap: () =>
                _apply((prefs) => prefs.copyWith(titleAlignment: alignment)),
          ),
      ],
    ),
  );

  Widget _restoreButton(BuildContext context) {
    final preset = ReaderSettingsTheme.of(context);
    final compact = ReaderSettingsFormLayout.isCompact(context);
    return Padding(
      padding: compact
          ? EdgeInsets.fromLTRB(
              ReaderSettingsFormLayout.gutterOf(context),
              4,
              ReaderSettingsFormLayout.gutterOf(context),
              4,
            )
          : const EdgeInsets.fromLTRB(16, 4, 16, 8),
      child: Center(
        child: TextButton(
          key: const ValueKey('reader-restore-defaults'),
          style: TextButton.styleFrom(
            backgroundColor: preset.paletteOf(context).fieldColor,
            padding: const EdgeInsets.symmetric(horizontal: 16),
            minimumSize: Size(compact ? 48 : 0, compact ? 48 : 32),
            shape: RoundedRectangleBorder(
              borderRadius: BorderRadius.circular(30),
            ),
          ),
          onPressed: () => onChanged(
            value.copyWith(
              fontSize: 18,
              fontWeight: 400,
              letterSpacing: 0,
              lineHeight: 1.2,
              paragraphSpacing: 2,
              horizontalPadding: 20,
              verticalPadding: 16,
              titleSize: 22,
              titleAlignment: ReaderTitleAlignment.start,
              style: value.style.update({
                'paddingLeft': 20,
                'paddingRight': 20,
                'paddingTop': 16,
                'paddingBottom': 16,
                'paragraphIndent': '　　',
                'titleFont': '',
                'titleFontFamily': '',
                'titleBold': 400,
                'titleTopSpacing': 0,
                'titleBottomSpacing': 0,
                'titleLineSpacingExtra': 12,
                'titleLineSpacingSub': 12,
                'titleColor': 0,
                'titleColorNight': 0,
                'titleSegType': 0,
                'titleSegScaling': 1.0,
                'titleSegDistance': 4,
                'titleSegFlag': '',
              }),
            ),
          ),
          child: const Text('恢复默认排版', style: TextStyle(fontSize: 12)),
        ),
      ),
    );
  }
}
