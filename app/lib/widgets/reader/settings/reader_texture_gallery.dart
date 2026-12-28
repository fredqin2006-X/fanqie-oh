import 'package:flutter/material.dart';

import '../../../services/reader_background_textures.dart';
import '../../../services/reader_preferences.dart';
import '../reader_theme.dart';

/// Horizontal thumbnail strip of bundled reader paper/background textures.
///
/// Tapping a texture activates `bgType = 1` with the texture's canonical file
/// name. On e-ink / OLED / locked mode the gallery is disabled so e-ink pure
/// black-and-white bypass cannot regress.
class ReaderTextureGallery extends StatelessWidget {
  const ReaderTextureGallery({
    super.key,
    required this.value,
    required this.onChanged,
    this.modeSuffix,
    this.disabled = false,
    this.autoSwitchPreset = true,
  });

  final ReaderPreferences value;
  final ValueChanged<ReaderPreferences> onChanged;

  /// When provided (e.g. from the 3-mode color editor), writes directly to
  /// `bgType$modeSuffix` / `bgStr$modeSuffix` without altering `themePreset`.
  /// When null, adapts to the texture's day/night polarity so text stays
  /// readable.
  final String? modeSuffix;
  final bool disabled;
  final bool autoSwitchPreset;

  String get _effectiveSuffix => modeSuffix ?? value.styleModeSuffix;

  ReaderBackgroundTexture? get _selectedTexture {
    if (disabled || _effectiveSuffix == 'EInk') return null;
    final suffix = _effectiveSuffix;
    if (value.style.integer('bgType$suffix', -1) != 1) return null;
    return ReaderBackgroundTextures.find(value.style.text('bgStr$suffix'));
  }

  void _clearTexture() {
    if (disabled || _effectiveSuffix == 'EInk') return;
    final suffix = _effectiveSuffix;
    final fallbackBg = suffix == 'Night'
        ? ReaderThemePreset.dark.backgroundColor
        : value.themePreset.isDark
        ? ReaderThemePreset.light.backgroundColor
        : value.themePreset.backgroundColor;
    onChanged(
      value.copyWith(
        useCustomImage: false,
        style: value.style.update({
          'bgType$suffix': 0,
          'bgStr$suffix':
              '#${fallbackBg.toARGB32().toRadixString(16).padLeft(8, '0')}',
        }),
      ),
    );
  }

  void _selectTexture(ReaderBackgroundTexture texture) {
    if (disabled) return;
    if (modeSuffix != null) {
      if (modeSuffix == 'EInk') return;
      onChanged(
        value.copyWith(
          useCustomImage: false,
          clearCustomBackground: true,
          style: value.style.update({
            'bgType$modeSuffix': 1,
            'bgStr$modeSuffix': texture.fileName,
          }),
        ),
      );
      return;
    }

    var targetPreset = value.themePreset;
    if (autoSwitchPreset) {
      if (texture.isDark) {
        targetPreset = ReaderThemePreset.dark;
      } else if (targetPreset.isDark || targetPreset.isEink) {
        targetPreset = ReaderThemePreset.parchment;
      }
    }
    final suffix = targetPreset.isDark ? 'Night' : '';
    final updates = <String, dynamic>{
      'bgType$suffix': 1,
      'bgStr$suffix': texture.fileName,
      if (targetPreset != value.themePreset)
        'textColor$suffix':
            '#${targetPreset.textColor.toARGB32().toRadixString(16).padLeft(8, '0')}',
    };
    onChanged(
      value.copyWith(
        themePreset: targetPreset,
        useCustomImage: false,
        clearCustomBackground: true,
        style: value.style.update(updates),
      ),
    );
  }

  @override
  Widget build(BuildContext context) {
    final palette = value.themePreset.paletteOf(context);
    final selected = _selectedTexture;
    final isEinkSlot = _effectiveSuffix == 'EInk';
    final effectiveDisabled = disabled || isEinkSlot;

    return Column(
      key: const ValueKey('reader-texture-gallery'),
      crossAxisAlignment: CrossAxisAlignment.start,
      children: [
        Padding(
          padding: const EdgeInsets.fromLTRB(0, 6, 0, 8),
          child: Row(
            children: [
              Text(
                '内置纹理',
                style: TextStyle(
                  fontSize: 13,
                  fontWeight: FontWeight.w600,
                  color: palette.textColor,
                ),
              ),
              const SizedBox(width: 8),
              Expanded(
                child: Text(
                  isEinkSlot ? '墨水屏固定纯白，不使用纹理' : (selected?.label ?? '纯色无纹理'),
                  maxLines: 1,
                  overflow: TextOverflow.ellipsis,
                  style: TextStyle(fontSize: 12, color: palette.mutedTextColor),
                ),
              ),
            ],
          ),
        ),
        SizedBox(
          height: 82,
          child: ListView.separated(
            scrollDirection: Axis.horizontal,
            itemCount: ReaderBackgroundTextures.all.length + 1,
            separatorBuilder: (_, _) => const SizedBox(width: 8),
            itemBuilder: (context, index) {
              if (index == 0) {
                final noneSelected = !effectiveDisabled && selected == null;
                return _TextureTile(
                  tileKey: const ValueKey('reader-texture-none'),
                  label: '无纹理',
                  selected: noneSelected,
                  disabled: effectiveDisabled,
                  accentColor: palette.accentColor,
                  borderColor: palette.borderColor,
                  textColor: palette.textColor,
                  preview: ColoredBox(
                    color: _effectiveSuffix == 'Night'
                        ? ReaderThemePreset.dark.backgroundColor
                        : value.themePreset.backgroundColor,
                    child: Center(
                      child: Icon(
                        Icons.block_outlined,
                        size: 18,
                        color: palette.mutedTextColor,
                      ),
                    ),
                  ),
                  onTap: effectiveDisabled ? null : _clearTexture,
                );
              }
              final texture = ReaderBackgroundTextures.all[index - 1];
              final isSelected =
                  !effectiveDisabled && selected?.fileName == texture.fileName;
              return _TextureTile(
                tileKey: ValueKey('reader-texture-${texture.fileName}'),
                label: texture.label,
                selected: isSelected,
                disabled: effectiveDisabled,
                accentColor: palette.accentColor,
                borderColor: palette.borderColor,
                textColor: palette.textColor,
                preview: Image.asset(
                  texture.assetPath,
                  fit: BoxFit.cover,
                  cacheWidth: 160,
                  excludeFromSemantics: true,
                  errorBuilder: (_, _, _) =>
                      ColoredBox(color: palette.fieldColor),
                ),
                onTap: effectiveDisabled ? null : () => _selectTexture(texture),
              );
            },
          ),
        ),
      ],
    );
  }
}

class _TextureTile extends StatelessWidget {
  const _TextureTile({
    required this.tileKey,
    required this.label,
    required this.selected,
    required this.disabled,
    required this.accentColor,
    required this.borderColor,
    required this.textColor,
    required this.preview,
    required this.onTap,
  });

  final Key tileKey;
  final String label;
  final bool selected;
  final bool disabled;
  final Color accentColor;
  final Color borderColor;
  final Color textColor;
  final Widget preview;
  final VoidCallback? onTap;

  @override
  Widget build(BuildContext context) {
    return Semantics(
      selected: selected,
      button: true,
      enabled: !disabled,
      label: '$label阅读纹理',
      child: Opacity(
        opacity: disabled ? 0.45 : 1,
        child: InkWell(
          key: tileKey,
          onTap: onTap,
          borderRadius: BorderRadius.circular(10),
          child: SizedBox(
            width: 60,
            child: Column(
              children: [
                Expanded(
                  child: Container(
                    decoration: BoxDecoration(
                      borderRadius: BorderRadius.circular(10),
                      border: Border.all(
                        color: selected ? accentColor : borderColor,
                        width: selected ? 2 : 0.8,
                      ),
                    ),
                    clipBehavior: Clip.antiAlias,
                    child: Stack(
                      fit: StackFit.expand,
                      children: [
                        preview,
                        if (selected)
                          Positioned(
                            right: 3,
                            top: 3,
                            child: Container(
                              width: 16,
                              height: 16,
                              decoration: BoxDecoration(
                                color: accentColor,
                                shape: BoxShape.circle,
                              ),
                              child: const Icon(
                                Icons.check,
                                size: 11,
                                color: Colors.white,
                              ),
                            ),
                          ),
                      ],
                    ),
                  ),
                ),
                const SizedBox(height: 4),
                Text(
                  label,
                  maxLines: 1,
                  overflow: TextOverflow.ellipsis,
                  style: TextStyle(
                    fontSize: 10.5,
                    fontWeight: selected ? FontWeight.w600 : FontWeight.normal,
                    color: selected ? accentColor : textColor,
                  ),
                ),
              ],
            ),
          ),
        ),
      ),
    );
  }
}
