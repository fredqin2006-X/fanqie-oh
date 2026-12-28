import 'dart:async';
import 'dart:convert';

import 'package:http/http.dart' as http;

import 'app_build_info.dart';

enum UpdateStatus {
  available,
  current,
  behind,
  unverified,
  unsupported,
  rateLimited,
  unavailable,
}

typedef WindowsUpdateResult = ({UpdateStatus status, String? target});

/// Pinned release metadata, not an authorization to install. The launcher must
/// still verify the signed manifest against the running build and these hashes.
typedef WindowsPortableCandidate = ({
  String channel,
  String source,
  String revision,
  String version,
  String windowsDigest,
  String zipDigest,
  int bytes,
  String manifestDigest,
});

typedef WindowsUpdatePlan = ({
  WindowsUpdateResult result,
  WindowsPortableCandidate? candidate,
});

typedef _Release = ({
  Iterable<Map<String, dynamic>> files,
  String version,
  String ref,
});

/// Read-only. The only navigation target is the official release page.
class WindowsUpdateCheck {
  const WindowsUpdateCheck({
    this.repository = AppBuildInfo.repository,
    this.channel = AppBuildInfo.channel,
    this.revision = AppBuildInfo.revision,
    this.version = AppBuildInfo.version,
  });

  static const _upstream = 'ch6vip/novel-sound';
  static const _releases = 'https://github.com/$_upstream/releases';
  static final _sha = RegExp(r'^[0-9a-f]{40}$');
  static final _zip = RegExp(r'^fqapp-windows-v(\d+\.\d+\.\d+)\.zip$');

  final String repository;
  final String channel;
  final String revision;
  final String version;

  bool get _preview => channel == 'preview';
  bool get supported =>
      repository == _upstream &&
      (_preview || channel == 'release') &&
      _sha.hasMatch(revision);

  String get releasePage => !supported
      ? _releases
      : _preview
      ? '$_releases/tag/preview'
      : '$_releases/latest';

  Future<WindowsUpdateResult> check() async =>
      (await _request(portable: false)).result;

  Future<WindowsUpdatePlan> checkPortable() => _request(portable: true);

  static WindowsUpdatePlan _failure(UpdateStatus status) =>
      (result: (status: status, target: null), candidate: null);

  Future<WindowsUpdatePlan> _request({required bool portable}) async {
    if (!supported) return _failure(UpdateStatus.unsupported);
    final client = http.Client();
    try {
      final (result, release) = await _check(
        client,
      ).timeout(const Duration(seconds: 15));
      WindowsPortableCandidate? candidate;
      if (portable &&
          result.status == UpdateStatus.available &&
          release != null) {
        try {
          candidate = await _candidate(
            client,
            release,
          ).timeout(const Duration(seconds: 10));
        } on Exception {
          // Missing evidence or a timeout cannot hide the manual release.
        }
      }
      return (result: result, candidate: candidate);
    } on FormatException {
      return _failure(UpdateStatus.unverified);
    } on _RateLimited {
      return _failure(UpdateStatus.rateLimited);
    } on Exception {
      return _failure(UpdateStatus.unavailable);
    } finally {
      client.close();
    }
  }

  Future<(WindowsUpdateResult, _Release?)> _check(http.Client client) async {
    final endpoint = _preview ? 'tags/preview' : 'latest';
    final release = await _json(client, 'releases/$endpoint');
    final assets = release['assets'];
    if (release['draft'] != false ||
        release['prerelease'] != _preview ||
        assets is! List) {
      throw const FormatException();
    }
    final files = assets.whereType<Map<String, dynamic>>();
    final zip = files
        .where((a) => _zip.hasMatch(a['name'].toString()))
        .singleOrNull;
    if (zip == null || zip['state'] != 'uploaded') {
      throw const FormatException();
    }
    final remote = _zip.firstMatch(zip['name'].toString())![1]!;
    if (release['tag_name'] != (_preview ? 'preview' : 'v$remote')) {
      throw const FormatException();
    }

    final order = _compareVersion(remote, version.split(' ').first);
    if (!_preview && order < 0) {
      return ((status: UpdateStatus.behind, target: remote), null);
    }

    // Formal releases are single-tag builds. Rolling previews can reuse an
    // earlier Windows run, so never compare against master or the preview ref.
    var ref = 'v$remote';
    if (_preview) {
      ref = await _windowsRevision(
        client,
        files,
        zip,
        release['target_commitish'],
      );
    }
    final target = _preview ? '$remote · ${ref.substring(0, 7)}' : remote;
    if (ref == revision) {
      return ((status: UpdateStatus.current, target: target), null);
    }

    // Only the first page contains file diffs. We only need the ancestry.
    final comparison = await _json(
      client,
      'compare/$revision...$ref?per_page=1&page=2',
    );
    final status = switch (comparison['status']) {
      'ahead' when order > 0 || (_preview && order == 0) =>
        UpdateStatus.available,
      'behind' => UpdateStatus.behind,
      'identical' => UpdateStatus.current,
      _ => UpdateStatus.unverified,
    };
    return (
      (status: status, target: target),
      (files: files, version: remote, ref: ref),
    );
  }

  Future<WindowsPortableCandidate?> _candidate(
    http.Client client,
    _Release release,
  ) async {
    final remote = release.version;
    if (!RegExp(
      r'^(?:0|[1-9]\d{0,8})(?:\.(?:0|[1-9]\d{0,8})){2}$',
    ).hasMatch(remote)) {
      return null;
    }
    ({String hash, int bytes}) asset(String name, {bool signed = false}) {
      final file = release.files.where((f) => f['name'] == name).singleOrNull;
      final size = file?['size'];
      final digest = file?['digest'];
      if (file?['state'] != 'uploaded' ||
          size is! int ||
          size <= (signed ? 513 : 0) ||
          size > (signed ? 65536 : 512 * 1024 * 1024) ||
          digest is! String ||
          !RegExp(r'^sha256:[a-f0-9]{64}$').hasMatch(digest)) {
        throw const FormatException();
      }
      return (hash: digest.substring(7), bytes: size);
    }

    final windows = asset('fqapp-windows-v$remote.zip');
    final name = 'fqapp-windows-portable-v$remote.zip';
    final zip = asset(name);
    final manifest = asset('$name.signed', signed: true);
    // Resolve and compare the immutable target, not just a moving tag.
    var ref = release.ref;
    if (!_preview) {
      ref = await _tagCommit(client, ref);
      if (ref == revision) return null;
      final comparison = await _json(
        client,
        'compare/$revision...$ref?per_page=1&page=2',
      );
      if (comparison['status'] != 'ahead') return null;
    }
    return (
      channel: channel,
      source: revision,
      revision: ref,
      version: remote,
      windowsDigest: windows.hash,
      zipDigest: zip.hash,
      bytes: zip.bytes,
      manifestDigest: manifest.hash,
    );
  }

  static Future<String> _tagCommit(http.Client client, String tag) async {
    final ref = await _json(client, 'git/ref/tags/$tag');
    if (ref['ref'] != 'refs/tags/$tag') throw const FormatException();
    var object = ref['object'];
    if (object case {
      'type': 'tag',
      'sha': final String sha,
    } when _sha.hasMatch(sha)) {
      final annotated = await _json(client, 'git/tags/$sha');
      if (annotated['tag'] != tag || annotated['sha'] != sha) {
        throw const FormatException();
      }
      object = annotated['object'];
    }
    if (object case {
      'type': 'commit',
      'sha': final String sha,
    } when _sha.hasMatch(sha)) {
      return sha;
    }
    throw const FormatException();
  }

  static int _compareVersion(String a, String b) {
    final left = a.split('.').map(int.parse).toList();
    final right = b.split('.').map(int.parse).toList();
    if (right.length != 3) throw const FormatException();
    for (var i = 0; i < 3; i++) {
      final order = left[i].compareTo(right[i]);
      if (order != 0) return order;
    }
    return 0;
  }

  // The preview is replaced asset by asset. A report for a different
  // Windows ZIP cannot tell us which revision is actually on offer.
  static Future<String> _windowsRevision(
    http.Client client,
    Iterable<Map<String, dynamic>> files,
    Map<String, dynamic> zip,
    Object? target,
  ) async {
    Map<String, dynamic> asset(String name) {
      final file = files.where((a) => a['name'] == name).singleOrNull;
      if (file == null || file['state'] != 'uploaded' || file['id'] is! int) {
        throw const FormatException();
      }
      return file;
    }

    final report = asset('VALIDATION.md');
    final text = await _read(
      client,
      'releases/assets/${report['id']}',
      asset: true,
    );
    final lines = const LineSplitter().convert(text);
    // The manual rollback to 811a1be has a short English report. Its
    // separate SHA256SUMS binds both that report and the ZIP to one upload.
    final restored = lines.where(
      (l) => l.startsWith('Preview rolled back to '),
    );
    if (restored.isNotEmpty) {
      final rollback = RegExp(
        r'^Preview rolled back to ([a-f0-9]{40}) .{1,256}Assets are the original CI build artifacts for that commit .{1,128}windows \d+',
      ).firstMatch(restored.singleOrNull ?? '');
      if (rollback == null || rollback[1] != target) {
        throw const FormatException();
      }
      final sums = await _read(
        client,
        'releases/assets/${asset('SHA256SUMS')['id']}',
        asset: true,
      );
      final hashes = const LineSplitter().convert(sums);
      _requireDigest(hashes, report);
      _requireDigest(hashes, zip);
      return rollback[1]!;
    }
    _requireDigest(lines, zip);
    final windows = lines.where((line) => line.startsWith('  - Windows：'));
    if (windows.isNotEmpty) {
      final match = RegExp(
        r'^  - Windows：提交 ([a-f0-9]{40})（run \d+）$',
      ).firstMatch(windows.singleOrNull ?? '');
      if (match != null) return match[1]!;
    } else if (lines.any(
      (line) =>
          line.startsWith('- CI：Android APK run ') &&
          line.contains('Windows run ') &&
          line.contains('均为同一提交'),
    )) {
      final base = RegExp(
        r'发布基准提交：([a-f0-9]{40})，',
      ).allMatches(text).singleOrNull;
      if (base != null) return base[1]!;
    }
    throw const FormatException();
  }

  static void _requireDigest(List<String> lines, Map<String, dynamic> file) {
    final digest = file['digest'];
    final name = file['name'];
    if (digest is! String ||
        !RegExp(r'^sha256:[a-f0-9]{64}$').hasMatch(digest) ||
        lines.where((line) => line.endsWith('  $name')).singleOrNull !=
            '${digest.substring(7)}  $name') {
      throw const FormatException();
    }
  }

  static Future<Map<String, dynamic>> _json(
    http.Client client,
    String path,
  ) async {
    final json = jsonDecode(await _read(client, path));
    if (json is! Map<String, dynamic>) throw const FormatException();
    return json;
  }

  static Future<String> _read(
    http.Client client,
    String path, {
    bool asset = false,
  }) async {
    final request = http.Request(
      'GET',
      Uri.parse('https://api.github.com/repos/$_upstream/$path'),
    );
    request.headers['User-Agent'] = 'fqapp-windows';
    request.headers['Accept'] = asset
        ? 'application/octet-stream'
        : 'application/vnd.github+json';
    final response = await client.send(request);
    if (response.statusCode == 429 || response.statusCode == 403) {
      throw const _RateLimited();
    }
    if (response.statusCode != 200) {
      throw http.ClientException('GitHub request failed');
    }
    final bytes = <int>[];
    await for (final chunk in response.stream) {
      if (bytes.length + chunk.length > 512 * 1024) {
        throw const FormatException();
      }
      bytes.addAll(chunk);
    }
    return utf8.decode(bytes);
  }
}

class _RateLimited implements Exception {
  const _RateLimited();
}
