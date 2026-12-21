import 'package:flutter_test/flutter_test.dart';
import 'package:grchat_client/src/auth/auth_repository.dart';
import 'package:grchat_client/src/chat/discovery_repository.dart';

import '../tool/redesign_demo_data.dart';

void main() {
  test(
    'Demo separates timeline, pending reads and versioned history',
    () async {
      final connection = DemoConnection();
      addTearDown(connection.dispose);
      final auth = AuthRepository(connection);
      final session = await auth.login(login: 'demo', password: 'atlas');
      final repo = DiscoveryRepository(connection, session);
      expect((await connection.request('ping'))['social_notifications_v'], 1);
      final timeline = await repo.feed(filter: 'timeline');
      expect(timeline.items.map((item) => item.kind).toSet(), {
        'post',
        'mention',
      });
      final first = await repo.notifications();
      expect(first.pendingCount, 3);
      expect(first.unreadCount, 3);
      expect(first.nextExpiryMs, isPositive);
      expect(first.items.every((item) => item.targetId == null), isTrue);
      final community = first.items.singleWhere(
        (item) => item.kind == 'community',
      );
      final changes = <String>[];
      final listener = connection.pushes.listen((event) {
        final type = event['type'] as String;
        if (type.startsWith('social_')) changes.add(type);
      });
      addTearDown(listener.cancel);
      await repo.read(community.id, stamp: community.created);
      await repo.read(community.id, stamp: community.created);
      await Future<void>.delayed(Duration.zero);
      expect(changes, ['social_changed']);
      final read = await repo.notifications();
      expect(read.pendingCount, 3);
      expect(read.unreadCount, 2);
      expect(await repo.decide(community.id, 'accept'), 'accepted');
      await expectLater(
        repo.read(community.id, stamp: community.created),
        throwsA(
          isA<GrchatException>().having((e) => e.code, 'code', 'CONFLICT'),
        ),
      );
      final history = await repo.notifications(history: true);
      final accepted = history.items.singleWhere(
        (item) => item.id == community.id,
      );
      expect(accepted.targetId, 'base');
      expect(accepted.status, 'accepted');
      expect(accepted.seen, isFalse);
      expect(history.pendingCount, 2);
      expect(history.unreadCount, 2);
      expect((await repo.notifications()).items, hasLength(2));
      expect(
        (await repo.feed(filter: 'timeline')).items
            .every((item) => !item.isSocialEdge),
        isTrue,
      );
    },
  );

  test('Demo declines and revokes are idempotent and do not emit duplicate signals', () async {
    final connection = DemoConnection();
    addTearDown(connection.dispose);
    final auth = AuthRepository(connection);
    final session = await auth.login(login: 'demo', password: 'atlas');
    final repo = DiscoveryRepository(connection, session);
    final incoming = (await repo.notifications()).items.singleWhere(
      (i) => i.kind == 'friend',
    );
    await repo.send('Саша', 'friend', null, 'outgoing');
    final outgoing = (await repo.notifications(history: true)).items
        .singleWhere((i) => i.outgoing);
    final changes = <String>[];
    final listener = connection.pushes.listen((event) {
      if (event['type'] == 'social_changed') changes.add('refresh');
    });
    addTearDown(listener.cancel);
    for (final _ in [0, 1]) {
      expect(await repo.decide(incoming.id, 'decline'), 'declined');
      expect(await repo.decide(outgoing.id, 'revoke'), 'revoked');
    }
    await Future<void>.delayed(Duration.zero);
    expect(changes, hasLength(2));
    final history = await repo.notifications(history: true);
    expect(
      history.items.map((item) => item.status),
      containsAll(['declined', 'revoked']),
    );
    expect(history.pendingCount, 2);
  });
}
