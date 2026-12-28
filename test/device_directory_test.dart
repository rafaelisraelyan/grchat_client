import 'dart:convert';
import 'dart:io';

import 'package:cryptography/cryptography.dart';
import 'package:flutter/material.dart';
import 'package:flutter_secure_storage/flutter_secure_storage.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:grchat_client/src/app/theme.dart';
import 'package:grchat_client/src/secure/device_directory.dart';
import 'package:grchat_client/src/secure/device_directory_store.dart';
import 'package:grchat_client/src/secure/device_management.dart';

void main() {
  late Directory home;
  late DeviceDirectoryStore owner, phone, laptop;
  late DeviceDirectory initial;
  Future<DeviceDirectoryStore> open(String profile, {String server = 'test'}) =>
      DeviceDirectoryStore.open(
        serverId: server,
        accountId: 'alice',
        testDirectory: Directory('${home.path}/$profile'),
      );
  setUp(() async {
    FlutterSecureStorage.setMockInitialValues({});
    home = await Directory.systemTemp.createTemp('gr321-directory-');
    owner = await open('one');
    phone = await open('two');
    laptop = await open('three');
    initial = await owner.makePrimary(await owner.request());
  });
  tearDown(() async {
    await home.delete(recursive: true);
  });

  Future<DeviceDirectory> sync(
    DeviceDirectoryStore store,
    DeviceDirectory dir,
  ) async => store.importDirectory(
    dir.encoded,
    expectedHead: (await store.load())?.head,
    checkedFingerprint: dir.primary.fingerprint,
    checkedHead: dir.head,
  );

  Future<DeviceDirectory> add(
    DeviceDirectoryStore store,
    DeviceDirectory dir,
  ) async {
    await sync(store, dir);
    final req = await store.request();
    return owner.approve(
      req.encoded,
      expectedHead: dir.head,
      checkedFingerprint: req.fingerprint,
    );
  }

  test('Three real MLS identities, separate control keys, explicit approval, selective retirement', () async {
    final second = await add(phone, initial);
    final third = await add(laptop, second);
    await sync(phone, third);
    await sync(laptop, third);
    expect(third.active.length, 3);
    expect(
      third.trusts(
        accountId: 'alice',
        deviceId: phone.localDeviceId,
        signatureKey: phone.localMlsPublicKey,
      ),
      isTrue,
    );
    expect(
      third.trusts(
        accountId: 'bob',
        deviceId: phone.localDeviceId,
        signatureKey: phone.localMlsPublicKey,
      ),
      isFalse,
    );
    expect(
      third.trusts(
        accountId: 'alice',
        deviceId: phone.localDeviceId,
        signatureKey: laptop.localMlsPublicKey,
      ),
      isFalse,
    );
    expect(
      await phone.withLocalMlsSigner(
        third.head,
        (bytes) async => bytes.isNotEmpty,
      ),
      isTrue,
    );
    final revoked = await owner.revoke(
      third.active[phone.localDeviceId]!,
      expectedHead: third.head,
    );
    await sync(phone, revoked);
    await sync(laptop, revoked);
    final reloaded = await open('one');
    expect((await reloaded.load())!.head, revoked.head);
    expect(revoked.active.length, 2);
    expect(
      revoked.active.keys,
      containsAll([owner.localDeviceId, laptop.localDeviceId]),
    );
    expect(revoked.active.keys, isNot(contains(phone.localDeviceId)));
    await expectLater(
      phone.withLocalMlsSigner(revoked.head, (bytes) async => true),
      throwsStateError,
    );
    expect(
      await laptop.withLocalMlsSigner(revoked.head, (bytes) async => true),
      isTrue,
    );
    await expectLater(sync(phone, third), throwsFormatException);
    expect((await phone.load())!.head, revoked.head);
    await expectLater(
      owner.revoke(revoked.primary, expectedHead: revoked.head),
      throwsFormatException,
    );
    expect(revoked.encoded, isNot(contains('signer')));
  });

  test(
    'Reject stale approvals, tampering, foreign scope and directory fork',
    () async {
      await sync(phone, initial);
      await sync(laptop, initial);
      final req = await phone.request();
      final other = await laptop.request();
      await expectLater(
        owner.approve(
          req.encoded,
          expectedHead: initial.head,
          checkedFingerprint: 'A' * 64,
        ),
        throwsFormatException,
      );
      await expectLater(
        DeviceEnrollment.parse(
          req.encoded.replaceFirst(phone.localDeviceId, 'changed'),
        ),
        throwsFormatException,
      );
      final wrong = await Ed25519().newKeyPair();
      addTearDown(wrong.destroy);
      await expectLater(
        initial.approve(
          req,
          checkedFingerprint: req.fingerprint,
          signer: wrong,
        ),
        throwsFormatException,
      );
      final reopened = await open('one');
      final accepted = await owner.approve(
        req.encoded,
        expectedHead: initial.head,
        checkedFingerprint: req.fingerprint.toLowerCase(),
      );
      await expectLater(
        reopened.approve(
          other.encoded,
          expectedHead: initial.head,
          checkedFingerprint: other.fingerprint,
        ),
        throwsStateError,
      );
      await expectLater(
        reopened.approve(
          other.encoded,
          expectedHead: accepted.head,
          checkedFingerprint: other.fingerprint,
        ),
        throwsFormatException,
      );
      final foreign = await open('foreign', server: 'other');
      await expectLater(sync(foreign, accepted), throwsStateError);
      expect(await foreign.load(), isNull);
      final corrupt = jsonDecode(accepted.encoded) as List;
      corrupt[1] = (corrupt[1] as String).replaceFirst('"add"', '"remove"');
      await expectLater(
        initial.advance(jsonEncode(corrupt)),
        throwsFormatException,
      );
      await expectLater(
        DeviceDirectory.bootstrap(
          accepted.encoded,
          checkedFingerprint: initial.primary.fingerprint,
          checkedHead: initial.head,
        ),
        throwsFormatException,
      );
      await expectLater(
        DeviceDirectory.bootstrap(
          accepted.encoded,
          checkedFingerprint: req.fingerprint,
          checkedHead: accepted.head,
        ),
        throwsFormatException,
      );
      expect((await owner.load())!.revision, 1);
    },
  );

  test('Independent valid branches cannot overwrite a checked head', () async {
    final ed = Ed25519();
    final key = await ed.newKeyPair();
    addTearDown(key.destroy);
    Future<DeviceEnrollment> issue(
      String device,
      int n,
      SimpleKeyPair pair,
      DeviceDirectory? current,
    ) => DeviceEnrollment.create(
      serverId: 'loop',
      accountId: 'user',
      deviceId: device,
      signatureKey: List.filled(32, n),
      control: pair,
      current: current,
    );
    final root = await issue('root', 1, key, null);
    final dir = DeviceDirectory.establish(
      root,
      checkedFingerprint: root.fingerprint,
    );
    Future<DeviceDirectory> branch(String id, int n) async {
      final child = await ed.newKeyPair();
      addTearDown(child.destroy);
      final req = await issue(id, n, child, dir);
      return dir.approve(req, checkedFingerprint: req.fingerprint, signer: key);
    }

    final a = await branch('a', 2);
    final b = await branch('b', 3);
    await expectLater(a.advance(b.encoded), throwsFormatException);
    await expectLater(a.advance(dir.encoded), throwsFormatException);
    expect((await a.advance(a.encoded)).head, a.head);
    expect((await dir.advance(a.encoded)).head, a.head);
  });

  test(
    'Revoked IDs remain retired and callbacks invalidate on a revision change',
    () async {
      final second = await add(phone, initial);
      await sync(phone, second);
      final entry = second.active[phone.localDeviceId]!;
      late List<int> captured;
      await expectLater(
        phone.withLocalMlsSigner(second.head, (bytes) async {
          captured = bytes;
          final revoked = await owner.revoke(entry, expectedHead: second.head);
          await sync(phone, revoked);
          return 'invalidated';
        }),
        throwsStateError,
      );
      expect(captured.every((n) => n == 0), isTrue);
      final restored = await (await open('two')).load();
      expect(restored!.retired(phone.localDeviceId), isTrue);
      await expectLater(phone.request(), throwsStateError);
    },
  );

  test(
    'Secondary approval is denied and the journal remains unchanged',
    () async {
      final second = await add(phone, initial);
      await sync(phone, second);
      await sync(laptop, second);
      final candidate = await laptop.request();
      await expectLater(
        phone.approve(
          candidate.encoded,
          expectedHead: second.head,
          checkedFingerprint: candidate.fingerprint,
        ),
        throwsFormatException,
      );
      expect((await phone.load())!.head, second.head);
      final modified = candidate.encoded.replaceFirst(
        candidate.mlsKey,
        phone.localMlsPublicKey.toString(),
      );
      await expectLater(
        DeviceEnrollment.parse(modified),
        throwsFormatException,
      );
    },
  );
  test(
    'Local device ID cannot be rebound to another MLS or control key',
    () async {
      await sync(phone, initial);
      final checked = await phone.request();
      final replacement = await Ed25519().newKeyPair();
      addTearDown(replacement.destroy);
      final other = await DeviceEnrollment.create(
        serverId: initial.serverId,
        accountId: initial.accountId,
        deviceId: phone.localDeviceId,
        signatureKey: phone.localMlsPublicKey,
        control: replacement,
        current: initial,
      );
      expect(other.fingerprint, isNot(checked.fingerprint));
      final changed = await owner.approve(
        other.encoded,
        expectedHead: initial.head,
        checkedFingerprint: other.fingerprint,
      );
      await expectLater(sync(phone, changed), throwsStateError);
      expect((await phone.load())!.head, initial.head);
      await expectLater(
        phone.withLocalMlsSigner(changed.head, (_) async => true),
        throwsStateError,
      );
    },
  );

  test(
    'Never approve a device when its future removal would exceed the journal',
    () async {
      final key = await Ed25519().newKeyPair();
      addTearDown(key.destroy);
      final root = await DeviceEnrollment.create(
        serverId: 'test',
        accountId: 'alice',
        deviceId: 'root',
        signatureKey: List.filled(32, 1),
        control: key,
      );
      var dir = DeviceDirectory.establish(
        root,
        checkedFingerprint: root.fingerprint,
      );
      Future<DeviceDirectory> approve(int i) async {
        final control = await Ed25519().newKeyPair();
        try {
          final request = await DeviceEnrollment.create(
            serverId: 'test',
            accountId: 'alice',
            deviceId: 'device-$i',
            signatureKey: List.filled(32, i + 2),
            control: control,
            current: dir,
          );
          return await dir.approve(
            request,
            checkedFingerprint: request.fingerprint,
            signer: key,
          );
        } finally {
          control.destroy();
        }
      }

      for (var i = 0; i < 64; i++) {
        dir = await approve(i);
      }
      await expectLater(approve(64), throwsStateError);
      for (final entry in dir.active.values.skip(1)) {
        dir = await dir.revoke(entry, signer: key);
      }
      expect(dir.revision, 128);
      expect(dir.active.keys, ['root']);
    },
  );

  testWidgets('Narrow panel states limits clearly and never approves on open', (
    tester,
  ) async {
    tester.view.physicalSize = const Size(360, 660);
    tester.view.devicePixelRatio = 1;
    addTearDown(tester.view.resetPhysicalSize);
    addTearDown(tester.view.resetDevicePixelRatio);
    await tester.pumpWidget(
      MaterialApp(
        theme: grchatDark,
        home: MediaQuery(
          data: const MediaQueryData(textScaler: TextScaler.linear(1.5)),
          child: Scaffold(
            body: DeviceManagementDialog(
              open: () async => throw StateError('unavailable'),
            ),
          ),
        ),
      ),
    );
    await tester.pumpAndSettle();
    expect(find.textContaining('Доступ к личным архивам'), findsOneWidget);
    expect(find.textContaining('Не удалось проверить данные'), findsOneWidget);
    expect(find.text('Сверить и добавить'), findsNothing);
    expect(tester.takeException(), isNull);
  });
}
