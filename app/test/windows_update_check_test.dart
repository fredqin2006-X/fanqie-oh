import 'dart:async';
import 'dart:convert';

import 'package:flutter_test/flutter_test.dart';
import 'package:fqapp/services/windows_update_check.dart';
import 'package:http/http.dart' as http;
import 'package:http/testing.dart';

const repo = 'ch6vip/novel-sound';
const current = '811a1be7e87f307ac801bb05fdc810cc64edb62f';
const older = '8e29cbccd45b94e6d991cb2402459e8fb557f342';
const newer = 'f209901e7b4c7c42e7bc1bc4750dfd5659a9876d';
const digest =
    'a96d9c2784db952097d3349ca318df322feab3f49de97e80b5dc1e214671885a';
const reportDigest =
    '94b798e8b51db91d64eaaf7376d789c7fedcf8395cc25bbe1c462dfdbdd77bef';
const sums =
    '$reportDigest  VALIDATION.md\n$digest  fqapp-windows-v1.0.207.zip\n';
const preview = WindowsUpdateCheck(
  repository: repo,
  channel: 'preview',
  revision: current,
  version: '1.0.207 (212)',
);
const stable = WindowsUpdateCheck(
  repository: repo,
  channel: 'release',
  revision: current,
  version: '1.0.207 (212)',
);
const rollback =
    'Preview rolled back to $current (2026-12-11 preview) on 2026-12-12 '
    'at maintainer request. Assets are the original CI build artifacts for that commit '
    '(android 48543875894, windows 48543875942, linux 48543875794, ios 48543875788).';

Map<String, dynamic> release({
  bool rolling = true,
  String version = '1.0.207',
}) => {
  'draft': false,
  'prerelease': rolling,
  'tag_name': rolling ? 'preview' : 'v$version',
  'target_commitish': rolling ? current : 'master',
  'assets': [
    {
      'name': 'fqapp-windows-v$version.zip',
      'state': 'uploaded',
      'size': 30000000,
      'digest': 'sha256:$digest',
    },
    {
      'name': 'VALIDATION.md',
      'id': 42,
      'state': 'uploaded',
      'digest': 'sha256:$reportDigest',
    },
    {'name': 'SHA256SUMS', 'id': 43, 'state': 'uploaded'},
  ],
};

String validation({String? windows, String hash = digest}) => [
  '- 版本：1.0.207+212，发布基准提交：$newer，构建时间：2026-12-12',
  if (windows == null)
    '- CI：Android APK run 12；Windows run 22；Linux run 32（均为同一提交、同一分支或 tag 的 push 成功构建）'
  else ...[
    '  - Android APK：提交 $newer（run 12）',
    '  - Windows：提交 $windows（run 22）',
  ],
  '$hash  fqapp-windows-v1.0.207.zip',
].join('\n');

const portableDigest =
    'bc77d806550d5f60a30a050af8e28e7ecb66eb39f2af7cdc94b44896479e1402';

Map<String, dynamic> portableRelease({
  bool rolling = true,
  String version = '1.0.207',
}) {
  final metadata = release(rolling: rolling, version: version);
  final files = metadata['assets'] as List;
  final name = 'fqapp-windows-portable-v$version.zip';
  files.addAll(<Map<String, Object>>[
    {
      'name': name,
      'state': 'uploaded',
      'size': 46137344,
      'digest': 'sha256:$portableDigest',
    },
    {
      'name': '$name.signed',
      'state': 'uploaded',
      'size': 1000,
      'digest': 'sha256:$reportDigest',
    },
  ]);
  return metadata;
}

void main() {
  late List<String> requests;
  setUp(() => requests = []);

  Future<WindowsUpdateResult> check(
    WindowsUpdateCheck build, {
    Map<String, dynamic>? metadata,
    String report = rollback,
    String checksums = sums,
    String relation = 'ahead',
    int status = 200,
  }) => http.runWithClient(
    build.check,
    () => MockClient((request) async {
      expect(request.method, 'GET');
      expect(request.url.origin, 'https://api.github.com');
      expect(request.url.path, startsWith('/repos/$repo/'));
      final path = request.url.path.substring('/repos/$repo/'.length);
      requests.add(path);
      if (path == 'releases/assets/42') {
        expect(request.headers['Accept'], 'application/octet-stream');
        return http.Response.bytes(utf8.encode(report), 200);
      }
      if (path == 'releases/assets/43') {
        expect(request.headers['Accept'], 'application/octet-stream');
        return http.Response(checksums, 200);
      }
      if (path.startsWith('compare/')) {
        expect(request.url.queryParameters['page'], '2');
        return http.Response(jsonEncode({'status': relation}), 200);
      }
      expect(
        path,
        build.channel == 'preview'
            ? 'releases/tags/preview'
            : 'releases/latest',
      );
      return http.Response(
        jsonEncode(metadata ?? release(rolling: build.channel == 'preview')),
        status,
      );
    }),
  );

  test(
    'stable does not cross channels or offer a same-version rebuild',
    () async {
      expect(
        (await check(stable, relation: 'identical')).status,
        UpdateStatus.current,
      );
      expect(requests, ['releases/latest', 'compare/$current...v1.0.207']);
      expect((await check(stable)).status, UpdateStatus.unverified);
      expect(
        (await check(stable, relation: 'behind')).status,
        UpdateStatus.behind,
      );
      expect(stable.releasePage, 'https://github.com/$repo/releases/latest');
    },
  );
  test(
    'stable compares numeric components and checks ancestry against the tag',
    () async {
      expect(
        (await check(
          stable,
          metadata: release(rolling: false, version: '1.0.99'),
        )).status,
        UpdateStatus.behind,
      );
      final next = release(rolling: false, version: '1.0.1000');
      expect(
        (await check(stable, metadata: next)).status,
        UpdateStatus.available,
      );
      expect(requests.last, 'compare/$current...v1.0.1000');
      expect(
        (await check(stable, metadata: next, relation: 'diverged')).status,
        UpdateStatus.unverified,
      );
    },
  );
  test(
    'same version and ZIP name can still be a newer Windows preview',
    () async {
      final result = await check(preview, report: validation());
      expect(result.status, UpdateStatus.available);
      expect(result.target, '1.0.207 · f209901');
      expect(requests, [
        'releases/tags/preview',
        'releases/assets/42',
        'compare/$current...$newer',
      ]);
      expect(
        preview.releasePage,
        'https://github.com/$repo/releases/tag/preview',
      );
    },
  );
  test('a newer release reusing this Windows build needs no update', () async {
    final result = await check(preview, report: validation(windows: current));
    expect(result.status, UpdateStatus.current);
    expect(result.target, '1.0.207 · 811a1be');
    expect(requests, hasLength(2));
  });
  test('a mixed release compares only the recorded Windows revision', () async {
    final result = await check(
      preview,
      report: validation(windows: older),
      relation: 'behind',
    );
    expect(result.status, UpdateStatus.behind);
    expect(requests.last, 'compare/$current...$older');
  });
  test(
    'manually restored preview handles installs before, at, and after it',
    () async {
      const before = WindowsUpdateCheck(
        repository: repo,
        channel: 'preview',
        revision: older,
        version: '1.0.207 (212)',
      );
      const after = WindowsUpdateCheck(
        repository: repo,
        channel: 'preview',
        revision: newer,
        version: '1.0.207 (213)',
      );
      expect((await check(before)).status, UpdateStatus.available);
      expect(requests.last, 'compare/$older...$current');
      expect((await check(preview)).status, UpdateStatus.current);
      expect(
        (await check(after, relation: 'behind')).status,
        UpdateStatus.behind,
      );
      expect(requests.last, 'compare/$newer...$current');
    },
  );
  test('different SHAs alone never imply an upgrade', () async {
    for (final status in ['diverged', 'unknown']) {
      expect(
        (await check(preview, report: validation(), relation: status)).status,
        UpdateStatus.unverified,
      );
    }
  });
  test(
    'a restored report and the Windows ZIP must match one checksum list',
    () async {
      for (final hashes in [
        '',
        sums.replaceFirst(digest, reportDigest),
        sums.replaceFirst(reportDigest, digest),
        '$sums$reportDigest  fqapp-windows-v1.0.207.zip',
      ]) {
        expect(
          (await check(preview, checksums: hashes)).status,
          UpdateStatus.unverified,
        );
      }
      expect(requests.where((p) => p.startsWith('compare/')), isEmpty);
    },
  );
  test(
    'a mixed upload, missing evidence or wrong channel fails closed',
    () async {
      for (final report in [
        '',
        validation(hash: 'bad'),
        validation(windows: 'truncated'),
        '发布基准提交：$newer，',
      ]) {
        expect(
          (await check(preview, report: report)).status,
          UpdateStatus.unverified,
        );
      }
      for (final invalid in [
        release(rolling: false),
        release()..['draft'] = true,
        release()..['assets'] = [],
        release()..['target_commitish'] = newer,
      ]) {
        expect(
          (await check(preview, metadata: invalid)).status,
          UpdateStatus.unverified,
        );
      }
      expect(requests.where((p) => p.startsWith('compare/')), isEmpty);
    },
  );
  test(
    'local builds, CI, forks and incomplete builds never query upstream',
    () async {
      for (final build in [
        const WindowsUpdateCheck(
          repository: repo,
          channel: 'local',
          revision: current,
        ),
        const WindowsUpdateCheck(
          repository: repo,
          channel: 'ci',
          revision: current,
        ),
        const WindowsUpdateCheck(
          repository: 'example/novel-sound',
          channel: 'preview',
          revision: current,
        ),
        const WindowsUpdateCheck(
          repository: repo,
          channel: 'release',
          revision: '811a1be',
        ),
        const WindowsUpdateCheck(
          repository: '',
          channel: 'release',
          revision: current,
        ),
      ]) {
        expect((await check(build)).status, UpdateStatus.unsupported);
        expect(build.releasePage, 'https://github.com/$repo/releases');
      }
      expect(requests, isEmpty);
    },
  );
  test('rate limit and network errors are distinct from up to date', () async {
    for (final code in [403, 429]) {
      expect(
        (await check(preview, status: code)).status,
        UpdateStatus.rateLimited,
      );
    }
    expect(
      (await check(preview, status: 503)).status,
      UpdateStatus.unavailable,
    );
    final timeout = await http.runWithClient(
      preview.check,
      () => MockClient((_) async => throw TimeoutException('offline')),
    );
    expect(timeout.status, UpdateStatus.unavailable);
  });

  Future<WindowsUpdatePlan> plan(
    WindowsUpdateCheck build,
    Map<String, dynamic> metadata, {
    String? windows,
    String relation = 'ahead',
    String exactRelation = 'ahead',
    bool annotated = false,
    bool missingTag = false,
  }) => http.runWithClient(
    build.checkPortable,
    () => MockClient((request) async {
      final tag = metadata['tag_name'];
      expect(request.url.origin, 'https://api.github.com');
      final path = request.url.path.substring('/repos/$repo/'.length);
      requests.add(path);
      http.Response json(Object value) => http.Response(jsonEncode(value), 200);
      if (path == 'releases/tags/preview' || path == 'releases/latest') {
        return json(metadata);
      }
      if (path == 'releases/assets/42') {
        return http.Response.bytes(
          utf8.encode(validation(windows: windows)),
          200,
        );
      }
      if (path == 'git/ref/tags/$tag') {
        if (missingTag) return http.Response('', 404);
        return json({
          'ref': 'refs/tags/$tag',
          'object': {
            'type': annotated ? 'tag' : 'commit',
            'sha': annotated ? older : newer,
          },
        });
      }
      if (path == 'git/tags/$older') {
        return json({
          'tag': tag,
          'sha': older,
          'object': {'type': 'commit', 'sha': newer},
        });
      }
      if (path.startsWith('compare/$current...')) {
        return json({
          'status': build.channel == 'release' && path.endsWith(newer)
              ? exactRelation
              : relation,
        });
      }
      fail('Unexpected request: $path');
    }),
  );

  test(
    'portable preview uses the recorded Windows commit and all digests',
    () async {
      final metadata = portableRelease();
      final offer = await plan(preview, metadata, windows: newer);
      expect(offer.result.status, UpdateStatus.available);
      expect(offer.candidate, (
        channel: 'preview',
        source: current,
        revision: newer,
        version: '1.0.207',
        windowsDigest: digest,
        zipDigest: portableDigest,
        bytes: 46137344,
        manifestDigest: reportDigest,
      ));
      expect(requests, [
        'releases/tags/preview',
        'releases/assets/42',
        'compare/$current...$newer',
      ]);
      expect(
        (await plan(preview, metadata, windows: current)).candidate,
        isNull,
      );
      for (final relation in ['behind', 'diverged', 'identical']) {
        final result = await plan(
          preview,
          metadata,
          windows: older,
          relation: relation,
        );
        expect(result.candidate, isNull);
      }
    },
  );

  test(
    'only newer stable releases with an exact descendant are offered',
    () async {
      final next = portableRelease(rolling: false, version: '1.0.208');
      for (final annotated in [false, true]) {
        final offer = await plan(stable, next, annotated: annotated);
        expect(offer.candidate?.revision, newer);
        expect(offer.candidate?.version, '1.0.208');
        expect(offer.candidate?.channel, 'release');
        expect(requests.last, 'compare/$current...$newer');
      }
      for (final fallback in [
        await plan(stable, next, missingTag: true),
        await plan(stable, next, exactRelation: 'behind'),
        await plan(stable, next, exactRelation: 'diverged'),
      ]) {
        expect(fallback.result.status, UpdateStatus.available);
        expect(fallback.candidate, isNull);
      }
      final same = await plan(stable, portableRelease(rolling: false));
      expect(same.candidate, isNull);
      expect((await plan(stable, portableRelease())).candidate, isNull);
    },
  );

  test(
    'unsigned, incomplete and ambiguous portable assets stay manual',
    () async {
      for (final change in <void Function(List)>[
        (assets) => assets.removeLast(),
        (assets) => assets.add(assets.last),
        (assets) => assets.last['state'] = 'new',
        (assets) => assets.last['size'] = 513,
        (assets) => assets.last['size'] = 65537,
        (assets) => assets.last['digest'] = 'sha256:abc',
        (assets) => assets[3]['size'] = 0,
        (assets) => assets[3]['size'] = (512 << 20) + 1,
        (assets) =>
            assets[3]['digest'] = 'sha256:${portableDigest.toUpperCase()}',
        (assets) => assets[3]['name'] = 'fqapp-windows-portable-v1.0.206.zip',
        (assets) => assets.first.remove('size'),
      ]) {
        final metadata = portableRelease();
        change(metadata['assets'] as List);
        final result = await plan(preview, metadata);
        expect(result.result.status, UpdateStatus.available);
        expect(result.candidate, isNull);
      }
      const fork = WindowsUpdateCheck(
        repository: 'example/novel-sound',
        channel: 'preview',
        revision: current,
      );
      requests.clear();
      final result = await plan(fork, portableRelease());
      expect(result.result.status, UpdateStatus.unsupported);
      expect(result.candidate, isNull);
      expect(requests, isEmpty);
    },
  );
}
