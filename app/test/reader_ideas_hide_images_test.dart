import 'dart:io';

import 'package:cached_network_image/cached_network_image.dart';
import 'package:flutter_lucide/flutter_lucide.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:flutter/material.dart';
import 'package:shared_preferences/shared_preferences.dart';

import 'package:fqapp/models/book_comment.dart';
import 'package:fqapp/models/chapter_ideas.dart';
import 'package:fqapp/models/comment_reply.dart';
import 'package:fqapp/models/media_item.dart';
import 'package:fqapp/pages/reader_page.dart';
import 'package:fqapp/pages/reader_preferences_page.dart';
import 'package:fqapp/services/app_theme.dart';
import 'package:fqapp/services/chapter_text_formatter.dart';
import 'package:fqapp/services/reader_preferences.dart';
import 'package:fqapp/widgets/comment_images.dart';
import 'package:fqapp/widgets/reader/eink_image_provider.dart';
import 'package:fqapp/widgets/reader/heif_illustration_provider.dart';
import 'package:fqapp/widgets/reader/reader_ideas_sheet.dart';
import 'package:fqapp/widgets/reader/reader_illustration.dart';
import 'package:fqapp/widgets/reader/settings/reader_more_settings_sheet.dart';

import 'support/fakes.dart';

class _CountingHttpClient implements HttpClient {
  _CountingHttpClient(this._inner, this._onRequest);

  final HttpClient _inner;
  final void Function(Uri uri) _onRequest;

  @override
  Future<HttpClientRequest> getUrl(Uri url) {
    _onRequest(url);
    return _inner.getUrl(url);
  }

  @override
  Future<HttpClientRequest> openUrl(String method, Uri url) {
    _onRequest(url);
    return _inner.openUrl(method, url);
  }

  @override
  Future<HttpClientRequest> get(String host, int port, String path) {
    _onRequest(Uri(host: host, port: port, path: path));
    return _inner.get(host, port, path);
  }

  @override
  Future<HttpClientRequest> open(
    String method,
    String host,
    int port,
    String path,
  ) {
    _onRequest(Uri(host: host, port: port, path: path));
    return _inner.open(method, host, port, path);
  }

  @override
  dynamic noSuchMethod(Invocation invocation) =>
      Function.apply(_innerNoSuch, [invocation]);

  dynamic _innerNoSuch(Invocation invocation) {
    throw UnimplementedError(
      'Unexpected HttpClient call: ${invocation.memberName}',
    );
  }

  @override
  bool get autoUncompress => _inner.autoUncompress;
  @override
  set autoUncompress(bool value) => _inner.autoUncompress = value;

  @override
  Duration? get connectionTimeout => _inner.connectionTimeout;
  @override
  set connectionTimeout(Duration? value) => _inner.connectionTimeout = value;

  @override
  Duration get idleTimeout => _inner.idleTimeout;
  @override
  set idleTimeout(Duration value) => _inner.idleTimeout = value;

  @override
  int? get maxConnectionsPerHost => _inner.maxConnectionsPerHost;
  @override
  set maxConnectionsPerHost(int? value) => _inner.maxConnectionsPerHost = value;

  @override
  String? get userAgent => _inner.userAgent;
  @override
  set userAgent(String? value) => _inner.userAgent = value;

  @override
  set badCertificateCallback(
    bool Function(X509Certificate cert, String host, int port)? callback,
  ) => _inner.badCertificateCallback = callback;

  @override
  set findProxy(String Function(Uri url)? f) => _inner.findProxy = f;

  @override
  void close({bool force = false}) => _inner.close(force: force);
}

class _CountingTestHttp extends HttpOverrides {
  _CountingTestHttp(this._delegate);

  final HttpOverrides? _delegate;
  final List<Uri> requestedUrls = <Uri>[];

  int get attempts => requestedUrls.length;
  void reset() => requestedUrls.clear();

  @override
  HttpClient createHttpClient(SecurityContext? context) {
    final inner =
        _delegate?.createHttpClient(context) ?? super.createHttpClient(context);
    return _CountingHttpClient(inner, requestedUrls.add);
  }
}

const _html =
    '<header><div class="tt-title">第一章</div></header><article>'
    '<p idx="0">第一段正文，带有一条图文段评。</p><p></p>'
    '<p idx="1">第二段正文。</p>'
    '</article>';

final _chapters = [
  Chapter(itemId: 'c1', title: '第一章', volumeName: '正文'),
  Chapter(itemId: 'c2', title: '第二章', volumeName: '正文'),
];

ChapterIdeas _ideas() => ChapterIdeas.fromPayload(const {
  'code': 0,
  'data': {
    'data': {
      '0': {
        'count': 5,
        'infos': [
          {'comment_id': 'c_text_img'},
        ],
      },
    },
  },
});

const _sampleComments = [
  BookComment(
    id: 'c_text_img',
    userId: 'u1',
    userName: '图文读者',
    userAvatar: 'https://example.invalid/avatar-1.jpg',
    text: '这段好笑[微笑]',
    imageUrls: ['https://example.invalid/pic-1.jpg'],
    replyCount: 2,
    dateSuffixText: '13小时前',
    diggCount: 502,
  ),
  BookComment(
    id: 'c_img_only',
    userId: 'u2',
    userName: '纯图读者',
    userAvatar: 'https://example.invalid/avatar-2.heic',
    text: '',
    imageUrls: [
      'https://example.invalid/pic-2a.jpg',
      'https://example.invalid/pic-2b.jpg',
    ],
  ),
  BookComment(
    id: 'c_perm_hidden',
    userId: 'u3',
    userName: '被隐藏读者',
    userAvatar: 'https://example.invalid/avatar-3.jpg',
    text: '不可见原文',
    hiddenByPermission: true,
  ),
  BookComment(
    id: 'c_folded',
    userId: 'u4',
    userName: '折叠读者',
    userAvatar: 'https://example.invalid/avatar-4.jpg',
    text: '',
    imageUrls: ['https://example.invalid/pic-4.jpg'],
    replyCount: 2,
    collapsedByServer: true,
  ),
];

const _sampleReplies = CommentReplyPage(
  replies: [
    CommentReply(
      id: 'r_text_img',
      userId: 'u5',
      userName: '回复者A',
      userAvatar: 'https://example.invalid/reply-avatar-1.jpg',
      text: '同感',
      imageUrls: ['https://example.invalid/reply-pic-1.jpg'],
    ),
    CommentReply(
      id: 'r_img_only',
      userId: 'u6',
      userName: '回复者B',
      userAvatar: 'https://example.invalid/reply-avatar-2.heic',
      text: '',
      imageUrls: ['https://example.invalid/reply-pic-2.jpg'],
    ),
  ],
  totalCount: 2,
  hasMore: false,
);

void _expectNoNetworkImages(WidgetTester tester) {
  expect(find.byType(CommentImages), findsNothing);
  expect(find.byType(ReaderIllustration), findsNothing);
  for (final image in tester.widgetList<Image>(find.byType(Image))) {
    final provider = image.image;
    expect(provider, isNot(isA<NetworkImage>()));
    expect(provider, isNot(isA<ResizeImage>()));
    expect(provider, isNot(isA<CachedNetworkImageProvider>()));
    expect(provider, isNot(isA<HeifIllustrationProvider>()));
    expect(provider, isNot(isA<EinkImageProvider>()));
  }
}

void main() {
  late final HttpOverrides? previousHttpOverrides;
  late final _CountingTestHttp sharedHttp;

  setUpAll(() {
    previousHttpOverrides = HttpOverrides.current;
    sharedHttp = _CountingTestHttp(previousHttpOverrides);
    HttpOverrides.global = sharedHttp;
  });

  tearDownAll(() async {
    HttpOverrides.global = previousHttpOverrides;
    await disposeReaderPortTestConfiguration();
  });

  setUp(() {
    einkModeNotifier.value = false;
    sharedHttp.reset();
    SharedPreferences.setMockInitialValues({});
  });

  tearDown(() {
    einkModeNotifier.value = false;
  });

  testWidgets(
    'hideImages=true issues zero HTTP requests across comments, replies, folded and permission-hidden rows, while keeping emoji assets and per-item reveal',
    (tester) async {
      await tester.pumpWidget(
        MaterialApp(
          home: Scaffold(
            body: ReaderIdeasSheet(
              ideas: _ideas(),
              preset: ReaderThemePreset.eink,
              hideImages: true,
              loadComments: (_, _) async => const BookCommentPage(
                comments: _sampleComments,
                totalCount: 4,
              ),
              pagedReplyLoader: (_, _) async => _sampleReplies,
            ),
          ),
        ),
      );
      await tester.pumpAndSettle();

      // Zero network requests & zero image widgets on initial render.
      _expectNoNetworkImages(tester);
      expect(sharedHttp.attempts, 0);

      // Local emoji asset stays rendered in comment body.
      expect(find.byType(Image), findsOneWidget);
      expect(tester.widget<Image>(find.byType(Image)).image, isA<AssetImage>());

      // Placeholders show for visible image comments; folded comment does not leak.
      expect(find.text('查看图片'), findsOneWidget);
      expect(find.text('查看 2 张图片'), findsOneWidget);
      expect(
        find.byKey(const ValueKey('reader_ideas_hidden_images_c_folded')),
        findsNothing,
      );
      expect(find.text('已为你隐藏不可见评论'), findsOneWidget);

      // Expanding folded comment reveals its placeholder but still 0 network requests.
      await tester.tap(
        find.byKey(const ValueKey('reader_ideas_expand_c_folded')),
      );
      await tester.pumpAndSettle();
      expect(
        find.byKey(const ValueKey('reader_ideas_hidden_images_c_folded')),
        findsOneWidget,
      );
      _expectNoNetworkImages(tester);
      expect(sharedHttp.attempts, 0);

      // Expanding replies on folded comment, revealing a reply image, then re-folding
      // clears revealed reply keys so re-expanding restores the hidden placeholder.
      final foldedReplyToggle = find.byKey(
        const ValueKey('reader_reply_toggle_c_folded'),
      );
      await tester.ensureVisible(foldedReplyToggle);
      await tester.pump();
      await tester.tap(foldedReplyToggle);
      await tester.pumpAndSettle();
      final foldedReplyImgPlaceholder = find.byKey(
        const ValueKey('reader_reply_hidden_images_r_img_only'),
      );
      await tester.ensureVisible(foldedReplyImgPlaceholder);
      await tester.pump();
      await tester.tap(foldedReplyImgPlaceholder);
      await tester.pump();
      expect(find.byType(CommentImages), findsOneWidget);

      final foldedExpand = find.byKey(
        const ValueKey('reader_ideas_expand_c_folded'),
      );
      await tester.ensureVisible(foldedExpand);
      await tester.pump();
      await tester.tap(foldedExpand);
      await tester.pumpAndSettle();
      sharedHttp.reset();
      await tester.ensureVisible(foldedExpand);
      await tester.pump();
      await tester.tap(foldedExpand);
      await tester.pumpAndSettle();
      await tester.ensureVisible(foldedReplyToggle);
      await tester.pump();
      await tester.tap(foldedReplyToggle);
      await tester.pumpAndSettle();
      expect(foldedReplyImgPlaceholder, findsOneWidget);
      _expectNoNetworkImages(tester);
      expect(sharedHttp.attempts, 0);
      // Collapse folded comment again to keep test focused on top comment.
      await tester.ensureVisible(foldedExpand);
      await tester.pump();
      await tester.tap(foldedExpand);
      await tester.pumpAndSettle();

      // Expanding replies hides reply avatars and reply images with placeholders.
      final topReplyToggle = find.byKey(
        const ValueKey('reader_reply_toggle_c_text_img'),
      );
      await tester.ensureVisible(topReplyToggle);
      await tester.pump();
      await tester.tap(topReplyToggle);
      await tester.pumpAndSettle();
      expect(find.text('回复者A'), findsOneWidget);
      expect(find.text('回复者B'), findsOneWidget);
      expect(
        tester.getTopLeft(find.text('回复者A')).dx,
        greaterThan(tester.getTopLeft(find.text('图文读者')).dx),
      );
      expect(
        find.byKey(const ValueKey('reader_reply_hidden_images_r_text_img')),
        findsOneWidget,
      );
      expect(
        find.byKey(const ValueKey('reader_reply_hidden_images_r_img_only')),
        findsOneWidget,
      );
      _expectNoNetworkImages(tester);
      expect(sharedHttp.attempts, 0);

      // Tapping a single comment placeholder reveals ONLY that comment's images.
      await tester.tap(
        find.byKey(const ValueKey('reader_ideas_hidden_images_c_img_only')),
      );
      await tester.pump();
      expect(find.byType(CommentImages), findsOneWidget);
      expect(
        find.byKey(const ValueKey('reader_ideas_hidden_images_c_img_only')),
        findsNothing,
      );
      expect(
        find.byKey(const ValueKey('reader_ideas_hidden_images_c_text_img')),
        findsOneWidget,
      );

      // Tapping a single reply placeholder reveals ONLY that reply's images.
      await tester.tap(
        find.byKey(const ValueKey('reader_reply_hidden_images_r_img_only')),
      );
      await tester.pump();
      expect(find.byType(CommentImages), findsNWidgets(2));
      expect(
        find.byKey(const ValueKey('reader_reply_hidden_images_r_text_img')),
        findsOneWidget,
      );
      // Closing a single preview leaves the other one visible.
      final closeReply = find.byKey(
        const Key('reader_reply_revealed_images_r_img_only'),
      );
      await tester.ensureVisible(closeReply);
      await tester.pump();
      await tester.tap(closeReply);
      await tester.pump();
      expect(find.byType(CommentImages), findsOneWidget);
      expect(
        find.byKey(const Key('reader_reply_hidden_images_r_img_only')),
        findsOneWidget,
      );

      final closeComment = find.byKey(
        const Key('reader_ideas_revealed_images_c_img_only'),
      );
      await tester.ensureVisible(closeComment);
      await tester.pump();
      await tester.tap(closeComment);
      await tester.pump();
      _expectNoNetworkImages(tester);
      expect(find.text('查看 2 张图片'), findsOneWidget);
    },
  );

  testWidgets('无图段评把时间和点赞放到昵称行，图片与回复入口共用一行', (tester) async {
    await tester.binding.setSurfaceSize(const Size(405, 600));
    addTearDown(() => tester.binding.setSurfaceSize(null));
    await tester.pumpWidget(
      MaterialApp(
        home: Scaffold(
          body: ReaderIdeasSheet(
            ideas: _ideas(),
            preset: ReaderThemePreset.light,
            hideImages: true,
            loadComments: (_, _) async =>
                const BookCommentPage(comments: _sampleComments),
            pagedReplyLoader: (_, _) async => CommentReplyPage(
              replies: [_sampleReplies.replies.first],
              totalCount: 2,
              cursor: 'next',
              hasMore: true,
            ),
          ),
        ),
      ),
    );
    await tester.pumpAndSettle();
    final headerY = tester.getCenter(find.text('图文读者')).dy;
    expect(tester.getCenter(find.text('13小时前')).dy, closeTo(headerY, 1));
    expect(tester.getCenter(find.text('502')).dy, closeTo(headerY, 1));
    final image = find.text('查看图片');
    final replies = find.text('展开 2 条回复');
    expect(
      tester.getCenter(image).dy,
      closeTo(tester.getCenter(replies).dy, 1),
    );
    expect(
      tester.getTopLeft(image).dx,
      lessThan(tester.getTopLeft(replies).dx),
    );
    await tester.tap(replies);
    await tester.pumpAndSettle();
    expect(
      tester.getCenter(find.text('继续展开')).dy,
      closeTo(tester.getCenter(find.text('收起')).dy, 1),
    );
    await tester.tap(find.byKey(const Key('reader-ideas-toggle-media')));
    await tester.pump();
    expect(image, findsNothing);
    expect(
      tester.getCenter(find.text('13小时前')).dy,
      greaterThan(
        tester
            .getBottomLeft(
              find.byKey(const Key('reader-ideas-body-c_text_img')),
            )
            .dy,
      ),
    );
  });

  testWidgets('窄屏大字号的无图段评能换行，纯图回复按钮只缩放一次', (tester) async {
    await tester.binding.setSurfaceSize(const Size(320, 850));
    addTearDown(() => tester.binding.setSurfaceSize(null));
    await tester.pumpWidget(
      MaterialApp(
        home: MediaQuery(
          data: const MediaQueryData(textScaler: TextScaler.linear(2)),
          child: Scaffold(
            body: ReaderIdeasSheet(
              ideas: _ideas(),
              preset: ReaderThemePreset.eink,
              hideImages: true,
              authorId: '123',
              loadComments: (_, _) async => const BookCommentPage(
                comments: [
                  BookComment(
                    id: 'wide',
                    userId: '123',
                    userName: '这是一位昵称很长的读者',
                    authorLiked: true,
                    dateSuffixText: '2025-06-16',
                    text: '冬至快乐',
                    imageUrls: ['https://example.invalid/a.jpg'],
                    replyCount: 2,
                  ),
                ],
              ),
              replyLoader: (_) async => _sampleReplies,
            ),
          ),
        ),
      ),
    );
    await tester.pumpAndSettle();
    final image = find.byKey(const Key('reader_ideas_hidden_images_wide'));
    final toggle = find.byKey(const Key('reader_reply_toggle_wide'));
    expect(
      tester.getTopLeft(toggle).dy,
      greaterThanOrEqualTo(tester.getBottomLeft(image).dy),
    );
    expect(find.text('作者赞过'), findsOneWidget);
    await tester.tap(toggle);
    await tester.pumpAndSettle();
    final reply = find.byKey(
      const Key('reader_reply_hidden_images_r_img_only'),
    );
    await tester.ensureVisible(reply);
    await tester.pump();
    expect(
      tester.getRect(reply).height,
      closeTo(tester.getRect(image).height, 1),
    );
    expect(tester.takeException(), isNull);
    _expectNoNetworkImages(tester);
    expect(sharedHttp.attempts, 0);
  });

  testWidgets(
    'header media toggle updates in place without losing scroll offset or expanded replies',
    (tester) async {
      final changes = <bool>[];
      final manyComments = List<BookComment>.generate(
        18,
        (i) => BookComment(
          id: 'c_$i',
          userId: 'u_$i',
          userName: '读者$i',
          userAvatar: 'https://example.invalid/a_$i.jpg',
          text: '第 $i 条段评正文，用来撑开列表高度便于验证滚动位置保持不变。',
          imageUrls: i == 5
              ? const ['https://example.invalid/p_5.jpg']
              : const [],
          replyCount: i == 5 ? 1 : 0,
        ),
      );
      await tester.pumpWidget(
        MaterialApp(
          home: Scaffold(
            body: ReaderIdeasSheet(
              ideas: _ideas(),
              preset: ReaderThemePreset.eink,
              hideImages: true,
              onHideImagesChanged: changes.add,
              loadComments: (_, _) async => BookCommentPage(
                comments: manyComments,
                totalCount: manyComments.length,
              ),
              pagedReplyLoader: (_, _) async => _sampleReplies,
            ),
          ),
        ),
      );
      await tester.pumpAndSettle();

      final toggleFinder = find.byKey(const Key('reader-ideas-toggle-media'));
      expect(toggleFinder, findsOneWidget);
      expect(
        find.descendant(
          of: toggleFinder,
          matching: find.byIcon(LucideIcons.image_off),
        ),
        findsOneWidget,
      );

      // Scroll down and expand comment #5's replies.
      final listFinder = find.byKey(const Key('reader-ideas-comments'));
      final controller = tester.widget<ListView>(listFinder).controller!;
      controller.jumpTo(300);
      await tester.pumpAndSettle();
      final offsetBefore = controller.offset;
      expect(offsetBefore, greaterThan(0));

      await tester.tap(find.byKey(const ValueKey('reader_reply_toggle_c_5')));
      await tester.pumpAndSettle();
      expect(
        find.byKey(const ValueKey('reader_reply_list_c_5')),
        findsOneWidget,
      );
      expect(
        find.byKey(const ValueKey('reader_ideas_hidden_images_c_5')),
        findsOneWidget,
      );

      // Toggle to show images in place.
      await tester.tap(toggleFinder);
      await tester.pump();
      expect(changes, [false]);
      expect(
        find.descendant(
          of: toggleFinder,
          matching: find.byIcon(LucideIcons.image),
        ),
        findsOneWidget,
      );
      // Replies stay expanded, scroll offset stays intact, images appear.
      expect(
        find.byKey(const ValueKey('reader_reply_list_c_5')),
        findsOneWidget,
      );
      expect(controller.offset, closeTo(offsetBefore, 1));
      expect(find.byType(CommentImages), findsWidgets);

      // Toggle back to hide images in place.
      await tester.tap(toggleFinder);
      await tester.pump();
      expect(changes, [false, true]);
      expect(
        find.byKey(const ValueKey('reader_reply_list_c_5')),
        findsOneWidget,
      );
      expect(
        find.byKey(const ValueKey('reader_ideas_hidden_images_c_5')),
        findsOneWidget,
      );
      expect(find.byType(CommentImages), findsNothing);
    },
  );

  group('ReaderPage integration', () {
    Future<void> openReaderIdeas(
      WidgetTester tester, {
      required ReaderThemePreset preset,
      bool globalEink = false,
      String? savedMode,
    }) async {
      einkModeNotifier.value = globalEink;
      SharedPreferences.setMockInitialValues({
        'reader_page_mode': 'paged',
        'reader_theme_preset': preset.name,
        'reader_paragraph_comment_image_mode': ?savedMode,
      });
      TestWidgetsFlutterBinding.instance.handleAppLifecycleStateChanged(
        AppLifecycleState.resumed,
      );
      await tester.binding.setSurfaceSize(const Size(400, 800));
      addTearDown(() => tester.binding.setSurfaceSize(null));
      await pumpReaderWidget(
        tester,
        MaterialApp(
          home: ReaderPage(
            bookId: 'book',
            title: '测试书',
            chapters: _chapters,
            startIndex: 0,
            readerStore: MemoryReaderStore(),
            chapterCache: MemoryChapterCache(),
            chapterLoader: (_) async =>
                parseChapterContent(_html).toCacheText(),
            ideasLoader: (_) async => _ideas(),
            commentResolver: (_, _, _) async =>
                const BookCommentPage(comments: _sampleComments, totalCount: 4),
          ),
        ),
      );
      await pumpReaderAndSettle(tester);
      await tester.tap(find.text('5'));
      await tester.pumpAndSettle();
    }

    testWidgets('normal device defaults to showing avatars and images', (
      tester,
    ) async {
      await openReaderIdeas(tester, preset: ReaderThemePreset.light);
      expect(find.byType(CommentImages), findsWidgets);
      expect(
        find.descendant(
          of: find.byKey(const Key('reader-ideas-toggle-media')),
          matching: find.byIcon(LucideIcons.image),
        ),
        findsOneWidget,
      );
    });

    testWidgets(
      'reader e-ink theme preset defaults to hidden even when global e-ink is off',
      (tester) async {
        await openReaderIdeas(
          tester,
          preset: ReaderThemePreset.eink,
          globalEink: false,
        );
        _expectNoNetworkImages(tester);
        expect(sharedHttp.attempts, 0);
        expect(
          find.descendant(
            of: find.byKey(const Key('reader-ideas-toggle-media')),
            matching: find.byIcon(LucideIcons.image_off),
          ),
          findsOneWidget,
        );
      },
    );

    testWidgets(
      'e-ink preset and global e-ink default to hidden with zero HTTP requests, and manual toggle persists',
      (tester) async {
        await openReaderIdeas(
          tester,
          preset: ReaderThemePreset.light,
          globalEink: true,
        );
        _expectNoNetworkImages(tester);
        expect(sharedHttp.attempts, 0);
        expect(
          find.descendant(
            of: find.byKey(const Key('reader-ideas-toggle-media')),
            matching: find.byIcon(LucideIcons.image_off),
          ),
          findsOneWidget,
        );

        // User manually switches to show images in e-ink mode.
        await tester.tap(find.byKey(const Key('reader-ideas-toggle-media')));
        await tester.pump();
        expect(find.byType(CommentImages), findsWidgets);
        expect(
          (await ReaderPreferences.load()).paragraphCommentImageMode,
          ReaderParagraphCommentImageMode.show,
        );

        // Close and reopen sheet: remembered as show even in e-ink.
        await tester.tap(find.byKey(const Key('reader-ideas-close')));
        await tester.pumpAndSettle();
        await tester.tap(find.text('5'));
        await tester.pumpAndSettle();
        expect(
          find.descendant(
            of: find.byKey(const Key('reader-ideas-toggle-media')),
            matching: find.byIcon(LucideIcons.image),
          ),
          findsOneWidget,
        );
        expect(find.byType(CommentImages), findsWidgets);
      },
    );

    testWidgets('normal device manual toggle to hide persists across reopen', (
      tester,
    ) async {
      await openReaderIdeas(tester, preset: ReaderThemePreset.light);
      await tester.tap(find.byKey(const Key('reader-ideas-toggle-media')));
      await tester.pump();
      expect(
        (await ReaderPreferences.load()).paragraphCommentImageMode,
        ReaderParagraphCommentImageMode.hide,
      );

      await tester.tap(find.byKey(const Key('reader-ideas-close')));
      await tester.pumpAndSettle();
      sharedHttp.reset();

      await tester.tap(find.text('5'));
      await tester.pumpAndSettle();
      _expectNoNetworkImages(tester);
      expect(sharedHttp.attempts, 0);
    });
  });

  testWidgets('ReaderMoreSettingsSheet exposes automatic/show/hide chips', (
    tester,
  ) async {
    ReaderPreferences? updated;
    await tester.pumpWidget(
      MaterialApp(
        home: Scaffold(
          body: ReaderMoreSettingsSheet(
            initialValue: const ReaderPreferences(),
            onChanged: (value) => updated = value,
          ),
        ),
      ),
    );
    await tester.pumpAndSettle();

    final hideChip = find.byKey(
      const ValueKey('reader-comment-image-mode-hide'),
    );
    await tester.scrollUntilVisible(
      hideChip,
      200,
      scrollable: find.byType(Scrollable).first,
    );
    final autoChip = find.byKey(
      const ValueKey('reader-comment-image-mode-automatic'),
    );
    expect(autoChip, findsOneWidget);
    expect(
      find.byKey(const ValueKey('reader-comment-image-mode-show')),
      findsOneWidget,
    );
    expect(hideChip, findsOneWidget);

    await tester.ensureVisible(hideChip);
    await tester.tap(hideChip);
    await tester.pump(const Duration(milliseconds: 400));
    expect(
      updated?.paragraphCommentImageMode,
      ReaderParagraphCommentImageMode.hide,
    );

    await tester.ensureVisible(autoChip);
    await tester.tap(autoChip);
    await tester.pump(const Duration(milliseconds: 400));
    expect(
      updated?.paragraphCommentImageMode,
      ReaderParagraphCommentImageMode.automatic,
    );
  });

  testWidgets(
    'ReaderPreferencesPage exposes and persists paragraph comment image mode',
    (tester) async {
      await prepareReaderPortTestConfiguration(tester);
      await tester.pumpWidget(const MaterialApp(home: ReaderPreferencesPage()));
      for (
        var i = 0;
        i < 20 && find.byType(Scrollable).evaluate().isEmpty;
        i++
      ) {
        await tester.runAsync(
          () => Future<void>.delayed(const Duration(milliseconds: 50)),
        );
        await tester.pump();
      }
      expect(find.byType(Scrollable), findsWidgets);

      final verticalScrollable = find
          .byWidgetPredicate(
            (w) => w is Scrollable && w.axisDirection == AxisDirection.down,
          )
          .first;
      final rowLabel = find.text('段评头像与图片');
      await tester.scrollUntilVisible(
        rowLabel,
        300,
        scrollable: verticalScrollable,
      );
      await tester.pump();
      expect(rowLabel, findsOneWidget);

      final hideKey = ValueKey(
        'reader-pref-${'段评头像与图片'.hashCode}-${ReaderParagraphCommentImageMode.hide.index}',
      );
      await tester.scrollUntilVisible(
        find.byKey(hideKey),
        200,
        scrollable: verticalScrollable,
      );
      await tester.ensureVisible(find.byKey(hideKey));
      await tester.pump();
      await tester.tap(find.byKey(hideKey));
      await tester.pump(const Duration(milliseconds: 600));
      await tester.runAsync(
        () => Future<void>.delayed(const Duration(milliseconds: 50)),
      );

      expect(
        (await ReaderPreferences.load()).paragraphCommentImageMode,
        ReaderParagraphCommentImageMode.hide,
      );
    },
  );
}
