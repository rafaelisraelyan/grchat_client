import 'dart:async';
import 'dart:ui' show PointerDeviceKind;

import 'package:flutter/gestures.dart' show kSecondaryMouseButton;
import 'package:flutter/material.dart';
import 'package:flutter/services.dart';
import 'package:flutter_riverpod/flutter_riverpod.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:grchat_client/src/app/providers.dart';
import 'package:grchat_client/src/app/theme.dart';
import 'package:grchat_client/src/auth/auth_repository.dart';
import 'package:grchat_client/src/chat/chat_repository.dart';
import 'package:grchat_client/src/chat/community_layout.dart';
import 'package:grchat_client/src/chat/home_state.dart';
import 'package:grchat_client/src/chat/models.dart';
import 'package:grchat_client/src/chat/widgets/community_channel_layout.dart';
import 'package:grchat_client/src/transport/grchat_connection.dart';

import 'find_action_hint.dart';

const _community = 'community';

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

class _LayoutRepository extends CommunityLayoutRepository {
  _LayoutRepository(GrchatConnection connection)
    : super(connection, Session(userId: 'me', nick: 'Я', token: 'test'));

  final names = {'chat': 'Беседы', 'voice': 'Голос'};
  final order = ['chat', 'voice'];
  final channels = <String?, List<String>>{
    null: ['intro'],
    'chat': ['general', 'help'],
    'voice': ['studio'],
  };
  final channelMoves = <({String id, String? categoryId, String? beforeId})>[];
  final categoryMoves = <({String id, String? beforeId})>[];
  bool canManage = true;
  bool denyNextMove = false;
  bool failNextMove = false;
  int loads = 0;

  CommunityLayoutSnapshot _snapshot() => CommunityLayoutSnapshot(
    canManage: canManage,
    categories: [
      for (final (index, id) in order.indexed)
        CommunityCategory(id: id, name: names[id]!, position: index),
    ],
    channels: [
      for (final entry in channels.entries)
        for (final (index, channel) in entry.value.indexed)
          CommunityChannelPosition(
            channelId: channel,
            categoryId: entry.key,
            position: index,
          ),
    ],
  );

  @override
  Future<CommunityLayoutSnapshot> load(String communityId) async {
    loads++;
    return _snapshot();
  }

  @override
  Future<CommunityLayoutSnapshot> saveCategory(
    String communityId,
    String name, {
    String? categoryId,
  }) async {
    final id = categoryId ?? 'new';
    names[id] = name;
    if (categoryId == null) {
      order.add(id);
      channels[id] = [];
    }
    return _snapshot();
  }

  @override
  Future<CommunityLayoutSnapshot> deleteCategory(
    String communityId,
    String categoryId,
  ) async {
    channels[null]!.addAll(channels.remove(categoryId)!);
    names.remove(categoryId);
    order.remove(categoryId);
    return _snapshot();
  }

  @override
  Future<CommunityLayoutSnapshot> moveCategory(
    String communityId,
    String categoryId, {
    required String? beforeId,
  }) async {
    categoryMoves.add((id: categoryId, beforeId: beforeId));
    order.remove(categoryId);
    order.insert(
      beforeId == null ? order.length : order.indexOf(beforeId),
      categoryId,
    );
    return _snapshot();
  }

  @override
  Future<CommunityLayoutSnapshot> moveChannel(
    String communityId,
    String channelId, {
    required String? categoryId,
    required String? beforeId,
  }) async {
    channelMoves.add((
      id: channelId,
      categoryId: categoryId,
      beforeId: beforeId,
    ));
    if (failNextMove) {
      failNextMove = false;
      throw GrchatException('TEMPORARY_FAILURE');
    }
    if (denyNextMove) {
      denyNextMove = false;
      canManage = false;
      throw GrchatException('FORBIDDEN');
    }
    for (final entries in channels.values) {
      entries.remove(channelId);
    }
    final next = channels[categoryId]!;
    next.insert(
      beforeId == null ? next.length : next.indexOf(beforeId),
      channelId,
    );
    return _snapshot();
  }
}

class _Chat extends ChatRepository {
  _Chat(GrchatConnection connection, this.layout)
    : super(connection, Session(userId: 'me', nick: 'Я', token: 'test'));

  final _LayoutRepository layout;
  final creates = <({String? communityId, String name, String type})>[];

  @override
  Future<({String channelId, String alias})> createChannel({
    String? communityId,
    required String name,
    required String type,
    String? alias,
    bool isPrivate = false,
    String? description,
  }) async {
    creates.add((communityId: communityId, name: name, type: type));
    layout.channels[null]!.add('newer');
    return (channelId: 'newer', alias: 'newer');
  }
}

class _Home extends HomeState {
  @override
  HomeData build() => const HomeData();

  @override
  Future<void> refresh() async {}
}

final _channels = [
  Channel(id: 'intro', name: 'Правила', type: 'text'),
  Channel(id: 'general', name: 'Общий', type: 'text'),
  Channel(id: 'help', name: 'Помощь', type: 'text'),
  Channel(id: 'studio', name: 'Студия', type: 'voice'),
  Channel(id: 'newer', name: 'Новый канал', type: 'text'),
];

Widget _app(
  _Connection connection,
  _LayoutRepository repository, {
  bool supported = true,
  _Chat? chat,
  ValueChanged<Channel>? onChannel,
  ValueChanged<Channel>? onEditChannelAccess,
  List<Channel>? channels,
}) => ProviderScope(
  overrides: [
    connectionProvider.overrideWithValue(connection),
    if (chat != null) ...[
      chatRepositoryProvider.overrideWithValue(chat),
      homeStateProvider.overrideWith(_Home.new),
    ],
    sessionProvider.overrideWith(_Account.new),
    communityLayoutRepositoryProvider.overrideWithValue(repository),
    communityLayoutSupportedProvider.overrideWithValue(AsyncData(supported)),
  ],
  child: MaterialApp(
    theme: grchatLight,
    home: Scaffold(
      body: SizedBox(
        width: 172,
        child: CommunityChannelLayoutView(
          communityId: _community,
          channels: channels ?? _channels,
          channelBuilder: (channel) => TextButton(
            onPressed: () => onChannel?.call(channel),
            child: Text(
              channel.name,
              maxLines: 1,
              overflow: TextOverflow.ellipsis,
            ),
          ),
          fallback: const Text('Прежний список'),
          onEditChannelAccess: onEditChannelAccess,
        ),
      ),
    ),
  ),
);

Future<void> _loaded(WidgetTester tester) async {
  await tester.pump(const Duration(milliseconds: 125));
  await tester.pumpAndSettle();
}

Future<void> _drag(WidgetTester tester, Finder handle, Finder target) async {
  final gesture = await tester.startGesture(
    tester.getCenter(handle),
    kind: PointerDeviceKind.mouse,
  );
  await gesture.moveBy(const Offset(0, 20));
  await tester.pump();
  await gesture.moveTo(tester.getCenter(target));
  await tester.pump();
  expect(
    find.byWidgetPredicate(
      (widget) =>
          widget is DecoratedBox &&
          widget.decoration is BoxDecoration &&
          ((widget.decoration as BoxDecoration).border as Border?)?.top.width ==
              2,
    ),
    findsOneWidget,
  );
  await gesture.up();
  await tester.pumpAndSettle();
}

Future<void> _editChannels(WidgetTester tester) async {
  final manage = find.text('Управление каналами');
  await tester.ensureVisible(manage);
  await tester.tap(manage);
  await tester.pumpAndSettle();
  expect(find.text('Завершить'), findsOneWidget);
}

Finder _channelHandle(String id) => find.descendant(
  of: find.byKey(ValueKey(id)),
  matching: findActionHint('Перетащить канал'),
);

void main() {
  late _Connection connection;
  late _LayoutRepository repository;

  setUp(() {
    connection = _Connection();
    repository = _LayoutRepository(connection);
  });
  tearDown(() => connection.dispose());

  testWidgets('COM-01 editor remains available while scrolling 54 channels', (
    tester,
  ) async {
    tester.view.physicalSize = const Size(680, 460);
    tester.view.devicePixelRatio = 1;
    addTearDown(tester.view.resetPhysicalSize);
    addTearDown(tester.view.resetDevicePixelRatio);
    final extra = List.generate(
      50,
      (i) => Channel(
        id: 'large-$i',
        name: 'Подробный канал планирования выездов — $i',
        type: 'text',
      ),
    );
    repository.channels['chat']!.addAll(extra.take(25).map((item) => item.id));
    repository.channels['voice']!.addAll(extra.skip(25).map((item) => item.id));
    await tester.pumpWidget(
      _app(connection, repository, channels: [..._channels, ...extra]),
    );
    await _loaded(tester);

    final manage = find.text('Управление каналами');
    expect(manage.hitTestable(), findsOneWidget);
    final top = tester.getTopLeft(manage).dy;
    await tester.drag(find.byType(ListView), const Offset(0, -490));
    await tester.pumpAndSettle();
    expect(manage.hitTestable(), findsOneWidget);
    expect(tester.getTopLeft(manage).dy, top);
    Focus.of(tester.element(manage)).requestFocus();
    await tester.pump();
    await tester.sendKeyEvent(LogicalKeyboardKey.enter);
    await tester.pumpAndSettle();
    expect(find.text('Завершить').hitTestable(), findsOneWidget);

    await tester.drag(find.byType(ListView), const Offset(0, 900));
    await tester.pumpAndSettle();
    final firstChannel = find.text('Общий');
    Focus.of(tester.element(firstChannel)).requestFocus();
    await tester.pump();
    await tester.sendKeyDownEvent(LogicalKeyboardKey.shiftLeft);
    await tester.sendKeyEvent(LogicalKeyboardKey.f10);
    await tester.sendKeyUpEvent(LogicalKeyboardKey.shiftLeft);
    await tester.pumpAndSettle();
    expect(find.text('Ниже'), findsOneWidget);
    await tester.sendKeyEvent(LogicalKeyboardKey.arrowDown);
    await tester.sendKeyEvent(LogicalKeyboardKey.enter);
    await tester.pumpAndSettle();
    expect(repository.channels['chat']!.take(2), ['help', 'general']);
    expect(tester.takeException(), isNull);
  });

  testWidgets('old server keeps the supplied sidebar without extra requests', (
    tester,
  ) async {
    await tester.pumpWidget(_app(connection, repository, supported: false));
    await _loaded(tester);
    expect(find.text('Прежний список'), findsOneWidget);
    expect(repository.loads, 0);
    expect(findActionHint('Создать категорию'), findsNothing);
  });

  testWidgets('category collapse and channel/category dragging preserve rows', (
    tester,
  ) async {
    Channel? opened;
    await tester.pumpWidget(
      _app(
        connection,
        repository,
        onChannel: (channel) {
          opened = channel;
        },
      ),
    );
    await _loaded(tester);
    expect(find.text('Новый канал'), findsNothing);
    await tester.tap(find.text('Беседы'));
    await tester.pumpAndSettle();
    expect(find.text('Общий'), findsNothing);
    expect(findActionHint('Развернуть Беседы'), findsOneWidget);
    await tester.tap(find.text('Беседы'));
    await tester.pumpAndSettle();

    expect(_channelHandle('help'), findsNothing);
    await _editChannels(tester);
    await _drag(tester, _channelHandle('help'), find.text('Общий'));
    expect(repository.channelMoves.last, (
      id: 'help',
      categoryId: 'chat',
      beforeId: 'general',
    ));
    expect(
      tester.getTopLeft(find.text('Помощь')).dy,
      lessThan(tester.getTopLeft(find.text('Общий')).dy),
    );
    await _drag(tester, _channelHandle('studio'), find.text('Беседы'));
    expect(repository.channelMoves.last, (
      id: 'studio',
      categoryId: 'chat',
      beforeId: null,
    ));
    expect(find.text('Студия'), findsOneWidget);
    await tester.tap(find.text('Студия'));
    expect(opened?.type, 'voice');
    await _drag(
      tester,
      _channelHandle('studio'),
      find.byKey(const ValueKey('community-uncategorized-end')),
    );
    expect(repository.channelMoves.last, (
      id: 'studio',
      categoryId: null,
      beforeId: null,
    ));
    await _drag(
      tester,
      findActionHint('Перетащить категорию').last,
      find.text('Беседы'),
    );
    expect(repository.categoryMoves.last, (id: 'voice', beforeId: 'chat'));
    expect(
      tester.getTopLeft(find.text('Голос')).dy,
      lessThan(tester.getTopLeft(find.text('Беседы')).dy),
    );
    await tester.tap(find.text('Завершить'));
    await tester.pumpAndSettle();
    expect(_channelHandle('help'), findsNothing);
  });

  testWidgets('FIX-07 context menus require explicit channel management', (
    tester,
  ) async {
    await tester.pumpWidget(_app(connection, repository));
    await _loaded(tester);
    final intro = find.text('Правила');
    final heading = find.byKey(const ValueKey(('channel-group', 'chat')));
    expect(tester.getSize(heading).height, 32);
    expect(
      tester.getTopLeft(intro).dy,
      lessThan(tester.getTopLeft(heading).dy),
    );
    expect(find.text('Без категории'), findsNothing);
    final add = findActionHint('Создать канал в категории Беседы');
    expect(add, findsNothing);
    expect(findActionHint('Действия канала Общий'), findsNothing);
    final mouse = await tester.createGesture(kind: PointerDeviceKind.mouse);
    await mouse.addPointer(location: tester.getCenter(heading));
    await tester.pumpAndSettle();
    expect(add, findsNothing);
    await mouse.removePointer();
    await _editChannels(tester);

    await tester.tap(
      find.text('Беседы'),
      kind: PointerDeviceKind.mouse,
      buttons: kSecondaryMouseButton,
    );
    await tester.pumpAndSettle();
    expect(find.text('Переименовать'), findsOneWidget);
    await tester.sendKeyEvent(LogicalKeyboardKey.escape);
    await tester.pumpAndSettle();

    final channel = find.text('Общий');
    Focus.of(tester.element(channel)).requestFocus();
    await tester.pump();
    await tester.sendKeyDownEvent(LogicalKeyboardKey.shiftLeft);
    await tester.sendKeyEvent(LogicalKeyboardKey.f10);
    await tester.sendKeyUpEvent(LogicalKeyboardKey.shiftLeft);
    await tester.pumpAndSettle();
    expect(find.text('Переместить в категорию'), findsOneWidget);
  });

  testWidgets('creation retries a rejected placement using the saved ID', (
    tester,
  ) async {
    final chat = _Chat(connection, repository);
    repository.failNextMove = true;
    await tester.pumpWidget(_app(connection, repository, chat: chat));
    await _loaded(tester);
    await _editChannels(tester);
    final add = findActionHint('Создать канал в категории Беседы');
    final mouse = await tester.createGesture(kind: PointerDeviceKind.mouse);
    await mouse.addPointer(location: tester.getCenter(find.text('Беседы')));
    await tester.pumpAndSettle();
    await tester.tap(add);
    await tester.pumpAndSettle();
    await tester.tap(find.text('Голосовой'));
    await tester.enterText(find.byType(TextField), 'Новый канал');
    await tester.pump();
    await tester.tap(find.widgetWithText(FilledButton, 'Создать'));
    await tester.pumpAndSettle();
    expect(chat.creates, [
      (communityId: _community, name: 'Новый канал', type: 'voice'),
    ]);
    expect(repository.channels[null], contains('newer'));
    expect(
      find.text('Канал создан. Перенос в категорию не подтверждён.'),
      findsOneWidget,
    );
    final newChannel = find.descendant(
      of: find.byKey(const ValueKey('newer')),
      matching: find.text('Новый канал'),
    );
    expect(
      tester.getTopLeft(newChannel).dy,
      lessThan(tester.getTopLeft(find.text('Беседы').first).dy),
    );
    await tester.tap(find.text('Повторить перенос'));
    await tester.pumpAndSettle();
    expect(chat.creates, hasLength(1));
    expect(repository.channelMoves, [
      (id: 'newer', categoryId: 'chat', beforeId: null),
      (id: 'newer', categoryId: 'chat', beforeId: null),
    ]);
    expect(repository.channels['chat'], contains('newer'));
    expect(repository.channels[null], isNot(contains('newer')));
    expect(find.text('Повторить перенос'), findsNothing);
    await mouse.removePointer();
  });

  testWidgets(
    'create, rename and delete preserve channels and refresh from push',
    (tester) async {
      await tester.pumpWidget(_app(connection, repository));
      await _loaded(tester);

      Future<void> enterName(String name) async {
        await tester.enterText(find.byType(TextField), name);
        await tester.pump();
        await tester.tap(find.text('Сохранить'));
        await tester.pumpAndSettle();
      }

      Future<void> menu(String name, String item) async {
        await tester.tap(findActionHint('Действия категории $name'));
        await tester.pumpAndSettle();
        await tester.tap(find.text(item));
        await tester.pumpAndSettle();
      }

      await _editChannels(tester);
      await tester.tap(findActionHint('Создать категорию'));
      await tester.pumpAndSettle();
      await enterName('Отдельное');
      expect(find.text('Отдельное'), findsOneWidget);
      await menu('Отдельное', 'Переименовать');
      await enterName('Новости');
      expect(find.text('Новости'), findsOneWidget);

      await menu('Беседы', 'Удалить категорию');
      await tester.tap(find.widgetWithText(FilledButton, 'Удалить категорию'));
      await tester.pumpAndSettle();
      expect(find.text('Беседы'), findsNothing);
      for (final channel in ['Общий', 'Помощь']) {
        expect(find.text(channel), findsOneWidget);
      }
      expect(repository.channels[null], containsAll(['general', 'help']));

      repository.names['voice'] = 'Голосовые комнаты';
      connection.events.add({
        'type': 'community_layout_changed',
        'community_id': _community,
      });
      await tester.pump();
      await _loaded(tester);
      expect(find.text('Голосовые комнаты'), findsOneWidget);
    },
  );

  testWidgets(
    'move menu survives a permission rejection using the server snapshot',
    (tester) async {
      await tester.pumpWidget(_app(connection, repository));
      await _loaded(tester);
      await _editChannels(tester);
      repository.denyNextMove = true;
      await tester.tap(findActionHint('Действия канала Помощь'));
      await tester.pumpAndSettle();
      await tester.tap(find.text('Переместить в категорию'));
      await tester.pumpAndSettle();
      await tester.tap(find.widgetWithText(ListTile, 'Голос'));
      await tester.pumpAndSettle();
      expect(repository.channelMoves.single, (
        id: 'help',
        categoryId: 'voice',
        beforeId: null,
      ));
      expect(repository.loads, 2);
      expect(find.text('Нет прав для изменения структуры'), findsOneWidget);
      expect(findActionHint('Действия канала Помощь'), findsNothing);
      expect(find.text('Помощь'), findsOneWidget);
      expect(repository.channels['chat'], contains('help'));
    },
  );

  testWidgets(
    'authoritative layout hides channels omitted by ACL even with cached metadata',
    (tester) async {
      Channel? managed;
      await tester.pumpWidget(
        _app(
          connection,
          repository,
          onEditChannelAccess: (channel) {
            managed = channel;
          },
        ),
      );
      await _loaded(tester);
      await _editChannels(tester);
      await tester.tap(findActionHint('Действия канала Студия'));
      await tester.pumpAndSettle();
      expect(find.text('Права доступа'), findsNothing);
      await tester.tapAt(const Offset(700, 500));
      await tester.pumpAndSettle();
      await tester.tap(findActionHint('Действия канала Общий'));
      await tester.pumpAndSettle();
      await tester.tap(find.text('Права доступа'));
      await tester.pumpAndSettle();
      expect(managed?.id, 'general');

      repository.channels['chat']!.remove('general');
      connection.events.add({
        'type': 'community_channel_acl_changed',
        'community_id': _community,
      });
      await tester.pump();
      await _loaded(tester);
      expect(find.text('Общий'), findsNothing);
      expect(find.text('Помощь'), findsOneWidget);
    },
  );
}
