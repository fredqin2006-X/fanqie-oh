import 'dart:async';
import 'dart:convert';
import 'dart:io' show Platform;
import 'dart:math';
import 'dart:isolate';

import 'package:crypto/crypto.dart';
import 'package:flutter/foundation.dart'
    show TargetPlatform, defaultTargetPlatform, kIsWeb;
import 'package:flutter/widgets.dart';
import 'package:flutter_secure_storage/flutter_secure_storage.dart';
import 'package:hive_ce/hive.dart';
import 'package:shared_preferences/shared_preferences.dart';

import '../../models/backup_extras.dart';
import '../../models/library_backup.dart';
import '../../models/reader_marks_backup.dart';
import '../app_theme_style.dart';
import '../backup_snapshot_store.dart';
import '../harmony_secure_key_storage.dart';
import '../library_store.dart';
import '../portable_settings_store.dart';
import '../reader_bookmark_store.dart';
import '../reader_underline_store.dart';
import '../shelf_group_store.dart';
import '../shelf_store.dart';
import '../text_replacement_store.dart';
import '../webdav_client.dart';
import '../legacy_webdav_config_store.dart';
import 'sync_document.dart';
import 'sync_capture_work.dart';
import 'sync_snapshot.dart';
import 'sync_transport.dart';
import 'cloud_sync_transport.dart';
import 'sync_settings_store.dart';
import 'upstream_webdav_exchange.dart';
import '../app_hive.dart';

String newSyncIdentity() => List.generate(
  16,
  (_) => Random.secure().nextInt(256),
).map((v) => v.toRadixString(16).padLeft(2, '0')).join();

typedef _PreparedProfile = ({
  String actor,
  SyncDocument document,
  SyncSnapshot baseline,
  int sequence,
  String published,
  DateTime? lastSuccess,
  bool upstreamEstablished,
  Map<String, dynamic>? pending,
});

bool isWebDavProvider(String? provider) =>
    provider == 'webdav' || provider == 'webdav-compat';

class SyncProvider {
  const SyncProvider(this.id, this.title, this.help);
  final String id, title, help;
  bool get available =>
      isWebDavProvider(id) ||
      !kIsWeb && defaultTargetPlatform == TargetPlatform.android;
  static const values = [
    SyncProvider('webdav', 'WebDAV', '连接 WebDAV 服务并选择同步目录。'),
    SyncProvider(
      'webdav-compat',
      'WebDAV 兼容模式',
      '用于坚果云等不提供强 ETag 的服务。每台设备单独写入快照，所有设备需选择此模式。',
    ),
    SyncProvider('ali', '阿里云盘', '官方手机网页登录，使用网页授权凭据直接读写，支持刷新令牌；登录后可验证持续同步。'),
    SyncProvider(
      'quark',
      '夸克网盘',
      '官方客户端授权，无需粘贴授权码，授权后返回本应用。固定快照通过双区轮换替换；夸克回收站可能保留旧快照。',
    ),
    SyncProvider('tianyi', '天翼云盘', '官方手机网页登录，使用覆盖提交保存固定快照。'),
    SyncProvider('mobile139', '中国移动云盘', '官方手机网页登录，登录后可运行持续同步验证。'),
    SyncProvider(
      'weiyun',
      '腾讯微云',
      '支持从微云官网获取 API Key，或在官方网页用密码或扫码登录。固定快照按双区轮换，仅替换非当前分区。',
    ),
    SyncProvider('ftp', 'FTP', '使用现有 FTP 服务器；账号和文件以明文传输。'),
    SyncProvider('ftps', 'FTPS', 'FTP over TLS，验证服务器证书并加密数据连接。'),
    SyncProvider('smb', 'SMB', '连接 NAS 或电脑的共享文件夹，需要局域网、VPN 或可达网络。'),
  ];
  static SyncProvider byId(String id) =>
      values.firstWhere((v) => v.id == id, orElse: () => values.first);
}

class MultiDeviceSyncService extends ChangeNotifier
    with WidgetsBindingObserver
    implements SyncSettingsStore, WebDavSyncSettings {
  MultiDeviceSyncService._();
  static final instance = MultiDeviceSyncService._();

  static const _secrets = _SyncSecrets();
  static const _configuredMarkerKey = 'fqapp_multi_device_sync_configured_v1';
  Box<dynamic>? _box;
  bool _ready = false;
  bool _listenersAttached = false;
  bool _secureStorageAvailable = true;
  String? _secureStorageWarning;
  List<String> _lastSkippedDomains = const [];
  Future<void>? _initializing;

  @visibleForTesting
  Future<SharedPreferences> Function()? preferencesProviderForTest;
  @visibleForTesting
  Future<List<ReaderBookmark>> Function()? bookmarksReaderForTest;
  @visibleForTesting
  Future<
    ({List<ReaderUnderline> paragraphs, List<ReaderRangeUnderline> selections})
  >
  Function()?
  underlinesReaderForTest;

  bool get secureStorageAvailable => _secureStorageAvailable;
  String? get secureStorageWarning => _secureStorageWarning;
  List<String> get lastSkippedDomains => _lastSkippedDomains;

  @visibleForTesting
  SyncDocument get documentForTesting => _document;

  @visibleForTesting
  SyncSnapshot get baselineForTesting => _baseline;

  @visibleForTesting
  Future<bool> captureForTesting() => _serial(_capture);

  @visibleForTesting
  void resetForTesting() {
    _ready = false;
    _initializing = null;
    _box = null;
    _config = {};
    _providerConfigs.clear();
    _legacyWebDav = null;
    _pendingRecovery = null;
    _document = SyncDocument();
    _baseline = SyncSnapshot({});
    _actor = '';
    _profile = '';
    _sequence = 0;
    _failures = 0;
    _published = '';
    lastSuccess = null;
    status = '未配置多端同步';
    _secureStorageAvailable = true;
    _secureStorageWarning = null;
    _lastSkippedDomains = const [];
    _stopping = false;
    _journalDirty = false;
    _upstreamEstablished = false;
    preferencesProviderForTest = null;
    bookmarksReaderForTest = null;
    underlinesReaderForTest = null;
    if (_listenersAttached) {
      unawaited(_historySubscription?.cancel());
      _historySubscription = null;
      LibraryStore.instance.watchedListenable.removeListener(_changed);
      LibraryStore.instance.readTimeListenable.removeListener(_readTimeChanged);
      ShelfStore.instance.listenable.removeListener(_changed);
      ShelfGroupStore.instance.listenable.removeListener(_changed);
      TextReplacementStore.instance.changes.removeListener(_changed);
      AppThemeStyleStore.instance.removeListener(_changed);
      WidgetsBinding.instance.removeObserver(this);
      _listenersAttached = false;
    }
  }

  Map<String, String> _config = {};
  final Map<String, Map<String, String>> _providerConfigs = {};
  WebDavConfig? _legacyWebDav;
  WebDavConfig? get _originalWebDav => _legacyWebDav;
  bool get hasSelectedSyncBackend => _config['unifiedSyncConfirmed'] == 'true';
  @override
  bool get needsWebDavReview =>
      (_originalWebDav?.enabled == true && !hasSelectedSyncBackend) ||
      (isWebDavProvider(_config['provider']) &&
          Uri.tryParse(_config['endpoint'] ?? '')?.scheme != 'https');

  Map<String, String> _savedWebDav() {
    final saved = _providerConfigs['webdav'];
    if (saved != null) return Map.unmodifiable(saved);
    final legacy = _originalWebDav;
    if (legacy != null) {
      return {
        'provider': 'webdav',
        'endpoint': legacy.directory,
        'username': legacy.username,
        'password': legacy.password,
        if (legacy.allowInsecureTls) 'allowInsecureTls': 'true',
      };
    }
    return const {};
  }

  @override
  Map<String, String> get config => Map.unmodifiable(_config);
  @override
  Map<String, String> configFor(String provider) {
    if (provider == 'webdav-compat') {
      final saved = _providerConfigs[provider];
      if (saved != null) return Map.unmodifiable(saved);
      final legacy = Map.of(_savedWebDav())
        ..remove('profile')
        ..remove('allowInsecureTls');
      return Map.unmodifiable({...legacy, 'provider': provider});
    }
    if (provider == 'webdav') {
      if (_config['provider'] == 'webdav') return config;
      return _savedWebDav();
    }
    return Map.unmodifiable(
      _providerConfigs[provider] ?? {'provider': provider, 'enabled': 'false'},
    );
  }

  SyncDocument _document = SyncDocument();
  SyncSnapshot _baseline = SyncSnapshot({});
  String _actor = '', _profile = '';
  int _sequence = 0, _failures = 0;
  String _published = '';
  @override
  String status = '未配置多端同步';
  @override
  DateTime? lastSuccess;
  @override
  bool get enabled => _config['enabled'] == 'true' && !needsWebDavReview;
  bool get ready => _ready;
  @override
  bool busy = false;
  bool _configuring = false;
  Future<void> _queue = Future.value();
  Future<void>? _running;
  Timer? _timer;
  Timer? _webDavPoll;
  StreamSubscription<BoxEvent>? _historySubscription;
  DateTime? _lastAttempt;
  SyncTransport? _activeTransport;
  UpstreamWebDavExchange? _activeUpstream;
  bool _stopping = false;
  bool _journalDirty = false;
  bool _upstreamEstablished = false;

  Future<T> _serial<T>(Future<T> Function() action) {
    final result = _queue.then((_) => action());
    _queue = result.then<void>((_) {}, onError: (Object _, StackTrace _) {});
    return result;
  }

  Future<void> initialize({bool force = false}) {
    if (_ready && !force && _secureStorageAvailable) return Future.value();
    final active = _initializing;
    if (active != null) return active;
    late final Future<void> task;
    task = _initialize().whenComplete(() {
      if (identical(_initializing, task)) _initializing = null;
    });
    _initializing = task;
    return task;
  }

  Future<bool?> _readConfiguredMarker() async {
    try {
      final prefs =
          await (preferencesProviderForTest ?? SharedPreferences.getInstance)();
      return prefs.getBool(_configuredMarkerKey) ?? false;
    } catch (_) {
      return null;
    }
  }

  Future<void> _writeConfiguredMarker(bool configured) async {
    try {
      final prefs =
          await (preferencesProviderForTest ?? SharedPreferences.getInstance)();
      await prefs.setBool(_configuredMarkerKey, configured);
    } catch (_) {
      // Non-secret hint marker; secure storage remains authoritative when available.
    }
  }

  void _attachListeners() {
    if (_listenersAttached) return;
    _listenersAttached = true;
    _historySubscription = LibraryStore.instance.historyChanges.listen(
      _historyChanged,
    );
    LibraryStore.instance.watchedListenable.addListener(_changed);
    LibraryStore.instance.readTimeListenable.addListener(_readTimeChanged);
    ShelfStore.instance.listenable.addListener(_changed);
    ShelfGroupStore.instance.listenable.addListener(_changed);
    TextReplacementStore.instance.changes.addListener(_changed);
    AppThemeStyleStore.instance.addListener(_changed);
    WidgetsBinding.instance.addObserver(this);
  }

  Future<void> _initialize() async {
    if (!ShelfStore.instance.isReady) {
      throw StateError('本机书架尚未准备好');
    }
    _ready = false;
    _config = {};
    _providerConfigs.clear();
    _legacyWebDav = null;
    _pendingRecovery = null;
    _secureStorageAvailable = true;
    _secureStorageWarning = null;
    try {
      _box ??= await AppHive.openBox(Hive, 'multi_device_sync_v1');
      final configuredMarker = await _readConfiguredMarker();
      final hasLocalProfileJournal = _box!.isNotEmpty;
      String? saved;
      String? profiles;
      try {
        saved = await _secrets.read(key: 'fqapp.multi-device-sync.config.v1');
        profiles = await _secrets.read(
          key: 'fqapp.multi-device-sync.providers.v1',
        );
      } catch (_) {
        // When sync has never been configured (marker explicitly false and no
        // local sync journal), an unavailable system secure store must not
        // lock the user out of the sync overview page.
        if (configuredMarker == false && !hasLocalProfileJournal) {
          _secureStorageAvailable = false;
          _secureStorageWarning = '系统安全存储暂不可用，当前未启用多端同步；恢复系统密钥服务后可配置并保存凭据。';
          _profile = '';
          _applyPreparedProfile(_newPreparedProfile());
          LibraryStore.instance.keepHistoryForSync = false;
          _ready = true;
          status = '未配置多端同步（系统安全存储暂不可用）';
          _attachListeners();
          notifyListeners();
          return;
        }
        rethrow;
      }
      if (saved != null) {
        _config = Map<String, String>.from(jsonDecode(saved) as Map);
      }
      if (profiles != null) {
        final raw = jsonDecode(profiles) as Map;
        for (final entry in raw.entries) {
          _providerConfigs[entry.key as String] = Map<String, String>.from(
            entry.value as Map,
          );
        }
      }
      if (_config['provider'] case final String provider) {
        final cached = _providerConfigs[provider];
        if (cached != null &&
            cached['profile'] == _config['profile'] &&
            cached['password'] != null) {
          _config = {..._config, 'password': cached['password']!};
        }
        _providerConfigs[provider] = Map.of(_config);
      }
      if ((_config.isNotEmpty || _providerConfigs.isNotEmpty) &&
          configuredMarker != true) {
        await _writeConfiguredMarker(true);
      }
      try {
        _legacyWebDav = await LegacyWebDavConfigStore.readSavedConfig();
      } catch (_) {
        // An unavailable legacy setting does not block an existing profile.
      }
      _profile = _config['profile'] ?? '';
      _applyPreparedProfile(
        _readProfileState(_profile) ?? _newPreparedProfile(),
      );
      LibraryStore.instance.keepHistoryForSync = hasSelectedSyncBackend;
      _ready = true;
      if (needsWebDavReview) {
        status = '请确认 HTTPS WebDAV 配置和目录后切换到多端同步';
      }
      _attachListeners();
      notifyListeners();
      _updateWebDavPolling(WidgetsBinding.instance.lifecycleState);
      if (enabled) unawaited(_autoSync());
    } catch (error) {
      _ready = false;
      status = '同步初始化失败，本机阅读不受影响';
      notifyListeners();
      rethrow;
    }
  }

  _PreparedProfile _newPreparedProfile() => (
    actor: newSyncIdentity(),
    document: SyncDocument(),
    baseline: SyncSnapshot({}),
    sequence: 0,
    published: '',
    lastSuccess: null,
    upstreamEstablished: false,
    pending: null,
  );

  SyncSnapshot _readValidatedSnapshot(Object? raw, String errorMessage) {
    if (raw is! Map) {
      throw FormatException(errorMessage);
    }
    final values = <String, Map<String, dynamic>>{};
    for (final entry in raw.entries) {
      if (entry.key is! String || entry.value is! Map) {
        throw FormatException(errorMessage);
      }
      values[entry.key as String] = Map<String, dynamic>.from(
        entry.value as Map,
      );
    }
    final snapshot = SyncSnapshot(values);
    for (final entry in snapshot.values.entries) {
      SyncSnapshot.validateKey(entry.key, entry.value);
    }
    final normalized = SyncSnapshot.fromBackup(snapshot.toBackup());
    if (syncJson(normalized.values) != syncJson(snapshot.values)) {
      throw FormatException(errorMessage);
    }
    return normalized;
  }

  _PreparedProfile? _readProfileState(String profile) {
    final raw = _box?.get(profile);
    if (raw == null) return null;
    if (raw is! String) {
      throw const FormatException('同步记录状态损坏');
    }
    final decoded = jsonDecode(raw);
    if (decoded is! Map) {
      throw const FormatException('同步记录状态损坏');
    }
    final saved = Map<String, dynamic>.from(decoded);
    final actor = saved['actor'];
    if (actor is! String || !syncActorPattern.hasMatch(actor)) {
      throw const FormatException('设备身份无效');
    }
    final document = saved['document'];
    if (document is! Map) {
      throw const FormatException('同步记录状态损坏');
    }
    final normalizedBaseline = _readValidatedSnapshot(
      saved['baseline'],
      '同步记录状态损坏',
    );
    final sequence = saved['sequence'];
    final published = saved['published'];
    if (sequence is! int ||
        sequence < 0 ||
        sequence > 9007199254740991 ||
        published is! String) {
      throw const FormatException('同步记录状态损坏');
    }
    final timestamp = saved['lastSuccess'];
    if (timestamp != null &&
        (timestamp is! int ||
            timestamp < -8640000000000000 ||
            timestamp > 8640000000000000)) {
      throw const FormatException('同步记录时间无效');
    }
    final savedPending = saved['pending'];
    final normalizedPending = savedPending == null
        ? null
        : _readValidatedSnapshot(savedPending, '同步记录待提交状态损坏');
    final parsedDocument = SyncDocument.fromJson(
      Map<String, dynamic>.from(document),
    );
    final documentSnapshot = SyncSnapshot.fromDocument(parsedDocument);
    if (syncJson(documentSnapshot.values) != syncJson(parsedDocument.visible)) {
      throw const FormatException('同步记录来源或内容无效');
    }
    return (
      actor: actor,
      document: parsedDocument,
      baseline: normalizedBaseline,
      sequence: sequence,
      published: published,
      lastSuccess: timestamp == null
          ? null
          : DateTime.fromMillisecondsSinceEpoch(timestamp),
      upstreamEstablished: saved['upstreamEstablished'] == true,
      pending: normalizedPending == null
          ? null
          : Map<String, dynamic>.from(normalizedPending.values),
    );
  }

  void _applyPreparedProfile(_PreparedProfile prepared) {
    _document = prepared.document;
    _baseline = prepared.baseline;
    _actor = prepared.actor;
    _sequence = prepared.sequence;
    _published = prepared.published;
    lastSuccess = prepared.lastSuccess;
    _journalDirty = false;
    _upstreamEstablished = prepared.upstreamEstablished;
    _pendingRecovery = prepared.pending;
    status = enabled ? '等待同步' : '未启用多端同步';
  }

  static String _encodePreparedProfile(
    _PreparedProfile prepared, {
    required bool includeUpstream,
  }) => jsonEncode({
    'actor': prepared.actor,
    'sequence': prepared.sequence,
    'published': prepared.published,
    'document': prepared.document.toJson(),
    'baseline': prepared.baseline.values,
    'lastSuccess': prepared.lastSuccess?.millisecondsSinceEpoch,
    if (includeUpstream) 'upstreamEstablished': prepared.upstreamEstablished,
    'pending': ?prepared.pending,
  });

  Map<String, dynamic>? _pendingRecovery;
  Future<void> _persist({Map<String, dynamic>? pending}) async {
    final prepared = (
      actor: _actor,
      document: _document,
      baseline: _baseline,
      sequence: _sequence,
      published: _published,
      lastSuccess: lastSuccess,
      upstreamEstablished: _upstreamEstablished,
      pending: pending,
    );
    final includeUpstream = _config['provider'] == 'webdav';
    final encoded = await Isolate.run(
      () => _encodePreparedProfile(prepared, includeUpstream: includeUpstream),
    );
    await _box!.put(_profile, encoded);
    await _box!.flush();
    _journalDirty = false;
  }

  @override
  Future<void> configure(Map<String, String> config) =>
      _saveConfiguration(config, verifyAccess: true);

  Future<void> _saveConfiguration(
    Map<String, String> config, {
    required bool verifyAccess,
  }) async {
    if (_configuring) throw const SyncFailure('请等待当前同步设置保存完成');
    _configuring = true;
    try {
      await _configure(config, verifyAccess: verifyAccess);
    } finally {
      _configuring = false;
      _updateWebDavPolling(WidgetsBinding.instance.lifecycleState);
    }
    if (enabled) unawaited(_autoSync());
  }

  Future<void> _configure(
    Map<String, String> config, {
    required bool verifyAccess,
  }) async {
    if (!ready) throw const SyncFailure('本机同步存储尚未准备好');
    final submitted = Map<String, String>.of(config);
    final previewRevision = submitted.remove('webdavPreview');
    final key = submitted['provider']!;
    final original = Map<String, String>.of(
      key == 'webdav' ? _savedWebDav() : _providerConfigs[key] ?? {},
    );
    final followsSavedCredential =
        original['profile'] != null &&
        (submitted['password'] ?? '') == (original['password'] ?? '');
    if (_running != null) await _running;
    await _serial(() async {
      final prior = key == 'webdav'
          ? _savedWebDav()
          : _providerConfigs[key] ?? {};
      if (followsSavedCredential && prior['profile'] != original['profile']) {
        throw const SyncFailure('登录状态已变化，请重新打开同步设置后保存');
      }
      final effective = {
        ...submitted,
        if (followsSavedCredential) 'password': prior['password'] ?? '',
      };
      final changed = [
        'provider',
        'endpoint',
        'username',
        'password',
        'domain',
        'implicit',
        'folderId',
        'folderParent',
      ].any((key) => effective[key] != prior[key]);
      // Toggling certificate verification on the same server re-verifies via
      // preview without recreating the sync profile/baseline.
      final tlsChanged =
          isWebDavProvider(key) &&
          (effective['allowInsecureTls'] == 'true') !=
              (prior['allowInsecureTls'] == 'true');
      final changingWebDav =
          changed ||
          tlsChanged ||
          key != _config['provider'] ||
          needsWebDavReview;
      final requiresPreview =
          key == 'webdav' &&
          effective['enabled'] == 'true' &&
          (previewRevision != null || changingWebDav);
      if (requiresPreview && previewRevision == null) {
        throw const SyncFailure('同步数据已变化，请重新预览后再保存');
      }
      if (verifyAccess &&
          isWebDavProvider(key) &&
          effective['enabled'] == 'true') {
        final client = WebDavClient(_upstreamConfig(effective));
        try {
          await client.verifyAccess(compatible: key == 'webdav-compat');
        } on WebDavException catch (error) {
          throw SyncFailure(error.message);
        } finally {
          client.close();
        }
      }
      // Read the latest local and remote revisions after the probe's network
      // round trips, immediately before preparing the new profile.
      if (requiresPreview &&
          (await _previewWebDav(effective)).revision != previewRevision) {
        throw const SyncFailure('同步数据已变化，请重新预览后再保存');
      }
      final next = {
        ...effective,
        if (effective['enabled'] == 'true') 'unifiedSyncConfirmed': 'true',
        'profile': changed || (prior['profile'] ?? '').isEmpty
            ? newSyncIdentity()
            : prior['profile']!,
      };
      final prepared = await _prepareProfile(next['profile']!);
      final providerConfigs = {..._providerConfigs, key: next};
      final providerConfig = Map<String, String>.of(next);
      // Store the inactive profile first. An interrupted settings save must
      // never point the old in-memory journal at the new destination.
      final wasUnavailable = !_secureStorageAvailable;
      try {
        await _secrets.write(
          key: 'fqapp.multi-device-sync.providers.v1',
          value: jsonEncode(providerConfigs),
        );
        await _secrets.write(
          key: 'fqapp.multi-device-sync.config.v1',
          value: jsonEncode(next),
        );
      } catch (_) {
        _secureStorageAvailable = false;
        _secureStorageWarning = '系统安全存储暂不可用，无法保存同步凭据，请恢复系统密钥服务后重试。';
        notifyListeners();
        if (wasUnavailable) {
          throw const SyncFailure('系统安全存储暂不可用，无法保存同步配置，请稍后重试');
        }
        rethrow;
      }
      _secureStorageAvailable = true;
      _secureStorageWarning = null;
      await _writeConfiguredMarker(true);
      _timer?.cancel();
      _captureWork.cancelHistoryDelay();
      _config = next;
      LibraryStore.instance.keepHistoryForSync = hasSelectedSyncBackend;
      _profile = next['profile']!;
      _providerConfigs[key] = providerConfig;
      _applyPreparedProfile(prepared);
      notifyListeners();
    });
  }

  Future<_PreparedProfile> _prepareProfile(String profile) async {
    final box = _box!;
    final existing = _readProfileState(profile);
    if (existing != null) {
      return existing;
    }

    final local = await _current();
    final current = local.snapshot;
    final actor = newSyncIdentity();
    final document = SyncDocument();
    for (final entry in current.values.entries) {
      final value = entry.value;
      final wall = value['time'] ?? value['addedAt'] ?? value['at'];
      document.change(
        entry.key,
        value,
        actor: actor,
        wall: wall is num && wall.isFinite ? wall.toInt() : 0,
      );
    }
    final prepared = (
      actor: actor,
      document: document,
      baseline: current,
      sequence: 0,
      published: '',
      lastSuccess: null,
      upstreamEstablished: false,
      pending: null,
    );
    await box.put(
      profile,
      _encodePreparedProfile(prepared, includeUpstream: true),
    );
    await box.flush();
    return _readProfileState(profile)!;
  }

  @override
  Future<void> setAutoSync(bool value) async {
    if (_config['provider'] == null) return;
    if (value && needsWebDavReview) {
      throw const SyncFailure('请先重新打开同步设置，确认目标后再启用');
    }
    if (!value) {
      _timer?.cancel();
      _activeTransport?.close();
      _activeUpstream?.close();
    }
    await _saveConfiguration({
      ..._config,
      'enabled': '$value',
    }, verifyAccess: false);
  }

  Future<void> _saveProviderConfigs() => _secrets.write(
    key: 'fqapp.multi-device-sync.providers.v1',
    value: jsonEncode(_providerConfigs),
  );

  Future<void> saveProviderCredentials(
    String provider,
    Map<String, String> updates, {
    String? profile,
  }) => _serial(() async {
    final prior = _providerConfigs[provider];
    if (prior == null) return;
    final target = profile ?? prior['profile'];
    if (prior['profile'] == target) {
      _providerConfigs[provider] = {...prior, ...updates};
      await _saveProviderConfigs();
    }
    if (_config['provider'] == provider && _config['profile'] == target) {
      _config = {..._config, ...updates};
      await _secrets.write(
        key: 'fqapp.multi-device-sync.config.v1',
        value: jsonEncode(_config),
      );
    }
    notifyListeners();
  });

  SyncTransport transportFor(Map<String, String> config) {
    final provider = config['provider'];
    if (isWebDavProvider(provider)) {
      return WebDavSyncTransport(
        config['endpoint'] ?? '',
        config['username'] ?? '',
        config['password'] ?? '',
        allowInsecureTls: config['allowInsecureTls'] == 'true',
      );
    }
    if ({'ftp', 'ftps', 'smb'}.contains(provider)) {
      return NativeSyncTransport(config);
    }
    return createCloudSyncTransport(
      config,
      (updates) => saveProviderCredentials(
        provider!,
        updates,
        profile: config['profile'],
      ),
    );
  }

  late final _captureWork = CoalescedSyncWork(
    enqueue: (action) => _serial(action),
    run: () async {
      if (!enabled || !ready || _stopping) return;
      try {
        if (await _capture()) _schedule();
      } catch (_) {
        status = '本地同步日志写入失败，记录仍保存在本机';
        _schedule();
        notifyListeners();
      }
    },
  );

  void _changed() {
    if (!enabled || !ready || _stopping) return;
    _captureWork.request();
  }

  void _readTimeChanged() {
    if (!enabled || !ready || _stopping) return;
    _captureWork.requestAfterHistoryIdle();
  }

  void _historyChanged(BoxEvent event) {
    if (!enabled || !ready || _stopping) return;
    if (event.deleted) {
      _changed();
    } else {
      _captureWork.requestAfterHistoryIdle();
    }
  }

  void _schedule() {
    if (_timer?.isActive ?? false) return;
    // Local scans coalesce independently; throttle network writes while a
    // player updates its position every few seconds.
    final elapsed = DateTime.now().difference(_lastAttempt ?? DateTime(2000));
    final wait = elapsed.inSeconds >= 30 ? 2 : 30 - elapsed.inSeconds;
    _timer = Timer(Duration(seconds: wait), () => unawaited(_autoSync()));
  }

  void _updateWebDavPolling(AppLifecycleState? state) {
    final foreground =
        state == null ||
        state == AppLifecycleState.resumed ||
        state == AppLifecycleState.inactive;
    if (!enabled ||
        !isWebDavProvider(_config['provider']) ||
        _stopping ||
        !foreground) {
      _webDavPoll?.cancel();
      _webDavPoll = null;
      return;
    }
    _webDavPoll ??= Timer.periodic(
      const Duration(minutes: 2),
      (_) => unawaited(_autoSync()),
    );
  }

  Future<
    ({
      SyncSnapshot snapshot,
      Set<String> unavailablePrefixes,
      List<String> unavailableLabels,
    })
  >
  _current() async {
    final library = await LibraryStore.instance.backupSnapshot();
    final shelf = ShelfStore.instance.records();
    final stats = ReadingStatsBackup.capture(
      days: LibraryStore.instance.readTimeSnapshot(),
      kinds: LibraryStore.instance.readTimeKindSnapshot(),
    );

    final unavailablePrefixes = <String>{};
    final unavailableLabels = <String>[];

    final Map<String, dynamic> groups;
    if (ShelfGroupStore.instance.isReady) {
      groups = ShelfGroupStore.instance.backupOrganization();
    } else {
      groups = const <String, dynamic>{};
      unavailablePrefixes.addAll(const ['gp|', 'ga|']);
      unavailableLabels.add('分组');
    }

    ReaderMarksBackup? marks;
    var bookmarks = const <ReaderBookmark>[];
    var paragraphs = const <ReaderUnderline>[];
    var selections = const <ReaderRangeUnderline>[];
    if (ReaderBookmarkStore.hiveReady) {
      try {
        bookmarks =
            (await (bookmarksReaderForTest ??
                    ReaderBookmarkStore.instance.backupSnapshot)())
                .where((b) => !b.bookId.startsWith('local_'))
                .toList();
      } catch (_) {
        unavailablePrefixes.add('bm|');
        unavailableLabels.add('书签');
      }
    } else {
      unavailablePrefixes.add('bm|');
      unavailableLabels.add('书签');
    }
    if (ReaderUnderlineStore.hiveReady) {
      try {
        final underlines =
            await (underlinesReaderForTest ??
                ReaderUnderlineStore.instance.backupSnapshot)();
        paragraphs = underlines.paragraphs
            .where((p) => !p.bookId.startsWith('local_'))
            .toList();
        selections = underlines.selections
            .where((s) => !s.bookId.startsWith('local_'))
            .toList();
      } catch (_) {
        unavailablePrefixes.addAll(const ['up|', 'ur|']);
        unavailableLabels.add('划线');
      }
    } else {
      unavailablePrefixes.addAll(const ['up|', 'ur|']);
      unavailableLabels.add('划线');
    }
    final candidateMarks = ReaderMarksBackup(
      bookmarks: bookmarks,
      paragraphs: paragraphs,
      selections: selections,
    );
    if (!candidateMarks.isEmpty) marks = candidateMarks;

    TextReplacementsBackup? replacements;
    try {
      await TextReplacementStore.instance.load();
      if (TextReplacementStore.instance.loadFailed) {
        unavailablePrefixes.addAll(const ['tr|', 'trm|']);
        unavailableLabels.add('替换规则');
      } else {
        final tr = TextReplacementStore.instance.snapshot;
        if (tr.rules.isNotEmpty) {
          replacements = TextReplacementsBackup(
            enabled: tr.enabled,
            rules: tr.rules,
          );
        }
      }
    } catch (_) {
      unavailablePrefixes.addAll(const ['tr|', 'trm|']);
      unavailableLabels.add('替换规则');
    }

    ThemeBackup? themes;
    PortableSettingsBackup? settings;
    SharedPreferences? sp;
    try {
      sp =
          await (preferencesProviderForTest ?? SharedPreferences.getInstance)();
    } catch (_) {
      unavailablePrefixes.addAll(const ['th|', 'thp|', 'st|']);
      unavailableLabels.add('主题与设置');
    }
    if (sp != null) {
      try {
        final th = PortableSettingsStore.captureTheme(sp);
        if (!th.isEmpty) themes = th;
      } catch (_) {
        unavailablePrefixes.addAll(const ['th|', 'thp|']);
        unavailableLabels.add('主题');
      }
      try {
        final st = PortableSettingsStore.captureSettings(sp);
        if (!st.isEmpty) settings = st;
      } catch (_) {
        unavailablePrefixes.add('st|');
        unavailableLabels.add('便携设置');
      }
    }

    final snapshot = await Isolate.run(
      () => SyncSnapshot.fromBackup(
        LibraryBackup.capture(
          shelf: shelf,
          history: library.history,
          watched: library.watched,
          groups: groups,
          readingMarks: marks,
          readingStats: stats.isEmpty ? null : stats,
          textReplacements: replacements,
          themes: themes,
          settings: settings,
        ),
      ),
    );
    return (
      snapshot: snapshot,
      unavailablePrefixes: unavailablePrefixes,
      unavailableLabels: unavailableLabels,
    );
  }

  static WebDavConfig _upstreamConfig(Map<String, String> config) =>
      WebDavConfig(
        directory: config['endpoint'] ?? '',
        username: config['username'] ?? '',
        password: config['password'] ?? '',
        enabled: true,
        allowInsecureTls: config['allowInsecureTls'] == 'true',
      );

  @override
  Future<WebDavSyncPreview> previewWebDav(Map<String, String> config) async {
    if (!ready) throw const SyncFailure('本机同步存储尚未准备好');
    return _serial(() => _previewWebDav(config));
  }

  Future<WebDavSyncPreview> _previewWebDav(Map<String, String> config) async {
    final local = await _current();
    final current = local.snapshot;
    final skippedPrefixes = local.unavailablePrefixes;
    final prior = _savedWebDav();
    final sameTarget = [
      'endpoint',
      'username',
      'password',
    ].every((key) => prior[key] == config[key]);
    final saved = sameTarget ? _readProfileState(prior['profile'] ?? '') : null;
    final baseline = saved?.baseline.values ?? const {};
    final document = saved?.document ?? SyncDocument();
    for (final key in {
      ...baseline.keys.cast<String>(),
      ...current.values.keys,
    }) {
      if (skippedPrefixes.any(key.startsWith)) continue;
      final value = current.values[key];
      if (syncJson(value) == syncJson(baseline[key])) continue;
      document.change(
        key,
        value,
        actor: saved?.actor ?? 'eeeeeeeeeeeeeeeeeeeeeeeeeeeeeeee',
        wall:
            (value?['time'] ?? value?['addedAt'] ?? value?['at']) as int? ?? 0,
      );
    }

    late final ({SyncDocument document, LibraryBackup? remote, String revision})
    preview;
    try {
      final upstream = UpstreamWebDavExchange.connect(_upstreamConfig(config));
      try {
        preview = await upstream.preview(
          document,
          requireJournal: saved?.upstreamEstablished == true,
        );
      } finally {
        upstream.close();
      }
    } on WebDavException catch (error) {
      throw SyncFailure(error.message);
    }

    final remote = preview.remote;
    final remoteBackup = remote == null
        ? null
        : SyncSnapshot.fromBackup(remote).toBackup();
    if (config[syncPreferLocalKey] == 'true') {
      applyLocalPriority(
        preview.document,
        current,
        actor: saved?.actor ?? 'eeeeeeeeeeeeeeeeeeeeeeeeeeeeeeee',
        wall: DateTime.now().millisecondsSinceEpoch,
      );
    }
    final desired = SyncSnapshot.fromDocument(preview.document);
    final backup = desired.toBackup();
    final localBackup = current.toBackup();
    return WebDavSyncPreview(
      revision: sha256
          .convert(
            utf8.encode(
              syncJson([
                config['endpoint'],
                config['username'],
                config['allowInsecureTls'] == 'true',
                preview.revision,
                current.values,
                config[syncPreferLocalKey] ?? '',
              ]),
            ),
          )
          .toString(),
      cloudShelf: remoteBackup?.shelf.length ?? 0,
      cloudHistory: remoteBackup?.history.length ?? 0,
      cloudEpisodes: remoteBackup?.episodeCount ?? 0,
      localShelf: localBackup.shelf.length,
      localHistory: localBackup.history.length,
      localEpisodes: localBackup.episodeCount,
      mergedShelf: backup.shelf.length,
      mergedHistory: backup.history.length,
      mergedEpisodes: backup.episodeCount,
      localRemovals: current.values.keys
          .where((key) => !desired.values.containsKey(key))
          .length,
    );
  }

  Future<bool> _capture() async {
    // Explicit sync and in-flight reconciliation already read current history.
    _captureWork.cancelHistoryDelay();
    final local = await _current();
    _lastSkippedDomains = List<String>.unmodifiable(local.unavailableLabels);
    final pending = _pendingRecovery;
    final captured = await diffLocalSyncCapture(
      local.snapshot,
      _baseline,
      pending,
      skippedPrefixes: local.unavailablePrefixes,
    );
    final current = captured.current;
    final firstCapture = _box!.get(_profile) == null;
    final changed = captured.changes.isNotEmpty;
    for (final key in captured.changes.keys) {
      final value = current.values[key];
      // Publish the read time in wall as well for older peers.
      _document.change(
        key,
        value,
        actor: _actor,
        wall:
            bookProgressTime(key, value) ??
            (firstCapture
                ? ((value?['time'] ?? value?['addedAt'] ?? value?['at'] ?? 0)
                          as num)
                      .toInt()
                : DateTime.now().millisecondsSinceEpoch),
      );
    }
    _baseline = current;
    _pendingRecovery = null;
    // Also persist recovery reconciliation when it produced no new operation.
    _journalDirty =
        _journalDirty ||
        changed ||
        pending != null ||
        _box!.get(_profile) == null;
    if (_journalDirty) {
      await _persist();
    }
    return changed;
  }

  SyncTransport _transport() {
    return transportFor(_config);
  }

  Future<void> _autoSync() {
    final state = WidgetsBinding.instance.lifecycleState;
    if (!enabled ||
        state == AppLifecycleState.paused ||
        state == AppLifecycleState.hidden ||
        state == AppLifecycleState.detached) {
      return Future.value();
    }
    return sync();
  }

  @override
  Future<void> sync() {
    if (!ready ||
        !hasSelectedSyncBackend ||
        needsWebDavReview ||
        _stopping ||
        _configuring) {
      return Future.value();
    }
    if (_running != null) return _running!;
    final future = _sync();
    _running = future;
    return future.whenComplete(() => _running = null);
  }

  Future<void> _applyMerged(SyncSnapshot desired) async {
    final backup = await prepareMergedSyncApply(desired, _baseline);
    if (backup == null) return;
    // Capture a local pre-sync snapshot before mutating local stores so the
    // user can one-tap roll back any unexpected remote merge.
    BackupSnapshotMeta? snapshot;
    try {
      snapshot = await BackupSnapshotStore.instance.capture(
        reason: '云端同步合并前自动快照',
      );
    } catch (_) {
      // Snapshot directory may be unavailable in isolated test bindings.
    }
    // Write the intent first so a process death cannot turn a downloaded
    // deletion into a fresh local add on next startup.
    await _persist(pending: desired.values);
    _pendingRecovery = desired.values;
    try {
      final shelfApplied = await ShelfStore.instance.applySyncedRecords(
        incoming: backup.shelf,
        acceptsCurrent: (shelf) => SyncSnapshot.fromBackup(
          LibraryBackup.capture(shelf: shelf, history: [], watched: {}),
        ).sameDomain(_baseline, 's|'),
      );
      if (shelfApplied) _baseline.replaceDomain(desired, 's|');
      final libraryApplied = await LibraryStore.instance.applySyncedRecords(
        history: backup.history,
        watched: backup.watched,
        acceptsCurrent: (history, watched) {
          final current = SyncSnapshot.fromBackup(
            LibraryBackup.capture(
              shelf: [],
              history: history,
              watched: watched,
            ),
          );
          return current.sameDomain(_baseline, 'h|') &&
              current.sameDomain(_baseline, 'w|');
        },
      );
      if (libraryApplied) {
        _baseline.replaceDomain(desired, 'h|');
        _baseline.replaceDomain(desired, 'w|');
      }

      // Expanded sync domains: reading stats, groups, marks, rules, themes, settings.
      if (!desired.sameDomain(_baseline, 'rt|')) {
        if (backup.readingStats case final stats? when !stats.isEmpty) {
          await LibraryStore.instance.mergeReadTimeBackup(
            days: stats.days,
            kinds: stats.kinds,
          );
        }
        _baseline.replaceDomain(desired, 'rt|');
      }
      if ((!desired.sameDomain(_baseline, 'gp|') ||
              !desired.sameDomain(_baseline, 'ga|')) &&
          ShelfGroupStore.instance.isReady) {
        if (backup.groups.isNotEmpty) {
          await ShelfGroupStore.instance.mergeBackup(backup.groups);
        }
        _baseline.replaceDomain(desired, 'gp|');
        _baseline.replaceDomain(desired, 'ga|');
      }
      if (!desired.sameDomain(_baseline, 'bm|') &&
          ReaderBookmarkStore.hiveReady) {
        if (backup.readingMarks case final marks?
            when marks.bookmarks.isNotEmpty) {
          await ReaderBookmarkStore.instance.mergeBackup(marks.bookmarks);
        }
        _baseline.replaceDomain(desired, 'bm|');
      }
      if ((!desired.sameDomain(_baseline, 'up|') ||
              !desired.sameDomain(_baseline, 'ur|')) &&
          ReaderUnderlineStore.hiveReady) {
        if (backup.readingMarks case final marks?
            when marks.paragraphs.isNotEmpty || marks.selections.isNotEmpty) {
          await ReaderUnderlineStore.instance.mergeBackup(
            marks.paragraphs,
            marks.selections,
          );
        }
        _baseline.replaceDomain(desired, 'up|');
        _baseline.replaceDomain(desired, 'ur|');
      }
      if (!desired.sameDomain(_baseline, 'tr|') ||
          !desired.sameDomain(_baseline, 'trm|')) {
        await TextReplacementStore.instance.load();
        if (!TextReplacementStore.instance.loadFailed) {
          if (backup.textReplacements case final tr? when !tr.isEmpty) {
            await TextReplacementStore.instance.mergeBackup(tr);
          }
          _baseline.replaceDomain(desired, 'tr|');
          _baseline.replaceDomain(desired, 'trm|');
        }
      }
      final themesChanged =
          !desired.sameDomain(_baseline, 'th|') ||
          !desired.sameDomain(_baseline, 'thp|');
      final settingsChanged = !desired.sameDomain(_baseline, 'st|');
      if (themesChanged || settingsChanged) {
        try {
          final sp =
              await (preferencesProviderForTest ??
                  SharedPreferences.getInstance)();
          if (themesChanged &&
              backup.themes != null &&
              !backup.themes!.isEmpty) {
            await PortableSettingsStore.applyTheme(sp, backup.themes!);
          }
          if (settingsChanged &&
              backup.settings != null &&
              !backup.settings!.isEmpty) {
            await PortableSettingsStore.applySettings(sp, backup.settings!);
          }
          await PortableSettingsStore.reloadAllInMemoryStores(sp);
          if (themesChanged) {
            _baseline.replaceDomain(desired, 'th|');
            _baseline.replaceDomain(desired, 'thp|');
          }
          if (settingsChanged) _baseline.replaceDomain(desired, 'st|');
        } catch (_) {}
      }

      _pendingRecovery = null;
      await _persist();
      await _capture(); // Capture user writes that raced the conditional apply.
    } catch (_) {
      if (snapshot != null) {
        try {
          await BackupSnapshotStore.instance.rollback(snapshot.id);
        } catch (_) {}
      }
      rethrow;
    }
  }

  /// Rolls back to a local snapshot while paused inside the serial sync queue
  /// so active auto-sync records the rolled-back state with a newer version.
  Future<void> rollbackToSnapshot(String snapshotId) async {
    if (!ready) {
      await BackupSnapshotStore.instance.rollback(snapshotId);
      return;
    }
    await _serial(() async {
      await BackupSnapshotStore.instance.rollback(snapshotId);
      if (enabled) {
        await _capture();
        _schedule();
      }
    });
  }

  Future<void> _sync() async {
    busy = true;
    status = '正在合并多端记录…';
    notifyListeners();
    _timer?.cancel();
    _lastAttempt = DateTime.now();
    SyncTransport? transport;
    try {
      await _serial(_capture);
      if (_config['provider'] == 'webdav') {
        final upstream = UpstreamWebDavExchange.connect(
          _upstreamConfig(_config),
        );
        _activeUpstream = upstream;
        final (published, priority) = await _serial(
          () async => (
            _document.copy(),
            _preferLocalPending ? SyncSnapshot(Map.of(_baseline.values)) : null,
          ),
        );
        final merged = await upstream.sync(
          published,
          requireJournal: _upstreamEstablished,
          localPriority: priority,
        );
        final serverVersion = await _documentVersion(merged);
        await _serial(() async {
          await _capture();
          final (document, snapshot) = await _reconcileWebDav(
            merged,
            _document,
          );
          _document = document;
          _upstreamEstablished = true;
          await _applyMerged(
            _preferLocalPending ? await _assertLocal(document) : snapshot,
          );
          lastSuccess = DateTime.now();
          await _clearLocalPriority();
          await _persist();
          if (await _documentVersion(_document) != serverVersion) {
            _schedule();
          }
        });
        _failures = 0;
        status = '同步完成';
        return;
      }
      transport = _transport();
      _activeTransport = transport;
      final exchange = SyncExchange(transport);
      final slots = await exchange.readAll(
        prepare: _config['provider'] != 'webdav-compat',
      );
      late SyncSlot outgoing;
      await _serial(() async {
        await _capture();
        final merged = _document.copy();
        for (final slot in slots.values) {
          merged.merge(slot.document);
        }
        final desired = _preferLocalPending
            ? await _assertLocal(merged)
            : SyncSnapshot.fromDocument(merged);
        _document = merged;
        if ((slots[_actor]?.sequence ?? 0) > _sequence) {
          _sequence = slots[_actor]!.sequence;
        }
        await _applyMerged(desired);
        outgoing = SyncSlot(_actor, _sequence + 1, _document.copy());
      });
      final fingerprint = sha256
          .convert(utf8.encode(syncJson(outgoing.document.toJson())))
          .toString();
      // Recreate our slots if a user intentionally changed/emptied the folder.
      final didPublish =
          fingerprint != _published || !slots.containsKey(_actor);
      if (didPublish) {
        await exchange.publish(outgoing);
      }
      await _serial(() async {
        if (didPublish) _sequence = outgoing.sequence;
        _published = fingerprint;
        lastSuccess = DateTime.now();
        await _clearLocalPriority();
        await _persist();
        if (syncJson(_document.toJson()) !=
            syncJson(outgoing.document.toJson())) {
          _schedule();
        }
      });
      _failures = 0;
      status = '同步完成';
    } catch (error) {
      _failures++;
      status = error is SyncFailure
          ? error.message
          : error is WebDavException
          ? error.message
          : error is FormatException
          ? error.message
          : '同步未完成，本机记录已保留';
      if (enabled && !_stopping) {
        _timer = Timer(
          Duration(seconds: min(300, 30 * (1 << min(_failures, 4)))),
          () => unawaited(_autoSync()),
        );
      }
    } finally {
      transport?.close();
      _activeUpstream?.close();
      _activeUpstream = null;
      _activeTransport = null;
      busy = false;
      notifyListeners();
    }
  }

  bool get _preferLocalPending => _config[syncPreferLocalKey] == 'true';

  /// Re-asserts every current local record into [document] (issue #3).
  Future<SyncSnapshot> _assertLocal(SyncDocument document) async {
    // Domains that could not be read are absent here, so they are left alone.
    final local = (await _current()).snapshot;
    applyLocalPriority(
      document,
      local,
      actor: _actor,
      wall: DateTime.now().millisecondsSinceEpoch,
    );
    return SyncSnapshot.fromDocument(document);
  }

  /// The local-priority request is one-shot: once the first merge applied it,
  /// later syncs merge normally again.
  Future<void> _clearLocalPriority() async {
    if (!_preferLocalPending) return;
    _config = Map.of(_config)..remove(syncPreferLocalKey);
    final provider = _config['provider'];
    final cached = provider == null ? null : _providerConfigs[provider];
    if (provider != null && cached != null) {
      _providerConfigs[provider] = Map.of(cached)..remove(syncPreferLocalKey);
      await _saveProviderConfigs();
    }
    await _secrets.write(
      key: 'fqapp.multi-device-sync.config.v1',
      value: jsonEncode(_config),
    );
  }

  static Future<String> _documentVersion(SyncDocument document) =>
      Isolate.run(() => syncJson(document.toJson()));

  static Future<(SyncDocument, SyncSnapshot)> _reconcileWebDav(
    SyncDocument merged,
    SyncDocument local,
  ) => Isolate.run(() {
    merged.merge(local);
    return (merged, SyncSnapshot.fromDocument(merged));
  });

  /// Called before closing Hive on desktop, and by integration tests. Cancels
  /// network IO but flushes the local journal; no reading records are removed.
  Future<void> shutdown() async {
    _stopping = true;
    _captureWork.cancelHistoryDelay();
    _timer?.cancel();
    _webDavPoll?.cancel();
    _activeTransport?.close();
    _activeUpstream?.close();
    await _running;
    if (_box == null) return;
    if (_listenersAttached) {
      await _historySubscription?.cancel();
      _historySubscription = null;
      LibraryStore.instance.watchedListenable.removeListener(_changed);
      LibraryStore.instance.readTimeListenable.removeListener(_readTimeChanged);
      ShelfStore.instance.listenable.removeListener(_changed);
      ShelfGroupStore.instance.listenable.removeListener(_changed);
      TextReplacementStore.instance.changes.removeListener(_changed);
      AppThemeStyleStore.instance.removeListener(_changed);
      WidgetsBinding.instance.removeObserver(this);
      _listenersAttached = false;
    }
    if (enabled) await _serial(_capture);
    _timer?.cancel();
  }

  @override
  void didChangeAppLifecycleState(AppLifecycleState state) {
    _updateWebDavPolling(state);
    if (state == AppLifecycleState.resumed) unawaited(_autoSync());
    if (state == AppLifecycleState.paused) _changed();
  }
}

/// `flutter_secure_storage` has no HarmonyOS implementation. On HarmonyOS the
/// sync credentials use the app's HUKS-backed `fqapp/secure_keys` channel;
/// other platforms keep the upstream storage unchanged.
class _SyncSecrets {
  const _SyncSecrets();
  static const _plugin = FlutterSecureStorage();
  static const _harmony = HarmonySecureKeyStorage();
  static bool get _onHarmony => !kIsWeb && Platform.operatingSystem == 'ohos';

  Future<String?> read({required String key}) =>
      _onHarmony ? _harmony.read(key) : _plugin.read(key: key);

  Future<void> write({required String key, required String value}) => _onHarmony
      ? _harmony.write(key, value)
      : _plugin.write(key: key, value: value);
}
