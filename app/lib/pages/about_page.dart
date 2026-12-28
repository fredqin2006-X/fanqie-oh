// Mobile settings use the same restrained shell in both presentations.
// Windows retains its embedded archive/classic layout and all actions share
// the existing handlers.
import 'dart:async';

import 'package:flutter/cupertino.dart';
import 'package:flutter/material.dart';
import 'package:flutter/services.dart';
import 'package:flutter_lucide/flutter_lucide.dart';
import 'package:url_launcher/url_launcher.dart';

import '../services/app_build_info.dart';
import '../services/desktop_platform.dart' show isWindowsDesktop;
import '../services/windows_portable_update.dart';
import '../services/windows_update_check.dart';
import '../widgets/windows_portable_update_dialog.dart';
import '../widgets/app_ui/app_ui_scope.dart';
import '../widgets/home/home_design.dart';
import '../widgets/settings/classic_settings_icons.dart';
import '../widgets/settings/settings_adaptive.dart';
import '../widgets/settings/settings_archive_page.dart';
import '../widgets/settings/settings_presentation.dart';
import '../widgets/settings/settings_widgets.dart';
import '../widgets/wenku/wenku_ui.dart';

/// About page in the selected presentation: centered logo/name header, a short
/// intro paragraph, then the version / updates / licences / source / feedback
/// rows and the support card.
class AboutPage extends StatelessWidget {
  const AboutPage({super.key, this.windowsUpdate = const WindowsUpdateCheck()});

  final WindowsUpdateCheck windowsUpdate;

  static const versionText = AppBuildInfo.version;

  /// Bundled WeChat reward code (赞赏码), shown large in a dialog from the
  /// support card. Copied from .github/wechat.png, the same image the repo's
  /// FUNDING.yml points at.
  static const _wechatRewardAsset = 'assets/images/wechat_reward.png';

  /// Pixel width of the bundled logo (assets/images/app_logo.webp). The logo
  /// is displayed at 80dp, so it only needs re-decoding above 4× DPI; clamping
  /// to the asset's real width keeps a high-DPI device from asking the decoder
  /// to upscale a surface the asset does not have. Keep it in sync with
  /// LOGO_SIZE in scripts/generate_app_icons.py.
  static const _logoPixelWidth = 384;

  @override
  Widget build(BuildContext context) {
    final theme = Theme.of(context);
    final palette = HomePalette.of(context);
    final scheme = theme.colorScheme;
    final classic = AppUiScope.isClassic(context);
    final mobile = !isWindowsDesktop;

    final content = ListView(
      key: const ValueKey('about-scroll'),
      padding: mobile
          ? EdgeInsets.fromLTRB(
              16 + MediaQuery.paddingOf(context).left,
              12,
              16 + MediaQuery.paddingOf(context).right,
              24 + MediaQuery.paddingOf(context).bottom,
            )
          : featurePadding(context),
      children: [
        const _AboutLogo(),
        const SizedBox(height: 12),
        const _AboutHeading(),
        const SizedBox(height: 16),
        Text(
          '番茄OH把小说、短剧、漫剧、漫画和听书聚到一起。'
          '所有签名与解密都在你的手机本地完成，不依赖第三方服务。',
          style: theme.textTheme.bodyMedium?.copyWith(
            color: mobile ? palette.muted : scheme.onSurfaceVariant,
            height: 1.7,
          ),
        ),
        const SizedBox(height: 12),
        // The archive page labels its info panel; the pre-#291 page put the
        // grouped card straight under the intro paragraph.
        if (!mobile && !classic) ...[
          const SizedBox(height: 12),
          const SettingsSection(title: '应用信息', code: 'FQAPP / ABOUT'),
          const SizedBox(height: 14),
        ],
        _AboutInfoCard(windowsUpdate),
        const SizedBox(height: 20),
        const _SupportCard(),
        const SizedBox(height: 24),
        Center(
          child: Text(
            '仅限个人学习研究使用\n请遵守相关法律法规',
            textAlign: TextAlign.center,
            style: TextStyle(fontSize: 12, color: palette.muted, height: 1.5),
          ),
        ),
        const SizedBox(height: 8),
      ],
    );
    if (mobile) {
      final page = SettingsPresentation(
        child: SettingsScaffold(
          title: '关于',
          showBack: Navigator.of(context).canPop(),
          body: content,
        ),
      );
      return classic ? page : WenkuScope(entrance: false, child: page);
    }
    return SettingsArchivePage(
      title: '关于',
      code: 'SYSTEM / ABOUT',
      child: content,
    );
  }

  /// 版本行点按：把版本号写进剪贴板，并用 SnackBar 明示已复制。
  static void _copyVersion(BuildContext context) {
    unawaited(Clipboard.setData(ClipboardData(text: AppBuildInfo.label)));
    ScaffoldMessenger.of(
      context,
    ).showSnackBar(const SnackBar(content: Text('已复制版本号')));
  }

  /// 微信赞赏码弹窗：大图 + 一句扫码提示，点遮罩或「关闭」退出。
  static Future<void> _showWechatReward(BuildContext context) {
    final palette = HomePalette.of(context);
    return showDialog<void>(
      context: context,
      builder: (context) => Dialog(
        shape: RoundedRectangleBorder(borderRadius: BorderRadius.circular(16)),
        child: Padding(
          padding: const EdgeInsets.fromLTRB(20, 20, 20, 8),
          child: Column(
            mainAxisSize: MainAxisSize.min,
            children: [
              ClipRRect(
                borderRadius: BorderRadius.circular(8),
                child: Image.asset(
                  _wechatRewardAsset,
                  width: 240,
                  height: 240,
                  fit: BoxFit.contain,
                ),
              ),
              const SizedBox(height: 12),
              Text(
                '微信扫一扫，赞赏上游作者',
                style: TextStyle(fontSize: 14, color: palette.muted),
              ),
              Align(
                alignment: Alignment.centerRight,
                child: TextButton(
                  onPressed: () => Navigator.of(context).pop(),
                  child: const Text('关闭'),
                ),
              ),
            ],
          ),
        ),
      ),
    );
  }
}

/// 信息卡：版本（点按复制）、检查更新、开源许可、源码与反馈。
class _AboutInfoCard extends StatelessWidget {
  const _AboutInfoCard(this.windowsUpdate);

  final WindowsUpdateCheck windowsUpdate;

  /// Fixed chrome around the version row: card gutters, the 38dp icon tile (or
  /// the 21dp archive glyph), the gaps and the trailing copy glyph/chevron.
  static const _classicChrome = 16 + 16 + 38 + 12 + 12 + 6 + 15;
  static const _archiveChrome = 16 + 16 + 21 + 12 + 8 + 8 + 14 + 6 + 15;

  static double _textWidth(BuildContext context, String text, TextStyle style) {
    final painter = TextPainter(
      text: TextSpan(text: text, style: style),
      textDirection: Directionality.of(context),
      textScaler: MediaQuery.textScalerOf(context),
      maxLines: 1,
    )..layout();
    final width = painter.width;
    painter.dispose();
    return width;
  }

  @override
  Widget build(BuildContext context) {
    final classic = AppUiScope.isClassic(context);
    final scheme = Theme.of(context).colorScheme;
    final palette = HomePalette.of(context);
    final versionStyle = const TextStyle(fontSize: 13);
    final titleStyle = const TextStyle(
      fontSize: 15,
      fontWeight: FontWeight.w600,
    );
    final muted = classic ? palette.muted : scheme.onSurfaceVariant;
    return LayoutBuilder(
      builder: (context, constraints) {
        // Keep the version inline while it and the row title fit; otherwise
        // move it to the subtitle so 320dp / 2× text cannot overflow the row
        // (the trailing row has natural width and cannot shrink).
        final mobile = !isWindowsDesktop;
        final chrome = mobile
            ? 16 + 16 + (classic ? 40 : 20) + 12 + 12 + 8 + 16
            : (classic ? _classicChrome : _archiveChrome);
        final needed =
            chrome +
            _textWidth(context, '当前版本', titleStyle) +
            _textWidth(context, AppBuildInfo.label, versionStyle);
        final inline = constraints.maxWidth >= needed;
        final copyIcon = Icon(
          LucideIcons.copy,
          size: mobile ? 16 : 15,
          color: classic ? palette.muted : scheme.onSurfaceVariant,
        );
        final rows = <Widget>[
          _InfoRow(
            icon: LucideIcons.badge_check,
            title: '当前版本',
            subtitle: inline ? null : AppBuildInfo.label,
            trailing: inline
                ? Row(
                    mainAxisSize: MainAxisSize.min,
                    children: [
                      Text(
                        AppBuildInfo.label,
                        style: TextStyle(fontSize: 13, color: muted),
                      ),
                      SizedBox(width: mobile ? 8 : 6),
                      copyIcon,
                    ],
                  )
                : copyIcon,
            onTap: () => AboutPage._copyVersion(context),
          ),
          _InfoRow(
            icon: LucideIcons.square_arrow_out_up_right,
            title: '检查更新',
            subtitle: isWindowsDesktop && windowsUpdate.supported
                ? '检查 Windows ${AppBuildInfo.channelLabelFor(windowsUpdate.channel)}更新'
                : '前往 GitHub 发布页查看新版本',
            onTap: isWindowsDesktop
                ? () => _checkWindowsUpdate(context, windowsUpdate)
                : () => _launchExternalUrl(
                    context,
                    'https://github.com/fredqin2006-X/fanqie-oh/releases',
                  ),
          ),
          _InfoRow(
            icon: LucideIcons.scale,
            title: '开源许可',
            subtitle: 'GPL-3.0 与第三方组件许可',
            onTap: () => showLicensePage(
              context: context,
              applicationName: '番茄OH',
              applicationVersion: AboutPage.versionText,
              applicationLegalese:
                  '番茄OH基于 GPL-3.0 协议开源，第三方组件遵循其各自的许可协议。'
                  'Wenku8 Flutter 界面来源与许可文本见 assets/licenses/wenku8。',
            ),
          ),
          _InfoRow(
            icon: LucideIcons.code_xml,
            title: '源代码',
            subtitle: 'github.com/fredqin2006-X/fanqie-oh',
            onTap: () => _launchExternalUrl(
              context,
              'https://github.com/fredqin2006-X/fanqie-oh',
            ),
          ),
          _InfoRow(
            icon: LucideIcons.message_square,
            title: '问题反馈',
            subtitle: '前往 GitHub Issues 提交',
            onTap: () => _launchExternalUrl(
              context,
              'https://github.com/fredqin2006-X/fanqie-oh/issues',
            ),
          ),
        ];
        if (classic) return SettingsGroupCard(children: rows);
        if (mobile) {
          return Column(
            crossAxisAlignment: CrossAxisAlignment.stretch,
            children: [
              for (var index = 0; index < rows.length; index++) ...[
                if (index > 0)
                  Divider(height: 0, thickness: 0, color: palette.line),
                rows[index],
              ],
            ],
          );
        }
        return ContentPanel(
          child: Column(
            crossAxisAlignment: CrossAxisAlignment.stretch,
            children: rows,
          ),
        );
      },
    );
  }
}

/// Information row: leading icon, title/subtitle and an optional trailing
/// value. The whole row is the tap target.
///
/// Classic renders the pre-#291 `SettingsRow` (soft icon tile, 38dp square);
/// archive keeps the Wenku8 inline row.
class _InfoRow extends StatelessWidget {
  const _InfoRow({
    required this.icon,
    required this.title,
    this.subtitle,
    this.trailing,
    this.onTap,
  });

  final IconData icon;
  final String title;
  final String? subtitle;
  final Widget? trailing;
  final VoidCallback? onTap;

  @override
  Widget build(BuildContext context) {
    final classic = AppUiScope.isClassic(context);
    if (classic || !isWindowsDesktop) {
      return SettingsRow(
        icon: classicSettingsIcon(title, icon),
        iconTile: classic,
        title: title,
        subtitle: subtitle,
        trailing: trailing,
        onTap: onTap,
      );
    }
    final scheme = Theme.of(context).colorScheme;
    final content = Padding(
      padding: const EdgeInsets.symmetric(vertical: 12),
      child: Row(
        children: [
          ArchiveIcon(icon, size: 21),
          const SizedBox(width: 12),
          Expanded(
            child: Column(
              crossAxisAlignment: CrossAxisAlignment.start,
              children: [
                AppText(
                  title,
                  style: const TextStyle(fontWeight: FontWeight.w600),
                ),
                if (subtitle != null) ...[
                  const SizedBox(height: 5),
                  AppText(
                    subtitle!,
                    style: TextStyle(
                      fontSize: 12,
                      color: scheme.onSurfaceVariant,
                    ),
                  ),
                ],
              ],
            ),
          ),
          if (trailing != null) ...[const SizedBox(width: 8), trailing!],
          if (onTap != null) ...[
            const SizedBox(width: 8),
            const ArchiveIcon(CupertinoIcons.chevron_right, size: 14),
          ],
        ],
      ),
    );
    if (onTap == null) return content;
    return Semantics(
      button: true,
      child: InkWell(
        borderRadius: BorderRadius.circular(4),
        onTap: onTap,
        child: content,
      ),
    );
  }
}

/// 头部 logo：全幅图片，圆角与投影跟随图版的 15% 板式圆角。
class _AboutLogo extends StatelessWidget {
  const _AboutLogo();

  @override
  Widget build(BuildContext context) {
    final palette = HomePalette.of(context);
    return Center(
      // The bundled logo is full-bleed; 12 of 80 keeps the plate's 15%
      // corner radius so the image and the shadow outline agree.
      child: Container(
        key: const ValueKey('about-logo-plate'),
        decoration: BoxDecoration(
          borderRadius: BorderRadius.circular(12),
          // 墨水屏没有彩色投影可投；留一圈阴影只会糊成一团黑。
          boxShadow: !isWindowsDesktop || palette.eink
              ? null
              : [
                  BoxShadow(
                    color: palette.accentText.withValues(alpha: 0.20),
                    blurRadius: 18,
                    offset: const Offset(0, 6),
                  ),
                ],
        ),
        child: ClipRRect(
          borderRadius: BorderRadius.circular(12),
          child: Image.asset(
            'assets/images/app_logo.webp',
            width: 80,
            height: 80,
            // Decode at the display size rather than the whole 384²
            // surface, which would hold ~590 KB in the image cache for a
            // 80dp logo.
            cacheWidth: (80 * MediaQuery.devicePixelRatioOf(context))
                .round()
                .clamp(80, AboutPage._logoPixelWidth),
            fit: BoxFit.contain,
            excludeFromSemantics: true,
          ),
        ),
      ),
    );
  }
}

/// 头部应用名与一行定位副标题。
class _AboutHeading extends StatelessWidget {
  const _AboutHeading();

  @override
  Widget build(BuildContext context) {
    final scheme = Theme.of(context).colorScheme;
    return Column(
      children: [
        AppText(
          '番茄OH',
          textAlign: TextAlign.center,
          style: TextStyle(
            fontSize: 22,
            height: 1.25,
            fontWeight: FontWeight.bold,
            letterSpacing: -0.3,
            color: scheme.onSurface,
          ),
        ),
        if (isWindowsDesktop) ...[
          const SizedBox(height: 6),
          AppText(
            '小说 / 短剧 / 漫剧 / 漫画 / 听书聚合客户端',
            textAlign: TextAlign.center,
            style: TextStyle(color: scheme.onSurfaceVariant, fontSize: 13),
          ),
        ],
      ],
    );
  }
}

Future<void> _checkWindowsUpdate(
  BuildContext context,
  WindowsUpdateCheck update,
) async {
  final portable = WindowsPortableUpdate.enabled && update.supported
      ? WindowsPortableUpdate()
      : null;
  final openPage = await showDialog<bool>(
    context: context,
    barrierDismissible: portable == null,
    builder: (_) => WindowsUpdateDialog(check: update, portable: portable),
  );
  if (openPage == true && context.mounted) {
    await _launchExternalUrl(context, update.releasePage);
  }
}

/// 用外部应用打开 [url]。Android 的包可见性可能让浏览器对 canLaunchUrl
/// 不可见，但仍能处理 ACTION_VIEW，所以这里不做预检查，失败统一走可见提示。
Future<void> _launchExternalUrl(BuildContext context, String url) async {
  final uri = Uri.parse(url);
  var launched = false;
  try {
    launched = await launchUrl(uri, mode: LaunchMode.externalApplication);
  } catch (_) {
    // Report launch failures through the same visible fallback.
  }
  if (!launched && context.mounted) {
    ScaffoldMessenger.of(
      context,
    ).showSnackBar(const SnackBar(content: Text('无法打开链接')));
  }
}

/// 手机支持区使用中性底和当前主题强调色；Windows 保留原赞助区配色。
/// 爱发电是主入口（实心按钮），微信赞赏是次级入口（描边按钮，点开弹窗看码）。
class _SupportCard extends StatelessWidget {
  const _SupportCard();

  static const _sponsorUrl = 'https://afdian.com/a/ch6vip';

  /// 爱发电品牌紫，与 README 里 shields.io 徽章同色。
  static const _brandColor = Color(0xFF946CE6);

  @override
  Widget build(BuildContext context) {
    final palette = HomePalette.of(context);
    final mobile = !isWindowsDesktop;
    final brand = mobile
        ? palette.accentText
        : (palette.eink ? palette.ink : _brandColor);
    final onBrand = mobile
        ? (palette.dark || palette.eink
              ? palette.canvas
              : Theme.of(context).colorScheme.onPrimary)
        : (palette.eink ? palette.canvas : Colors.white);
    final tint = brand.withValues(
      alpha: palette.eink ? 0.06 : (palette.dark ? 0.20 : 0.10),
    );

    return Material(
      color: mobile ? palette.surface : tint,
      clipBehavior: Clip.antiAlias,
      shape: RoundedRectangleBorder(
        borderRadius: BorderRadius.circular(SettingsGroupCard.radius),
        side: mobile
            ? BorderSide.none
            : BorderSide(color: brand.withValues(alpha: 0.35), width: 0.6),
      ),
      child: Padding(
        padding: const EdgeInsets.fromLTRB(16, 16, 16, 12),
        child: Column(
          crossAxisAlignment: CrossAxisAlignment.start,
          children: [
            _SupportHeader(brand: brand, onBrand: onBrand),
            const SizedBox(height: 12),
            SizedBox(
              width: double.infinity,
              child: FilledButton.icon(
                onPressed: () => _launchExternalUrl(context, _sponsorUrl),
                icon: Icon(LucideIcons.heart, size: mobile ? 20 : 18),
                label: const Text('前往爱发电'),
                style: FilledButton.styleFrom(
                  backgroundColor: brand,
                  foregroundColor: onBrand,
                  minimumSize: mobile ? const Size(0, 48) : null,
                  padding: const EdgeInsets.symmetric(vertical: 12),
                  shape: RoundedRectangleBorder(
                    borderRadius: BorderRadius.circular(12),
                  ),
                ),
              ),
            ),
            const SizedBox(height: 8),
            SizedBox(
              width: double.infinity,
              child: OutlinedButton.icon(
                onPressed: () => AboutPage._showWechatReward(context),
                icon: Icon(LucideIcons.qr_code, size: mobile ? 20 : 18),
                label: const Text('微信赞赏'),
                style: OutlinedButton.styleFrom(
                  foregroundColor: brand,
                  minimumSize: mobile ? const Size(0, 48) : null,
                  side: BorderSide(color: brand.withValues(alpha: 0.55)),
                  padding: const EdgeInsets.symmetric(vertical: 12),
                  shape: RoundedRectangleBorder(
                    borderRadius: BorderRadius.circular(12),
                  ),
                ),
              ),
            ),
          ],
        ),
      ),
    );
  }
}

/// 支持卡头部：品牌色图标块 + 标题与一句说明。
class _SupportHeader extends StatelessWidget {
  final Color brand;
  final Color onBrand;

  const _SupportHeader({required this.brand, required this.onBrand});

  @override
  Widget build(BuildContext context) {
    final scheme = Theme.of(context).colorScheme;
    final palette = HomePalette.of(context);
    final mobile = !isWindowsDesktop;
    return Row(
      children: [
        Container(
          width: mobile ? 40 : 38,
          height: mobile ? 40 : 38,
          decoration: BoxDecoration(
            color: mobile ? palette.soft : brand,
            borderRadius: BorderRadius.circular(mobile ? 8 : 10),
          ),
          child: Icon(
            LucideIcons.hand_heart,
            size: 20,
            color: mobile ? brand : onBrand,
          ),
        ),
        const SizedBox(width: 12),
        Expanded(
          child: Column(
            crossAxisAlignment: CrossAxisAlignment.start,
            children: [
              Text(
                '支持作者',
                style: TextStyle(
                  fontWeight: FontWeight.w600,
                  fontSize: 15,
                  color: mobile ? palette.ink : scheme.onSurface,
                ),
              ),
              if (!mobile) ...[
                const SizedBox(height: 2),
                Text(
                  '如果这个项目对你有帮助，欢迎在爱发电支持我',
                  style: TextStyle(
                    fontSize: 12.5,
                    color: scheme.onSurfaceVariant,
                  ),
                ),
              ],
            ],
          ),
        ),
      ],
    );
  }
}
