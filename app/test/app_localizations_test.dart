import 'dart:io';

import 'package:flutter/material.dart';
import 'package:flutter_localizations/flutter_localizations.dart';
import 'package:flutter_test/flutter_test.dart';

/// issue #79：搜索框粘贴时系统文本菜单显示英文。
///
/// 原因是 MaterialApp 没有 `localizationsDelegates`，Flutter 只能回退到英文
/// 的 MaterialLocalizations——与系统语言无关。这组用例钉住两件事：配置还在
/// （防止回归），以及这套配置确实产出中文菜单文案。
void main() {
  test('main.dart keeps the Chinese localization wiring (#79)', () {
    // 源码扫描只关心接线是否还在，不关心 dart format 怎么折行：先归一化空白。
    final source = File(
      'lib/main.dart',
    ).readAsStringSync().replaceAll(RegExp(r'\s+'), ' ');
    expect(
      source,
      contains('package:flutter/material.dart'),
      reason: '缺少 material_ui 导入',
    );
    expect(
      source,
      contains('AppLocalizations.delegate'),
      reason: '缺少 AppLocalizations.delegate',
    );
    expect(
      source,
      contains('...GlobalMaterialLocalizations.delegates'),
      reason: '缺少 GlobalMaterialLocalizations.delegates，Material 文案会回退英文',
    );
    expect(
      source,
      contains('supportedLocales: AppLocalizations.supportedLocales'),
      reason: '缺少 supportedLocales，无法解析中文与英文界面资源',
    );
    expect(
      source,
      contains('locale: AppLocaleService.instance.materialLocale'),
      reason: '缺少 locale 绑定（默认简体中文，并支持切换英语/跟随系统）',
    );
  });

  testWidgets('the Material text menu resolves to Chinese labels', (
    tester,
  ) async {
    late MaterialLocalizations localizations;
    await tester.pumpWidget(
      MaterialApp(
        locale: const Locale('zh', 'CN'),
        supportedLocales: const [Locale('zh', 'CN'), Locale('en')],
        localizationsDelegates: GlobalMaterialLocalizations.delegates,
        home: Builder(
          builder: (context) {
            localizations = MaterialLocalizations.of(context);
            return const SizedBox.shrink();
          },
        ),
      ),
    );

    expect(localizations.pasteButtonLabel, '粘贴');
    expect(localizations.copyButtonLabel, '复制');
    expect(localizations.selectAllButtonLabel, '全选');
  });
}
