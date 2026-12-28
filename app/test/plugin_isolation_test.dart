import 'package:flutter_test/flutter_test.dart';

import 'package:fqapp/services/plugin_manager.dart';

void main() {
  test(
    'InstalledPlugin isolates storageNamespaceKey by source and publisher',
    () {
      const official = InstalledPlugin(
        id: 'org.fqapp.novel_official',
        name: '官方小说书源',
        version: '1.0.0',
        author: 'FQApp',
        description: '官方',
        zipPath: '/tmp/a.zip',
        capabilities: ['search'],
        httpHosts: [],
        signedRequestHosts: [],
        trustLevel: 'official',
        enabled: true,
        publisher: 'ed25519:official_pubkey_hex',
      );

      const unsignedSameId = InstalledPlugin(
        id: 'org.fqapp.novel_official',
        name: '第三方同名书源',
        version: '1.0.0',
        author: 'ThirdParty',
        description: '未签名',
        zipPath: '/tmp/b.zip',
        capabilities: ['search'],
        httpHosts: [],
        signedRequestHosts: [],
        trustLevel: 'unsigned_third_party',
        enabled: true,
        publisher: 'unsigned',
      );

      expect(
        official.storageNamespaceKey,
        isNot(equals(unsignedSameId.storageNamespaceKey)),
      );
      expect(official.publisherTrustLabel, '官方签名');
      expect(unsignedSameId.publisherTrustLabel, '未签名第三方');

      final roundTrip = InstalledPlugin.fromJson(official.toJson());
      expect(roundTrip.publisher, official.publisher);
      expect(roundTrip.storageNamespaceKey, official.storageNamespaceKey);
    },
  );

  test(
    'PluginInspection preserves publisher and unsigned third-party flag',
    () {
      final inspection = PluginInspection.fromNative({
        'trustLevel': 'unsigned_third_party',
        'wasmSize': 12345,
        'manifest': {
          'id': 'org.third.demo',
          'name': '第三方书源',
          'version': '0.1.0',
          'author': 'Demo',
          'description': '无签名测试',
          'apiVersion': '1',
          'capabilities': ['search'],
          'permissions': {
            'httpHosts': ['example.com'],
            'storage': true,
          },
        },
      });
      expect(inspection.isOfficial, isFalse);
      expect(inspection.isUnsignedThirdParty, isTrue);
      expect(inspection.publisher, 'unsigned');
    },
  );
}
