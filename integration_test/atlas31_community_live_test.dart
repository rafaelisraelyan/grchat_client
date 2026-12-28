import 'dart:convert';
import 'dart:io';
import 'dart:math';

import 'package:flutter_test/flutter_test.dart';
import 'package:integration_test/integration_test.dart';

import 'package:grchat_client/src/auth/auth_repository.dart';
import 'package:grchat_client/src/chat/chat_repository.dart';
import 'package:grchat_client/src/chat/home_state.dart';
import 'package:grchat_client/src/transport/client_request_id.dart';

import 'media_fixture.dart';

const _fixtureRoot = String.fromEnvironment('GRCHAT_FEATURE_FIXTURE');

void main() {
  IntegrationTestWidgetsFlutterBinding.ensureInitialized();
  test('Atlas 3.1 TLS clients contest an address and re-read the initial community', () async {
    final settings = jsonDecode(
      await File('$_fixtureRoot/ready.json').readAsString(),
    ) as Map<String, dynamic>;
    final ports = settings['ports'] as Map<String, dynamic>;
    final suffix = Random.secure().nextInt(0xffffff).toRadixString(16);
    final first = await openMediaFixtureAccount(
      settings,
      ports['A'] as int,
      'atlas31_a_$suffix',
    );
    final second = await openMediaFixtureAccount(
      settings,
      ports['B'] as int,
      'atlas31_b_$suffix',
    );
    addTearDown(first.dispose);
    addTearDown(second.dispose);
    final creators = [
      first.read(chatRepositoryProvider),
      second.read(chatRepositoryProvider),
    ];
    final alias = 'atlas31_$suffix';
    for (final creator in creators) {
      expect(await creator.communitySetupSupported(), isTrue);
      expect((await creator.checkCommunityAddress(alias)).available, isTrue);
    }
    final requests = [newClientRequestId(), newClientRequestId()];
    Future<({String? id, String? error})> create(
      ChatRepository repo,
      String request,
      String address,
    ) async {
      try {
        return (
          id: await repo.createCommunitySetup(
            requestId: request,
            name: 'Студия Atlas',
            description: 'Тест закрытого сообщества',
            alias: address,
            isPrivate: true,
            categories: ['Студия'],
            rooms: [
              (name: 'Обсуждения', type: 'text', category: 0),
              (name: 'Запись', type: 'voice', category: 0),
            ],
          ),
          error: null,
        );
      } on GrchatException catch (error) {
        return (id: null, error: error.code);
      }
    }

    final responses = await Future.wait([
      create(creators.first, requests.first, alias),
      create(creators.last, requests.last, alias.toUpperCase()),
    ]);
    final winner = responses.indexWhere((item) => item.id != null);
    expect(winner, greaterThanOrEqualTo(0));
    expect(responses[1 - winner].error, 'ALIAS_TAKEN');
    final owner = creators[winner];
    final visitor = creators[1 - winner];
    final id = responses[winner].id!;
    expect((await owner.checkCommunityAddress(alias)).available, isFalse);
    expect((await create(owner, requests[winner], alias)).id, id);
    final loaded = (await owner.myCommunities()).singleWhere(
      (item) => item.id == id,
    );
    expect(loaded.canManage, isTrue);
    expect(loaded.isPrivate, isTrue);
    expect(loaded.description, 'Тест закрытого сообщества');
    expect(
      loaded.channels.map((channel) => channel.name),
      containsAll(['Обсуждения', 'Запись']),
    );
    expect(await visitor.myCommunities(), isEmpty);
  });
}
