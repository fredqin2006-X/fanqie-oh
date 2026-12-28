import 'package:flutter/services.dart' show Clipboard;
import 'package:flutter/material.dart';
import 'package:url_launcher/url_launcher.dart';

import '../services/platform_channel.dart';
import '../services/sync/multi_device_sync_service.dart';
import '../services/sync/sync_folder_name.dart';
import '../services/sync/sync_settings_store.dart';
import '../services/sync/sync_setup_session.dart';
import '../services/sync/sync_transport.dart';
import '../services/webdav_http_client.dart';
import '../widgets/settings/settings_widgets.dart';
import 'sync_folder_picker.dart';

typedef CloudSyncLogin = Future<String?> Function(String provider);
Future<String?> loginCloudSync(String provider) => const AppMethodChannel(
  'fqapp/cloud_login',
).invokeMethod<String>('login', {'provider': provider});

class SyncSetupPage extends StatefulWidget {
  const SyncSetupPage({
    super.key,
    required this.provider,
    required this.store,
    required this.openSession,
    required this.login,
  });
  final String provider;
  final SyncSettingsStore store;
  final SyncSetupFactory openSession;
  final CloudSyncLogin login;
  @override
  State<SyncSetupPage> createState() => _SyncSetupPageState();
}

class _SyncSetupPageState extends State<SyncSetupPage> {
  static const _weiyunAuthorizationUrl = 'https://www.weiyun.com/authorize';

  final address = TextEditingController(),
      username = TextEditingController(),
      password = TextEditingController(),
      domain = TextEditingController(),
      weiyunToken = TextEditingController(),
      folderName = TextEditingController(text: defaultSyncFolderName);
  final _scroll = ScrollController();
  SyncSetupSession? session;
  Map<String, String>? selection;
  WebDavSyncPreview? preview;
  bool busy = false, implicit = false, manual = false;
  bool allowInsecureTls = false;
  bool weiyunTokenEntry = false;
  bool preferLocal = false;
  String _tlsOrigin = '';
  int step = 0;
  String? error;
  late String provider = widget.provider;
  bool get jianguoyun =>
      isWebDavProvider(provider) &&
      isJianguoyunWebDav(Uri.tryParse(address.text.trim()));
  bool get cloud =>
      !isWebDavProvider(provider) && !{'ftp', 'ftps', 'smb'}.contains(provider);
  String get title => SyncProvider.byId(provider).title;
  WebDavSyncSettings? get webDavSettings => switch (widget.store) {
    final WebDavSyncSettings settings when provider == 'webdav' => settings,
    _ => null,
  };

  @override
  void initState() {
    super.initState();
    final saved = widget.store.configFor(provider);
    _loadFields(saved);
    address.addListener(_onAddressChanged);
  }

  static String _serverAuthority(String raw) {
    final uri = Uri.tryParse(raw.trim());
    if (uri == null || uri.host.isEmpty) return '';
    final host = normalizeWebDavTlsHost(uri.host);
    final port = uri.hasPort ? uri.port : (uri.scheme == 'http' ? 80 : 443);
    return '$host:$port';
  }

  void _loadFields(Map<String, String> saved) {
    address.text = saved['endpoint'] ?? '';
    username.text = saved['username'] ?? '';
    password.text = saved['password'] ?? '';
    domain.text = saved['domain'] ?? '';
    implicit = saved['implicit'] == 'true';
    allowInsecureTls =
        isWebDavProvider(provider) && saved['allowInsecureTls'] == 'true';
    _tlsOrigin = _serverAuthority(address.text);
  }

  void _onAddressChanged() {
    if (!isWebDavProvider(provider)) return;
    final current = _serverAuthority(address.text);
    if (_tlsOrigin == current) return;
    // A self-signed exception must not carry over to another server.
    setState(() {
      error = null;
      allowInsecureTls = false;
      _tlsOrigin = current;
    });
  }

  Future<void> _toggleAllowInsecureTls(bool value) async {
    if (!value) {
      setState(() {
        allowInsecureTls = false;
        _tlsOrigin = _serverAuthority(address.text);
      });
      return;
    }
    final target = Uri.tryParse(address.text.trim())?.host ?? '';
    final targetLine = target.isEmpty ? '' : '当前服务器：$target\n\n';
    final confirmed = await showSettingsConfirmDialog(
      context: context,
      title: '跳过 HTTPS 证书验证？',
      scrollable: true,
      message:
          '$targetLine'
          '公共网盘请保持证书验证开启。跳过验证无法解决账号或目录权限问题。仅建议在可信内网使用自签名证书时开启。\n\n'
          '开启后将不再验证该 WebDAV 服务器的身份；在公共或不可信网络上，'
          'WebDAV 账号密码与同步数据可能被中间人截获或篡改。\n\n'
          '此选项仅对当前 WebDAV 服务器生效，默认关闭，不影响应用内其他网络请求。',
      confirmLabel: '了解风险并开启',
      destructive: true,
    );
    if (!mounted || !confirmed) return;
    setState(() {
      allowInsecureTls = true;
      _tlsOrigin = _serverAuthority(address.text);
      error = null;
    });
  }

  @override
  void dispose() {
    _scroll.dispose();
    address.removeListener(_onAddressChanged);
    for (final controller in [
      address,
      username,
      password,
      domain,
      weiyunToken,
      folderName,
    ]) {
      controller.dispose();
    }
    session?.close();
    super.dispose();
  }

  Map<String, String> form({String? token}) => {
    'provider': provider,
    'endpoint': address.text.trim(),
    'username': username.text.trim(),
    'password': token ?? password.text,
    'domain': domain.text.trim(),
    'implicit': '$implicit',
    if (isWebDavProvider(provider)) 'allowInsecureTls': '$allowInsecureTls',
    'enabled': 'false',
    if ((token ?? password.text) == _savedForFormat['password'] &&
        _savedForFormat['profile'] != null)
      'profile': _savedForFormat['profile']!,
  };

  Map<String, String> get _savedForFormat => widget.store.configFor(provider);

  Future<void> run(Future<void> Function() action) async {
    setState(() {
      busy = true;
      error = null;
    });
    try {
      await action();
    } catch (failure) {
      if (mounted) {
        setState(
          () => error = failure is SyncFailure
              ? failure.message
              : '操作未完成，请检查连接或重新登录',
        );
        if (isWebDavProvider(provider)) {
          WidgetsBinding.instance.addPostFrameCallback((_) {
            if (!mounted || error == null || !_scroll.hasClients) return;
            _scroll.jumpTo(_scroll.position.maxScrollExtent);
          });
        }
      }
    } finally {
      if (mounted) setState(() => busy = false);
    }
  }

  Future<void> login() => run(() async {
    final token = await widget.login(provider);
    if (!mounted || token == null || token.isEmpty) return;
    password.text = token;
    await connect();
  });

  Future<void> openWeiyunAuthorization() async {
    final confirmed = await showSettingsConfirmDialog(
      context: context,
      title: '在微云官网申请 API Key',
      message:
          '打开官网后，先点右上角的「登录」。\n\n'
          '受微信扫码登录限制，建议用电脑或另一台手机打开下面的网址，再用微信扫码登录。\n\n'
          '$_weiyunAuthorizationUrl',
      confirmLabel: '继续打开官网',
    );
    if (!mounted || !confirmed) return;
    await run(() async {
      final opened = await launchUrl(
        Uri.parse(_weiyunAuthorizationUrl),
        mode: LaunchMode.externalApplication,
      );
      if (!opened) {
        throw const SyncFailure('无法打开微云官网，请在浏览器访问 $_weiyunAuthorizationUrl');
      }
    });
  }

  Future<void> pasteWeiyunAuthorization() => run(() async {
    final text = (await Clipboard.getData(Clipboard.kTextPlain))?.text?.trim();
    if (!mounted) return;
    if (text == null || text.isEmpty) {
      throw const SyncFailure('请先从微云官网复制 API Key');
    }
    weiyunToken.text = text;
  });

  Future<void> connectWeiyunToken() => run(() async {
    final token = weiyunToken.text.trim();
    if (token.isEmpty) throw const SyncFailure('请先粘贴微云 API Key');
    await connect(token: token);
  });

  Future<void> connect({String? token}) async {
    if (isWebDavProvider(provider)) {
      _tlsOrigin = _serverAuthority(address.text);
    }
    final opened = await widget.openSession(form(token: token));
    if (!mounted) {
      opened.close();
      return;
    }
    session?.close();
    session = opened;
    await opened.folders(opened.root);
    if (!mounted) return;
    setState(() => step = 1);
    await chooseFolder();
  }

  Future<void> chooseFolder() async {
    final saved = widget.store.configFor(provider);
    final previousFolderName = (saved['endpoint'] ?? '')
        .split('/')
        .where((part) => part.isNotEmpty)
        .lastOrNull;
    final selected = await Navigator.of(context).push<SyncFolder>(
      MaterialPageRoute(
        builder: (_) => SyncFolderPicker(
          session: session!,
          previousFolderId: saved['folderId'],
          previousFolderName: previousFolderName,
        ),
      ),
    );
    if (!mounted || selected == null) return;
    setState(() {
      selection = session!.select(selected);
      preview = null;
      step = manual ? 3 : 2;
    });
  }

  Future<void> finishToken() => run(() async {
    if (password.text.trim().isEmpty) throw const SyncFailure('请填写 Token');
    final opened = await widget.openSession(form());
    if (!mounted) {
      opened.close();
      return;
    }
    session?.close();
    session = opened;
    final folders = await opened.folders(opened.root);
    final matches = folders
        .where((folder) => folder.name == folderName.text.trim())
        .toList();
    SyncFolder selected;
    if (matches.length > 1) throw const SyncFailure('存在重名目录，请返回修改目录名');
    if (matches.isNotEmpty) {
      selected = matches.single;
    } else {
      if (!mounted) return;
      final confirmed = await showSettingsConfirmDialog(
        context: context,
        title: '新建同步目录',
        message: '没有找到“${folderName.text.trim()}”，是否新建此目录？',
        confirmLabel: '新建',
      );
      if (!confirmed) return;
      selected = await opened.createFolder(opened.root, folderName.text.trim());
    }
    if (mounted) {
      setState(() {
        selection = opened.select(selected);
        step = 3;
      });
    }
  });

  Future<void> save() => run(() async {
    await widget.store.configure({
      ...selection!,
      'enabled': 'true',
      if (preview != null) 'webdavPreview': preview!.revision,
      if (preferLocal && _webDavFamily) syncPreferLocalKey: 'true',
    });
    if (mounted) Navigator.pop(context, true);
  });

  bool get _webDavFamily => provider == 'webdav' || provider == 'webdav-compat';

  Future<void> previewTarget() => run(() async {
    setState(() => preview = null);
    final result = await webDavSettings!.previewWebDav({
      ...selection!,
      if (preferLocal) syncPreferLocalKey: 'true',
    });
    if (mounted) setState(() => preview = result);
  });

  Widget field(
    TextEditingController controller,
    String label, {
    bool secret = false,
    String? hint,
  }) => Padding(
    padding: const EdgeInsets.only(bottom: 16),
    child: TextField(
      key: ValueKey('sync-field-$label'),
      controller: controller,
      enabled: !busy,
      obscureText: secret,
      autocorrect: false,
      enableSuggestions: false,
      decoration: InputDecoration(
        labelText: label,
        hintText: hint,
        border: const OutlineInputBorder(),
      ),
    ),
  );

  @override
  Widget build(BuildContext context) {
    final review = step == (manual ? 3 : 2);
    final heading = review
        ? '确认同步设置'
        : step == 0
        ? (weiyunTokenEntry ? '填写微云 API Key' : '登录$title')
        : step == 1
        ? '选择同步目录'
        : '填写 Token';
    return SettingsScaffold(
      title: heading,
      body: SafeArea(
        child: Center(
          child: ConstrainedBox(
            constraints: const BoxConstraints(maxWidth: 640),
            child: ListView(
              controller: _scroll,
              padding: const EdgeInsets.all(16),
              children: [
                if (step != 0 || provider != 'weiyun') ...[
                  Text(
                    manual ? '登录 → 目录 → Token → 保存' : '登录 → 选择目录 → 保存',
                    textAlign: TextAlign.center,
                  ),
                  const SizedBox(height: 24),
                ],
                if (step == 0) ...[
                  if (!cloud) ...[
                    field(
                      address,
                      '服务器地址',
                      hint: isWebDavProvider(provider)
                          ? 'https://example.com/dav/'
                          : provider == 'smb'
                          ? 'smb://NAS/共享名/'
                          : '$provider://host/',
                    ),
                    if (jianguoyun) ...[
                      SettingsGroupCard(
                        indent: 16,
                        children: [
                          SettingsRow(
                            title: provider == 'webdav'
                                ? '坚果云建议使用 WebDAV 兼容模式'
                                : '坚果云 · WebDAV 兼容模式',
                            subtitle:
                                '请使用坚果云账号和第三方应用密码，保留 HTTPS 证书验证。所有设备需选择相同模式和目录。',
                          ),
                          if (provider == 'webdav')
                            TextButton(
                              onPressed: busy
                                  ? null
                                  : () => setState(() {
                                      provider = 'webdav-compat';
                                      allowInsecureTls = false;
                                      error = null;
                                    }),
                              child: const Text('切换到兼容模式'),
                            ),
                        ],
                      ),
                      const SizedBox(height: 16),
                    ],
                    field(username, '账号'),
                    field(password, '密码', secret: true),
                    if (isWebDavProvider(provider))
                      SettingsGroupCard(
                        children: [
                          SettingsRow(
                            title: '跳过 HTTPS 证书验证',
                            subtitle:
                                '公共网盘请保持此开关关闭。仅用于可信内网的自签名证书。'
                                '开启后不再验证服务器身份，在不可信网络上账号密码与同步数据可能被中间人截获。',
                            trailing: SettingsSwitch(
                              key: const ValueKey(
                                'sync-webdav-allow-insecure-tls',
                              ),
                              value: allowInsecureTls,
                              semanticLabel: '跳过 HTTPS 证书验证',
                              onChanged: busy ? null : _toggleAllowInsecureTls,
                            ),
                          ),
                        ],
                      ),
                    if (provider == 'smb') field(domain, '域（可留空）'),
                    if (provider == 'ftps')
                      SettingsGroupCard(
                        children: [
                          SettingsRow(
                            title: '隐式 FTPS',
                            trailing: SettingsSwitch(
                              value: implicit,
                              onChanged: busy
                                  ? null
                                  : (value) => setState(() => implicit = value),
                            ),
                          ),
                        ],
                      ),
                    const SizedBox(height: 16),
                    FilledButton(
                      onPressed: busy ? null : () => run(connect),
                      child: const Text('登录并继续'),
                    ),
                  ] else if (provider == 'weiyun') ...[
                    if (weiyunTokenEntry) ...[
                      const Text('在微云官网申请 API Key，复制后回到番茄OH粘贴。'),
                      const SizedBox(height: 12),
                      OutlinedButton(
                        onPressed: busy ? null : openWeiyunAuthorization,
                        child: const Text('打开微云官网申请'),
                      ),
                      const SizedBox(height: 16),
                      field(weiyunToken, 'API Key', secret: true),
                      OutlinedButton(
                        onPressed: busy ? null : pasteWeiyunAuthorization,
                        child: const Text('从剪贴板粘贴'),
                      ),
                      FilledButton(
                        onPressed: busy ? null : connectWeiyunToken,
                        child: const Text('验证并继续'),
                      ),
                      TextButton(
                        onPressed: busy
                            ? null
                            : () => setState(() {
                                weiyunToken.clear();
                                weiyunTokenEntry = false;
                                error = null;
                              }),
                        child: const Text('返回登录方式'),
                      ),
                    ] else ...[
                      SettingsGroupCard(
                        children: [
                          SettingsRow(
                            title: '申请并粘贴 API Key',
                            subtitle: '从微云官网获取 API Key',
                            onTap: busy
                                ? null
                                : () => setState(() {
                                    weiyunTokenEntry = true;
                                    error = null;
                                  }),
                          ),
                          SettingsRow(
                            title: '密码或扫码登录',
                            subtitle: '在内置浏览器打开微云官方登录页',
                            onTap: busy ? null : login,
                          ),
                        ],
                      ),
                      if (password.text.isNotEmpty) ...[
                        const SizedBox(height: 16),
                        OutlinedButton(
                          onPressed: busy ? null : () => run(connect),
                          child: const Text('使用已有登录继续'),
                        ),
                      ],
                    ],
                  ] else ...[
                    SettingsGroupCard(
                      children: [
                        SettingsRow(
                          title: title,
                          subtitle: password.text.isEmpty
                              ? '请先登录你的网盘账号'
                              : '已有登录信息，可以继续选择目录',
                        ),
                      ],
                    ),
                    const SizedBox(height: 24),
                    FilledButton(
                      onPressed: busy ? null : login,
                      child: Text(
                        password.text.isEmpty ? '登录$title' : '重新登录$title',
                      ),
                    ),
                    if (password.text.isNotEmpty)
                      OutlinedButton(
                        onPressed: busy ? null : () => run(connect),
                        child: const Text('使用已有登录继续'),
                      ),
                    TextButton(
                      onPressed: busy
                          ? null
                          : () => setState(() {
                              manual = true;
                              step = 1;
                              error = null;
                            }),
                      child: const Text('使用已有 Token'),
                    ),
                  ],
                ] else if (step == 1) ...[
                  if (manual && session == null) ...[
                    field(folderName, '同步目录名称'),
                    FilledButton(
                      onPressed: busy
                          ? null
                          : () {
                              try {
                                validateSyncFolderName(folderName.text.trim());
                                setState(() {
                                  step = 2;
                                  error = null;
                                });
                              } on SyncFailure catch (failure) {
                                setState(() => error = failure.message);
                              }
                            },
                      child: const Text('下一步'),
                    ),
                  ] else ...[
                    SettingsGroupCard(
                      children: [
                        SettingsRow(
                          title: '同步目录',
                          subtitle: '选择已有目录或新建目录',
                          onTap: chooseFolder,
                        ),
                      ],
                    ),
                  ],
                ] else if (!review) ...[
                  field(password, 'Token', secret: true),
                  FilledButton(
                    onPressed: busy ? null : finishToken,
                    child: const Text('验证并继续'),
                  ),
                ] else ...[
                  SettingsGroupCard(
                    children: [
                      SettingsRow(title: '存储服务', value: title),
                      SettingsRow(
                        title: '同步目录',
                        subtitle: selection!['endpoint'],
                        onTap: busy ? null : () => run(chooseFolder),
                      ),
                      const SettingsRow(title: '登录状态', value: '已登录'),
                      if (isWebDavProvider(provider) &&
                          selection!['allowInsecureTls'] == 'true')
                        const SettingsRow(
                          title: 'HTTPS 证书验证',
                          subtitle: '当前服务器已跳过证书验证，请仅在可信内网使用',
                          value: '已跳过',
                        ),
                    ],
                  ),
                  const SizedBox(height: 20),
                  if (provider == 'webdav-compat')
                    const Text('所有设备请选择兼容模式及同一目录。旧版 WebDAV 备份请先通过备份与导入恢复到本机。'),
                  const Text('多端同步仅包含番茄收藏、阅读播放记录和已看剧集；不上传正文、视频和登录凭据。'),
                  const SizedBox(height: 12),
                  if (_webDavFamily)
                    SwitchListTile(
                      key: const ValueKey('sync-prefer-local'),
                      contentPadding: EdgeInsets.zero,
                      title: const Text('以本机记录为准'),
                      subtitle: const Text(
                        '首次同步时把本机的收藏、阅读播放记录和已看剧集上传到云端，'
                        '覆盖云端的同一条目，不从本机移除记录；云端独有的记录仍会合并到本机。'
                        '适合本机从未同步、云端是旧数据的情况。',
                      ),
                      value: preferLocal,
                      onChanged: busy
                          ? null
                          : (value) => setState(() {
                              preferLocal = value;
                              preview = null;
                            }),
                    ),
                  const SizedBox(height: 8),
                  if (preview case final summary?) ...[
                    Text(
                      '本机：番茄收藏 ${summary.localShelf} 项、阅读播放 ${summary.localHistory} 条、已看剧集 ${summary.localEpisodes} 集\n'
                      '云端：番茄收藏 ${summary.cloudShelf} 项、阅读播放 ${summary.cloudHistory} 条、已看剧集 ${summary.cloudEpisodes} 集\n'
                      '预计合并：番茄收藏 ${summary.mergedShelf} 项、阅读播放 ${summary.mergedHistory} 条、已看剧集 ${summary.mergedEpisodes} 集\n'
                      '预计从本机移除 ${summary.localRemovals} 条记录',
                    ),
                    if (provider == 'webdav')
                      const Text(
                        '合并数量仅统计番茄收藏、阅读播放记录和已看剧集；WebDAV 原有的书旗、分组和 AI 数据会保留，不参与多端同步。',
                      ),
                    const SizedBox(height: 12),
                  ],
                  if (isWebDavProvider(provider))
                    const Padding(
                      padding: EdgeInsets.symmetric(vertical: 12),
                      child: Text('保存前会写入、回读并删除一个临时文件，检查目录权限。测试文件不含个人数据。'),
                    ),
                  if (webDavSettings != null)
                    OutlinedButton(
                      onPressed: busy ? null : previewTarget,
                      child: Text(preview == null ? '预览同步结果' : '重新预览'),
                    ),
                  FilledButton(
                    onPressed:
                        busy || (webDavSettings != null && preview == null)
                        ? null
                        : save,
                    child: const Text('保存并启用'),
                  ),
                ],
                if (busy)
                  const Padding(
                    padding: EdgeInsets.all(20),
                    child: Center(child: CircularProgressIndicator()),
                  ),
                if (error != null)
                  Padding(
                    padding: const EdgeInsets.only(top: 16),
                    child: Text(
                      error!,
                      style: TextStyle(
                        color: Theme.of(context).colorScheme.error,
                      ),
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
