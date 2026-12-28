import 'dart:async';

import 'package:flutter_lucide/flutter_lucide.dart';
import 'package:flutter/material.dart';

import '../widgets/app_popup_menu.dart';
import '../models/rss_subscription.dart';
import '../services/rss_feed_parser.dart';
import '../services/rss_feed_service.dart';
import '../services/rss_reader_bridge.dart';
import '../services/rss_subscription_store.dart';

class RssSubscriptionsPage extends StatefulWidget {
  const RssSubscriptionsPage({super.key, this.store, this.feedService});

  final RssSubscriptionStore? store;
  final RssFeedService? feedService;

  @override
  State<RssSubscriptionsPage> createState() => _RssSubscriptionsPageState();
}

class _RssSubscriptionsPageState extends State<RssSubscriptionsPage> {
  late final RssSubscriptionStore _store =
      widget.store ?? RssSubscriptionStore.instance;
  late final RssFeedService _feedService =
      widget.feedService ?? RssFeedService.instance;
  List<RssSubscription> _subscriptions = const [];
  bool _loading = true;
  bool _busy = false;
  String? _loadError;

  @override
  void initState() {
    super.initState();
    _reload();
  }

  Future<void> _reload() async {
    try {
      await _store.init();
      final rows = _store.subscriptions();
      if (!mounted) return;
      setState(() {
        _subscriptions = rows;
        _loading = false;
        _loadError = null;
      });
    } on Object {
      if (!mounted) return;
      setState(() {
        _loading = false;
        _loadError = 'RSS 订阅存储不可用，请稍后重试。';
      });
    }
  }

  Future<void> _addSubscription() async {
    final draft = await _showSubscriptionEditor(context);
    if (draft == null || !mounted) return;
    setState(() => _busy = true);
    try {
      final sub = await _feedService.addSubscription(
        feedUrl: draft.feedUrl,
        title: draft.title,
      );
      final result = await _feedService.refresh(sub.id);
      await _reload();
      if (!mounted) return;
      _showMessage(
        result.succeeded
            ? '已添加「${_store.subscription(sub.id)?.title ?? sub.title}」'
            : '订阅已保存，可稍后重试：${result.message}',
      );
    } on FormatException catch (error) {
      _showMessage(error.message.toString());
    } on Object {
      _showMessage('添加订阅失败，请检查地址或稍后重试。');
    } finally {
      if (mounted) setState(() => _busy = false);
    }
  }

  Future<void> _refreshAll() async {
    if (_busy || _subscriptions.isEmpty) return;
    setState(() => _busy = true);
    var succeeded = 0;
    try {
      for (final sub in _subscriptions) {
        final result = await _feedService.refresh(sub.id);
        if (result.succeeded) succeeded++;
        if (!mounted) return;
      }
      await _reload();
      if (mounted) {
        _showMessage('已更新 $succeeded / ${_subscriptions.length} 个订阅');
      }
    } on Object {
      if (mounted) _showMessage('刷新订阅时发生错误，请稍后重试。');
    } finally {
      if (mounted) setState(() => _busy = false);
    }
  }

  Future<void> _editSubscription(RssSubscription subscription) async {
    final draft = await _showSubscriptionEditor(
      context,
      subscription: subscription,
    );
    if (draft == null || !mounted) return;
    setState(() => _busy = true);
    try {
      final updated = await _feedService.editSubscription(
        id: subscription.id,
        feedUrl: draft.feedUrl,
        title: draft.title,
      );
      if (updated == null) {
        _showMessage('订阅已删除，请刷新列表。');
        await _reload();
        return;
      }
      final result = await _feedService.refresh(updated.id);
      await _reload();
      if (mounted) {
        _showMessage(
          result.succeeded ? '订阅已保存并刷新' : '订阅已保存，可稍后重试：${result.message}',
        );
      }
    } on FormatException catch (error) {
      _showMessage(error.message.toString());
    } on Object {
      _showMessage('保存订阅失败，请稍后重试。');
    } finally {
      if (mounted) setState(() => _busy = false);
    }
  }

  Future<void> _deleteSubscription(RssSubscription subscription) async {
    final confirmed = await showDialog<bool>(
      context: context,
      builder: (dialogContext) => AlertDialog(
        title: const Text('删除订阅？'),
        content: Text('「${subscription.title}」将从订阅列表移除。已收藏文章快照仍可从书架打开。'),
        actions: [
          TextButton(
            onPressed: () => Navigator.pop(dialogContext, false),
            child: const Text('取消'),
          ),
          FilledButton(
            onPressed: () => Navigator.pop(dialogContext, true),
            child: const Text('删除订阅'),
          ),
        ],
      ),
    );
    if (confirmed != true || !mounted) return;
    await _store.deleteSubscription(subscription.id);
    await _reload();
  }

  void _openSubscription(RssSubscription subscription) {
    Navigator.of(context)
        .push<void>(
          MaterialPageRoute<void>(
            builder: (_) => RssSubscriptionDetailPage(
              subscriptionId: subscription.id,
              store: _store,
              feedService: _feedService,
            ),
          ),
        )
        .then((_) => _reload());
  }

  void _showMessage(String message) {
    if (!mounted) return;
    ScaffoldMessenger.of(
      context,
    ).showSnackBar(SnackBar(content: Text(message)));
  }

  @override
  Widget build(BuildContext context) => Scaffold(
    appBar: AppBar(
      title: const Text('RSS 订阅'),
      actions: [
        IconButton(
          key: const ValueKey('rss-refresh-all'),
          tooltip: '刷新全部',
          onPressed: _busy ? null : _refreshAll,
          icon: _busy
              ? const SizedBox.square(
                  dimension: 20,
                  child: CircularProgressIndicator(strokeWidth: 2),
                )
              : const Icon(LucideIcons.refresh_cw),
        ),
        IconButton(
          key: const ValueKey('rss-add-subscription'),
          tooltip: '添加订阅',
          onPressed: _busy ? null : _addSubscription,
          icon: const Icon(LucideIcons.plus),
        ),
      ],
    ),
    body: _loading
        ? const Center(child: CircularProgressIndicator())
        : _loadError != null
        ? _RssNotice(
            icon: LucideIcons.triangle_alert,
            message: _loadError!,
            actionLabel: '重试',
            onAction: _reload,
          )
        : _subscriptions.isEmpty
        ? _RssNotice(
            icon: LucideIcons.rss,
            message: '还没有订阅源。添加 RSS 2.0 或 Atom 地址后，就能在这里阅读更新。',
            actionLabel: '添加订阅',
            onAction: _addSubscription,
          )
        : RefreshIndicator(
            onRefresh: _reload,
            child: ListView.separated(
              key: const ValueKey('rss-subscription-list'),
              padding: const EdgeInsets.fromLTRB(16, 12, 16, 24),
              itemCount: _subscriptions.length,
              separatorBuilder: (_, _) => const SizedBox(height: 8),
              itemBuilder: (context, index) {
                final sub = _subscriptions[index];
                final count = _store.articlesFor(sub.id).length;
                return Card(
                  clipBehavior: Clip.antiAlias,
                  child: ListTile(
                    key: ValueKey('rss-subscription-${sub.id}'),
                    leading: const CircleAvatar(child: Icon(LucideIcons.rss)),
                    title: Text(
                      sub.title,
                      maxLines: 1,
                      overflow: TextOverflow.ellipsis,
                    ),
                    subtitle: Padding(
                      padding: const EdgeInsets.only(top: 4),
                      child: Column(
                        crossAxisAlignment: CrossAxisAlignment.start,
                        children: [
                          Text('${_safeHost(sub.feedUrl)} · $count 篇文章'),
                          if (sub.lastError != null) ...[
                            const SizedBox(height: 4),
                            Text(
                              '刷新失败：${sub.lastError}',
                              style: TextStyle(
                                color: Theme.of(context).colorScheme.error,
                              ),
                            ),
                          ] else if (sub.lastFetchedAt != null)
                            Text('更新于 ${_formatDateTime(sub.lastFetchedAt!)}'),
                        ],
                      ),
                    ),
                    trailing: AppPopupMenuButton<String>(
                      tooltip: '管理订阅',
                      onSelected: (action) {
                        switch (action) {
                          case 'refresh':
                            unawaited(_refreshOne(sub));
                            break;
                          case 'edit':
                            unawaited(_editSubscription(sub));
                            break;
                          case 'delete':
                            unawaited(_deleteSubscription(sub));
                            break;
                        }
                      },
                      itemBuilder: (_) => const [
                        PopupMenuItem(
                          value: 'refresh',
                          child: AppMenuLabel(LucideIcons.refresh_cw, '刷新'),
                        ),
                        PopupMenuItem(
                          value: 'edit',
                          child: AppMenuLabel(LucideIcons.pencil, '编辑'),
                        ),
                        PopupMenuItem(
                          value: 'delete',
                          child: AppMenuLabel(
                            LucideIcons.trash,
                            '删除',
                            destructive: true,
                          ),
                        ),
                      ],
                    ),
                    onTap: () => _openSubscription(sub),
                  ),
                );
              },
            ),
          ),
  );

  Future<void> _refreshOne(RssSubscription sub) async {
    if (_busy) return;
    setState(() => _busy = true);
    try {
      final result = await _feedService.refresh(sub.id);
      await _reload();
      if (mounted) _showMessage(result.message);
    } on Object {
      if (mounted) _showMessage('刷新订阅时发生错误，请稍后重试。');
    } finally {
      if (mounted) setState(() => _busy = false);
    }
  }
}

class RssSubscriptionDetailPage extends StatefulWidget {
  const RssSubscriptionDetailPage({
    super.key,
    required this.subscriptionId,
    this.store,
    this.feedService,
  });

  final String subscriptionId;
  final RssSubscriptionStore? store;
  final RssFeedService? feedService;

  @override
  State<RssSubscriptionDetailPage> createState() =>
      _RssSubscriptionDetailPageState();
}

class _RssSubscriptionDetailPageState extends State<RssSubscriptionDetailPage> {
  late final RssSubscriptionStore _store =
      widget.store ?? RssSubscriptionStore.instance;
  late final RssFeedService _feedService =
      widget.feedService ?? RssFeedService.instance;
  RssSubscription? _subscription;
  List<RssArticle> _articles = const [];
  bool _loading = true;
  bool _refreshing = false;
  String? _loadError;

  @override
  void initState() {
    super.initState();
    _reload();
  }

  Future<void> _reload() async {
    try {
      await _store.init();
      final sub = _store.subscription(widget.subscriptionId);
      if (!mounted) return;
      setState(() {
        _subscription = sub;
        _articles = _store.articlesFor(widget.subscriptionId);
        _loading = false;
        _loadError = null;
      });
    } on Object {
      if (!mounted) return;
      setState(() {
        _loading = false;
        _loadError = '无法读取这个订阅，请返回列表重试。';
      });
    }
  }

  Future<void> _refresh() async {
    if (_refreshing) return;
    setState(() => _refreshing = true);
    try {
      final result = await _feedService.refresh(widget.subscriptionId);
      await _reload();
      if (mounted) {
        ScaffoldMessenger.of(
          context,
        ).showSnackBar(SnackBar(content: Text(result.message)));
      }
    } on Object {
      if (mounted) {
        ScaffoldMessenger.of(
          context,
        ).showSnackBar(const SnackBar(content: Text('刷新订阅时发生错误，请稍后重试。')));
      }
    } finally {
      if (mounted) setState(() => _refreshing = false);
    }
  }

  Future<void> _toggleRead(RssArticle article) async {
    await _store.markRead(article.id, !article.isRead);
    await _reload();
  }

  Future<void> _openArticle(RssArticle article) async {
    await RssReaderBridge.openArticle(context, article, store: _store);
    if (mounted) await _reload();
  }

  @override
  Widget build(BuildContext context) {
    final subscription = _subscription;
    return Scaffold(
      appBar: AppBar(
        title: Text(subscription?.title ?? 'RSS 订阅'),
        actions: [
          IconButton(
            key: const ValueKey('rss-refresh-current'),
            tooltip: '刷新订阅',
            onPressed: _refreshing ? null : _refresh,
            icon: _refreshing
                ? const SizedBox.square(
                    dimension: 20,
                    child: CircularProgressIndicator(strokeWidth: 2),
                  )
                : const Icon(LucideIcons.refresh_cw),
          ),
        ],
      ),
      body: _loading
          ? const Center(child: CircularProgressIndicator())
          : _loadError != null
          ? _RssNotice(
              icon: LucideIcons.triangle_alert,
              message: _loadError!,
              actionLabel: '重试',
              onAction: _reload,
            )
          : subscription == null
          ? const _RssNotice(icon: LucideIcons.rss, message: '此订阅已删除，请返回订阅列表。')
          : RefreshIndicator(
              onRefresh: _refresh,
              child: _articles.isEmpty
                  ? ListView(
                      children: [
                        const SizedBox(height: 100),
                        _RssNotice(
                          icon: subscription.lastError == null
                              ? LucideIcons.rss
                              : LucideIcons.triangle_alert,
                          message: subscription.lastError == null
                              ? '此订阅暂时没有文章，向下拉或点右上角刷新。'
                              : '刷新失败：${subscription.lastError}\n已有文章不会因刷新失败而丢失。',
                          actionLabel: '重试刷新',
                          onAction: _refresh,
                        ),
                      ],
                    )
                  : ListView.separated(
                      key: const ValueKey('rss-article-list'),
                      padding: const EdgeInsets.fromLTRB(12, 12, 12, 24),
                      itemCount: _articles.length,
                      separatorBuilder: (_, _) => const Divider(height: 1),
                      itemBuilder: (context, index) {
                        final article = _articles[index];
                        return ListTile(
                          key: ValueKey('rss-article-${article.id}'),
                          onTap: () => _openArticle(article),
                          title: Text(
                            article.title,
                            maxLines: 2,
                            overflow: TextOverflow.ellipsis,
                            style: article.isRead
                                ? null
                                : const TextStyle(fontWeight: FontWeight.w700),
                          ),
                          subtitle: Column(
                            crossAxisAlignment: CrossAxisAlignment.start,
                            children: [
                              if (article.summary.isNotEmpty) ...[
                                const SizedBox(height: 4),
                                Text(
                                  article.summary,
                                  maxLines: 3,
                                  overflow: TextOverflow.ellipsis,
                                ),
                              ],
                              if (article.publishedAt.isNotEmpty) ...[
                                const SizedBox(height: 4),
                                Text(article.publishedAt),
                              ],
                              if (!article.isReadable) ...[
                                const SizedBox(height: 4),
                                const Text('此条目未包含可阅读正文，可尝试打开原文。'),
                              ],
                            ],
                          ),
                          trailing: Wrap(
                            spacing: 0,
                            children: [
                              IconButton(
                                tooltip: article.isRead ? '标为未读' : '标为已读',
                                onPressed: () => _toggleRead(article),
                                icon: Icon(
                                  article.isRead
                                      ? LucideIcons.mail_open
                                      : LucideIcons.mail,
                                ),
                              ),
                              IconButton(
                                tooltip: article.link == null
                                    ? article.linkIssue ?? '原文链接不可用'
                                    : '打开原文',
                                onPressed: () => RssReaderBridge.openOriginal(
                                  context,
                                  article,
                                ),
                                icon: Icon(
                                  article.link == null
                                      ? LucideIcons.link_2_off
                                      : LucideIcons.external_link,
                                ),
                              ),
                            ],
                          ),
                        );
                      },
                    ),
            ),
    );
  }
}

class _RssNotice extends StatelessWidget {
  const _RssNotice({
    required this.icon,
    required this.message,
    this.actionLabel,
    this.onAction,
  });

  final IconData icon;
  final String message;
  final String? actionLabel;
  final VoidCallback? onAction;

  @override
  Widget build(BuildContext context) => Center(
    child: Padding(
      padding: const EdgeInsets.all(28),
      child: Column(
        mainAxisSize: MainAxisSize.min,
        children: [
          Icon(icon, size: 38),
          const SizedBox(height: 14),
          Text(message, textAlign: TextAlign.center),
          if (actionLabel != null && onAction != null) ...[
            const SizedBox(height: 16),
            FilledButton(onPressed: onAction, child: Text(actionLabel!)),
          ],
        ],
      ),
    ),
  );
}

class _RssSubscriptionDraft {
  const _RssSubscriptionDraft({required this.feedUrl, required this.title});

  final String feedUrl;
  final String title;
}

Future<_RssSubscriptionDraft?> _showSubscriptionEditor(
  BuildContext context, {
  RssSubscription? subscription,
}) => showDialog<_RssSubscriptionDraft>(
  context: context,
  builder: (_) => _RssSubscriptionEditorDialog(subscription: subscription),
);

class _RssSubscriptionEditorDialog extends StatefulWidget {
  const _RssSubscriptionEditorDialog({this.subscription});

  final RssSubscription? subscription;

  @override
  State<_RssSubscriptionEditorDialog> createState() =>
      _RssSubscriptionEditorDialogState();
}

class _RssSubscriptionEditorDialogState
    extends State<_RssSubscriptionEditorDialog> {
  late final TextEditingController _url = TextEditingController(
    text: widget.subscription?.feedUrl ?? '',
  );
  late final TextEditingController _title = TextEditingController(
    text: widget.subscription?.title ?? '',
  );
  String? _error;

  @override
  void dispose() {
    _url.dispose();
    _title.dispose();
    super.dispose();
  }

  void _submit() {
    try {
      final safe = RssUrlPolicy.feedUrl(_url.text);
      Navigator.pop(
        context,
        _RssSubscriptionDraft(feedUrl: safe.url!, title: _title.text.trim()),
      );
    } on FormatException catch (error) {
      setState(() => _error = error.message.toString());
    }
  }

  @override
  Widget build(BuildContext context) => AlertDialog(
    title: Text(widget.subscription == null ? '添加 RSS 订阅' : '编辑 RSS 订阅'),
    content: ConstrainedBox(
      constraints: const BoxConstraints(maxWidth: 460),
      child: Column(
        mainAxisSize: MainAxisSize.min,
        children: [
          TextField(
            key: const ValueKey('rss-feed-url-input'),
            controller: _url,
            autofocus: true,
            keyboardType: TextInputType.url,
            decoration: const InputDecoration(
              labelText: '订阅地址',
              hintText: 'https://example.com/feed.xml',
              helperText: '仅支持 HTTP 或 HTTPS；不会附带书源 Cookie 或登录凭证。',
            ),
          ),
          const SizedBox(height: 10),
          TextField(
            key: const ValueKey('rss-feed-title-input'),
            controller: _title,
            decoration: const InputDecoration(
              labelText: '名称（可选）',
              hintText: '留空时使用订阅源名称',
            ),
          ),
          if (_error != null) ...[
            const SizedBox(height: 10),
            Align(
              alignment: Alignment.centerLeft,
              child: Text(
                _error!,
                style: TextStyle(color: Theme.of(context).colorScheme.error),
              ),
            ),
          ],
        ],
      ),
    ),
    actions: [
      TextButton(
        onPressed: () => Navigator.pop(context),
        child: const Text('取消'),
      ),
      FilledButton(
        key: const ValueKey('rss-save-subscription'),
        onPressed: _submit,
        child: const Text('保存并刷新'),
      ),
    ],
  );
}

String _safeHost(String feedUrl) => Uri.tryParse(feedUrl)?.host ?? '订阅地址';

String _formatDateTime(DateTime value) {
  final local = value.toLocal();
  String two(int number) => number.toString().padLeft(2, '0');
  return '${local.year}-${two(local.month)}-${two(local.day)} '
      '${two(local.hour)}:${two(local.minute)}';
}
