import 'dart:async';

import 'package:flutter/gestures.dart'
    show kSecondaryMouseButton, PointerDeviceKind;
import 'package:flutter/material.dart';
import 'package:flutter/rendering.dart' show ScrollCacheExtent;
import 'package:flutter/services.dart';
import 'package:flutter_riverpod/flutter_riverpod.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:grchat_client/src/app/providers.dart';
import 'package:grchat_client/src/app/theme.dart';
import 'package:grchat_client/src/auth/auth_repository.dart';
import 'package:grchat_client/src/chat/models.dart';
import 'package:grchat_client/src/chat/post_repository.dart';
import 'package:grchat_client/src/chat/widgets/channel_feed.dart';
import 'package:grchat_client/src/chat/widgets/post_comments.dart';
import 'package:grchat_client/src/chat/widgets/post_engagement.dart';
import 'package:grchat_client/src/transport/grchat_connection.dart';

import 'find_action_hint.dart';

const _channel = 'channel';
const _post = 'post';
const _createdAt = '2026-12-09T12:00:00Z';

class _Account extends SessionState {
  @override
  Session? build() => Session(userId: 'me', nick: 'Я', token: 'test');
}

class _Connection extends GrchatConnection {
  final events = StreamController<Map<String, dynamic>>.broadcast();

  @override
  Stream<Map<String, dynamic>> get pushes => events.stream;

  @override
  Future<void> dispose() async {
    await events.close();
    await super.dispose();
  }
}

PostComment _comment(
  String id,
  String author,
  String text, {
  String? replyTo,
}) => PostComment(
  id: id,
  authorId: author,
  authorNick: author == 'me' ? 'Я' : 'Друг',
  text: text,
  createdAt: _createdAt,
  replyTo: replyTo,
);

class _PostRepository extends PostRepository {
  _PostRepository(GrchatConnection connection)
    : super(connection, Session(userId: 'me', nick: 'Я', token: 'test'));

  final views = <List<String>>[];
  final viewed = <String>{};
  final reactions = <PostReaction?>[];
  final beforeIds = <String?>[];
  final sent = <({String text, String? replyTo})>[];
  final commentsData = [
    _comment('earliest', 'peer', 'Старый комментарий'),
    _comment('latest', 'peer', 'Первый ответ'),
  ];
  String? pinned;
  List<String>? pins;
  PostReaction? reaction;

  @override
  Future<PostStatsBatch> state(String channelId, List<String> ids) async =>
      _snapshot(ids);

  @override
  Future<PostStatsBatch> view(String channelId, List<String> ids) async {
    views.add(ids);
    viewed.addAll(ids);
    return _snapshot(ids);
  }

  @override
  Future<PostStatsBatch> react(
    String channelId,
    String id,
    PostReaction? value,
  ) async {
    reactions.add(value);
    reaction = value;
    return _snapshot([id]);
  }

  @override
  Future<PostStatsBatch> pin(String channelId, String? id) async {
    pinned = id;
    return _snapshot([]);
  }

  PostStatsBatch _snapshot(List<String> ids) => PostStatsBatch(
    pinnedPostId: pinned,
    pinIds: pins,
    posts: [
      for (final id in ids)
        PostStats(
          id: id,
          views: viewed.contains(id) ? 1 : 0,
          comments: commentsData.length,
          reactions: {?reaction: 1},
          myReaction: reaction,
        ),
    ],
  );

  @override
  Future<PostCommentsPage> comments(
    String channelId,
    String postId, {
    String? beforeId,
  }) async {
    beforeIds.add(beforeId);
    return beforeId == null
        ? PostCommentsPage(
            comments: commentsData.skip(1).toList(),
            hasMore: true,
          )
        : PostCommentsPage(comments: [commentsData.first], hasMore: false);
  }

  @override
  Future<PostComment> sendComment(
    String channelId,
    String postId,
    String text, {
    String? replyTo,
  }) async {
    sent.add((text: text, replyTo: replyTo));
    final created = _comment('sent', 'me', text, replyTo: replyTo);
    commentsData.add(created);
    return created;
  }

  @override
  Future<PostComment> editComment(
    String channelId,
    String postId,
    String commentId,
    String text,
  ) async {
    final index = commentsData.indexWhere((comment) => comment.id == commentId);
    final updated = _comment(
      commentId,
      'me',
      text,
      replyTo: commentsData[index].replyTo,
    );
    commentsData[index] = updated;
    return updated;
  }

  @override
  Future<void> deleteComment(
    String channelId,
    String postId,
    String commentId,
  ) async {
    commentsData.removeWhere((comment) => comment.id == commentId);
  }
}

Widget _app(
  Widget body,
  _Connection connection,
  _PostRepository repository, {
  bool supported = true,
}) => ProviderScope(
  overrides: [
    sessionProvider.overrideWith(_Account.new),
    connectionProvider.overrideWithValue(connection),
    postRepositoryProvider.overrideWithValue(repository),
    channelPostsSupportedProvider.overrideWithValue(AsyncData(supported)),
  ],
  child: MaterialApp(
    theme: grchatLight,
    home: Scaffold(body: body),
  ),
);

Future<void> _flush(WidgetTester tester) async {
  await tester.pump(const Duration(milliseconds: 250));
  await tester.pump();
}

void main() {
  late _Connection connection;
  late _PostRepository repository;

  setUp(() {
    connection = _Connection();
    repository = _PostRepository(connection);
  });
  tearDown(() => connection.dispose());

  testWidgets('multiple pins preserve newest-first order and open older item', (
    tester,
  ) async {
    repository.pinned = 'newer';
    repository.pins = const ['newer', 'older'];
    String? opened;
    await tester.pumpWidget(
      _app(
        PinnedPostBar(
          channelId: _channel,
          onOpen: (id) => opened = id,
          onShowList: (_) {},
        ),
        connection,
        repository,
      ),
    );
    await _flush(tester);
    expect(find.text('Закреплено · 2'), findsOneWidget);
    await tester.tap(find.byIcon(Icons.list_rounded));
    await tester.pumpAndSettle();
    await tester.tap(find.text('Публикация №1'));
    await tester.pumpAndSettle();
    expect(opened, 'older');
  });

  testWidgets('only painted feed items register a deduplicated batch', (
    tester,
  ) async {
    final scroll = ScrollController();
    addTearDown(scroll.dispose);
    await tester.pumpWidget(
      _app(
        SizedBox(
          height: 140,
          child: ListView.builder(
            controller: scroll,
            padding: EdgeInsets.zero,
            itemExtent: 70,
            scrollCacheExtent: const ScrollCacheExtent.pixels(700),
            itemCount: 20,
            itemBuilder: (_, index) => PostViewTracker(
              channelId: _channel,
              postId: '$index',
              child: Text('Post $index'),
            ),
          ),
        ),
        connection,
        repository,
      ),
    );
    await _flush(tester);
    expect(repository.views, [
      ['0', '1'],
    ]);
    scroll.jumpTo(350);
    await tester.pump();
    await _flush(tester);
    expect(repository.views, [
      ['0', '1'],
      ['5', '6'],
    ]);
    scroll.jumpTo(0);
    await tester.pump();
    await _flush(tester);
    expect(repository.views.length, 2);
  });

  testWidgets('reaction toggles, pin navigation and subscriber updates', (
    tester,
  ) async {
    String? opened;
    final post = Message(
      id: _post,
      channelId: _channel,
      kind: 'post',
      authorId: 'peer',
      authorNick: 'Друг',
      text: 'Новая публикация',
      createdAt: _createdAt,
    );
    await tester.pumpWidget(
      _app(
        Column(
          children: [
            PinnedPostBar(channelId: _channel, onOpen: (id) => opened = id),
            PostViewTracker(
              channelId: _channel,
              postId: _post,
              child: PostCard(
                message: post,
                canModerate: true,
                moderationChannel: _channel,
                engagement: PostEngagementFooter(
                  channelId: _channel,
                  post: post,
                  canModerate: true,
                  onOpenComments: () {},
                ),
              ),
            ),
          ],
        ),
        connection,
        repository,
      ),
    );
    await _flush(tester);
    final comments = find.ancestor(
      of: find.text('Комментарии 2'),
      matching: find.byWidgetPredicate((widget) => widget is TextButton),
    );
    final views = findActionHint('Уникальные просмотры');
    expect(
      tester.getTopLeft(views).dx - tester.getTopRight(comments).dx,
      inInclusiveRange(0, 24),
      reason: 'VIS-01: views belong with related actions even in a wide card',
    );
    await tester.tap(findActionHint('Выбрать реакцию'));
    await tester.pumpAndSettle();
    await tester.tap(findActionHint('Огонь'));
    await tester.pumpAndSettle();
    final chip = find.widgetWithText(FilterChip, '🔥 1');
    expect(tester.widget<FilterChip>(chip).selected, isTrue);
    await tester.tap(chip);
    await tester.pumpAndSettle();
    expect(chip, findsNothing);
    expect(repository.reactions, [PostReaction.fire, null]);

    expect(find.text('Закрепить публикацию'), findsNothing);
    await tester.tapAt(
      tester.getTopLeft(find.byType(PostCard)) + const Offset(10, 30),
      kind: PointerDeviceKind.mouse,
      buttons: kSecondaryMouseButton,
    );
    await tester.pumpAndSettle();
    await tester.tap(find.text('Закрепить публикацию'));
    await tester.pumpAndSettle();
    await tester.tap(find.textContaining('Закреплено', findRichText: true));
    expect(opened, _post);
    repository.pinned = null;
    connection.events.add({
      'type': 'post_changed',
      'channel_id': _channel,
      'change': 'pin',
    });
    await tester.pump();
    await _flush(tester);
    expect(find.textContaining('Закреплено', findRichText: true), findsNothing);
  });

  testWidgets('comments page, reply, edit and delete preserve the thread', (
    tester,
  ) async {
    final draft = PostDiscussionDraft();
    addTearDown(draft.dispose);
    await tester.pumpWidget(
      _app(
        SizedBox(
          width: 340,
          child: PostDiscussionPane(
            id: (channelId: _channel, postId: _post),
            postText: 'Описание выпуска для обсуждения',
            postAuthor: 'Автор',
            canModerate: false,
            draft: draft,
            onClose: () {},
          ),
        ),
        connection,
        repository,
      ),
    );
    await tester.pumpAndSettle();
    expect(find.text('Первый ответ'), findsOneWidget);
    expect(find.text('Описание выпуска для обсуждения'), findsOneWidget);
    await tester.tap(find.text('Показать более ранние'));
    await tester.pumpAndSettle();
    expect(repository.beforeIds, [null, 'latest']);
    expect(find.text('Старый комментарий'), findsOneWidget);

    Future<void> menu(String id) async {
      await tester.tap(
        find.descendant(
          of: find.byKey(ValueKey(id)),
          matching: findActionHint('Действия с комментарием'),
        ),
      );
      await tester.pumpAndSettle();
    }

    await menu('latest');
    expect(find.text('Изменить'), findsNothing);
    expect(find.text('Удалить'), findsNothing);
    await tester.tap(find.text('Ответить'));
    await tester.pumpAndSettle();
    await tester.enterText(find.byType(TextField), 'Ответ с привязкой');
    await tester.pump();
    await tester.tap(findActionHint('Отправить комментарий'));
    await tester.pumpAndSettle();
    expect(repository.sent.single, (
      text: 'Ответ с привязкой',
      replyTo: 'latest',
    ));
    expect(find.text('Ответ с привязкой'), findsOneWidget);

    await menu('sent');
    await tester.tap(find.text('Изменить'));
    await tester.pumpAndSettle();
    await tester.enterText(find.byType(TextField), 'Исправленный ответ');
    await tester.pump();
    await tester.tap(findActionHint('Сохранить комментарий'));
    await tester.pumpAndSettle();
    expect(find.text('Исправленный ответ'), findsOneWidget);

    await menu('sent');
    await tester.tap(find.text('Удалить'));
    await tester.pumpAndSettle();
    await tester.tap(find.widgetWithText(FilledButton, 'Удалить'));
    await tester.pumpAndSettle();
    expect(find.text('Исправленный ответ'), findsNothing);
  });

  testWidgets('discussion quote jumps to an offscreen parent and returns', (
    tester,
  ) async {
    repository.commentsData
      ..clear()
      ..add(_comment('earliest', 'peer', 'Скрытый предыдущий комментарий'))
      ..add(_comment('original', 'peer', 'Исходный комментарий'))
      ..addAll([
        for (var index = 0; index < 36; index++)
          _comment(
            'middle-$index',
            'peer',
            'Комментарий $index · ${List.filled(index % 5 + 2, 'длинная строка').join(' ')}',
          ),
      ])
      ..add(_comment('answer', 'me', 'Последний ответ', replyTo: 'original'));
    final draft = PostDiscussionDraft();
    addTearDown(draft.dispose);
    await tester.pumpWidget(
      _app(
        SizedBox(
          width: 340,
          child: PostDiscussionPane(
            id: (channelId: _channel, postId: _post),
            postText: 'Публикация',
            postAuthor: 'Автор',
            canModerate: false,
            draft: draft,
            onClose: () {},
          ),
        ),
        connection,
        repository,
      ),
    );
    await tester.pumpAndSettle();
    const original = ValueKey('original');
    const answer = ValueKey('answer');
    await tester.scrollUntilVisible(
      find.byKey(answer),
      240,
      scrollable: find.byType(Scrollable).first,
    );
    await tester.pumpAndSettle();
    expect(find.byKey(original).hitTestable(), findsNothing);
    final quote = findActionHint('Перейти к исходному комментарию');
    final quoteText = find.descendant(of: quote, matching: find.byType(Text));
    Focus.of(tester.element(quoteText.first)).requestFocus();
    await tester.pump();
    await tester.sendKeyEvent(LogicalKeyboardKey.enter);
    await tester.pumpAndSettle();
    final thread = find.byType(CustomScrollView);
    expect(find.text('Вернуться к ответу'), findsOneWidget);
    expect(find.byKey(original), findsOneWidget);
    expect(
      tester.getRect(thread).contains(tester.getCenter(find.byKey(original))),
      isTrue,
      reason:
          'parent ${tester.getRect(find.byKey(original))}, '
          'viewport ${tester.getRect(thread)}, '
          'scroll ${tester.state<ScrollableState>(find.byType(Scrollable).first).position}',
    );
    expect(find.byKey(answer).hitTestable(), findsNothing);
    final back = find.widgetWithText(TextButton, 'Вернуться к ответу');
    expect(tester.widget<TextButton>(back).focusNode?.hasFocus, isTrue);
    await tester.sendKeyEvent(LogicalKeyboardKey.enter);
    await tester.pumpAndSettle();
    expect(find.byKey(answer), findsOneWidget);
    expect(
      tester.getRect(thread).contains(tester.getCenter(find.byKey(answer))),
      isTrue,
    );
    expect(find.byKey(original).hitTestable(), findsNothing);
    expect(Focus.of(tester.element(quoteText.first)).hasFocus, isTrue);
    expect(repository.beforeIds, [null]);
  });

  testWidgets('quote links only to a loaded parent', (tester) async {
    repository.commentsData[1] = _comment(
      'latest',
      'peer',
      'Ответ без загруженного родителя',
      replyTo: 'earliest',
    );
    final draft = PostDiscussionDraft();
    addTearDown(draft.dispose);
    await tester.pumpWidget(
      _app(
        SizedBox(
          width: 340,
          child: PostDiscussionPane(
            id: (channelId: _channel, postId: _post),
            postText: 'Публикация',
            postAuthor: 'Автор',
            canModerate: false,
            draft: draft,
            onClose: () {},
          ),
        ),
        connection,
        repository,
      ),
    );
    await tester.pumpAndSettle();
    expect(
      find.text('Исходный комментарий не загружен или удалён'),
      findsOneWidget,
    );
    expect(findActionHint('Перейти к исходному комментарию'), findsNothing);
    expect(repository.beforeIds, [null]);
    await tester.tap(find.text('Показать более ранние'));
    await tester.pumpAndSettle();
    expect(repository.beforeIds, [null, 'latest']);
    expect(findActionHint('Перейти к исходному комментарию'), findsOneWidget);
  });

  testWidgets('reading position survives width change and reopening', (
    tester,
  ) async {
    repository.commentsData.addAll([
      for (var index = 0; index < 32; index++)
        _comment(
          'entry-$index',
          'peer',
          'Сообщение $index · ${List.filled(10, 'текст с переносом').join(' ')}',
        ),
    ]);
    final draft = PostDiscussionDraft();
    final layout = ValueNotifier((width: 340.0, open: true));
    addTearDown(draft.dispose);
    addTearDown(layout.dispose);
    await tester.pumpWidget(
      _app(
        ValueListenableBuilder(
          valueListenable: layout,
          builder: (context, view, _) => view.open
              ? SizedBox(
                  width: view.width,
                  child: PostDiscussionPane(
                    id: (channelId: _channel, postId: _post),
                    postText: 'Публикация',
                    postAuthor: 'Автор',
                    canModerate: false,
                    compact: view.width < 400,
                    draft: draft,
                    onClose: () {},
                  ),
                )
              : const SizedBox.shrink(),
        ),
        connection,
        repository,
      ),
    );
    await tester.pumpAndSettle();
    final anchor = find.byKey(const ValueKey('entry-21'));
    await tester.scrollUntilVisible(
      anchor,
      240,
      scrollable: find.byType(Scrollable).first,
    );
    await tester.pumpAndSettle();
    detectorOffset() =>
        tester.getTopLeft(anchor).dy -
        tester.getTopLeft(find.byType(CustomScrollView)).dy;
    final originalOffset = detectorOffset();

    layout.value = (width: 560, open: true);
    await tester.pumpAndSettle();
    expect(detectorOffset(), closeTo(originalOffset, 1));
    layout.value = (width: 560, open: false);
    await tester.pumpAndSettle();
    expect(anchor, findsNothing);
    layout.value = (width: 340, open: true);
    await tester.pumpAndSettle();
    expect(detectorOffset(), closeTo(originalOffset, 1));
  });
}
