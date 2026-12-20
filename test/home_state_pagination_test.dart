import 'dart:async';

import 'package:flutter_riverpod/flutter_riverpod.dart';
import 'package:flutter_test/flutter_test.dart';

import 'package:grchat_client/src/app/providers.dart';
import 'package:grchat_client/src/auth/auth_repository.dart';
import 'package:grchat_client/src/chat/chat_repository.dart';
import 'package:grchat_client/src/chat/home_state.dart';
import 'package:grchat_client/src/chat/models.dart';
import 'package:grchat_client/src/transport/grchat_connection.dart';

final _channel = Channel(id: 'feed', name: 'Feed', type: 'broadcast');
final _account = Session(userId: 'owner', nick: 'Owner', token: 'fixture');

Message _message(String id) => Message(
  id: id,
  authorId: 'owner',
  authorNick: 'Owner',
  text: id,
  createdAt: '',
);

class _Home extends HomeState {
  @override
  HomeData build() {
    final initial = super.build();
    return ref.read(sessionProvider)?.userId == _account.userId
        ? initial.copyWith(
            scope: ChannelScope(null, _channel),
            messages: [_message('recent')],
            loading: false,
          )
        : initial;
  }

  void updateChannelMetadata() {
    state = state.copyWith(
      scope: ChannelScope(
        null,
        Channel(id: 'feed', name: 'Updated', type: 'broadcast'),
      ),
    );
  }
}

class _Repository extends ChatRepository {
  _Repository(GrchatConnection connection) : super(connection, _account);

  final loads = <Completer<List<Message>>>[];

  @override
  Future<List<Message>> historyChannel(
    String channelId, {
    int limit = 50,
    String? beforeId,
  }) {
    if (beforeId == null) return Future.value([_message(channelId)]);
    final load = Completer<List<Message>>();
    loads.add(load);
    return load.future;
  }
}

void main() {
  late ProviderContainer container;
  late _Repository repo;
  late _Home home;

  setUp(() {
    final connection = GrchatConnection();
    addTearDown(connection.dispose);
    repo = _Repository(connection);
    container = ProviderContainer(
      overrides: [
        chatRepositoryProvider.overrideWithValue(repo),
        homeStateProvider.overrideWith(_Home.new),
      ],
    );
    addTearDown(container.dispose);
    container.read(sessionProvider.notifier).set(_account);
    home = container.read(homeStateProvider.notifier) as _Home;
  });

  test(
    'updated permissions retain an in-flight older page for the same channel',
    () async {
      final loading = home.loadOlder();
      home.updateChannelMetadata();
      repo.loads.single.complete([_message('older')]);

      expect(await loading, 1);
      final data = container.read(homeStateProvider);
      expect(data.scope?.title, '# Updated');
      expect(data.messages.map((message) => message.id), ['older', 'recent']);
      expect(data.loadingOlder, isFalse);
    },
  );

  test(
    'an old pagination failure cannot unlock a later conversation load',
    () async {
      final oldLoad = home.loadOlder();
      await home.selectStandaloneChannel(
        Channel(id: 'different', name: 'Other', type: 'text'),
      );
      final newLoad = home.loadOlder();
      repo.loads.first.completeError(StateError('Previous request failed'));

      expect(await oldLoad, 0);
      expect(container.read(homeStateProvider).loadingOlder, isTrue);
      repo.loads.last.complete([_message('previous')]);
      expect(await newLoad, 1);
      expect(container.read(homeStateProvider).loadingOlder, isFalse);
    },
  );

  test('a completed old page cannot repopulate history after logout', () async {
    final loading = home.loadOlder();
    container.read(sessionProvider.notifier).set(null);
    expect(container.read(homeStateProvider).messages, isEmpty);
    repo.loads.single.complete([_message('older')]);

    expect(await loading, 0);
    expect(container.read(homeStateProvider).messages, isEmpty);
  });

  test('duplicate pages cannot insert duplicates or trap the cursor', () async {
    final first = home.loadOlder();
    expect(await home.loadOlder(), 0);
    repo.loads.single.complete([
      for (var i = 0; i < 48; i++) _message('id-$i'),
      _message('id-4'),
      _message('recent'),
    ]);
    expect(await first, 48);
    expect(container.read(homeStateProvider).hasMore, isTrue);
    final before = container.read(homeStateProvider).messages;
    final second = home.loadOlder();
    repo.loads.last.complete(List.filled(50, _message('id-4')));
    expect(await second, 0);
    final current = container.read(homeStateProvider);
    expect(current.messages, same(before));
    expect(current.hasMore, isFalse);
    expect(current.loadingOlder, isFalse);
  });
}
