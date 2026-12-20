import 'dart:ui' as ui;

import 'package:flutter/material.dart';
import 'package:flutter_riverpod/flutter_riverpod.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:grchat_client/src/app/providers.dart';
import 'package:grchat_client/src/app/theme.dart';
import 'package:grchat_client/src/auth/auth_repository.dart';
import 'package:grchat_client/src/chat/adaptive_workspace.dart';
import 'package:grchat_client/src/chat/home_screen.dart';
import 'package:grchat_client/src/chat/home_state.dart';
import 'package:grchat_client/src/chat/models.dart';
import 'package:grchat_client/src/chat/post_repository.dart';
import 'package:grchat_client/src/chat/widgets/chat_view.dart';
import 'package:grchat_client/src/chat/widgets/channel_feed.dart';
import 'package:grchat_client/src/chat/widgets/message_list.dart';
import 'package:grchat_client/src/chat/widgets/post_comments.dart';
import 'package:grchat_client/src/transport/grchat_connection.dart';

import 'find_action_hint.dart';

final _session = Session(userId: 'owner', nick: 'Автор', token: 'fixture');

class _Session extends SessionState {
  @override
  Session? build() => _session;
}

Message _message(String id, String text, {bool post = false}) => Message(
  id: id,
  channelId: 'news',
  authorId: 'owner',
  authorNick: 'Автор',
  text: text,
  createdAt: '2026-09-10T12:15:00Z',
  kind: post ? 'post' : 'text',
);

class _Broadcast extends HomeState {
  @override
  HomeData build() => HomeData(
    scope: ChannelScope(
      null,
      Channel(id: 'news', name: 'Новости', type: 'broadcast'),
    ),
    loading: false,
    hasMore: false,
    messages: [
      _message('first', 'Первая публикация', post: true),
      _message('second', 'Вторая публикация', post: true),
    ],
  );
}

class _DirectHome extends HomeState {
  static final thread = DmThread(
    id: 'alice',
    isGroup: false,
    members: [DmMember(userId: 'peer', nick: 'Испытатель')],
  );

  @override
  HomeData build() => HomeData(
    dms: [thread],
    scope: DmScope(thread, 'owner'),
    loading: false,
    hasMore: false,
  );

  @override
  Future<void> init() async {}
}

class _Posts extends PostRepository {
  _Posts(GrchatConnection connection) : super(connection, _session);

  @override
  Future<PostStatsBatch> view(String channelId, List<String> ids) =>
      state(channelId, ids);

  @override
  Future<PostStatsBatch> state(String channelId, List<String> ids) async =>
      const PostStatsBatch(pinnedPostId: null, posts: []);

  @override
  Future<PostCommentsPage> comments(
    String channelId,
    String postId, {
    String? beforeId,
  }) async => PostCommentsPage(
    hasMore: false,
    comments: [
      PostComment(
        id: 'c-$postId',
        authorId: 'peer',
        authorNick: 'Репортёр',
        text: 'Комментарий $postId',
        createdAt: '2026-09-10T12:20:00Z',
      ),
    ],
  );
}

void main() {
  test('RSP-01 reserves a readable center and respects inspector intent', () {
    AdaptiveWorkspaceLayout at(
      double width, {
      AdaptiveWorkspaceLayout? previous,
      bool details = false,
      double scale = 1,
    }) => AdaptiveWorkspaceLayout.resolve(
      width: width,
      textScale: scale,
      publication: false,
      detailsRequested: details,
      previous: previous,
    );
    expect(at(560).rail, isFalse);
    final belowOld = at(759);
    final aboveOld = at(760, previous: belowOld);
    expect(aboveOld.rail, belowOld.rail);
    expect(aboveOld.sidebar, belowOld.sidebar);

    final wide = at(900);
    expect(wide.hasSidebar, isTrue);
    expect(at(880).hasSidebar, isTrue);
    expect(at(880, previous: wide).hasSidebar, isTrue);
    expect(at(768, previous: wide).hasSidebar, isTrue);
    expect(at(767, previous: wide).hasSidebar, isFalse);
    expect(at(1219).dockDetails, isFalse);
    expect(at(1220).dockDetails, isFalse);
    expect(at(1280, details: true).dockDetails, isTrue);
    expect(at(1024, details: true).dockDetails, isFalse);
    final largeText = at(1024, scale: 2);
    expect(largeText.readingMinimum, greaterThan(600));
    expect(
      1024 -
          largeText.sidebar -
          2 * largeText.inset -
          largeText.railExtent -
          2 * largeText.gap,
      greaterThanOrEqualTo(largeText.readingMinimum),
    );
  });

  testWidgets('RSP-01 keeps opt-in profile, selection and composer on resize', (
    tester,
  ) async {
    tester.view.physicalSize = const Size(1280, 700);
    tester.view.devicePixelRatio = 1;
    addTearDown(tester.view.resetPhysicalSize);
    addTearDown(tester.view.resetDevicePixelRatio);
    final connection = GrchatConnection();
    addTearDown(connection.dispose);
    await tester.pumpWidget(
      ProviderScope(
        overrides: [
          connectionProvider.overrideWithValue(connection),
          sessionProvider.overrideWith(_Session.new),
          homeStateProvider.overrideWith(_DirectHome.new),
        ],
        child: MaterialApp(theme: grchatDark, home: const HomeScreen()),
      ),
    );
    await tester.pumpAndSettle();
    final panel = find.byKey(const ValueKey('workspace-details'));
    expect(panel, findsNothing);
    final composer = find.byWidgetPredicate(
      (w) => w is TextField && w.key != const ValueKey('scope.input'),
    );
    final composerElement = tester.element(composer);
    await tester.tap(findActionHint('Профиль'));
    await tester.pumpAndSettle();
    expect(tester.getSize(panel).width, AdaptiveWorkspaceLayout.detailsWidth);
    await tester.enterText(composer, 'Черновик Atlas');
    final node = tester.widget<TextField>(composer).focusNode;
    expect(node?.hasFocus, isTrue);

    tester.view.physicalSize = const Size(680, 520);
    await tester.pumpAndSettle();
    expect(panel, findsNothing);
    expect(tester.element(composer), same(composerElement));
    expect(node?.hasFocus, isTrue);
    expect(find.text('Черновик Atlas'), findsOneWidget);
    await tester.tap(findActionHint('Профиль'));
    await tester.pumpAndSettle();
    expect(tester.getSize(panel).width, 680);
    expect(composer, findsNothing);
    final back = findActionHint('Назад к переписке');
    expect(back, findsOneWidget);
    await tester.tap(back);
    await tester.pumpAndSettle();
    expect(tester.element(composer), same(composerElement));

    tester.view.physicalSize = const Size(1600, 800);
    await tester.pumpAndSettle();
    expect(panel, findsNothing);
    expect(tester.element(composer), same(composerElement));
    expect(tester.takeException(), isNull);
    await tester.pump(const Duration(seconds: 3));
  });

  testWidgets(
    'Discussion is a sibling, retains per-post draft and survives resize',
    (tester) async {
      tester.view.physicalSize = const Size(1280, 800);
      tester.view.devicePixelRatio = 1;
      addTearDown(tester.view.resetPhysicalSize);
      addTearDown(tester.view.resetDevicePixelRatio);
      final connection = GrchatConnection();
      addTearDown(connection.dispose);
      await tester.pumpWidget(
        ProviderScope(
          overrides: [
            connectionProvider.overrideWithValue(connection),
            sessionProvider.overrideWith(_Session.new),
            homeStateProvider.overrideWith(_Broadcast.new),
            channelPostsSupportedProvider.overrideWith((_) async => true),
            postRepositoryProvider.overrideWithValue(_Posts(connection)),
          ],
          child: MaterialApp(
            theme: grchatDark,
            home: Scaffold(
              body: ChatView(onToggleMembers: () {}, onInvite: () {}),
            ),
          ),
        ),
      );
      await tester.pumpAndSettle();
      final list = find.byKey(const PageStorageKey('c:news'));
      final oldList = tester.element(list);
      final oldWidth = tester.getSize(list).width;

      Future<void> open(String id) async {
        final card = find.descendant(
          of: find.byKey(ValueKey(id)),
          matching: find.byType(PostCard),
        );
        final comments = find.descendant(
          of: card,
          matching: find.byIcon(Icons.chat_bubble_outline),
        );
        await tester.tap(comments);
        await tester.pumpAndSettle();
      }

      await open('first');
      final pane = find.byType(PostDiscussionPane);
      final feed = find.byKey(const PageStorageKey('c:news'));
      expect(pane, findsOneWidget);
      expect(find.byType(Dialog), findsNothing);
      expect(tester.element(feed), same(oldList));
      expect(tester.getSize(feed).width, lessThan(oldWidth));
      expect(
        tester.getRect(pane).left - tester.getRect(feed).right,
        closeTo(8, .01),
      );
      expect(find.text('Комментарий first'), findsOneWidget);
      await tester.enterText(
        find.byWidgetPredicate(
          (w) => w is TextField && w.key != const ValueKey('scope.input'),
        ),
        'Незавершённый ответ',
      );
      await open('second');
      expect(find.text('Комментарий second'), findsOneWidget);
      expect(find.text('Незавершённый ответ'), findsNothing);
      await open('first');
      expect(find.text('Незавершённый ответ'), findsOneWidget);

      final discussionState = tester.state(pane);
      // ChatView is pumped without HomeScreen. Supply the actual remaining
      // workspace at a 1280 dp desktop width after rail, list and gaps.
      final shell = AdaptiveWorkspaceLayout.resolve(
        width: 1280,
        textScale: 1,
        publication: true,
        detailsRequested: false,
      );
      tester.view.physicalSize = Size(
        1280 - shell.sidebar - shell.railExtent - 2 * (shell.inset + shell.gap),
        800,
      );
      await tester.pumpAndSettle();
      expect(feed, findsNothing);
      expect(tester.state(pane), same(discussionState));
      tester.view.physicalSize = const Size(680, 800);
      await tester.pumpAndSettle();
      expect(feed, findsNothing);
      expect(tester.state(pane), same(discussionState));

      tester.view.physicalSize = const Size(560, 800);
      await tester.pumpAndSettle();
      expect(feed, findsNothing);
      expect(pane, findsOneWidget);
      expect(find.text('Незавершённый ответ'), findsOneWidget);
      expect(tester.state(pane), same(discussionState));
      await tester.tap(findActionHint('Вернуться к ленте'));
      await tester.pumpAndSettle();
      expect(pane, findsNothing);
      expect(tester.element(feed), same(oldList));
      expect(tester.takeException(), isNull);
    },
  );

  testWidgets(
    'Grouped short message actions fit their own row at scaled text',
    (tester) async {
      await tester.pumpWidget(
        ProviderScope(
          child: MaterialApp(
            theme: grchatDark,
            home: Scaffold(
              body: Align(
                alignment: Alignment.topLeft,
                child: SizedBox(
                  width: 340,
                  child: MediaQuery(
                    data: const MediaQueryData(
                      textScaler: TextScaler.linear(1.5),
                    ),
                    child: MessageGroup(
                      messages: [
                        _message('first', 'Да'),
                        _message('second', 'Готово'),
                      ],
                      myId: 'owner',
                    ),
                  ),
                ),
              ),
            ),
          ),
        ),
      );
      final first = find.byKey(const ValueKey('first'));
      final second = find.byKey(const ValueKey('second'));
      final cursor = await tester.createGesture(
        kind: ui.PointerDeviceKind.mouse,
      );
      await cursor.addPointer(location: tester.getCenter(first));
      await tester.pumpAndSettle();
      final bounds = tester.getRect(first);
      for (final label in ['Изменить', 'Удалить']) {
        final button = tester.getRect(
          find.descendant(of: first, matching: findActionHint(label)),
        );
        expect(button.top, greaterThanOrEqualTo(bounds.top));
        expect(button.bottom, lessThanOrEqualTo(bounds.bottom));
        expect(button.height, greaterThanOrEqualTo(32));
      }
      expect(bounds.bottom, lessThanOrEqualTo(tester.getTopLeft(second).dy));
      expect(tester.takeException(), isNull);
      await cursor.removePointer();
    },
  );
}
