import 'dart:convert';
import 'dart:io';
import 'dart:typed_data';

import 'package:flutter_secure_storage/flutter_secure_storage.dart';
import 'package:flutter/foundation.dart' show listEquals;
import 'package:flutter_test/flutter_test.dart';
import 'package:grchat_client/src/auth/auth_repository.dart';
import 'package:grchat_client/src/secure/secure_dm.dart';

typedef _Map = Map<String, dynamic>;

/// Delivery only. The cryptography and separate on-disk databases are real.
/// The platform vault is replaced to avoid touching a Windows user profile.
class _Relay {
  final devices = <String, _Map>{};
  final events = <_Map>[];
  int calls = 0;
  bool loseAck = false;
  bool offlineSend = false;
  bool unsupported = false;
  bool disabled = false;
  bool leak = false;
  bool forged = false;

  SecureRequest forUser(String user) => (type, fields) async {
    calls++;
    if (disabled) throw GrchatException('MLS_DISABLED');
    if (unsupported) throw GrchatException('UNSUPPORTED_FORMAT');
    leak |=
        jsonEncode(fields).contains('marker-') ||
        fields.keys.any(
          {'db', 'signer', 'text', 'draft', 'history', 'pin'}.contains,
        );
    final response = <String, dynamic>{'type': type};
    switch (type) {
      case 'secure_status':
        return {
          ...response,
          'devices': devices.values.toList(),
          'retire_v': 1,
          'secure_media_v': 1,
          'last_seq': events.length,
          'sealed': devices.length == 1 && events.isNotEmpty,
          'epoch': events.lastOrNull?['epoch'] ?? 0,
          'group_id': events.lastOrNull?['group_id'],
        };
      case 'secure_register':
        devices[user] = {...fields, 'user_id': user};
      case 'secure_revoke':
        devices.remove(user);
        response['revoked'] = true;
      case 'secure_send':
        if (offlineSend) throw GrchatException('DISCONNECTED');
        final old = events
            .where((e) => e['op_id'] == fields['op_id'])
            .singleOrNull;
        if (old != null) {
          expect(old['payload'] == fields['payload'], isTrue);
          return {...response, 'seq': old['seq']};
        }
        events.add({...fields, 'user_id': user, 'seq': events.length + 1});
        if (loseAck) {
          loseAck = false;
          throw GrchatException('DISCONNECTED');
        }
        return {...response, 'seq': events.length};
      case 'secure_page':
        final after = fields['after'] as int;
        final page = events.skip(after).take(2).map((event) {
          final copy = {...event}
            ..remove('peer_device_id')
            ..remove('dm_id');
          if (forged && event['kind'] == 'app') {
            final broken = base64Decode(event['payload'] as String);
            broken.last ^= 1;
            copy['payload'] = base64Encode(broken);
          }
          return copy;
        }).toList();
        return {
          ...response,
          'events': page,
          'has_more': after + page.length < events.length,
        };
      default:
        throw StateError('Unexpected command');
    }
    return response;
  };
}

void main() {
  TestWidgetsFlutterBinding.ensureInitialized();
  late Directory home;
  late _Relay relay;
  final clients = <SecureDm>{};

  Future<SecureDm> open(String user, {bool exchangeEnabled = true}) async {
    final client = await SecureDm.open(
      serverId: 'test.invalid',
      dmId: 'fixture',
      accountId: user,
      request: relay.forUser(user),
      exchangeEnabled: exchangeEnabled,
      testDirectory: home,
    );
    clients.add(client);
    return client;
  }

  Future<void> close(SecureDm client) async {
    await client.close();
    clients.remove(client);
  }

  setUp(() async {
    FlutterSecureStorage.setMockInitialValues({});
    home = await Directory.systemTemp.createTemp('gr-mls-fixture-');
    relay = _Relay();
  });
  tearDown(() async {
    for (final client in clients.toList()) {
      await close(client);
    }
    await home.delete(recursive: true);
  });

  Future<(SecureDm, SecureDm)> pair() async {
    final a = await open('a');
    final b = await open('b');
    await a.register();
    await b.register();
    await a.sync();
    expect(a.phase, SecurePhase.verify);
    await a.verifyPeer(b.localFingerprint!);
    expect(a.phase, SecurePhase.protected);
    await b.verifyPeer(a.localFingerprint!);
    expect(b.phase, SecurePhase.protected);
    return (a, b);
  }

  test(
    'MLS edits, actions, selected replies and call signals stay private',
    () async {
      final (a, b) = await pair();
      await a.send(
        'marker-один два',
        media: {
          'files': ['marker-attachment'],
        },
      );
      await b.sync();
      final item = b.messages.single;
      expect(item.media?['files'], ['marker-attachment']);
      expect(item.senderDeviceId, a.deviceId);
      expect(b.unread, 1);
      await b.markRead(b.revision - 1);
      expect(b.unread, 1);
      await b.markRead(b.revision);
      expect(b.unread, 0);
      await expectLater(b.edit(item, 'forbidden'), throwsA(anything));
      await expectLater(b.delete(item), throwsA(anything));
      await expectLater(
        b.send('answer', reply: item, quote: 'absent'),
        throwsA(anything),
      );
      await b.send('marker-answer', reply: item, quote: 'два');
      await b.react(item, '❤');
      await b.setPinned(item, true);
      await a.sync();
      expect(a.messages.last.quote, 'два');
      expect(a.messages.first.peerReaction, '❤');
      expect(a.messages.first.pinned, isTrue);
      await a.edit(a.messages.first, 'marker-edit');
      await b.sync();
      expect(b.messages.first.edited, isTrue);
      expect(b.messages.first.text, 'marker-edit');
      final firstKey = await a.exportCallKey('call-a');
      expect(firstKey.length, 32);
      expect(listEquals(await b.exportCallKey('call-a'), firstKey), isTrue);
      expect(listEquals(await b.exportCallKey('call-b'), firstKey), isFalse);
      final event = b.callSignals.first.timeout(const Duration(seconds: 4));
      await a.sendCall({'test': 'marker-signal', 'body': 'x' * 20480});
      await b.sync();
      expect((await event)['test'], 'marker-signal');
      expect(b.messages.length, 2);
      relay.loseAck = true;
      await expectLater(
        a.delete(a.messages.first),
        throwsA(isA<GrchatException>()),
      );
      final count = relay.events.length;
      await close(a);
      final reopened = await open('a');
      expect(relay.events.length, count);
      expect(reopened.messages.first.deleted, isTrue);
      await b.sync();
      expect(b.messages.first.deleted, isTrue);
      expect(b.messages.first.pinned, isFalse);
      expect(b.messages.first.media, isNull);
      expect((await b.searchLocal('marker-edit')).matches, 0);
      expect(relay.leak, isFalse);
    },
    skip: !Platform.isWindows,
  );

  test('archived actions survive copy on write, restart and removal', () async {
    final (a, b) = await pair();
    for (var i = 0; i < 98; i++) {
      await a.send('marker-record-$i');
    }
    final early = (await a.searchLocal('marker-record-0')).items.single;
    await a.edit(early, 'marker-revised');
    await b.sync();
    expect((await b.searchLocal('marker-record-0')).matches, 0);
    await close(b);
    final resumed = await open('b');
    final fresh = (await resumed.searchLocal('marker-revised')).items.single;
    expect(fresh.edited, isTrue);
    await resumed.setPinned(fresh, true);
    await a.sync();
    final pinned = (await a.searchLocal('marker-revised')).items.single;
    expect(pinned.pinned, isTrue);
    await a.delete(pinned);
    await resumed.sync();
    expect((await resumed.searchLocal('marker-revised')).matches, 0);
    expect(resumed.available, 98);
    expect(resumed.unread, 97);
    expect(relay.leak, isFalse);
  }, skip: !Platform.isWindows);

  test(
    'explicit forwarding only reencrypts text for an established other pair',
    () async {
      final (a, b) = await pair();
      await b.send('marker-original');
      await a.sync();
      final second = _Relay();
      Future<SecureDm> destination(String user) async {
        final client = await SecureDm.open(
          serverId: 'test.invalid',
          dmId: 'second',
          accountId: user,
          request: second.forUser(user),
          exchangeEnabled: true,
          testDirectory: home,
        );
        clients.add(client);
        return client;
      }

      final sender = await destination('a');
      final receiver = await destination('c');
      await expectLater(
        a.forwardText(a.messages.single, sender),
        throwsA(anything),
      );
      await sender.register();
      await receiver.register();
      await sender.sync();
      await sender.verifyPeer(receiver.localFingerprint!);
      await receiver.verifyPeer(sender.localFingerprint!);
      await a.forwardText(a.messages.single, sender);
      await receiver.sync();
      expect(receiver.messages.single.text, 'marker-original');
      expect(receiver.messages.single.replyTo, isNull);
      expect(receiver.messages.single.id, isNot(a.messages.single.id));
      expect(
        second.events.last['payload'] == relay.events.last['payload'],
        isFalse,
      );
      expect(second.leak, isFalse);
    },
    skip: !Platform.isWindows,
  );

  test(
    'default build cannot request exchange or create an MLS identity',
    () async {
      final dm = await SecureDm.open(
        serverId: 'test.invalid',
        dmId: 'fixture',
        accountId: 'default-profile',
        request: relay.forUser('default-profile'),
        testDirectory: home,
      );
      clients.add(dm);
      expect(dm.phase, SecurePhase.disabled);
      await expectLater(
        dm.register(),
        throwsA(
          isA<GrchatException>().having((e) => e.code, 'code', 'MLS_DISABLED'),
        ),
      );
      expect(dm.deviceId, isNull);
      expect(relay.calls, 0);
      expect(dm.phase, SecurePhase.disabled);
    },
    skip: !Platform.isWindows || experimentalMlsBuild,
  );

  test(
    'server opt-out and user build keep the verified archive read-only',
    () async {
      final (a, b) = await pair();
      await a.send('marker-archived');
      await b.sync();
      relay.offlineSend = true;
      await expectLater(
        a.send('marker-pending'),
        throwsA(isA<GrchatException>()),
      );
      expect(a.pending, isTrue);
      relay.disabled = true;
      await a.sync();
      expect(a.phase, SecurePhase.localArchive);
      expect(a.canRevoke, isFalse);
      await close(a);

      final reader = await open('a', exchangeEnabled: false);
      final before = relay.calls;
      expect(reader.phase, SecurePhase.localArchive);
      expect(
        (await reader.searchLocal('ARCHIVED')).items.single.text,
        'marker-archived',
      );
      expect(reader.pending, isTrue);
      for (final operation in [
        () => reader.send('marker-stopped'),
        reader.revoke,
      ]) {
        await expectLater(operation(), throwsA(isA<GrchatException>()));
      }
      await reader.sync();
      expect(reader.phase, SecurePhase.localArchive);
      expect(relay.calls, before);
      expect(relay.events.length, 2);
      expect(relay.leak, isFalse);
    },
    skip: !Platform.isWindows,
  );

  test(
    'local pages persist beyond the previous horizon and fail closed',
    () async {
      final (a, b) = await pair();
      for (var i = 0; i < 67; i++) {
        await a.send('marker-$i');
      }
      await b.sync();
      await close(b);
      final reader = await open('b');
      expect(reader.available, 67);
      final before = relay.calls;
      expect(
        (await reader.searchLocal('MARKER-0')).items.single.text,
        'marker-0',
      );
      expect((await reader.searchLocal('', offset: 48)).items.length, 19);
      expect(relay.calls, before);
      Iterable<File> pages() => home
          .listSync(recursive: true)
          .whereType<File>()
          .where((f) => f.path.endsWith('.page'));
      expect(pages().length, 2);
      for (final f in pages()) {
        expect(
          utf8.decode(await f.readAsBytes(), allowMalformed: true),
          isNot(contains('marker-')),
        );
      }
      final outsider = await open('other');
      await expectLater(outsider.searchLocal('marker'), throwsFormatException);
      await reader.revoke();
      expect(pages().length, 1);
      final file = pages().single;
      final bytes = await file.readAsBytes();
      bytes.last ^= 1;
      await file.writeAsBytes(bytes);
      await expectLater(a.searchLocal('marker'), throwsA(anything));
      expect(relay.leak, isFalse);
    },
    skip: !Platform.isWindows,
  );

  test('MLS only, unsupported relay fails closed', () async {
    relay.unsupported = true;
    final a = await open('a');
    expect(a.phase, SecurePhase.unsupported);
    await expectLater(
      a.send('marker-unsupported'),
      throwsA(isA<GrchatException>()),
    );
    expect(relay.events.isEmpty, isTrue);
  }, skip: !Platform.isWindows);

  test(
    'independent pins, restart, exact retry, update, revoke and no plaintext',
    () async {
      final (a, b) = await pair();
      await a.send('marker-one');
      await b.sync();
      expect(b.messages.single.text == 'marker-one', isTrue);
      await close(b);
      final reopened = await open('b');
      expect(reopened.phase, SecurePhase.protected);
      expect(reopened.messages.single.text == 'marker-one', isTrue);
      relay.loseAck = true;
      await expectLater(
        reopened.send('marker-two', reply: reopened.messages.single),
        throwsA(isA<GrchatException>()),
      );
      expect(reopened.pending, isTrue);
      await reopened.sync();
      expect(reopened.pending, isFalse);
      await a.sync();
      expect(a.messages.length, 2);
      expect(a.messages.last.replyTo, a.messages.first.id);
      expect(relay.events.last.containsKey('reply'), isFalse);
      expect(a.messages.last.text == 'marker-two', isTrue);
      await a.rotate();
      await reopened.sync();
      expect(reopened.phase, SecurePhase.protected);
      expect(reopened.epoch, 2);
      await reopened.send('marker-epoch-two');
      await a.sync();
      expect(a.messages.last.text == 'marker-epoch-two', isTrue);
      await reopened.revoke();
      await a.sync();
      expect(a.phase, SecurePhase.archive);
      expect(a.messages.last.text, 'marker-epoch-two');
      await expectLater(a.send('marker-stopped'), throwsFormatException);
      expect(relay.devices.keys, ['a']);
      expect(relay.leak, isFalse);
    },
    skip: !Platform.isWindows,
  );

  for (final accepted in [false, true]) {
    test(
      'sealed delivery resolves pending ciphertext, accepted=$accepted',
      () async {
        final (a, b) = await pair();
        relay.loseAck = accepted;
        relay.offlineSend = !accepted;
        await expectLater(
          a.send('marker-awaiting'),
          throwsA(isA<GrchatException>()),
        );
        expect(a.pending, isTrue);
        await b.revoke();
        final size = relay.events.length;
        await close(a);
        final resumed = await open('a');
        expect(resumed.phase, SecurePhase.archive);
        expect(resumed.pending, isFalse);
        expect(resumed.unconfirmedAtClose, !accepted);
        expect(resumed.messages.length, accepted ? 1 : 0);
        expect(relay.events.length, size);
      },
      skip: !Platform.isWindows,
    );
  }

  test(
    'wrong fingerprint and substituted signing key block delivery',
    () async {
      final a = await open('a');
      final b = await open('b');
      await a.register();
      await b.register();
      await a.sync();
      await a.verifyPeer('0000');
      expect(a.phase, SecurePhase.verify);
      expect(relay.events.isEmpty, isTrue);
      await a.verifyPeer(b.localFingerprint!);
      expect(a.phase, SecurePhase.protected);
      relay.devices['b']!['public_key'] = base64Encode(Uint8List(32));
      await a.sync();
      expect(a.phase, SecurePhase.changed);
      await expectLater(
        a.send('marker-blocked'),
        throwsA(isA<FormatException>()),
      );
      expect(relay.events.length, 1);
      expect(relay.leak, isFalse);
    },
    skip: !Platform.isWindows,
  );

  test(
    'tampering does not advance receiver, valid ciphertext remains readable',
    () async {
      final (a, b) = await pair();
      await a.send('marker-original');
      relay.forged = true;
      await b.sync();
      expect(b.phase, SecurePhase.unreadable);
      expect(b.messages.isEmpty, isTrue);
      relay.forged = false;
      await b.sync();
      expect(b.phase, SecurePhase.protected);
      expect(b.messages.single.text == 'marker-original', isTrue);
      relay.events.add({...relay.events.last, 'seq': relay.events.length + 1});
      await b.sync();
      expect(b.phase, SecurePhase.unreadable);
      expect(relay.leak, isFalse);
    },
    skip: !Platform.isWindows,
  );
}
