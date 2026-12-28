import 'package:flutter/foundation.dart';
import 'package:flutter/widgets.dart';

/// Typed localization resources synchronized with `lib/l10n/app_zh.arb`,
/// `lib/l10n/app_zh_TW.arb`, and `lib/l10n/app_en.arb`.
///
/// Every lookup guarantees a human-readable string (falling back to Simplified
/// Chinese rather than ever displaying a raw key).
@immutable
class AppLocalizations {
  const AppLocalizations(this.locale, this._messages);

  final Locale locale;
  final Map<String, String> _messages;

  static const Locale traditionalChineseLocale = Locale.fromSubtags(
    languageCode: 'zh',
    scriptCode: 'Hant',
    countryCode: 'TW',
  );

  static const List<Locale> supportedLocales = <Locale>[
    Locale('zh', 'CN'),
    traditionalChineseLocale,
    Locale('en', 'US'),
  ];

  static const LocalizationsDelegate<AppLocalizations> delegate =
      _AppLocalizationsDelegate();

  static const AppLocalizations zh = AppLocalizations(
    Locale('zh', 'CN'),
    _zhMessages,
  );
  static const AppLocalizations zhHant = AppLocalizations(
    traditionalChineseLocale,
    _zhHantMessages,
  );
  static const AppLocalizations en = AppLocalizations(
    Locale('en', 'US'),
    _enMessages,
  );

  static bool isTraditionalChineseLocale(Locale? locale) {
    if (locale == null || locale.languageCode.toLowerCase() != 'zh') {
      return false;
    }
    if (locale.scriptCode?.toLowerCase() == 'hant') return true;
    const traditionalCountries = <String>{'TW', 'HK', 'MO'};
    return traditionalCountries.contains(locale.countryCode?.toUpperCase());
  }

  static AppLocalizations of(BuildContext context) =>
      Localizations.of<AppLocalizations>(context, AppLocalizations) ?? zh;

  static AppLocalizations forLocale(Locale locale) {
    if (locale.languageCode.toLowerCase() == 'en') return en;
    if (isTraditionalChineseLocale(locale)) return zhHant;
    return zh;
  }

  String lookup(String key) {
    final direct = _messages[key];
    if (direct != null && direct.trim().isNotEmpty) return direct;
    final fallback = _zhMessages[key];
    if (fallback != null && fallback.trim().isNotEmpty) return fallback;
    throw StateError('Unknown localization key: $key');
  }

  @visibleForTesting
  static Set<String> get messageKeys => _zhMessages.keys.toSet();

  @visibleForTesting
  static Map<String, String> messagesForLocale(String languageCode) {
    final normalized = languageCode.toLowerCase();
    if (normalized == 'en') return _enMessages;
    if (normalized == 'zh_tw' ||
        normalized == 'zh-tw' ||
        normalized == 'zh_hant') {
      return _zhHantMessages;
    }
    return _zhMessages;
  }

  String get appTitle => lookup('appTitle');
  String get navHome => lookup('navHome');
  String get navDrama => lookup('navDrama');
  String get navBookshelf => lookup('navBookshelf');
  String get navMine => lookup('navMine');
  String get settingsTitle => lookup('settingsTitle');
  String get settingsAppearanceTitle => lookup('settingsAppearanceTitle');
  String get settingsAppearanceSubtitle => lookup('settingsAppearanceSubtitle');
  String get settingsReadingTitle => lookup('settingsReadingTitle');
  String get settingsListeningTitle => lookup('settingsListeningTitle');
  String get settingsDramaTitle => lookup('settingsDramaTitle');
  String get settingsFeaturesTitle => lookup('settingsFeaturesTitle');
  String get settingsDataSyncTitle => lookup('settingsDataSyncTitle');
  String get settingsExtensionsTitle => lookup('settingsExtensionsTitle');
  String get settingsNetworkTitle => lookup('settingsNetworkTitle');
  String get settingsAboutTitle => lookup('settingsAboutTitle');
  String get settingsGroupPreferences => lookup('settingsGroupPreferences');
  String get settingsGroupDataAndExtensions =>
      lookup('settingsGroupDataAndExtensions');
  String get settingsGroupOther => lookup('settingsGroupOther');
  String get settingsLanguageTitle => lookup('settingsLanguageTitle');
  String get settingsLanguageSubtitle => lookup('settingsLanguageSubtitle');
  String get languagePageTitle => lookup('languagePageTitle');
  String get languageSectionTitle => lookup('languageSectionTitle');
  String get languageSimplifiedChinese => lookup('languageSimplifiedChinese');
  String get languageSimplifiedChineseDesc =>
      lookup('languageSimplifiedChineseDesc');
  String get languageTraditionalChinese => lookup('languageTraditionalChinese');
  String get languageTraditionalChineseDesc =>
      lookup('languageTraditionalChineseDesc');
  String get languageEnglish => lookup('languageEnglish');
  String get languageEnglishDesc => lookup('languageEnglishDesc');
  String get languageFollowSystem => lookup('languageFollowSystem');
  String get languageFollowSystemDesc => lookup('languageFollowSystemDesc');
  String get languageCoverageNotice => lookup('languageCoverageNotice');
  String get languagePreviewTitle => lookup('languagePreviewTitle');
  String get languageSavedToast => lookup('languageSavedToast');
  String get actionCancel => lookup('actionCancel');
  String get actionConfirm => lookup('actionConfirm');
  String get actionSave => lookup('actionSave');
  String get actionBack => lookup('actionBack');

  static const Map<String, String> _zhMessages = <String, String>{
    'appTitle': '番茄OH',
    'navHome': '首页',
    'navDrama': '短剧',
    'navBookshelf': '书架',
    'navMine': '我的',
    'settingsTitle': '设置',
    'settingsAppearanceTitle': '外观与显示',
    'settingsAppearanceSubtitle': '主题风格、语言与显示效果',
    'settingsReadingTitle': '阅读设置',
    'settingsListeningTitle': '听书与短剧',
    'settingsDramaTitle': '短剧设置',
    'settingsFeaturesTitle': '通用与安全',
    'settingsDataSyncTitle': '数据与同步',
    'settingsExtensionsTitle': '书源与扩展',
    'settingsNetworkTitle': '网络与服务',
    'settingsAboutTitle': '关于',
    'settingsGroupPreferences': '偏好设置',
    'settingsGroupDataAndExtensions': '数据与扩展',
    'settingsGroupOther': '其他',
    'settingsLanguageTitle': '语言设置',
    'settingsLanguageSubtitle': '切换界面语言或跟随系统（当前覆盖核心入口与设置流程）',
    'languagePageTitle': '语言设置',
    'languageSectionTitle': '界面语言',
    'languageSimplifiedChinese': '简体中文',
    'languageSimplifiedChineseDesc': '默认完整中文界面',
    'languageTraditionalChinese': '繁體中文',
    'languageTraditionalChineseDesc': '完整繁體中文介面，並同步切換閱讀器簡繁顯示',
    'languageEnglish': 'English',
    'languageEnglishDesc':
        'Core navigation, settings, and language flows in English',
    'languageFollowSystem': '跟随系统',
    'languageFollowSystemDesc': '根据系统语言自动选择简体中文、繁體中文或英语，其余语言自动回退简体中文',
    'languageCoverageNotice':
        '当前已支持简体中文、繁體中文与英语；繁體中文自动转换全应用界面并同步阅读器简繁显示，不会显示原始占位键。',
    'languagePreviewTitle': '当前语言预览',
    'languageSavedToast': '语言设置已保存',
    'actionCancel': '取消',
    'actionConfirm': '确定',
    'actionSave': '保存',
    'actionBack': '返回',
  };

  static const Map<String, String> _zhHantMessages = <String, String>{
    'appTitle': '番茄OH',
    'navHome': '首頁',
    'navDrama': '短劇',
    'navBookshelf': '書架',
    'navMine': '我的',
    'settingsTitle': '設定',
    'settingsAppearanceTitle': '外觀與顯示',
    'settingsAppearanceSubtitle': '主題風格、語言與顯示效果',
    'settingsReadingTitle': '閱讀設定',
    'settingsListeningTitle': '聽書與短劇',
    'settingsDramaTitle': '短劇設定',
    'settingsFeaturesTitle': '通用與安全',
    'settingsDataSyncTitle': '資料與同步',
    'settingsExtensionsTitle': '書源與擴充',
    'settingsNetworkTitle': '網路與服務',
    'settingsAboutTitle': '關於',
    'settingsGroupPreferences': '偏好設定',
    'settingsGroupDataAndExtensions': '資料與擴充',
    'settingsGroupOther': '其他',
    'settingsLanguageTitle': '語言設定',
    'settingsLanguageSubtitle': '切換介面語言或跟隨系統（支援繁體中文全域轉換）',
    'languagePageTitle': '語言設定',
    'languageSectionTitle': '介面語言',
    'languageSimplifiedChinese': '簡體中文',
    'languageSimplifiedChineseDesc': '預設完整簡體中文介面',
    'languageTraditionalChinese': '繁體中文',
    'languageTraditionalChineseDesc': '完整繁體中文介面，並同步切換閱讀器簡繁顯示',
    'languageEnglish': 'English',
    'languageEnglishDesc':
        'Core navigation, settings, and language flows in English',
    'languageFollowSystem': '跟隨系統',
    'languageFollowSystemDesc': '依系統語言自動選擇簡體中文、繁體中文或英語，其餘語言自動回退簡體中文',
    'languageCoverageNotice':
        '目前已支援簡體中文、繁體中文與英語；繁體中文會自動轉換全應用程式介面並同步閱讀器簡繁顯示，不會顯示原始佔位鍵。',
    'languagePreviewTitle': '目前語言預覽',
    'languageSavedToast': '語言設定已儲存',
    'actionCancel': '取消',
    'actionConfirm': '確定',
    'actionSave': '儲存',
    'actionBack': '返回',
  };

  static const Map<String, String> _enMessages = <String, String>{
    'appTitle': 'FanqieOH',
    'navHome': 'Discover',
    'navDrama': 'Drama',
    'navBookshelf': 'Bookshelf',
    'navMine': 'Mine',
    'settingsTitle': 'Settings',
    'settingsAppearanceTitle': 'Appearance & Display',
    'settingsAppearanceSubtitle': 'Themes, language, and display options',
    'settingsReadingTitle': 'Reading',
    'settingsListeningTitle': 'Listening & Drama',
    'settingsDramaTitle': 'Short Drama',
    'settingsFeaturesTitle': 'General & Security',
    'settingsDataSyncTitle': 'Data & Sync',
    'settingsExtensionsTitle': 'Sources & Extensions',
    'settingsNetworkTitle': 'Network & Services',
    'settingsAboutTitle': 'About',
    'settingsGroupPreferences': 'Preferences',
    'settingsGroupDataAndExtensions': 'Data & Extensions',
    'settingsGroupOther': 'Other',
    'settingsLanguageTitle': 'Language',
    'settingsLanguageSubtitle':
        'Switch app language or follow system (core shell & settings)',
    'languagePageTitle': 'Language',
    'languageSectionTitle': 'Interface Language',
    'languageSimplifiedChinese': '简体中文 (Simplified Chinese)',
    'languageSimplifiedChineseDesc': 'Default full Chinese interface',
    'languageTraditionalChinese': '繁體中文 (Traditional Chinese)',
    'languageTraditionalChineseDesc':
        'Full Traditional Chinese interface with reader conversion sync',
    'languageEnglish': 'English',
    'languageEnglishDesc':
        'Core navigation, settings, and language flows in English',
    'languageFollowSystem': 'Follow System',
    'languageFollowSystemDesc':
        'Match device language (Simplified/Traditional Chinese or English); unsupported locales fall back to Chinese',
    'languageCoverageNotice':
        'Simplified Chinese, Traditional Chinese, and English are supported. Additional languages are planned and never fall back to raw message keys.',
    'languagePreviewTitle': 'Active Locale Preview',
    'languageSavedToast': 'Language preference saved',
    'actionCancel': 'Cancel',
    'actionConfirm': 'OK',
    'actionSave': 'Save',
    'actionBack': 'Back',
  };
}

class _AppLocalizationsDelegate
    extends LocalizationsDelegate<AppLocalizations> {
  const _AppLocalizationsDelegate();

  @override
  bool isSupported(Locale locale) =>
      locale.languageCode == 'zh' || locale.languageCode == 'en';

  @override
  Future<AppLocalizations> load(Locale locale) =>
      SynchronousFuture<AppLocalizations>(AppLocalizations.forLocale(locale));

  @override
  bool shouldReload(_AppLocalizationsDelegate old) => false;
}
