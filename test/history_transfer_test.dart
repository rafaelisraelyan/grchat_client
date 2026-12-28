import 'dart:convert';
import 'dart:io';

import 'package:flutter/material.dart';
import 'package:grchat_client/src/secure/history_transfer_dialog.dart';

import 'package:flutter_secure_storage/flutter_secure_storage.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:grchat_client/src/secure/device_directory_store.dart';
import 'package:grchat_client/src/secure/secure_dm.dart';
import 'package:grchat_client/src/secure/history_transfer.dart';

void main() {
  TestWidgetsFlutterBinding.ensureInitialized();
  testWidgets('No plain history or approval without a verified directory', (
    tester,
  ) async {
    await tester.pumpWidget(
      MaterialApp(
        home: Scaffold(
          body: Builder(
            builder: (context) => TextButton(
              onPressed: () => showDialog<void>(
                context: context,
                builder: (_) => HistoryTransferDialog(
                  open: () async => throw StateError('unpaired'),
                  history: () => const [
                    SecureText(mine: true, text: 'excluded'),
                  ],
                ),
              ),
              child: const Text('open'),
            ),
          ),
        ),
      ),
    );
    await tester.tap(find.text('open'));
    await tester.pumpAndSettle();
    expect(find.textContaining('два действующих устройства'), findsOneWidget);
    expect(find.byType(CheckboxListTile), findsNothing);
    expect(find.text('excluded'), findsNothing);
    await tester.tap(find.text('Закрыть'));
    await tester.pumpAndSettle();
    expect(find.byType(HistoryTransferDialog), findsNothing);
  });
  const marker = 'private text sample';
  const lines = [
    SecureText(mine: true, text: marker),
    SecureText(mine: false, text: 'deleted', deleted: true),
    SecureText(mine: true, text: 'attachment', media: {}),
    SecureText(
      mine: false,
      text: 'reply',
      quote: 'never copy',
      replyTo: 'outside',
    ),
  ];
  test('Transfer snapshot omits media, references and tombstones', () {
    final safe = HistoryTransfer.available(lines);
    expect(safe.map((e) => e.text), [marker, 'reply']);
    expect(safe.last.quote, isNull);
    expect(safe.last.replyTo, isNull);
    expect(
      HistoryTransfer.available(List.filled(21, lines.first)),
      hasLength(20),
    );
  });
  test('Only a checked, complete single-use offline transfer opens', () async {
    if (!Platform.isWindows) return;
    FlutterSecureStorage.setMockInitialValues({});
    final dir = await Directory.systemTemp.createTemp('history-tests-');
    addTearDown(() => dir.delete(recursive: true));
    Future<DeviceDirectoryStore> open(String name) => DeviceDirectoryStore.open(
      serverId: 'local',
      accountId: 'user',
      testDirectory: Directory('${dir.path}/$name'),
    );
    final a = await open('a');
    final b = await open('b');
    final old = await a.makePrimary(await a.request());
    await b.importDirectory(
      old.encoded,
      expectedHead: null,
      checkedHead: old.head,
      checkedFingerprint: old.primary.fingerprint,
    );
    final request = await b.request();
    final next = await a.approve(
      request.encoded,
      expectedHead: old.head,
      checkedFingerprint: request.fingerprint,
    );
    await b.importDirectory(
      next.encoded,
      expectedHead: old.head,
      checkedHead: next.head,
      checkedFingerprint: old.primary.fingerprint,
    );
    if (!experimentalMlsBuild) {
      await expectLater(
        HistoryTransfer.open(b, 'scope'),
        throwsFormatException,
      );
      return;
    }
    for (final scenario in ['ok', 'truncated', 'wrong', 'revoke']) {
      final sender = await HistoryTransfer.open(a, 'scope');
      final receiver = await HistoryTransfer.open(b, 'scope');
      try {
        final key = await receiver.invite();
        Future<HistoryExcerpt> send(bool ok, String checked) => sender.seal(
          invitation: key,
          checkedTarget: checked,
          messages: HistoryTransfer.available(lines),
          authorized: ok,
        );
        await expectLater(
          send(false, request.fingerprint),
          throwsFormatException,
        );
        await expectLater(send(true, '0' * 64), throwsFormatException);
        final data = await send(true, request.fingerprint);
        expect(data.wire, isNot(contains(marker)));
        expect(data.wire, isNot(contains(data.fingerprint)));
        if (scenario == 'revoke') {
          final revoked = await a.revoke(request, expectedHead: next.head);
          await b.importDirectory(
            revoked.encoded,
            expectedHead: next.head,
            checkedHead: revoked.head,
            checkedFingerprint: old.primary.fingerprint,
          );
        }
        final read = receiver.receive(
          scenario == 'truncated'
              ? jsonEncode((jsonDecode(data.wire) as List)..removeLast())
              : data.wire,
          checkedFingerprint: scenario == 'wrong' ? '0' * 64 : data.fingerprint,
        );
        if (scenario == 'ok') {
          final result = await read;
          expect(result.first.text, marker);
          expect(result.last.text, 'reply');
          expect(result.last.mine, isFalse);
        } else {
          await expectLater(read, throwsFormatException);
        }
        await expectLater(
          receiver.receive(data.wire, checkedFingerprint: data.fingerprint),
          throwsFormatException,
        );
      } finally {
        await sender.close();
        await receiver.close();
      }
    }
  });
}
