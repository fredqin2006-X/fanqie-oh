import 'package:flutter/cupertino.dart';

import '../services/backend_service.dart';
import '../widgets/settings/core_proxy_settings_panel.dart';
import '../widgets/settings/settings_archive_page.dart';
import '../widgets/wenku/wenku_ui.dart';

/// Reuses the service console's proxy editor and restart behaviour.
class ProxySettingsPage extends StatelessWidget {
  const ProxySettingsPage({super.key});

  @override
  Widget build(BuildContext context) => SettingsArchivePage(
    title: '代理设置',
    code: 'SYSTEM / NETWORK PROXY',
    child: ListView(
      padding: featurePadding(context),
      children: [
        CoreProxySettingsPanel(
          applyChanges: BackendService.instance.restartForConfiguration,
        ),
      ],
    ),
  );
}
