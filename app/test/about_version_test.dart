import 'dart:io';

import 'package:flutter_test/flutter_test.dart';
import 'package:fqapp/pages/about_page.dart';
import 'package:fqapp/services/app_build_info.dart';

void main() {
  test('about page version matches pubspec.yaml', () {
    final pubspec = File('pubspec.yaml').readAsStringSync();
    final match = RegExp(
      r'^version:\s*(\d+)\.(\d+)\.(\d+)\+(\d+)\s*$',
      multiLine: true,
    ).firstMatch(pubspec);
    expect(match, isNotNull, reason: 'pubspec.yaml must declare a version');
    final expected =
        '${match!.group(1)}.${match.group(2)}.${match.group(3)} '
        '(${match.group(4)})';
    expect(AboutPage.versionText, expected);
  });

  test(
    'channel and revision formatting handles all channels and SHA forms',
    () {
      expect(AppBuildInfo.channelLabelFor('release'), '正式版');
      expect(AppBuildInfo.channelLabelFor('preview'), '预览版');
      expect(AppBuildInfo.channelLabelFor('ci'), 'CI 构建');
      expect(AppBuildInfo.channelLabelFor('experimental'), '实验版');
      expect(AppBuildInfo.channelLabelFor('local'), '本地构建');
      expect(AppBuildInfo.channelLabelFor('nightly'), '渠道未知');
      expect(AppBuildInfo.channelLabelFor(''), '渠道未知');

      expect(
        AppBuildInfo.shortRevisionFor(
          'B32FC9F19D57BA07AD712406960053A46DF64921',
        ),
        'b32fc9f',
      );
      expect(AppBuildInfo.shortRevisionFor('1234567'), '1234567');
      expect(AppBuildInfo.shortRevisionFor('123456'), isNull);
      expect(AppBuildInfo.shortRevisionFor('not-a-sha'), isNull);
      expect(AppBuildInfo.shortRevisionFor(''), isNull);
      expect(AppBuildInfo.shortRevisionFor('a' * 41), isNull);

      expect(
        AppBuildInfo.formatLabel(
          channel: 'preview',
          revision: 'ABCDEF1234567890',
          version: '1.0.207 (212)',
        ),
        '1.0.207 (212) · 预览版 · abcdef1',
      );
      expect(
        AppBuildInfo.formatLabel(
          channel: 'local',
          revision: '',
          version: '1.0.207 (212)',
        ),
        '1.0.207 (212) · 本地构建',
      );
    },
  );

  test('build identity matches compile-time defines', () {
    const channel = String.fromEnvironment(
      'FQAPP_BUILD_CHANNEL',
      defaultValue: 'local',
    );
    const revision = String.fromEnvironment('FQAPP_BUILD_SHA');
    expect(AppBuildInfo.channelLabel, AppBuildInfo.channelLabelFor(channel));
    expect(AppBuildInfo.shortRevision, AppBuildInfo.shortRevisionFor(revision));
    expect(
      AppBuildInfo.label,
      AppBuildInfo.formatLabel(channel: channel, revision: revision),
    );
  });
}
