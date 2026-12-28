import 'dart:convert';

import 'package:crypto/crypto.dart';

/// Standard Legado 3.0 JSON book source model, implemented strictly from the
/// public Legado JSON format specification.
///
/// Unknown extra top-level JSON fields are preserved in [extraFields] so
/// community book sources round-trip without losing author metadata.
class LegadoBookSource {
  const LegadoBookSource({
    required this.bookSourceUrl,
    required this.bookSourceName,
    this.bookSourceGroup = '',
    this.bookSourceType = 0,
    this.bookSourceComment = '',
    this.bookUrlPattern = '',
    this.customOrder = 0,
    this.enabled = true,
    this.enabledExplore = true,
    this.enabledCookieJar = true,
    this.header = '',
    this.loginUrl = '',
    this.loginUi = '',
    this.loginCheckJs = '',
    this.concurrentRate = '',
    this.jsLib = '',
    this.variableComment = '',
    this.exploreUrl = '',
    this.searchUrl = '',
    this.lastUpdateTime = 0,
    this.respondTime = 180000,
    this.weight = 0,
    this.ruleExplore,
    this.ruleSearch,
    this.ruleBookInfo,
    this.ruleToc,
    this.ruleContent,
    this.extraFields = const {},
  });

  final String bookSourceUrl;
  final String bookSourceName;
  final String bookSourceGroup;

  /// `0` = text novel, `1` = audio, `2` = image/comic, `3` = file.
  final int bookSourceType;
  final String bookSourceComment;
  final String bookUrlPattern;
  final int customOrder;
  final bool enabled;
  final bool enabledExplore;
  final bool enabledCookieJar;
  final String header;
  final String loginUrl;
  final String loginUi;
  final String loginCheckJs;
  final String concurrentRate;
  final String jsLib;
  final String variableComment;
  final String exploreUrl;
  final String searchUrl;
  final int lastUpdateTime;
  final int respondTime;
  final int weight;

  final LegadoExploreRule? ruleExplore;
  final LegadoSearchRule? ruleSearch;
  final LegadoBookInfoRule? ruleBookInfo;
  final LegadoTocRule? ruleToc;
  final LegadoContentRule? ruleContent;

  /// Preserves any non-standard fields present in imported community JSON.
  final Map<String, dynamic> extraFields;

  /// Stable collision-resistant ID derived from [bookSourceUrl] for isolated
  /// cookie/session/variable storage and scoped book/shelf IDs.
  String get sourceKey {
    final digest = sha256.convert(utf8.encode(bookSourceUrl.trim())).toString();
    return 'legado_${digest.substring(0, 16)}';
  }

  /// Parsed group tags split by `,` / `，` / `;` / `；`.
  List<String> get groups {
    final raw = bookSourceGroup.trim();
    if (raw.isEmpty) return const [];
    return raw
        .split(RegExp(r'[,，;；\s]+'))
        .map((e) => e.trim())
        .where((e) => e.isNotEmpty)
        .toSet()
        .toList(growable: false);
  }

  bool get supportsSearch =>
      searchUrl.trim().isNotEmpty &&
      (ruleSearch?.bookList.trim().isNotEmpty ?? false);

  bool get supportsExplore =>
      enabledExplore &&
      exploreUrl.trim().isNotEmpty &&
      (ruleExplore?.bookList.trim().isNotEmpty ??
          ruleSearch?.bookList.trim().isNotEmpty ??
          false);

  String get typeLabel => switch (bookSourceType) {
    1 => '音频',
    2 => '漫画',
    3 => '文件',
    _ => '文本',
  };

  LegadoBookSource copyWith({
    String? bookSourceUrl,
    String? bookSourceName,
    String? bookSourceGroup,
    int? bookSourceType,
    String? bookSourceComment,
    String? bookUrlPattern,
    int? customOrder,
    bool? enabled,
    bool? enabledExplore,
    bool? enabledCookieJar,
    String? header,
    String? loginUrl,
    String? loginUi,
    String? loginCheckJs,
    String? concurrentRate,
    String? jsLib,
    String? variableComment,
    String? exploreUrl,
    String? searchUrl,
    int? lastUpdateTime,
    int? respondTime,
    int? weight,
    LegadoExploreRule? ruleExplore,
    LegadoSearchRule? ruleSearch,
    LegadoBookInfoRule? ruleBookInfo,
    LegadoTocRule? ruleToc,
    LegadoContentRule? ruleContent,
    Map<String, dynamic>? extraFields,
  }) {
    return LegadoBookSource(
      bookSourceUrl: bookSourceUrl ?? this.bookSourceUrl,
      bookSourceName: bookSourceName ?? this.bookSourceName,
      bookSourceGroup: bookSourceGroup ?? this.bookSourceGroup,
      bookSourceType: bookSourceType ?? this.bookSourceType,
      bookSourceComment: bookSourceComment ?? this.bookSourceComment,
      bookUrlPattern: bookUrlPattern ?? this.bookUrlPattern,
      customOrder: customOrder ?? this.customOrder,
      enabled: enabled ?? this.enabled,
      enabledExplore: enabledExplore ?? this.enabledExplore,
      enabledCookieJar: enabledCookieJar ?? this.enabledCookieJar,
      header: header ?? this.header,
      loginUrl: loginUrl ?? this.loginUrl,
      loginUi: loginUi ?? this.loginUi,
      loginCheckJs: loginCheckJs ?? this.loginCheckJs,
      concurrentRate: concurrentRate ?? this.concurrentRate,
      jsLib: jsLib ?? this.jsLib,
      variableComment: variableComment ?? this.variableComment,
      exploreUrl: exploreUrl ?? this.exploreUrl,
      searchUrl: searchUrl ?? this.searchUrl,
      lastUpdateTime: lastUpdateTime ?? this.lastUpdateTime,
      respondTime: respondTime ?? this.respondTime,
      weight: weight ?? this.weight,
      ruleExplore: ruleExplore ?? this.ruleExplore,
      ruleSearch: ruleSearch ?? this.ruleSearch,
      ruleBookInfo: ruleBookInfo ?? this.ruleBookInfo,
      ruleToc: ruleToc ?? this.ruleToc,
      ruleContent: ruleContent ?? this.ruleContent,
      extraFields: extraFields ?? this.extraFields,
    );
  }

  static const _knownKeys = <String>{
    'bookSourceUrl',
    'bookSourceName',
    'bookSourceGroup',
    'bookSourceType',
    'bookSourceComment',
    'bookUrlPattern',
    'customOrder',
    'enabled',
    'enabledExplore',
    'enabledCookieJar',
    'header',
    'loginUrl',
    'loginUi',
    'loginCheckJs',
    'concurrentRate',
    'jsLib',
    'variableComment',
    'exploreUrl',
    'searchUrl',
    'lastUpdateTime',
    'respondTime',
    'weight',
    'ruleExplore',
    'ruleSearch',
    'ruleBookInfo',
    'ruleToc',
    'ruleContent',
  };

  static String _asStr(dynamic v) => v == null ? '' : v.toString();

  static int _asInt(dynamic v, [int fallback = 0]) {
    if (v is int) return v;
    if (v is num) return v.toInt();
    if (v is String) return int.tryParse(v.trim()) ?? fallback;
    return fallback;
  }

  static bool _asBool(dynamic v, [bool fallback = true]) {
    if (v is bool) return v;
    if (v is num) return v != 0;
    if (v is String) {
      final low = v.trim().toLowerCase();
      if (low == 'true' || low == '1') return true;
      if (low == 'false' || low == '0') return false;
    }
    return fallback;
  }

  static Map<String, dynamic>? _asMap(dynamic v) {
    if (v is Map) return v.cast<String, dynamic>();
    return null;
  }

  static LegadoBookSource? tryFromJson(Map<String, dynamic> j) {
    final url = _asStr(j['bookSourceUrl']).trim();
    final name = _asStr(j['bookSourceName']).trim();
    if (url.isEmpty || name.isEmpty) return null;

    final extras = <String, dynamic>{};
    for (final entry in j.entries) {
      if (!_knownKeys.contains(entry.key)) {
        extras[entry.key] = entry.value;
      }
    }

    final re = _asMap(j['ruleExplore']);
    final rs = _asMap(j['ruleSearch']);
    final bi = _asMap(j['ruleBookInfo']);
    final rt = _asMap(j['ruleToc']);
    final rc = _asMap(j['ruleContent']);

    return LegadoBookSource(
      bookSourceUrl: url,
      bookSourceName: name,
      bookSourceGroup: _asStr(j['bookSourceGroup']),
      bookSourceType: _asInt(j['bookSourceType'], 0),
      bookSourceComment: _asStr(j['bookSourceComment']),
      bookUrlPattern: _asStr(j['bookUrlPattern']),
      customOrder: _asInt(j['customOrder'], 0),
      enabled: _asBool(j['enabled'], true),
      enabledExplore: _asBool(j['enabledExplore'], true),
      enabledCookieJar: _asBool(j['enabledCookieJar'], true),
      header: _asStr(j['header']),
      loginUrl: _asStr(j['loginUrl']),
      loginUi: _asStr(j['loginUi']),
      loginCheckJs: _asStr(j['loginCheckJs']),
      concurrentRate: _asStr(j['concurrentRate']),
      jsLib: _asStr(j['jsLib']),
      variableComment: _asStr(j['variableComment']),
      exploreUrl: _asStr(j['exploreUrl']),
      searchUrl: _asStr(j['searchUrl']),
      lastUpdateTime: _asInt(j['lastUpdateTime'], 0),
      respondTime: _asInt(j['respondTime'], 180000),
      weight: _asInt(j['weight'], 0),
      ruleExplore: re == null ? null : LegadoExploreRule.fromJson(re),
      ruleSearch: rs == null ? null : LegadoSearchRule.fromJson(rs),
      ruleBookInfo: bi == null ? null : LegadoBookInfoRule.fromJson(bi),
      ruleToc: rt == null ? null : LegadoTocRule.fromJson(rt),
      ruleContent: rc == null ? null : LegadoContentRule.fromJson(rc),
      extraFields: extras,
    );
  }

  Map<String, dynamic> toJson() {
    final map = <String, dynamic>{
      ...extraFields,
      'bookSourceUrl': bookSourceUrl,
      'bookSourceName': bookSourceName,
      if (bookSourceGroup.isNotEmpty) 'bookSourceGroup': bookSourceGroup,
      'bookSourceType': bookSourceType,
      if (bookSourceComment.isNotEmpty) 'bookSourceComment': bookSourceComment,
      if (bookUrlPattern.isNotEmpty) 'bookUrlPattern': bookUrlPattern,
      'customOrder': customOrder,
      'enabled': enabled,
      'enabledExplore': enabledExplore,
      'enabledCookieJar': enabledCookieJar,
      if (header.isNotEmpty) 'header': header,
      if (loginUrl.isNotEmpty) 'loginUrl': loginUrl,
      if (loginUi.isNotEmpty) 'loginUi': loginUi,
      if (loginCheckJs.isNotEmpty) 'loginCheckJs': loginCheckJs,
      if (concurrentRate.isNotEmpty) 'concurrentRate': concurrentRate,
      if (jsLib.isNotEmpty) 'jsLib': jsLib,
      if (variableComment.isNotEmpty) 'variableComment': variableComment,
      if (exploreUrl.isNotEmpty) 'exploreUrl': exploreUrl,
      if (searchUrl.isNotEmpty) 'searchUrl': searchUrl,
      'lastUpdateTime': lastUpdateTime,
      'respondTime': respondTime,
      'weight': weight,
      if (ruleExplore != null) 'ruleExplore': ruleExplore!.toJson(),
      if (ruleSearch != null) 'ruleSearch': ruleSearch!.toJson(),
      if (ruleBookInfo != null) 'ruleBookInfo': ruleBookInfo!.toJson(),
      if (ruleToc != null) 'ruleToc': ruleToc!.toJson(),
      if (ruleContent != null) 'ruleContent': ruleContent!.toJson(),
    };
    return map;
  }

  /// Parse either a single JSON object or a JSON array of Legado book sources.
  static List<LegadoBookSource> parseJsonText(String rawJson) {
    final trimmed = rawJson.trim();
    if (trimmed.isEmpty) return const [];
    final decoded = jsonDecode(trimmed);
    final out = <LegadoBookSource>[];
    if (decoded is Map) {
      final parsed = tryFromJson(decoded.cast<String, dynamic>());
      if (parsed != null) out.add(parsed);
    } else if (decoded is List) {
      for (final item in decoded) {
        if (item is Map) {
          final parsed = tryFromJson(item.cast<String, dynamic>());
          if (parsed != null) out.add(parsed);
        }
      }
    }
    return out;
  }
}

class LegadoExploreRule {
  const LegadoExploreRule({
    this.bookList = '',
    this.name = '',
    this.author = '',
    this.intro = '',
    this.kind = '',
    this.lastChapter = '',
    this.updateTime = '',
    this.bookUrl = '',
    this.coverUrl = '',
    this.wordCount = '',
  });

  final String bookList;
  final String name;
  final String author;
  final String intro;
  final String kind;
  final String lastChapter;
  final String updateTime;
  final String bookUrl;
  final String coverUrl;
  final String wordCount;

  static String _s(dynamic v) => v == null ? '' : v.toString();

  factory LegadoExploreRule.fromJson(Map<String, dynamic> j) =>
      LegadoExploreRule(
        bookList: _s(j['bookList']),
        name: _s(j['name']),
        author: _s(j['author']),
        intro: _s(j['intro']),
        kind: _s(j['kind']),
        lastChapter: _s(j['lastChapter']),
        updateTime: _s(j['updateTime']),
        bookUrl: _s(j['bookUrl']),
        coverUrl: _s(j['coverUrl']),
        wordCount: _s(j['wordCount']),
      );

  Map<String, dynamic> toJson() => {
    if (bookList.isNotEmpty) 'bookList': bookList,
    if (name.isNotEmpty) 'name': name,
    if (author.isNotEmpty) 'author': author,
    if (intro.isNotEmpty) 'intro': intro,
    if (kind.isNotEmpty) 'kind': kind,
    if (lastChapter.isNotEmpty) 'lastChapter': lastChapter,
    if (updateTime.isNotEmpty) 'updateTime': updateTime,
    if (bookUrl.isNotEmpty) 'bookUrl': bookUrl,
    if (coverUrl.isNotEmpty) 'coverUrl': coverUrl,
    if (wordCount.isNotEmpty) 'wordCount': wordCount,
  };
}

class LegadoSearchRule {
  const LegadoSearchRule({
    this.checkKeyWord = '',
    this.bookList = '',
    this.name = '',
    this.author = '',
    this.intro = '',
    this.kind = '',
    this.lastChapter = '',
    this.updateTime = '',
    this.bookUrl = '',
    this.coverUrl = '',
    this.wordCount = '',
  });

  final String checkKeyWord;
  final String bookList;
  final String name;
  final String author;
  final String intro;
  final String kind;
  final String lastChapter;
  final String updateTime;
  final String bookUrl;
  final String coverUrl;
  final String wordCount;

  static String _s(dynamic v) => v == null ? '' : v.toString();

  factory LegadoSearchRule.fromJson(Map<String, dynamic> j) => LegadoSearchRule(
    checkKeyWord: _s(j['checkKeyWord']),
    bookList: _s(j['bookList']),
    name: _s(j['name']),
    author: _s(j['author']),
    intro: _s(j['intro']),
    kind: _s(j['kind']),
    lastChapter: _s(j['lastChapter']),
    updateTime: _s(j['updateTime']),
    bookUrl: _s(j['bookUrl']),
    coverUrl: _s(j['coverUrl']),
    wordCount: _s(j['wordCount']),
  );

  Map<String, dynamic> toJson() => {
    if (checkKeyWord.isNotEmpty) 'checkKeyWord': checkKeyWord,
    if (bookList.isNotEmpty) 'bookList': bookList,
    if (name.isNotEmpty) 'name': name,
    if (author.isNotEmpty) 'author': author,
    if (intro.isNotEmpty) 'intro': intro,
    if (kind.isNotEmpty) 'kind': kind,
    if (lastChapter.isNotEmpty) 'lastChapter': lastChapter,
    if (updateTime.isNotEmpty) 'updateTime': updateTime,
    if (bookUrl.isNotEmpty) 'bookUrl': bookUrl,
    if (coverUrl.isNotEmpty) 'coverUrl': coverUrl,
    if (wordCount.isNotEmpty) 'wordCount': wordCount,
  };
}

class LegadoBookInfoRule {
  const LegadoBookInfoRule({
    this.init = '',
    this.name = '',
    this.author = '',
    this.intro = '',
    this.kind = '',
    this.lastChapter = '',
    this.updateTime = '',
    this.coverUrl = '',
    this.tocUrl = '',
    this.wordCount = '',
    this.canReName = '',
  });

  final String init;
  final String name;
  final String author;
  final String intro;
  final String kind;
  final String lastChapter;
  final String updateTime;
  final String coverUrl;
  final String tocUrl;
  final String wordCount;
  final String canReName;

  static String _s(dynamic v) => v == null ? '' : v.toString();

  factory LegadoBookInfoRule.fromJson(Map<String, dynamic> j) =>
      LegadoBookInfoRule(
        init: _s(j['init']),
        name: _s(j['name']),
        author: _s(j['author']),
        intro: _s(j['intro']),
        kind: _s(j['kind']),
        lastChapter: _s(j['lastChapter']),
        updateTime: _s(j['updateTime']),
        coverUrl: _s(j['coverUrl']),
        tocUrl: _s(j['tocUrl']),
        wordCount: _s(j['wordCount']),
        canReName: _s(j['canReName']),
      );

  Map<String, dynamic> toJson() => {
    if (init.isNotEmpty) 'init': init,
    if (name.isNotEmpty) 'name': name,
    if (author.isNotEmpty) 'author': author,
    if (intro.isNotEmpty) 'intro': intro,
    if (kind.isNotEmpty) 'kind': kind,
    if (lastChapter.isNotEmpty) 'lastChapter': lastChapter,
    if (updateTime.isNotEmpty) 'updateTime': updateTime,
    if (coverUrl.isNotEmpty) 'coverUrl': coverUrl,
    if (tocUrl.isNotEmpty) 'tocUrl': tocUrl,
    if (wordCount.isNotEmpty) 'wordCount': wordCount,
    if (canReName.isNotEmpty) 'canReName': canReName,
  };
}

class LegadoTocRule {
  const LegadoTocRule({
    this.preUpdateJs = '',
    this.chapterList = '',
    this.chapterName = '',
    this.chapterUrl = '',
    this.formatJs = '',
    this.isVolume = '',
    this.isVip = '',
    this.isPay = '',
    this.updateTime = '',
    this.nextTocUrl = '',
  });

  final String preUpdateJs;
  final String chapterList;
  final String chapterName;
  final String chapterUrl;
  final String formatJs;
  final String isVolume;
  final String isVip;
  final String isPay;
  final String updateTime;
  final String nextTocUrl;

  static String _s(dynamic v) => v == null ? '' : v.toString();

  factory LegadoTocRule.fromJson(Map<String, dynamic> j) => LegadoTocRule(
    preUpdateJs: _s(j['preUpdateJs']),
    chapterList: _s(j['chapterList']),
    chapterName: _s(j['chapterName']),
    chapterUrl: _s(j['chapterUrl']),
    formatJs: _s(j['formatJs']),
    isVolume: _s(j['isVolume']),
    isVip: _s(j['isVip']),
    isPay: _s(j['isPay']),
    updateTime: _s(j['updateTime']),
    nextTocUrl: _s(j['nextTocUrl']),
  );

  Map<String, dynamic> toJson() => {
    if (preUpdateJs.isNotEmpty) 'preUpdateJs': preUpdateJs,
    if (chapterList.isNotEmpty) 'chapterList': chapterList,
    if (chapterName.isNotEmpty) 'chapterName': chapterName,
    if (chapterUrl.isNotEmpty) 'chapterUrl': chapterUrl,
    if (formatJs.isNotEmpty) 'formatJs': formatJs,
    if (isVolume.isNotEmpty) 'isVolume': isVolume,
    if (isVip.isNotEmpty) 'isVip': isVip,
    if (isPay.isNotEmpty) 'isPay': isPay,
    if (updateTime.isNotEmpty) 'updateTime': updateTime,
    if (nextTocUrl.isNotEmpty) 'nextTocUrl': nextTocUrl,
  };
}

class LegadoContentRule {
  const LegadoContentRule({
    this.content = '',
    this.title = '',
    this.nextContentUrl = '',
    this.webJs = '',
    this.sourceRegex = '',
    this.replaceRegex = '',
    this.imageStyle = '',
    this.payAction = '',
  });

  final String content;
  final String title;
  final String nextContentUrl;
  final String webJs;
  final String sourceRegex;
  final String replaceRegex;
  final String imageStyle;
  final String payAction;

  static String _s(dynamic v) => v == null ? '' : v.toString();

  factory LegadoContentRule.fromJson(Map<String, dynamic> j) =>
      LegadoContentRule(
        content: _s(j['content']),
        title: _s(j['title']),
        nextContentUrl: _s(j['nextContentUrl']),
        webJs: _s(j['webJs']),
        sourceRegex: _s(j['sourceRegex']),
        replaceRegex: _s(j['replaceRegex']),
        imageStyle: _s(j['imageStyle']),
        payAction: _s(j['payAction']),
      );

  Map<String, dynamic> toJson() => {
    if (content.isNotEmpty) 'content': content,
    if (title.isNotEmpty) 'title': title,
    if (nextContentUrl.isNotEmpty) 'nextContentUrl': nextContentUrl,
    if (webJs.isNotEmpty) 'webJs': webJs,
    if (sourceRegex.isNotEmpty) 'sourceRegex': sourceRegex,
    if (replaceRegex.isNotEmpty) 'replaceRegex': replaceRegex,
    if (imageStyle.isNotEmpty) 'imageStyle': imageStyle,
    if (payAction.isNotEmpty) 'payAction': payAction,
  };
}

/// Result of checking whether a Legado book source is reachable and healthy.
class LegadoSourceCheckResult {
  const LegadoSourceCheckResult({
    required this.sourceUrl,
    required this.ok,
    required this.elapsedMs,
    this.stage = '',
    this.message = '',
    this.checkedAtMs = 0,
  });

  final String sourceUrl;
  final bool ok;
  final int elapsedMs;
  final String stage;
  final String message;
  final int checkedAtMs;
}
