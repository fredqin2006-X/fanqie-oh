import 'dart:convert';

import 'package:html/dom.dart' as dom;
import 'package:html/parser.dart' as html_parser;
import 'package:json_path/json_path.dart';
import 'package:xpath_selector_html_parser/xpath_selector_html_parser.dart';

import 'legado_http_client.dart';
import 'legado_js_engine.dart';

/// Complete Legado rule engine supporting CSS, Legado shorthand
/// (`class.`/`tag.`/`id.`/`!idx`), XPath (`//` / `@XPath:`), JSONPath
/// (`$.` / `@Json:`), Regex (`##pat##rep` / `:regex`), combinators
/// (`&&` / `||` / `%%`), variables (`@put:` / `@get:` / `{{...}}`), and
/// full-capability chained JS (`@js:` / `<js>...</js>`).
class LegadoRuleEngine {
  LegadoRuleEngine({required LegadoJsEngine jsEngine}) : _js = jsEngine {
    _js.attachRuleCallbacks(
      queryString: (rule, content, baseUrl, isUrl) => evalStringSync(
        rule,
        content: content,
        baseUrl: baseUrl,
        isUrl: isUrl,
      ),
      queryList: (rule, content, baseUrl, isUrl) => evalStringListSync(
        rule,
        content: content,
        baseUrl: baseUrl,
        isUrl: isUrl,
      ),
      queryElements: (rule, content, baseUrl) =>
          _evalElementsNoJs(rule, content, baseUrl),
    );
  }

  final LegadoJsEngine _js;

  // Several independent selectors usually read the same immutable response.
  // Limit retention to one small document. Selector chains never mutate it.
  String? _lastSource;
  dom.Document? _lastDocument;
  dom.Document _documentFor(String source) {
    if (source == _lastSource) return _lastDocument!;
    final document = html_parser.parse(source);
    if (source.length <= 256 * 1024) {
      _lastSource = source;
      _lastDocument = document;
    }
    return document;
  }

  /// Evaluate a Legado rule returning a list of raw element/JSON item strings
  /// (used for `bookList`, `chapterList`, etc.).
  Future<List<String>> evalElements(
    String rawRule, {
    required dynamic content,
    required LegadoJsContext ctx,
  }) async {
    final trimmed = rawRule.trim();
    if (trimmed.isEmpty) return const [];

    final (ruleBody, putMap) = _extractPutRules(trimmed);
    if (putMap.isNotEmpty) {
      for (final e in putMap.entries) {
        final v = await evalString(e.value, content: content, ctx: ctx);
        ctx.variables[e.key] = v;
      }
    }
    if (ruleBody.isEmpty) return const [];

    // Handle leading/chained `<js>...</js>` or `@js:`
    final segments = _splitJsSegments(ruleBody);
    dynamic current = content;

    for (var i = 0; i < segments.length; i++) {
      final seg = segments[i];
      if (seg.isJs) {
        ctx.result = current;
        current = await _js.eval(seg.text, ctx);
      } else {
        final isLast = i == segments.length - 1;
        final items = _evalElementsNoJs(seg.text, current, ctx.baseUrl);
        current = isLast ? items : (items.length == 1 ? items.first : items);
      }
    }

    if (current is List) {
      return current
          .map((e) => e is Map || e is List ? jsonEncode(e) : e.toString())
          .where((s) => s.isNotEmpty)
          .toList(growable: false);
    }
    if (current == null) return const [];
    final s = current.toString();
    return s.isEmpty ? const [] : [s];
  }

  /// Evaluate a Legado rule returning a single resolved string (or URL if
  /// [isUrl] is true).
  Future<String> evalString(
    String rawRule, {
    required dynamic content,
    required LegadoJsContext ctx,
    bool isUrl = false,
  }) async {
    final trimmed = rawRule.trim();
    if (trimmed.isEmpty) return '';

    final (ruleBody, putMap) = _extractPutRules(trimmed);
    if (putMap.isNotEmpty) {
      for (final e in putMap.entries) {
        final v = await evalString(e.value, content: content, ctx: ctx);
        ctx.variables[e.key] = v;
      }
    }
    if (ruleBody.isEmpty) return '';

    final segments = _splitJsSegments(ruleBody);
    dynamic current = content;

    for (var i = 0; i < segments.length; i++) {
      final seg = segments[i];
      if (seg.isJs) {
        ctx.result = current;
        var jsCode = seg.text;
        if (jsCode.contains('{{@@') && jsCode.contains('}}')) {
          jsCode = jsCode.replaceAllMapped(RegExp(r'\{\{@@([^}]+)\}\}'), (m) {
            final rule = (m.group(1) ?? '').trim();
            final val = evalStringSync(
              rule,
              content: current?.toString() ?? '',
              baseUrl: ctx.baseUrl,
              variables: ctx.variables,
            );
            return val.replaceAll(r'\', r'\\').replaceAll('"', r'\"');
          });
        }
        current = await _js.eval(jsCode, ctx);
      } else if (seg.text.contains('{{') && seg.text.contains('}}')) {
        current = await _resolveTemplateBraces(
          seg.text,
          content: current,
          ctx: ctx,
        );
      } else {
        final list = _evalStringListNoJs(
          seg.text,
          current,
          ctx.baseUrl,
          ctx.variables,
          isUrl: isUrl && i == segments.length - 1,
        );
        final nextIsJs = i + 1 < segments.length && segments[i + 1].isJs;
        current = (nextIsJs && (list.length > 1 || seg.text.contains('&&')))
            ? list
            : list.join('\n');
      }
    }

    final out = current == null ? '' : current.toString().trim();
    if (isUrl && out.isNotEmpty) {
      return LegadoHttpClient.resolveUrl(ctx.baseUrl, out);
    }
    return out;
  }

  /// Evaluate a Legado rule returning a list of strings (used for
  /// `nextTocUrl`, `nextContentUrl`, `java.getStringList`, etc.).
  Future<List<String>> evalStringList(
    String rawRule, {
    required dynamic content,
    required LegadoJsContext ctx,
    bool isUrl = false,
  }) async {
    final trimmed = rawRule.trim();
    if (trimmed.isEmpty) return const [];

    final (ruleBody, putMap) = _extractPutRules(trimmed);
    if (putMap.isNotEmpty) {
      for (final e in putMap.entries) {
        final v = await evalString(e.value, content: content, ctx: ctx);
        ctx.variables[e.key] = v;
      }
    }
    if (ruleBody.isEmpty) return const [];

    final segments = _splitJsSegments(ruleBody);
    dynamic current = content;

    for (var i = 0; i < segments.length; i++) {
      final seg = segments[i];
      if (seg.isJs) {
        ctx.result = current;
        current = await _js.eval(seg.text, ctx);
      } else {
        final list = _evalStringListNoJs(
          seg.text,
          current,
          ctx.baseUrl,
          ctx.variables,
          isUrl: isUrl && i == segments.length - 1,
        );
        current = list;
      }
    }

    List<String> out;
    if (current is List) {
      out = current
          .map((e) => e.toString().trim())
          .where((s) => s.isNotEmpty)
          .toList();
    } else if (current == null) {
      out = const [];
    } else {
      out = current
          .toString()
          .split('\n')
          .map((e) => e.trim())
          .where((s) => s.isNotEmpty)
          .toList();
    }

    if (isUrl) {
      return out
          .map((u) => LegadoHttpClient.resolveUrl(ctx.baseUrl, u))
          .where((u) => u.isNotEmpty)
          .toList(growable: false);
    }
    return out;
  }

  /// Synchronous rule evaluation used inside JS `java.getString(...)`.
  String evalStringSync(
    String rawRule, {
    required String content,
    required String baseUrl,
    Map<String, String> variables = const {},
    bool isUrl = false,
  }) {
    final list = evalStringListSync(
      rawRule,
      content: content,
      baseUrl: baseUrl,
      variables: variables,
      isUrl: isUrl,
    );
    final joined = list.join('\n').trim();
    return isUrl && joined.isNotEmpty
        ? LegadoHttpClient.resolveUrl(baseUrl, joined)
        : joined;
  }

  /// Synchronous list evaluation used inside JS `java.getStringList(...)`.
  List<String> evalStringListSync(
    String rawRule, {
    required String content,
    required String baseUrl,
    Map<String, String> variables = const {},
    bool isUrl = false,
  }) {
    return _evalStringListNoJs(
      rawRule.trim(),
      content,
      baseUrl,
      variables,
      isUrl: isUrl,
    );
  }

  // ── Internal template / @put / JS splitting ───────────────────────────────

  Future<String> _resolveTemplateBraces(
    String template, {
    required dynamic content,
    required LegadoJsContext ctx,
  }) async {
    final matches = RegExp(r'\{\{([\s\S]*?)\}\}').allMatches(template).toList();
    if (matches.isEmpty) return template;
    final sb = StringBuffer();
    var last = 0;
    for (final m in matches) {
      sb.write(template.substring(last, m.start));
      final inner = (m.group(1) ?? '').trim();
      String replacement;
      if (inner.startsWith('@get:')) {
        final key = inner
            .substring(5)
            .trim()
            .replaceAll('{', '')
            .replaceAll('}', '');
        replacement = ctx.variables[key] ?? '';
      } else if (inner.startsWith('@@')) {
        replacement = await evalString(
          inner.substring(2),
          content: content,
          ctx: ctx,
        );
      } else if (inner.startsWith(r'$.') ||
          inner.startsWith('@Json:') ||
          inner.startsWith('//') ||
          inner.startsWith('@XPath:') ||
          inner.startsWith('@css:')) {
        replacement = await evalString(inner, content: content, ctx: ctx);
      } else if (inner == 'key') {
        replacement = ctx.key;
      } else if (inner == 'page') {
        replacement = '${ctx.page}';
      } else if (inner == 'baseUrl') {
        replacement = ctx.baseUrl;
      } else if (ctx.variables.containsKey(inner)) {
        replacement = ctx.variables[inner]!;
      } else {
        ctx.result = content;
        final val = await _js.eval(inner, ctx);
        replacement = val?.toString() ?? '';
      }
      sb.write(replacement);
      last = m.end;
    }
    sb.write(template.substring(last));
    return sb.toString();
  }

  /// Extract `@put:{key1:rule1, key2:rule2}` prefix/inline directives.
  static (String remaining, Map<String, String> puts) _extractPutRules(
    String rule,
  ) {
    final puts = <String, String>{};
    final out = rule.replaceAllMapped(RegExp(r'@put:\{([^}]*)\}'), (m) {
      final body = m.group(1) ?? '';
      for (final part in body.split(',')) {
        final idx = part.indexOf(':');
        if (idx > 0) {
          final k = part.substring(0, idx).trim().replaceAll('"', '');
          final v = part.substring(idx + 1).trim().replaceAll('"', '');
          if (k.isNotEmpty) puts[k] = v;
        }
      }
      return '';
    });
    return (out.trim(), puts);
  }

  static List<({bool isJs, String text})> _splitJsSegments(String rule) {
    final segments = <({bool isJs, String text})>[];
    var rest = rule.trim();

    // First split any `<js>...</js>` blocks in order.
    final tagRe = RegExp(r'<js>([\s\S]*?)</js>', caseSensitive: false);
    if (tagRe.hasMatch(rest)) {
      var cursor = 0;
      for (final m in tagRe.allMatches(rest)) {
        final before = rest.substring(cursor, m.start).trim();
        if (before.isNotEmpty) {
          segments.addAll(_splitAtJs(before));
        }
        final jsBody = (m.group(1) ?? '').trim();
        if (jsBody.isNotEmpty) {
          segments.add((isJs: true, text: jsBody));
        }
        cursor = m.end;
      }
      final tail = rest.substring(cursor).trim();
      if (tail.isNotEmpty) {
        segments.addAll(_splitAtJs(tail));
      }
      return segments;
    }

    return _splitAtJs(rest);
  }

  static List<({bool isJs, String text})> _splitAtJs(String rule) {
    final idx = rule.indexOf('@js:');
    if (idx < 0) return [(isJs: false, text: rule)];
    final out = <({bool isJs, String text})>[];
    final before = rule.substring(0, idx).trim();
    if (before.isNotEmpty) out.add((isJs: false, text: before));
    final jsCode = rule.substring(idx + 4).trim();
    if (jsCode.isNotEmpty) out.add((isJs: true, text: jsCode));
    return out;
  }

  // ── Non-JS core rule evaluation (combinators, XPath, JSONPath, CSS, Regex) ─

  List<String> _evalElementsNoJs(String rule, dynamic content, String baseUrl) {
    final r = rule.trim();
    if (r.isEmpty) return const [];

    // Reverse list prefix `-`
    final reverse = r.startsWith('-') && !r.startsWith('--');
    final body = reverse ? r.substring(1).trim() : r;

    List<String> result;
    if (_containsTopLevel(body, '&&')) {
      result = [];
      for (final part in _splitTopLevel(body, '&&')) {
        result.addAll(_evalElementsSingle(part, content, baseUrl));
      }
    } else if (_containsTopLevel(body, '||')) {
      result = [];
      for (final part in _splitTopLevel(body, '||')) {
        final candidate = _evalElementsSingle(part, content, baseUrl);
        if (candidate.isNotEmpty) {
          result = candidate;
          break;
        }
      }
    } else if (_containsTopLevel(body, '%%')) {
      final lists = _splitTopLevel(
        body,
        '%%',
      ).map((p) => _evalElementsSingle(p, content, baseUrl)).toList();
      result = _interleave(lists);
    } else {
      result = _evalElementsSingle(body, content, baseUrl);
    }

    return reverse ? result.reversed.toList(growable: false) : result;
  }

  List<String> _evalElementsSingle(
    String rule,
    dynamic content,
    String baseUrl,
  ) {
    final r = rule.trim();
    if (r.isEmpty) return const [];
    final rawStr = content is String ? content : jsonEncode(content);

    // 1. JSONPath (`$.` / `@Json:`)
    if (r.startsWith(r'$.') || r.startsWith(r'$[') || r.startsWith('@Json:')) {
      final expr = r.startsWith('@Json:') ? r.substring(6).trim() : r;
      final normalized = expr.startsWith(r'$') ? expr : '\$.$expr';
      return _evalJsonPath(rawStr, normalized, asElements: true);
    }

    // 2. XPath (`//` / `@XPath:`)
    if (r.startsWith('//') || r.startsWith('@XPath:')) {
      final expr = r.startsWith('@XPath:') ? r.substring(7).trim() : r;
      return _evalXPath(rawStr, expr, asElements: true);
    }

    // 3. AllInOne regex (`:pattern`)
    if (r.startsWith(':')) {
      final pattern = r.substring(1);
      final matches = RegExp(pattern, dotAll: true).allMatches(rawStr);
      return matches.map((m) => m.group(0) ?? '').toList(growable: false);
    }

    // 4. CSS (`@css:`) or Legado default shorthand
    final cssRule = r.startsWith('@css:') ? r.substring(5).trim() : r;
    final (selPart, regexOp) = _splitRegexSuffix(cssRule);
    final doc = _documentFor(rawStr);
    final nodes = _selectNodesByLegadoChain(doc, selPart);
    var out = nodes.map((n) => n.outerHtml).toList(growable: false);
    if (regexOp != null) {
      out = out
          .map((s) => _applyRegexOp(s, regexOp))
          .where((s) => s.isNotEmpty)
          .toList(growable: false);
    }
    return out;
  }

  List<String> _evalStringListNoJs(
    String rule,
    dynamic content,
    String baseUrl,
    Map<String, String> variables, {
    bool isUrl = false,
  }) {
    final r = rule.trim();
    if (r.isEmpty) return const [];

    if (r.startsWith('@get:')) {
      final key = r.substring(5).trim().replaceAll('{', '').replaceAll('}', '');
      final val = variables[key] ?? '';
      return val.isEmpty ? const [] : [val];
    }

    // Top-level combinators (`&&`, `||`, `%%`)
    if (_containsTopLevel(r, '&&')) {
      final out = <String>[];
      for (final part in _splitTopLevel(r, '&&')) {
        out.addAll(
          _evalStringListSingle(
            part,
            content,
            baseUrl,
            variables,
            isUrl: isUrl,
          ),
        );
      }
      return out;
    }
    if (_containsTopLevel(r, '||')) {
      for (final part in _splitTopLevel(r, '||')) {
        final candidate = _evalStringListSingle(
          part,
          content,
          baseUrl,
          variables,
          isUrl: isUrl,
        );
        if (candidate.any((e) => e.trim().isNotEmpty)) {
          return candidate;
        }
      }
      return const [];
    }
    if (_containsTopLevel(r, '%%')) {
      final lists = _splitTopLevel(r, '%%')
          .map(
            (p) => _evalStringListSingle(
              p,
              content,
              baseUrl,
              variables,
              isUrl: isUrl,
            ),
          )
          .toList();
      return _interleave(lists);
    }

    return _evalStringListSingle(r, content, baseUrl, variables, isUrl: isUrl);
  }

  List<String> _evalStringListSingle(
    String rule,
    dynamic content,
    String baseUrl,
    Map<String, String> variables, {
    bool isUrl = false,
  }) {
    final r = rule.trim();
    if (r.isEmpty) return const [];

    final (mainRule, regexOp) = _splitRegexSuffix(r);
    final rawStr = content is String ? content : jsonEncode(content);

    List<String> rawValues;
    if (mainRule.isEmpty) {
      rawValues = [rawStr];
    } else if (mainRule.startsWith(r'$.') ||
        mainRule.startsWith(r'$[') ||
        mainRule.startsWith('@Json:')) {
      final expr = mainRule.startsWith('@Json:')
          ? mainRule.substring(6).trim()
          : mainRule;
      final normalized = expr.startsWith(r'$') ? expr : '\$.$expr';
      rawValues = _evalJsonPath(rawStr, normalized, asElements: false);
    } else if (mainRule.startsWith('//') || mainRule.startsWith('@XPath:')) {
      final expr = mainRule.startsWith('@XPath:')
          ? mainRule.substring(7).trim()
          : mainRule;
      rawValues = _evalXPath(rawStr, expr, asElements: false);
    } else if (_looksLikeJsonKey(rawStr, mainRule)) {
      rawValues = _evalJsonPath(rawStr, '\$.$mainRule', asElements: false);
    } else {
      final cssBody = mainRule.startsWith('@css:')
          ? mainRule.substring(5).trim()
          : mainRule;
      rawValues = _evalCssOrShorthandValue(rawStr, cssBody);
    }

    if (regexOp != null) {
      rawValues = rawValues
          .map((s) => _applyRegexOp(s, regexOp))
          .where((s) => s.isNotEmpty)
          .toList(growable: false);
    }

    if (isUrl) {
      return rawValues
          .map((u) => LegadoHttpClient.resolveUrl(baseUrl, u))
          .where((u) => u.isNotEmpty)
          .toList(growable: false);
    }
    return rawValues;
  }

  static bool _looksLikeJsonKey(String rawStr, String rule) {
    final t = rawStr.trimLeft();
    if (!t.startsWith('{') && !t.startsWith('[')) return false;
    return RegExp(r'^[a-zA-Z0-9_.\[\]]+$').hasMatch(rule) &&
        !rule.startsWith('class.') &&
        !rule.startsWith('tag.') &&
        !rule.startsWith('id.');
  }

  // ── JSONPath ─────────────────────────────────────────────────────────────

  List<String> _evalJsonPath(
    String rawJson,
    String expr, {
    required bool asElements,
  }) {
    dynamic decoded;
    try {
      decoded = jsonDecode(rawJson);
    } catch (_) {
      return const [];
    }
    try {
      final jp = JsonPath(expr);
      final matches = jp.read(decoded);
      final out = <String>[];
      for (final m in matches) {
        final v = m.value;
        if (v == null) continue;
        if (asElements && v is List) {
          for (final item in v) {
            if (item == null) continue;
            out.add(item is Map || item is List ? jsonEncode(item) : '$item');
          }
        } else if (v is Map || v is List) {
          out.add(jsonEncode(v));
        } else {
          out.add(v.toString());
        }
      }
      return out;
    } catch (_) {
      return const [];
    }
  }

  // ── XPath ────────────────────────────────────────────────────────────────

  List<String> _evalXPath(
    String rawHtml,
    String expr, {
    required bool asElements,
  }) {
    try {
      final xp = HtmlXPath.html(rawHtml);
      final query = xp.query(expr);
      if (asElements) {
        return query.nodes
            .map(
              (n) => n.node is dom.Element
                  ? (n.node as dom.Element).outerHtml
                  : (n.text ?? ''),
            )
            .where((s) => s.isNotEmpty)
            .toList(growable: false);
      }
      final attrs = query.attrs
          .whereType<String>()
          .map((s) => s.trim())
          .where((s) => s.isNotEmpty)
          .toList(growable: false);
      if (attrs.isNotEmpty) return attrs;
      return query.nodes
          .map((n) => (n.text ?? '').trim())
          .where((s) => s.isNotEmpty)
          .toList(growable: false);
    } catch (_) {
      return const [];
    }
  }

  // ── CSS & Legado Shorthand (`class.foo.0@tag.a.0@text`) ──────────────────

  static const _terminalExtractors = <String>{
    'text',
    'textnodes',
    'owntext',
    'html',
    'all',
    'href',
    'src',
    'data-src',
    'data-original',
    'content',
    'title',
    'alt',
    'value',
  };

  List<String> _evalCssOrShorthandValue(String rawHtml, String rule) {
    final doc = _documentFor(rawHtml);
    final parts = rule
        .split('@')
        .map((e) => e.trim())
        .where((e) => e.isNotEmpty)
        .toList();
    if (parts.isEmpty) return const [];

    String extractor = 'text';
    List<String> selectorSteps;
    if (parts.length == 1 &&
        _terminalExtractors.contains(parts[0].toLowerCase())) {
      extractor = parts[0];
      selectorSteps = const [];
    } else if (parts.length >= 2 &&
        (_terminalExtractors.contains(parts.last.toLowerCase()) ||
            !parts.last.contains('.') &&
                !parts.last.contains('#') &&
                !parts.last.contains(' ') &&
                !parts.last.contains('[') &&
                !parts.last.contains(':'))) {
      extractor = parts.last;
      selectorSteps = parts.sublist(0, parts.length - 1);
    } else {
      selectorSteps = parts;
    }

    final nodes = selectorSteps.isEmpty
        ? _rootContentElements(doc)
        : _selectNodesByLegadoSteps(doc, selectorSteps);

    return nodes
        .map((el) => _extractFromElement(el, extractor))
        .where((s) => s.isNotEmpty)
        .toList(growable: false);
  }

  List<dom.Element> _rootContentElements(dom.Document doc) {
    final body = doc.body;
    if (body == null) return const [];
    if (body.children.length == 1) return [body.children.first];
    return [body];
  }

  List<dom.Element> _selectNodesByLegadoChain(dom.Document doc, String chain) {
    final steps = chain
        .split('@')
        .map((e) => e.trim())
        .where((e) => e.isNotEmpty)
        .toList();
    if (steps.isEmpty) return _rootContentElements(doc);
    return _selectNodesByLegadoSteps(doc, steps);
  }

  List<dom.Element> _selectNodesByLegadoSteps(
    dom.Document doc,
    List<String> steps,
  ) {
    List<dom.Element> current = _rootContentElements(doc);
    for (var i = 0; i < steps.length; i++) {
      final step = steps[i];
      if (i == 0 &&
          (step == 'body' || step == 'tag.body' || step == 'tag.body.0')) {
        current = doc.body != null ? [doc.body!] : const [];
        continue;
      }
      if (i == 0 &&
          (step == 'html' || step == 'tag.html' || step == 'tag.html.0')) {
        current = doc.documentElement != null
            ? [doc.documentElement!]
            : const [];
        continue;
      }
      final next = <dom.Element>[];
      for (final root in current) {
        next.addAll(_selectStepFromRoot(root, step));
      }
      current = next;
      if (current.isEmpty) break;
    }
    return current;
  }

  List<dom.Element> _selectStepFromRoot(dom.Element root, String rawStep) {
    // Handle index exclusions (`!0:1`) and index slices (`.0`, `.-1`, `[0:5]`).
    var step = rawStep.trim();
    Set<int>? excludeIdx;
    int? singleIndex;
    (int start, int end)? sliceRange;

    final sliceMatch = RegExp(r'\[(-?\d*):(-?\d*)\]$').firstMatch(step);
    if (sliceMatch != null) {
      step = step.substring(0, sliceMatch.start).trim();
      final s = int.tryParse(sliceMatch.group(1) ?? '') ?? 0;
      final e = int.tryParse(sliceMatch.group(2) ?? '') ?? 999999;
      sliceRange = (s, e);
    }

    final exclMatch = RegExp(r'!([0-9:,-]+)$').firstMatch(step);
    if (exclMatch != null) {
      step = step.substring(0, exclMatch.start).trim();
      excludeIdx = exclMatch
          .group(1)!
          .split(RegExp(r'[:,]'))
          .map(int.tryParse)
          .whereType<int>()
          .toSet();
    }

    // Legado shorthand prefixes: `class.foo.0`, `tag.div.0`, `id.main`, `children`, `text.xxx`
    List<dom.Element> matched;
    if (step == 'children') {
      matched = root.children;
    } else if (step.startsWith('class.')) {
      final rest = step.substring(6);
      final (name, idx) = _splitTrailingIndex(rest);
      singleIndex = idx;
      final clsSelector = name
          .trim()
          .split(RegExp(r'\s+'))
          .where((c) => c.isNotEmpty)
          .map((c) => '.$c')
          .join();
      matched = _queryAllIncludingSelf(root, clsSelector);
    } else if (step.startsWith('tag.')) {
      final rest = step.substring(4);
      final (name, idx) = _splitTrailingIndex(rest);
      singleIndex = idx;
      matched = _queryAllIncludingSelf(root, name.trim());
    } else if (step.startsWith('id.')) {
      final rest = step.substring(3);
      final (name, idx) = _splitTrailingIndex(rest);
      singleIndex = idx;
      matched = _queryAllIncludingSelf(root, '#${name.trim()}');
    } else if (step.startsWith('text.')) {
      final needle = step.substring(5);
      matched = root
          .querySelectorAll('*')
          .where((e) => e.text.contains(needle))
          .toList(growable: false);
    } else {
      // Standard CSS selector with optional trailing `.0` / `.-1` Legado index
      final (cssSel, idx) = _splitTrailingNumericIndex(step);
      singleIndex = idx;
      try {
        matched = _queryAllIncludingSelf(root, cssSel);
      } catch (_) {
        matched = const [];
      }
    }

    if (excludeIdx != null && excludeIdx.isNotEmpty) {
      final len = matched.length;
      final normalizedExcl = excludeIdx.map((i) => i < 0 ? len + i : i).toSet();
      matched = [
        for (var i = 0; i < len; i++)
          if (!normalizedExcl.contains(i)) matched[i],
      ];
    }

    if (sliceRange != null && matched.isNotEmpty) {
      final len = matched.length;
      final s = (sliceRange.$1 < 0 ? len + sliceRange.$1 : sliceRange.$1).clamp(
        0,
        len,
      );
      final e = (sliceRange.$2 < 0 ? len + sliceRange.$2 : sliceRange.$2 + 1)
          .clamp(s, len);
      matched = matched.sublist(s, e);
    }

    if (singleIndex != null) {
      final idx = singleIndex < 0 ? matched.length + singleIndex : singleIndex;
      if (idx >= 0 && idx < matched.length) {
        return [matched[idx]];
      }
      return const [];
    }
    return matched;
  }

  List<dom.Element> _queryAllIncludingSelf(dom.Element root, String selector) {
    final s = selector.trim();
    if (s.isEmpty) return const [];
    final found = root.querySelectorAll(s);
    if (found.isNotEmpty) return found;
    // Also check if `root` itself matches (important when parsing an element
    // fragment like `<a href="/1">Ch1</a>` with `tag.a@href` or `a@href`).
    final wrapper = html_parser.parse('<div>${root.outerHtml}</div>');
    final selfMatch = wrapper.body?.firstChild is dom.Element
        ? (wrapper.body!.firstChild! as dom.Element).querySelectorAll(s)
        : const <dom.Element>[];
    return selfMatch;
  }

  static (String name, int? index) _splitTrailingIndex(String input) {
    final m = RegExp(r'^(.+?)\.(-?\d+)$').firstMatch(input.trim());
    if (m != null) {
      return (m.group(1)!, int.tryParse(m.group(2)!));
    }
    return (input.trim(), null);
  }

  static (String selector, int? index) _splitTrailingNumericIndex(
    String input,
  ) {
    final m = RegExp(r'^(.+?)\.(-?\d+)$').firstMatch(input.trim());
    if (m != null) {
      return (m.group(1)!, int.tryParse(m.group(2)!));
    }
    return (input.trim(), null);
  }

  String _extractFromElement(dom.Element el, String extractor) {
    final lower = extractor.toLowerCase();
    switch (lower) {
      case 'text':
        return el.text.trim();
      case 'owntext':
        return el.nodes
            .where((n) => n.nodeType == dom.Node.TEXT_NODE)
            .map((n) => n.text ?? '')
            .join('\n')
            .trim();
      case 'textnodes':
        return el.nodes
            .where((n) => n.nodeType == dom.Node.TEXT_NODE)
            .map((n) => (n.text ?? '').trim())
            .where((s) => s.isNotEmpty)
            .join('\n');
      case 'html':
        return el.innerHtml.trim();
      case 'all':
        return el.outerHtml.trim();
      default:
        return (el.attributes[extractor] ?? el.attributes[lower] ?? '').trim();
    }
  }

  // ── Regex post-processing (`##pattern##replacement[###]`) ─────────────────

  static (String mainRule, _RegexOp? op) _splitRegexSuffix(String rule) {
    final idx = rule.indexOf('##');
    if (idx < 0) return (rule, null);
    final main = rule.substring(0, idx).trim();
    final rest = rule.substring(idx + 2);
    final replaceFirst = rest.endsWith('###');
    final body = replaceFirst ? rest.substring(0, rest.length - 3) : rest;
    final sep = body.indexOf('##');
    if (sep < 0) {
      return (
        main,
        _RegexOp(pattern: body, replacement: '', firstOnly: replaceFirst),
      );
    }
    return (
      main,
      _RegexOp(
        pattern: body.substring(0, sep),
        replacement: body.substring(sep + 2),
        firstOnly: replaceFirst,
      ),
    );
  }

  static String _applyRegexOp(String input, _RegexOp op) {
    if (op.pattern.isEmpty) return input;
    try {
      final re = RegExp(op.pattern, multiLine: true, dotAll: true);
      if (op.firstOnly) {
        final m = re.firstMatch(input);
        if (m == null) return '';
        return _expandBackrefs(op.replacement, m);
      }
      return input.replaceAllMapped(
        re,
        (m) => _expandBackrefs(op.replacement, m),
      );
    } catch (_) {
      return input;
    }
  }

  static String _expandBackrefs(String replacement, Match m) {
    return replacement.replaceAllMapped(RegExp(r'\$(\d+)'), (ref) {
      final idx = int.tryParse(ref.group(1) ?? '') ?? 0;
      if (idx <= m.groupCount) {
        return m.group(idx) ?? '';
      }
      return '';
    });
  }

  // ── Top-level combinator splitting (ignores inside quotes/braces) ─────────

  static bool _containsTopLevel(String s, String op) =>
      _splitTopLevel(s, op).length > 1;

  static List<String> _splitTopLevel(String s, String op) {
    final out = <String>[];
    var depthBrace = 0;
    var depthBracket = 0;
    var depthParen = 0;
    var start = 0;
    for (var i = 0; i <= s.length - op.length; i++) {
      final ch = s[i];
      if (ch == '{') depthBrace++;
      if (ch == '}' && depthBrace > 0) depthBrace--;
      if (ch == '[') depthBracket++;
      if (ch == ']' && depthBracket > 0) depthBracket--;
      if (ch == '(') depthParen++;
      if (ch == ')' && depthParen > 0) depthParen--;
      if (depthBrace == 0 &&
          depthBracket == 0 &&
          depthParen == 0 &&
          s.substring(i, i + op.length) == op) {
        out.add(s.substring(start, i).trim());
        start = i + op.length;
        i += op.length - 1;
      }
    }
    out.add(s.substring(start).trim());
    return out;
  }

  static List<String> _interleave(List<List<String>> lists) {
    final maxLen = lists.fold<int>(0, (m, l) => l.length > m ? l.length : m);
    final out = <String>[];
    for (var i = 0; i < maxLen; i++) {
      for (final l in lists) {
        if (i < l.length) out.add(l[i]);
      }
    }
    return out;
  }
}

class _RegexOp {
  const _RegexOp({
    required this.pattern,
    required this.replacement,
    required this.firstOnly,
  });

  final String pattern;
  final String replacement;
  final bool firstOnly;
}
