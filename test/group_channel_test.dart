import 'dart:convert';
import 'dart:io';
import 'dart:math';
import 'dart:typed_data';

import 'package:flutter_secure_storage/flutter_secure_storage.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:grchat_client/src/secure/device_directory_store.dart';
import 'package:grchat_client/src/secure/group_channel.dart';
import 'package:grchat_client/src/secure/secure_dm.dart';
import 'package:openmls/openmls.dart';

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
      var roster = GroupRoster([alice, bob]);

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
          approved: () => roster,
          request: relay(store.accountId),
        );
      }

      if (!experimentalMlsBuild) {
        await expectLater(peer(a), throwsUnsupportedError);
        expect(events, isEmpty);
        return;
      }
      final first = await peer(a);
      var second = await peer(b);
      final third = await peer(c);
      Future<void> latest(GroupChannel peer) async =>
          peer.receive((await peer.page()).single);
      await first.change(
        expectedEpoch: 0,
        packages: [await second.keyPackage()],
      );
      expect(first.pending, isTrue);
      await latest(first);
      final intro = (await second.page(invitation: first.groupId)).single;
      await second.join(
        intro,
        expectedGroup: first.groupId!,
        expectedFingerprint: await first.fingerprint(),
        expectedEpoch: 1,
      );
      expect(await first.roomKey('call'), await second.roomKey('call'));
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
      roster = GroupRoster([alice, bob]);
      await expectLater(
        first.sendText('marker-private'),
        throwsFormatException,
      );
      await expectLater(
        first.change(expectedEpoch: 1, packages: [Uint8List(20)]),
        throwsA(anything),
      );
      expect(events.length, 1);
      await first.change(
        expectedEpoch: 1,
        packages: [await third.keyPackage()],
      );
      await latest(first);
      await latest(second);
      await third.join(
        events.last,
        expectedGroup: first.groupId!,
        expectedFingerprint: await first.fingerprint(),
        expectedEpoch: 2,
      );
      final oldKey = await third.roomKey('call');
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
      exclude = false;
      await expectLater(first.change(expectedEpoch: 1), throwsFormatException);
      final before = roster;
      alice = await a.revoke(enrollment, expectedHead: alice.head);
      roster = GroupRoster([alice, bob]);
      await expectLater(third.roomKey('call'), throwsFormatException);
      await expectLater(
        second.sendText('marker-private'),
        throwsFormatException,
      );
      await first.change(expectedEpoch: 2);
      await latest(first);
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
