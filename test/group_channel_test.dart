import 'dart:convert';
import 'dart:io';
import 'dart:math';
import 'dart:typed_data';

import 'package:flutter/foundation.dart' show ValueNotifier;
import 'package:flutter_secure_storage/flutter_secure_storage.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:grchat_client/src/call/room_options.dart';
import 'package:grchat_client/src/secure/device_directory_store.dart';
import 'package:grchat_client/src/secure/group_channel.dart';
import 'package:grchat_client/src/secure/secure_dm.dart';
import 'package:openmls/openmls.dart';

import 'synthetic_provider.dart';

void main() {
  TestWidgetsFlutterBinding.ensureInitialized();
  test(
    experimentalMlsBuild
        ? 'Research MLS verifies three leaves, epochs, replay, reopen and selective removal'
        : 'Standard keeps the MLS group route unavailable',
    () async {
      if (!Platform.isWindows) {
        await expectLater(
          DeviceDirectoryStore.open(
            serverId: 'test.invalid',
            accountId: 'alice',
          ),
          throwsUnsupportedError,
        );
        return;
      }
      FlutterSecureStorage.setMockInitialValues({});
      final home = await Directory.systemTemp.createTemp('gr321-group-');
      addTearDown(() => home.delete(recursive: true));
      final events = <Map<String, dynamic>>[];
      var lose = false;
      var offline = false;
      var exclude = false;
      SecureRequest relay(String user) => (type, fields) async {
        expect(jsonEncode(fields), isNot(contains('marker-private')));
        if (type == 'secure_group_page') {
          return {
            'type': type,
            'events': events.where((e) => e['seq'] > fields['after']).toList(),
            'has_more': false,
          };
        }
        expect(type, 'secure_group_send');
        if (offline) throw const HttpException('before publish');
        if (exclude) return {'type': 'error', 'code': 'EPOCH_CONFLICT'};
        final matching = events.where((e) => e['op_id'] == fields['op_id']);
        if (matching.isEmpty) {
          events.add({...fields, 'seq': events.length + 1, 'user_id': user});
        } else {
          expect(matching.single, {
            ...fields,
            'seq': events.length,
            'user_id': user,
          });
        }
        if (lose) throw const HttpException('synthetic disconnect');
        return {'type': type, 'seq': events.length};
      };

      Future<DeviceDirectoryStore> open(String user, String device) =>
          DeviceDirectoryStore.open(
            serverId: 'test.invalid',
            accountId: user,
            testDirectory: Directory('${home.path}/$device'),
          );
      final a = await open('alice', 'a');
      final b = await open('bob', 'b');
      final c = await open('alice', 'c');
      var alice = await a.makePrimary(await a.request());
      final bob = await b.makePrimary(await b.request());
      final d = await open('dana', 'd');
      final dana = await d.makePrimary(await d.request());
      var roster = GroupRoster([alice, bob, dana]);

      GroupChannel? stopAtThirdEpoch;
      final keys = <String, Uint8List>{};
      final engines = <MlsEngine>{};
      addTearDown(() async {
        for (final engine in engines) {
          await engine.close();
        }
        for (final key in keys.values) {
          key.fillRange(0, key.length, 0);
        }
      });
      Future<GroupChannel> peer(DeviceDirectoryStore store) async {
        final random = Random.secure();
        final engine = await MlsEngine.create(
          dbPath: '${home.path}/${store.localDeviceId}.db',
          encryptionKey: keys.putIfAbsent(
            store.localDeviceId,
            () => Uint8List.fromList(
              List.generate(32, (_) => random.nextInt(256)),
            ),
          ),
        );
        engines.add(engine);
        return GroupChannel(
          engine: engine,
          store: store,
          dmId: 'topic',
          owner: 'alice',
          approved: () {
            if (stopAtThirdEpoch?.epoch == 3) {
              throw StateError('interrupted after merge');
            }
            return roster;
          },
          request: relay(store.accountId),
        );
      }

      if (!experimentalMlsBuild) {
        await expectLater(peer(a), throwsUnsupportedError);
        expect(events, isEmpty);
        return;
      }
      var first = await peer(a);
      final fourth = await peer(d);
      Future<void> restartOwner() async {
        engines.remove(first.engine);
        await first.engine.close();
        first = await peer(a);
      }

      var second = await peer(b);
      final third = await peer(c);
      Future<void> latest(GroupChannel peer) async =>
          peer.receive((await peer.page()).single);
      offline = true;
      final packages = [await second.keyPackage(), await fourth.keyPackage()];
      final creating = first.change(expectedEpoch: 0, packages: packages);
      await expectLater(first.change(expectedEpoch: 0), throwsStateError);
      await expectLater(creating, throwsA(isA<HttpException>()));
      expect(events, isEmpty);
      final createdGroup = first.groupId;
      await restartOwner();
      offline = false;
      await first.restoreChange();
      expect(first.groupId, createdGroup);
      await first.retry();
      expect(first.pending, isTrue);
      await latest(first);
      final intro = (await second.page(invitation: first.groupId)).single;
      await second.join(
        intro,
        expectedGroup: first.groupId!,
        expectedFingerprint: await first.fingerprint(),
        expectedEpoch: 1,
      );
      await fourth.join(
        intro,
        expectedGroup: first.groupId!,
        expectedFingerprint: await first.fingerprint(),
        expectedEpoch: 1,
      );
      expect(await first.roomKey('call'), await second.roomKey('call'));
      final provider = SyntheticProvider()..attach();
      final authorized = ValueNotifier(true);
      addTearDown(authorized.dispose);
      Future<SecureRoomLease> lease(GroupChannel group) async {
        final lease = await SecureRoomLease.forGroup(
          group: group,
          callId: 'call',
          authorized: authorized,
        );
        addTearDown(lease.close);
        return lease;
      }

      final firstLease = await lease(first);
      expect(provider.installed, await second.roomKey('call'));
      authorized.value = false;
      expect(firstLease.closed, isTrue);
      await firstLease.done;
      await expectLater(lease(first), throwsStateError);
      authorized.value = true;
      final secondLease = await lease(second);
      await expectLater(second.change(expectedEpoch: 1), throwsFormatException);

      final original = roster;
      await c.importDirectory(
        alice.encoded,
        expectedHead: null,
        checkedFingerprint: alice.primary.fingerprint,
        checkedHead: alice.head,
      );
      final enrollment = await c.request();
      alice = await a.approve(
        enrollment.encoded,
        expectedHead: alice.head,
        checkedFingerprint: enrollment.fingerprint,
      );
      await c.importDirectory(
        alice.encoded,
        expectedHead: original.head('alice'),
        checkedFingerprint: alice.primary.fingerprint,
        checkedHead: alice.head,
      );
      roster = GroupRoster([alice, bob, dana]);
      await expectLater(
        first.sendText('marker-private'),
        throwsFormatException,
      );
      await expectLater(
        first.change(expectedEpoch: 1, packages: [Uint8List(20)]),
        throwsA(anything),
      );
      expect(events.length, 1);
      lose = true;
      final addDevice = [await third.keyPackage()];
      await expectLater(
        first.change(expectedEpoch: 1, packages: addDevice),
        throwsA(isA<HttpException>()),
      );
      lose = false;
      await restartOwner();
      await expectLater(
        first.restoreChange(previous: roster),
        throwsFormatException,
      );
      await first.restoreChange(previous: original);
      await first.retry();
      expect(events.length, 2);
      // The process stops after the native commit and before journal deletion.
      await first.engine.mergePendingCommit(
        groupIdBytes: base64Decode(first.groupId!),
      );
      await restartOwner();
      final echo = events.removeLast();
      await expectLater(
        first.restoreChange(previous: original),
        throwsFormatException,
      );
      for (final field in ['payload', 'welcome', 'op_id', 'user_id']) {
        events.add({...echo, field: 'wrong'});
        await expectLater(
          first.restoreChange(previous: original),
          throwsFormatException,
        );
        events.removeLast();
        await expectLater(first.roomKey('call'), throwsFormatException);
        await expectLater(
          first.sendText('marker-private'),
          throwsFormatException,
        );
        expect(first.groupId, isNull);
      }
      events.add(echo);
      await first.restoreChange(previous: original);
      expect(first.pending, isFalse);
      expect(first.cursor, echo['seq']);
      expect(first.epoch, 2);
      expect(await first.page(), isEmpty);
      await latest(second);
      await third.join(
        events.last,
        expectedGroup: first.groupId!,
        expectedFingerprint: await first.fingerprint(),
        expectedEpoch: 2,
      );
      expect(secondLease.closed, isTrue);
      await secondLease.done;
      final oldKey = await third.roomKey('call');
      final epochTwo = await lease(first);
      expect(provider.installed, oldKey);
      expect(oldKey, await first.roomKey('call'));
      expect(oldKey, await second.roomKey('call'));
      expect(await first.roomKey('other'), isNot(oldKey));

      lose = true;
      await expectLater(
        third.sendText('marker-private'),
        throwsA(isA<HttpException>()),
      );
      lose = false;
      await third.retry();
      expect(events.length, 3);
      await latest(third);
      final msg = events.last;
      await expectLater(
        second.receive({...msg, 'device_id': first.local.device}),
        throwsFormatException,
      );
      expect(await second.receive(msg), 'marker-private');
      await expectLater(second.receive(msg), throwsFormatException);
      expect(await first.receive(msg), 'marker-private');

      exclude = true;
      await expectLater(first.change(expectedEpoch: 2), throwsStateError);
      expect(first.pending, isFalse);
      expect(epochTwo.closed, isTrue);
      await epochTwo.done;
      await expectLater(first.roomKey('call'), throwsFormatException);
      exclude = false;
      await expectLater(first.change(expectedEpoch: 1), throwsFormatException);
      await fourth.receive(events[1]);
      expect(await fourth.receive(events[2]), 'marker-private');
      final before = roster;
      alice = await a.revoke(enrollment, expectedHead: alice.head);
      roster = GroupRoster([alice, bob, dana]);
      await expectLater(third.roomKey('call'), throwsFormatException);
      await expectLater(
        second.sendText('marker-private'),
        throwsFormatException,
      );
      await first.change(expectedEpoch: 2);
      stopAtThirdEpoch = first;
      await expectLater(latest(first), throwsStateError);
      expect(first.epoch, 3);
      stopAtThirdEpoch = null;
      await restartOwner();
      final removal = events.removeLast();
      events.add({...removal, 'seq': 99});
      await expectLater(
        first.restoreChange(previous: before),
        throwsFormatException,
      );
      expect(first.groupId, isNull);
      events.last = removal;
      await first.restoreChange(previous: before);
      expect(first.cursor, removal['seq']);
      await latest(second);
      final through = second.cursor;
      final fingerprint = await first.fingerprint();
      expect(await second.fingerprint(), fingerprint);
      engines.remove(second.engine);
      await second.engine.close();
      second = await peer(b);
      await expectLater(
        second.reopen(
          expectedGroup: first.groupId!,
          expectedEpoch: 2,
          expectedFingerprint: fingerprint,
          through: through,
        ),
        throwsFormatException,
      );
      await expectLater(
        second.reopen(
          expectedGroup: first.groupId!,
          expectedEpoch: 3,
          expectedFingerprint: '0' * 64,
          through: through,
        ),
        throwsFormatException,
      );
      await second.reopen(
        expectedGroup: first.groupId!,
        expectedEpoch: 3,
        expectedFingerprint: fingerprint,
        through: through,
      );
      final after = await first.roomKey('call');
      expect(after, isNot(oldKey));
      expect(after, await second.roomKey('call'));
      final renewed = await lease(second);
      expect(provider.installed, after);
      expect(provider.installed, isNot(oldKey));
      await renewed.close();
      expect(provider.created, 4);
      expect(provider.disposed, provider.created);
      await second.sendText('marker-private after removal');
      await latest(second);
      expect(await first.receive(events.last), 'marker-private after removal');
      await expectLater(
        third.engine.inspectMessage(
          groupIdBytes: base64Decode(first.groupId!),
          messageBytes: base64Decode(events.last['payload'] as String),
        ),
        throwsA(anything),
      );
      // A third account catches up after the latest membership change offline.
      await fourth.receive(events[3]);
      expect(await fourth.receive(events[4]), 'marker-private after removal');
      expect(await fourth.fingerprint(), await first.fingerprint());
      roster = before;
      await expectLater(
        second.sendText('marker-private stale'),
        throwsFormatException,
      );
      expect(events.length, 5);
      expect(first.epoch, 3);
      expect(second.epoch, 3);
      expect(third.epoch, 2);
      expect(first.cursor, 5);
      expect(second.cursor, 5);
    },
  );
}
