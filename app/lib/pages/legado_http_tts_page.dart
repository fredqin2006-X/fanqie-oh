import 'dart:async';
import 'dart:convert';

import 'package:file_selector/file_selector.dart';
import 'package:flutter/material.dart';

import '../services/audio_preferences.dart';
import '../services/backend_transport.dart';
import '../services/legado_http_tts_rule.dart';
import '../services/legado_http_tts_store.dart';
import '../services/legado_http_tts_synthesizer.dart';
import '../services/system_tts.dart';

class LegadoHttpTtsPage extends StatefulWidget {
  const LegadoHttpTtsPage({super.key});

  @override
  State<LegadoHttpTtsPage> createState() => _LegadoHttpTtsPageState();
}

class _LegadoHttpTtsPageState extends State<LegadoHttpTtsPage> {
  final _editor = TextEditingController();
  final _synthesizer = LegadoHttpTtsSynthesizer();
  final _store = LegadoHttpTtsStore.instance;
  BackendRequest? _probeRequest;
  LegadoHttpTtsRule? _validated;
  String? _message;
  bool _loading = true;
  bool _busy = false;

  @override
  void initState() {
    super.initState();
    _store.addListener(_storeChanged);
    unawaited(_load());
  }

  @override
  void dispose() {
    _store.removeListener(_storeChanged);
    _probeRequest?.cancel();
    _editor.dispose();
    super.dispose();
  }

  Future<void> _load() async {
    await _store.load();
    if (!mounted) return;
    setState(() => _loading = false);
    final selected = _store.selectedRule;
    if (selected != null) _edit(selected);
  }

  void _storeChanged() {
    if (mounted) setState(() {});
  }

  void _edit(LegadoHttpTtsRule rule) {
    _editor.text = const JsonEncoder.withIndent('  ').convert(rule.toJson());
    setState(() {
      _validated = rule;
      _message = null;
    });
  }

  void _newRule() {
    _editor.text = const JsonEncoder.withIndent('  ').convert({
      'name': '我的在线朗读',
      'url':
          'https://tts.example.com/text2audio,{"method":"POST","body":"text={{java.encodeURI(speakText)}}&speed={{speakSpeed}}"}',
      'allowLocalTarget': false,
      'timeoutMs': 15000,
    });
    setState(() {
      _validated = null;
      _message = '编辑 name 和 url 后验证并保存。示例地址不能直接请求。';
    });
  }

  Future<LegadoHttpTtsRule?> _parseEditor() async {
    try {
      final rules = LegadoHttpTtsRule.importJson(_editor.text);
      if (rules.length != 1) {
        throw const FormatException('编辑器一次只验证一条规则；多条规则请使用 JSON 导入');
      }
      return rules.single;
    } on Object catch (error) {
      if (mounted) setState(() => _message = error.toString());
      return null;
    }
  }

  Future<void> _validate() async {
    final rule = await _parseEditor();
    if (!mounted || rule == null) return;
    setState(() {
      _validated = rule;
      _message = rule.allowLocalTarget
          ? '规则结构有效；此规则已明确允许访问本机或内网地址。'
          : '规则结构有效；运行时会拒绝本机、内网和元数据地址。';
    });
  }

  Future<void> _save() async {
    if (_busy) return;
    final rule = await _parseEditor();
    if (!mounted || rule == null) return;
    setState(() => _busy = true);
    try {
      await _store.saveRule(rule);
      await _store.select(rule.id);
      await AudioPreferences.instance.setListenEngine(ListenEngine.http);
      if (mounted) {
        setState(() {
          _validated = rule;
          _message = '已保存并设为 HTTP 朗读默认规则。';
        });
      }
    } catch (error) {
      if (mounted) setState(() => _message = '保存失败：$error');
    } finally {
      if (mounted) setState(() => _busy = false);
    }
  }

  Future<void> _import() async {
    try {
      final file = await openFile(
        acceptedTypeGroups: const [
          XTypeGroup(
            label: 'JSON',
            extensions: ['json'],
            uniformTypeIdentifiers: ['public.json', 'public.plain-text'],
          ),
        ],
      );
      if (file == null) return;
      final imported = LegadoHttpTtsRule.importJson(await file.readAsString());
      await _store.importRules(imported);
      if (!mounted) return;
      _edit(imported.first);
      setState(
        () => _message = '已导入 ${imported.length} 条规则；选中目标后即可用于 HTTP 朗读。',
      );
    } catch (error) {
      if (mounted) setState(() => _message = '导入失败：$error');
    }
  }

  Future<void> _probe() async {
    if (_busy) return;
    final rule = await _parseEditor();
    if (!mounted || rule == null) return;
    final request = _probeRequest = BackendRequest();
    setState(() {
      _busy = true;
      _message = '正在向规则地址发送测试文本…';
    });
    try {
      final prefs = await SystemTtsPreferences.load();
      final audio = await _synthesizer.synthesize(
        rule: rule,
        text: '在线朗读规则测试。',
        rate: prefs.safeRate,
        cancellation: request,
      );
      if (!mounted || !identical(_probeRequest, request)) return;
      setState(() {
        _validated = rule;
        _message =
            '请求成功，收到 ${audio.bytes.length} 字节 ${audio.contentType} 音频。保存后可在阅读页实际播放。';
      });
    } catch (error) {
      if (!mounted || !identical(_probeRequest, request)) return;
      setState(() => _message = _errorMessage(error));
    } finally {
      if (identical(_probeRequest, request)) _probeRequest = null;
      if (mounted) setState(() => _busy = false);
    }
  }

  void _cancelProbe() {
    _probeRequest?.cancel();
    setState(() {
      _probeRequest = null;
      _busy = false;
      _message = '测试请求已取消。';
    });
  }

  Future<void> _select(LegadoHttpTtsRule rule) async {
    await _store.select(rule.id);
    await AudioPreferences.instance.setListenEngine(ListenEngine.http);
    if (mounted) _edit(rule);
  }

  Future<void> _delete() async {
    final rule = _validated;
    if (rule == null) return;
    await _store.delete(rule.id);
    if (!mounted) return;
    _editor.clear();
    setState(() {
      _validated = null;
      _message = '规则已删除。';
    });
  }

  @override
  Widget build(BuildContext context) {
    if (_loading) {
      return const Scaffold(body: Center(child: CircularProgressIndicator()));
    }
    return Scaffold(
      appBar: AppBar(
        title: const Text('Legado HTTP 朗读'),
        actions: [
          IconButton(
            key: const ValueKey('http-tts-import'),
            tooltip: '导入 JSON',
            onPressed: _busy ? null : _import,
            icon: const Icon(Icons.file_open_outlined),
          ),
          IconButton(
            key: const ValueKey('http-tts-new'),
            tooltip: '新建规则',
            onPressed: _busy ? null : _newRule,
            icon: const Icon(Icons.add),
          ),
        ],
      ),
      body: ListView(
        padding: const EdgeInsets.all(16),
        children: [
          const Text(
            '支持 Legado 的 name/url 规则和末尾 JSON 请求选项。只解释 speakText、speakSpeed 与 java.encodeURI(speakText)，不会执行任意 JavaScript。',
          ),
          const SizedBox(height: 12),
          if (_store.rules.isNotEmpty) ...[
            DropdownButtonFormField<String>(
              key: ValueKey('http-tts-selected-${_store.selectedId}'),
              initialValue: _store.selectedId,
              decoration: const InputDecoration(labelText: '默认 HTTP 朗读规则'),
              items: [
                for (final rule in _store.rules)
                  DropdownMenuItem(value: rule.id, child: Text(rule.name)),
              ],
              onChanged: _busy
                  ? null
                  : (id) {
                      if (id == null) return;
                      final rule = _store.rules.firstWhere(
                        (item) => item.id == id,
                      );
                      unawaited(_select(rule));
                    },
            ),
            const SizedBox(height: 8),
            Wrap(
              spacing: 8,
              children: [
                for (final rule in _store.rules)
                  ActionChip(
                    key: ValueKey('http-tts-rule-${rule.id}'),
                    label: Text(rule.name),
                    onPressed: _busy ? null : () => _edit(rule),
                  ),
              ],
            ),
            const SizedBox(height: 12),
          ],
          TextField(
            key: const ValueKey('http-tts-json-editor'),
            controller: _editor,
            minLines: 10,
            maxLines: 24,
            autocorrect: false,
            enableSuggestions: false,
            decoration: const InputDecoration(
              labelText: 'Legado JSON 规则',
              alignLabelWithHint: true,
              border: OutlineInputBorder(),
              hintText: '{"name":"...","url":"https://..."}',
            ),
            onChanged: (_) => setState(() => _validated = null),
          ),
          const SizedBox(height: 8),
          CheckboxListTile(
            key: const ValueKey('http-tts-local-opt-in'),
            contentPadding: EdgeInsets.zero,
            value: _validated?.allowLocalTarget ?? _editorAllowsLocal(),
            title: const Text('允许此规则访问本机或内网服务'),
            subtitle: const Text('仅对这条用户规则生效；云元数据、重定向和跨服务器音频地址仍会被拒绝。'),
            onChanged: _busy ? null : _toggleLocal,
          ),
          if (_message case final message?) ...[
            const SizedBox(height: 8),
            SelectableText(message, key: const ValueKey('http-tts-message')),
          ],
          const SizedBox(height: 12),
          Wrap(
            spacing: 8,
            runSpacing: 8,
            children: [
              OutlinedButton(
                key: const ValueKey('http-tts-validate'),
                onPressed: _busy ? null : _validate,
                child: const Text('验证规则'),
              ),
              OutlinedButton(
                key: const ValueKey('http-tts-test'),
                onPressed: _busy ? null : _probe,
                child: const Text('发送测试请求'),
              ),
              if (_probeRequest != null)
                TextButton(onPressed: _cancelProbe, child: const Text('取消请求')),
              FilledButton(
                key: const ValueKey('http-tts-save'),
                onPressed: _busy ? null : _save,
                child: const Text('保存并设为默认'),
              ),
              if (_validated != null)
                TextButton(
                  key: const ValueKey('http-tts-delete'),
                  onPressed: _busy ? null : _delete,
                  child: const Text('删除当前规则'),
                ),
            ],
          ),
        ],
      ),
    );
  }

  bool _editorAllowsLocal() {
    try {
      final value = jsonDecode(_editor.text);
      return value is Map && value['allowLocalTarget'] == true;
    } catch (_) {
      return false;
    }
  }

  void _toggleLocal(bool? value) {
    if (value == null) return;
    try {
      final decoded = jsonDecode(_editor.text);
      if (decoded is! Map) return;
      decoded['allowLocalTarget'] = value;
      _editor.text = const JsonEncoder.withIndent('  ').convert(decoded);
      setState(() => _validated = null);
    } catch (error) {
      setState(() => _message = '请先修复 JSON 格式，再设置本地网络权限：$error');
    }
  }

  String _errorMessage(Object error) => switch (error) {
    LegadoHttpTtsException(:final message) => message,
    BackendRequestAborted(:final message) => message,
    _ => '在线朗读测试失败：${error.runtimeType}',
  };
}
