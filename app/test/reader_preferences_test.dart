import 'dart:ui' show Size;

import 'package:flutter_test/flutter_test.dart';
import 'package:shared_preferences/shared_preferences.dart';

import 'package:fqapp/models/backup_extras.dart';
import 'package:fqapp/services/portable_settings_store.dart';
import 'package:fqapp/services/reader_preferences.dart';
import 'package:fqapp/services/sync/sync_snapshot.dart';

void main() {
  TestWidgetsFlutterBinding.ensureInitialized();

  setUp(() {
    SharedPreferences.setMockInitialValues({});
  });

  test('comment batch sizes default, persist, export and clamp', () async {
    final defaults = await ReaderPreferences.load();
    expect(defaults.paragraphCommentCount, 20);
    expect(defaults.commentReplyBatchCount, 5);
    final changed = defaults.copyWith(
      paragraphCommentCount: 3,
      commentReplyBatchCount: 2,
    );
    await changed.save();
    final restored = await ReaderPreferences.load();
    expect(restored.paragraphCommentCount, 3);
    expect(restored.commentReplyBatchCount, 2);
    final imported = ReaderPreferences.fromJson(changed.toJson());
    expect(imported.paragraphCommentCount, 3);
    expect(imported.commentReplyBatchCount, 2);
    final bounded = changed
        .copyWith(paragraphCommentCount: -1, commentReplyBatchCount: 999)
        .normalized();
    expect(bounded.paragraphCommentCount, 1);
    expect(bounded.commentReplyBatchCount, 50);
  });

  test(
    'neighbor chapter prefetch count is backward compatible and bounded',
    () async {
      final defaults = await ReaderPreferences.load();
      expect(defaults.neighborChapterPrefetchCount, 1);
      expect(
        ReaderPreferences.fromJson({
          'fontSize': 20,
        }).neighborChapterPrefetchCount,
        1,
      );

      final disabled = defaults.copyWith(neighborChapterPrefetchCount: 0);
      await disabled.save();
      expect((await ReaderPreferences.load()).neighborChapterPrefetchCount, 0);
      expect(
        ReaderPreferences.fromJson(
          disabled.toJson(),
        ).neighborChapterPrefetchCount,
        0,
      );

      expect(
        defaults
            .copyWith(neighborChapterPrefetchCount: -1)
            .normalized()
            .neighborChapterPrefetchCount,
        0,
      );
      expect(
        defaults
            .copyWith(neighborChapterPrefetchCount: 999)
            .normalized()
            .neighborChapterPrefetchCount,
        3,
      );
    },
  );

  test(
    'system status bar defaults on and preserves explicit choices',
    () async {
      final defaults = await ReaderPreferences.load();
      expect(defaults.showSystemStatusBar, isTrue);
      expect(const ReaderPreferences().showSystemStatusBar, isTrue);
      await defaults.copyWith(showSystemStatusBar: false).save();
      final restored = await ReaderPreferences.load();
      expect(restored.showSystemStatusBar, isFalse);
      expect(restored.copyWith(fontSize: 22).showSystemStatusBar, isFalse);
      await restored.copyWith(showSystemStatusBar: true).save();
      expect((await ReaderPreferences.load()).showSystemStatusBar, isTrue);
      SharedPreferences.setMockInitialValues({
        'reader_show_system_status_bar': 'yes',
      });
      // 存储值无效时回到默认（显示）。
      expect((await ReaderPreferences.load()).showSystemStatusBar, isTrue);
    },
  );

  test(
    'reading info migrates the old switch and remembers an explicit mode',
    () async {
      expect(
        (await ReaderPreferences.load()).readingInfoMode,
        ReaderInfoMode.compact,
      );
      SharedPreferences.setMockInitialValues({
        'reader_show_reading_info': false,
      });
      final hidden = await ReaderPreferences.load();
      expect(hidden.readingInfoMode, ReaderInfoMode.hidden);
      await hidden.copyWith(readingInfoMode: ReaderInfoMode.detailed).save();
      final restored = await ReaderPreferences.load();
      expect(restored.readingInfoMode, ReaderInfoMode.detailed);
      expect(
        restored.copyWith(fontSize: 22).readingInfoMode,
        ReaderInfoMode.detailed,
      );
      SharedPreferences.setMockInitialValues({
        'reader_info_mode': 'unknown',
        'reader_show_reading_info': false,
      });
      expect((await ReaderPreferences.load()).showReadingInfo, isFalse);
    },
  );

  test('reader preferences persist all appearance values', () async {
    const expected = ReaderPreferences(
      fontSize: 23,
      fontWeight: 600,
      lineHeight: 1.65,
      paragraphSpacing: 18,
      horizontalPadding: 28,
      themePreset: ReaderThemePreset.eyeCare,
      letterSpacing: 0.08,
      verticalPadding: 30,
      titleSize: 28,
      titleAlignment: ReaderTitleAlignment.center,
      showReadingInfo: false,
      followSystemBrightness: false,
      brightness: 0.3,
      negativeBrightness: 0.45,
      fontPath: '/private/reader-fonts/test.font',
      fontName: '测试宋体.ttf',
      pageMode: ReaderPageMode.scroll,
      columnMode: ReaderColumnMode.dual,
      continuousReading: false,
      showParagraphBubbles: false,
    );

    await expected.save();
    final restored = await ReaderPreferences.load();

    expect(restored.fontSize, 23);
    expect(restored.fontWeight, 600);
    expect(restored.lineHeight, 1.65);
    expect(restored.paragraphSpacing, 18);
    expect(restored.horizontalPadding, 28);
    expect(restored.themePreset, ReaderThemePreset.eyeCare);
    expect(restored.letterSpacing, 0.08);
    expect(restored.verticalPadding, 30);
    expect(restored.titleSize, 28);
    expect(restored.titleAlignment, ReaderTitleAlignment.center);
    expect(restored.showReadingInfo, isFalse);
    expect(restored.followSystemBrightness, isFalse);
    expect(restored.brightness, 0.3);
    expect(restored.negativeBrightness, 0.45);
    expect(restored.fontPath, '/private/reader-fonts/test.font');
    expect(restored.fontName, '测试宋体.ttf');
    expect(restored.pageMode, ReaderPageMode.scroll);
    expect(restored.columnMode, ReaderColumnMode.dual);
    expect(restored.continuousReading, isFalse);
    expect(restored.showParagraphBubbles, isFalse);
  });

  test(
    'custom reader image and readability settings persist independently',
    () async {
      const expected = ReaderPreferences(
        themePreset: ReaderThemePreset.parchment,
        customImagePath: '/private/reader-backgrounds/image.png',
        useCustomImage: true,
        customImageOverlayMode: ReaderImageOverlayMode.white,
        customImageOverlayOpacity: 0.55,
        customImageLightText: true,
      );

      await expected.save();
      final restored = await ReaderPreferences.load();
      final storage = await SharedPreferences.getInstance();

      expect(restored.useCustomImage, isTrue);
      expect(restored.customImagePath, expected.customImagePath);
      expect(restored.themePreset, ReaderThemePreset.parchment);
      expect(restored.customImageOverlayMode, ReaderImageOverlayMode.white);
      expect(restored.customImageOverlayOpacity, 0.55);
      expect(restored.customImageLightText, isTrue);
      expect(
        storage.getString('reader_custom_image_path'),
        expected.customImagePath,
      );
      expect(storage.get('reader_custom_image'), isNull);

      await restored.copyWith(useCustomImage: false).save();
      final preset = await ReaderPreferences.load();
      expect(preset.useCustomImage, isFalse);
      expect(preset.customImagePath, expected.customImagePath);
      expect(preset.themePreset, ReaderThemePreset.parchment);
    },
  );

  test('reader preferences normalize invalid stored values', () async {
    SharedPreferences.setMockInitialValues({
      'reader_font_size': 99,
      'reader_font_weight': 455,
      'reader_line_height': 0.5,
      'reader_paragraph_spacing': -4,
      'reader_horizontal_padding': 100,
      'reader_theme_preset': 'missing',
      'reader_letter_spacing': 8,
      'reader_vertical_padding': -10,
      'reader_title_size': 100,
      'reader_title_alignment': 'unknown',
      'reader_show_reading_info': 'no',
      'reader_follow_system_brightness': 3,
      'reader_brightness': 0,
      'reader_negative_brightness': 1,
      'reader_page_mode': 'unknown',
      'reader_column_mode': 'unknown',
      'reader_continuous_reading': 'yes',
      'reader_show_paragraph_bubbles': 'yes',
    });

    final restored = await ReaderPreferences.load();

    expect(restored.fontSize, 50);
    expect(restored.fontWeight, 500);
    expect(restored.lineHeight, 0.5);
    expect(restored.paragraphSpacing, 0);
    expect(restored.horizontalPadding, 100);
    expect(restored.themePreset, ReaderThemePreset.light);
    // Legacy letter spacing is stored in px and migrates to em.
    expect(restored.letterSpacing, 8 / 50);
    expect(restored.verticalPadding, 0);
    expect(restored.titleSize, 70);
    expect(restored.titleAlignment, ReaderTitleAlignment.start);
    expect(restored.showReadingInfo, isTrue);
    expect(restored.followSystemBrightness, isTrue);
    expect(restored.brightness, 0.02);
    expect(restored.negativeBrightness, 0.75);
    expect(restored.pageMode, ReaderPageMode.paged);
    expect(restored.columnMode, ReaderColumnMode.auto);
    // A wrong-typed stored value falls back to the default (on).
    expect(restored.continuousReading, isTrue);
    expect(restored.showParagraphBubbles, isTrue);
  });

  test('font size uses the imported range and unit steps', () async {
    expect(const ReaderPreferences().fontSize, 18);
    expect((await ReaderPreferences.load()).fontSize, 18);

    expect(ReaderPreferences.minFontSize, 5);
    expect(ReaderPreferences.maxFontSize, 50);

    expect(ReaderPreferences.snapFontSize(14), 14);
    expect(ReaderPreferences.snapFontSize(30), 30);
    expect(ReaderPreferences.snapFontSize(31), 31);
    expect(ReaderPreferences.snapFontSize(33), 33);
    expect(ReaderPreferences.snapFontSize(45), 45);
    expect(ReaderPreferences.snapFontSize(99), 50);
    expect(ReaderPreferences.snapFontSize(4), 5);
    expect(ReaderPreferences.snapFontSize(double.nan), 18);

    // The absolute title size is limited to body size plus 20.
    await const ReaderPreferences(fontSize: 50, titleSize: 70).save();
    final restored = await ReaderPreferences.load();
    expect(restored.fontSize, 50);
    expect(restored.titleSize, 70);
  });

  test('column mode resolves single vs two-column spread by viewport', () {
    expect(ReaderColumnMode.auto.resolveColumns(const Size(390, 844)), 1);
    expect(ReaderColumnMode.auto.resolveColumns(const Size(780, 360)), 1);
    expect(ReaderColumnMode.auto.resolveColumns(const Size(1120, 746)), 2);
    expect(ReaderColumnMode.single.resolveColumns(const Size(1260, 840)), 1);
    expect(ReaderColumnMode.dual.resolveColumns(const Size(600, 800)), 2);
  });

  test(
    'wrong types and non-finite values fall back to safe defaults',
    () async {
      SharedPreferences.setMockInitialValues({
        'reader_font_size': double.nan,
        'reader_font_weight': double.infinity,
        'reader_line_height': 'large',
        'reader_paragraph_spacing': double.negativeInfinity,
        'reader_horizontal_padding': double.nan,
        'reader_theme_preset': 42,
      });
      final restored = await ReaderPreferences.load();
      expect(restored.fontSize, 18);
      expect(restored.fontWeight, 400);
      expect(restored.lineHeight, 1.8);
      // Legacy px spacing is preserved as a glyph-height ratio.
      expect(restored.paragraphSpacing, closeTo(12 * 10 / 18, .001));
      expect(restored.horizontalPadding, 20);
      expect(restored.themePreset, ReaderThemePreset.light);
    },
  );

  test('normalization never passes non-finite dimensions to the reader', () {
    final value = const ReaderPreferences(
      fontSize: double.nan,
      lineHeight: double.infinity,
      paragraphSpacing: double.negativeInfinity,
      horizontalPadding: double.nan,
    ).normalized();
    expect(value.fontSize, 18);
    expect(value.lineHeight, 1.2);
    expect(value.paragraphSpacing, 2);
    expect(value.horizontalPadding, 20);
  });

  test(
    'legacy preferences preserve their title size and use system brightness',
    () async {
      SharedPreferences.setMockInitialValues({'reader_font_size': 24});
      final restored = await ReaderPreferences.load();
      expect(restored.titleSize, 26);
      expect(restored.followSystemBrightness, isTrue);
      expect(restored.fontPath, isEmpty);
    },
  );

  test(
    'overlapping saves leave one complete latest preference snapshot',
    () async {
      final first = const ReaderPreferences(
        fontSize: 16,
        brightness: 0.2,
      ).save();
      final last = const ReaderPreferences(
        fontSize: 25,
        brightness: 0.7,
        titleAlignment: ReaderTitleAlignment.center,
        followSystemBrightness: false,
      ).save();
      final restored = await ReaderPreferences.load();
      await Future.wait([first, last]);
      expect(restored.fontSize, 25);
      expect(restored.brightness, 0.7);
      expect(restored.followSystemBrightness, isFalse);
      expect(restored.titleAlignment, ReaderTitleAlignment.center);
    },
  );

  test(
    'desktop sidebar open defaults on and persists explicit choice',
    () async {
      final defaults = await ReaderPreferences.load();
      expect(defaults.desktopSidebarOpen, isTrue);
      expect(const ReaderPreferences().desktopSidebarOpen, isTrue);

      await defaults.copyWith(desktopSidebarOpen: false).save();
      final collapsed = await ReaderPreferences.load();
      expect(collapsed.desktopSidebarOpen, isFalse);
      expect(collapsed.copyWith(fontSize: 20).desktopSidebarOpen, isFalse);

      await collapsed.copyWith(desktopSidebarOpen: true).save();
      expect((await ReaderPreferences.load()).desktopSidebarOpen, isTrue);

      SharedPreferences.setMockInitialValues({
        'reader_desktop_sidebar_open': 'invalid',
      });
      expect((await ReaderPreferences.load()).desktopSidebarOpen, isTrue);
    },
  );

  test(
    'paragraph comment image mode defaults automatic, resolves by preset, persists and enters portable backup',
    () async {
      final defaults = await ReaderPreferences.load();
      expect(
        defaults.paragraphCommentImageMode,
        ReaderParagraphCommentImageMode.automatic,
      );

      for (final preset in ReaderThemePreset.values) {
        expect(
          defaults.hideParagraphCommentImagesFor(preset),
          preset == ReaderThemePreset.eink,
        );
        expect(
          defaults
              .copyWith(
                paragraphCommentImageMode: ReaderParagraphCommentImageMode.hide,
              )
              .hideParagraphCommentImagesFor(preset),
          isTrue,
        );
        expect(
          defaults
              .copyWith(
                paragraphCommentImageMode: ReaderParagraphCommentImageMode.show,
              )
              .hideParagraphCommentImagesFor(preset),
          isFalse,
        );
      }

      final hidden = defaults.copyWith(
        paragraphCommentImageMode: ReaderParagraphCommentImageMode.hide,
      );
      expect(
        hidden.normalized().paragraphCommentImageMode,
        ReaderParagraphCommentImageMode.hide,
      );
      expect(
        hidden.copyWith(fontSize: 22).paragraphCommentImageMode,
        ReaderParagraphCommentImageMode.hide,
      );
      await hidden.save();
      expect(
        (await ReaderPreferences.load()).paragraphCommentImageMode,
        ReaderParagraphCommentImageMode.hide,
      );
      expect(
        ReaderPreferences.fromJson(hidden.toJson()).paragraphCommentImageMode,
        ReaderParagraphCommentImageMode.hide,
      );

      // Portable backup allowlist, applySettings & SyncSnapshot round-trip.
      expect(
        portableSettingsAllowlist,
        contains('reader_paragraph_comment_image_mode'),
      );
      final sp = await SharedPreferences.getInstance();
      final captured = PortableSettingsStore.captureSettings(sp);
      expect(captured.values['reader_paragraph_comment_image_mode'], 'hide');
      expect(
        () => SyncSnapshot.validateKey(
          'st|reader_paragraph_comment_image_mode',
          {'v': 'hide'},
        ),
        returnsNormally,
      );
      final snap = SyncSnapshot({
        'st|reader_paragraph_comment_image_mode': {'v': 'hide'},
      });
      final backup = snap.toBackup();
      expect(
        backup.settings?.values['reader_paragraph_comment_image_mode'],
        'hide',
      );
      final roundTripped = SyncSnapshot.fromBackup(backup);
      expect(roundTripped.values['st|reader_paragraph_comment_image_mode'], {
        'v': 'hide',
      });
      // Merge mode (replace: false) fills missing keys & replace mode (replace: true) overwrites.
      await sp.remove('reader_paragraph_comment_image_mode');
      await PortableSettingsStore.applySettings(sp, captured, replace: false);
      expect(
        (await ReaderPreferences.load()).paragraphCommentImageMode,
        ReaderParagraphCommentImageMode.hide,
      );
      await sp.setString('reader_paragraph_comment_image_mode', 'show');
      await PortableSettingsStore.applySettings(
        sp,
        const PortableSettingsBackup(
          values: {'reader_paragraph_comment_image_mode': 'automatic'},
        ),
        replace: true,
      );
      expect(
        (await ReaderPreferences.load()).paragraphCommentImageMode,
        ReaderParagraphCommentImageMode.automatic,
      );

      final shown = hidden.copyWith(
        paragraphCommentImageMode: ReaderParagraphCommentImageMode.show,
      );
      await shown.save();
      expect(
        (await ReaderPreferences.load()).paragraphCommentImageMode,
        ReaderParagraphCommentImageMode.show,
      );

      SharedPreferences.setMockInitialValues({
        'reader_paragraph_comment_image_mode': 'unknown_value',
      });
      expect(
        (await ReaderPreferences.load()).paragraphCommentImageMode,
        ReaderParagraphCommentImageMode.automatic,
      );
    },
  );
}
