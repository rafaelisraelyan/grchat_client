import 'dart:async';
import 'dart:convert';
import 'dart:io';

import 'package:crypto/crypto.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:shared_preferences/shared_preferences.dart';
import 'package:grchat_client/src/auth/auth_repository.dart';
import 'package:grchat_client/src/chat/chat_repository.dart';
import 'package:grchat_client/src/chat/file_api.dart';
import 'package:grchat_client/src/chat/pending_operations.dart';
import 'package:grchat_client/src/transport/grchat_connection.dart';

class _Peer extends GrchatConnection {
  @override
  String get cacheEndpoint => 'loopback.invalid:100';
  final calls = <String>[];
  String? requestId;
  String? quote;
  String? fileId;
  bool lose = false;
  bool supportQuote = true;
  String? error;

  @override
  Future<Map<String, dynamic>> request(
    String type, {
    String? reqId,
    Map<String, dynamic> fields = const {},
  }) async {
    calls.add(type);
    switch (type) {
      case 'ping':
        return {
          'type': 'pong',
          'message_reply_v': 1,
          if (supportQuote) 'message_quote_v': 1,
        };
      case 'file_offer':
        return {'type': 'file_offered', 'file_id': 'existing-file'};
      case 'file_chunk':
        return {'received_bytes': base64Decode(fields['data']).length};
      case 'file_commit':
        fileId = fields['file_id'];
        expect(fields['reliable'], true);
      case 'message_send':
      case 'message_forward':
        requestId = fields['request_id'];
        quote = fields['quote_text'];
      default:
        throw StateError('unexpected $type');
    }
    if (lose) throw TimeoutException('lost reply');
    if (error != null) return {'type': 'error', 'code': error};
    return {'type': 'message_sent', 'message_id': 'confirmed'};
  }
}

void main() {
  setUp(() => SharedPreferences.setMockInitialValues({}));
  final session = Session(
    userId: 'user-id',
    nick: 'name',
    token: 'session-secret',
  );
  test('A03 receipt tracks selected text without persisting it and reuses matching ID', () async {
    final peer = _Peer()..lose = true;
    final repo = ChatRepository(peer, session);
    Future<void> send(String id, String? quote) async {
      await repo.messageAction(
        'message_send',
        requestId: id,
        text: 'answer',
        origin: 'source',
        dmId: 'dm',
        quote: quote,
      );
    }

    await expectLater(
      send('first', 'selected part'),
      throwsA(isA<TimeoutException>()),
    );
    final prefs = await SharedPreferences.getInstance();
    for (final k in prefs.getKeys()) {
      expect('$k ${prefs.get(k)}', isNot(contains('selected part')));
    }
    peer.lose = false;
    peer.supportQuote = false;
    final beforeRetry = peer.calls.length;
    await expectLater(
      send('first', 'selected part'),
      throwsA(isA<GrchatException>()),
    );
    expect(peer.calls.skip(beforeRetry), ['ping']);
    peer.supportQuote = true;
    await send('different', 'different part');
    expect(peer.requestId, 'different');
    await send('plain', null);
    expect(peer.requestId, 'plain');
    await send('retry', 'selected part');
    expect(peer.requestId, 'first');
    expect(peer.quote, 'selected part');
  });

  test(
    'legacy negotiation cannot bypass a pending ordinary text receipt',
    () async {
      final peer = _Peer()..lose = true;
      final repo = ChatRepository(peer, session);
      Future<void> send(bool legacy) async {
        await repo.messageAction(
          'message_send',
          requestId: 'same',
          text: 'hello',
          dmId: 'dm',
          legacyPlainText: legacy,
        );
      }

      await expectLater(send(false), throwsA(isA<TimeoutException>()));
      peer.lose = false;
      await expectLater(send(true), throwsA(isA<GrchatException>()));
      expect(peer.calls.length, 1);
      await send(false);
      expect(peer.requestId, 'same');
      await send(true);
      expect(peer.requestId, isNull);
    },
  );
  for (final action in ['message_send', 'message_forward']) {
    test(
      '$action retains ID across a fresh repository and separates destinations',
      () async {
        Future<void> submit(_Peer p, String requestId, String dm) async {
          await ChatRepository(p, session).messageAction(
            action,
            requestId: requestId,
            dmId: dm,
            origin: 'source-id',
            text: action == 'message_send' ? 'private-reply' : null,
          );
        }

        final lost = _Peer()..lose = true;
        await expectLater(
          submit(lost, 'stable', 'one'),
          throwsA(isA<TimeoutException>()),
        );
        final prefs = await SharedPreferences.getInstance();
        for (final k in prefs.getKeys()) {
          final stored = '$k ${prefs.get(k)}';
          for (final value in [
            'source-id',
            'user-id',
            'private-reply',
            'session-secret',
          ]) {
            expect(stored, isNot(contains(value)));
          }
        }
        final fresh = _Peer();
        await submit(fresh, 'other', 'two');
        expect(fresh.requestId, 'other');
        await submit(fresh, 'new-id', 'one');
        expect(fresh.requestId, 'stable');
        await submit(fresh, 'another', 'one');
        expect(fresh.requestId, 'another');
      },
    );
  }
  test(
    'profile journal imports existing IDs and isolates reconnect recovery',
    () async {
      final directory = await Directory.systemTemp.createTemp(
        'grchat-pending-',
      );
      addTearDown(() => directory.delete(recursive: true));
      final oldDigest = sha256.convert(
        utf8.encode(
          jsonEncode([
            'loopback.invalid:100',
            'user-id',
            'message_send',
            null,
            'private-room',
            null,
            'private-first-message',
          ]),
        ),
      );
      final oldKey = 'grchat.pending.v2.$oldDigest';
      final oldReceipt = ['original', '2026-12-01T22:00:00.000Z'];
      SharedPreferences.setMockInitialValues({oldKey: oldReceipt});
      final store = PendingOperations.profile(() async => directory);
      final peer = _Peer()..lose = true;
      final repo = ChatRepository(peer, session, pending: store);
      expect(await repo.pendingMessages(dmId: 'private-room'), isEmpty);
      Future<void> send(String text, String id, {String? expected}) =>
          repo.messageAction(
            'message_send',
            requestId: id,
            dmId: 'private-room',
            text: text,
            expectedPendingId: expected,
          );
      await expectLater(
        send('private-first-message', 'replacement'),
        throwsA(isA<TimeoutException>()),
      );
      expect(peer.requestId, 'original');
      final pending = (await repo.pendingMessages(dmId: 'private-room')).single;
      expect(pending.id, 'original');
      expect(await repo.pendingMessages(dmId: 'other-room'), isEmpty);
      final outsider = ChatRepository(
        peer,
        Session(userId: 'other-account', nick: 'Other', token: 'other-private'),
        pending: store,
      );
      expect(await outsider.pendingMessages(dmId: 'private-room'), isEmpty);
      await expectLater(
        outsider.forgetPendingMessage(pending, dmId: 'private-room'),
        throwsA(
          isA<GrchatException>().having(
            (e) => e.code,
            'code',
            'OPERATION_MISSING',
          ),
        ),
      );
      final saved = await File(
        '${directory.path}/pending-operations/journal.json',
      ).readAsString();
      for (final literal in [
        'loopback.invalid',
        'private-room',
        'private-first-message',
        'user-id',
        'session-secret',
      ]) {
        expect(saved, isNot(contains(literal)));
      }
      peer.lose = false;
      await send('private-first-message', 'new', expected: pending.id);
      expect(peer.requestId, 'original');
      expect(await repo.pendingMessages(dmId: 'private-room'), isEmpty);
      await expectLater(
        send('private-first-message', 'never-send', expected: pending.id),
        throwsA(
          isA<GrchatException>().having(
            (e) => e.code,
            'code',
            'OPERATION_MISSING',
          ),
        ),
      );
      expect(peer.calls, ['message_send', 'message_send']);
      final prefs = await SharedPreferences.getInstance();
      expect(prefs.getStringList(oldKey), oldReceipt);
      await send('private-first-message', 'new-distinct-operation');
      expect(peer.requestId, 'new-distinct-operation');
    },
  );

  test('journal protects an in-flight receipt and retains revoked or expired retries', () async {
    final directory = await Directory.systemTemp.createTemp('grchat-pending-');
    addTearDown(() => directory.delete(recursive: true));
    final store = PendingOperations.profile(() async => directory);
    const scope = ('loopback.invalid:100', 'user-id', null, 'chat');
    final held = Completer<void>();
    final outcome = Completer<Map<String, dynamic>>();
    Future<Map<String, dynamic>> send(
      String? expected,
      Future<Map<String, dynamic>> Function(String) action,
    ) => store.run(
      scope: scope,
      action: 'message_send',
      origin: null,
      text: 'private text',
      proposed: 'stored-id',
      expected: expected,
      send: action,
    );
    Matcher code(String value) =>
        throwsA(isA<GrchatException>().having((e) => e.code, 'code', value));
    final first = send(null, (id) {
      expect(id, 'stored-id');
      held.complete();
      return outcome.future;
    });
    final failure = expectLater(first, throwsA(isA<TimeoutException>()));
    await held.future;
    final item = (await store.entries(scope)).single;
    await expectLater(store.forget(scope, item), code('OPERATION_PENDING'));
    await expectLater(
      send(item.id, (_) => throw StateError('must not send')),
      code('OPERATION_PENDING'),
    );
    outcome.completeError(
      TimeoutException('record committed, response unknown'),
    );
    await failure;
    for (final error in ['NO_PERMISSION', 'REQUEST_EXPIRED']) {
      expect(
        await send(item.id, (id) async {
          expect(id, item.id);
          return {'type': 'error', 'code': error};
        }),
        {'type': 'error', 'code': error},
      );
      expect((await store.entries(scope)).single.id, item.id);
    }
    await store.forget(scope, item);
    expect(await store.entries(scope), isEmpty);
    await expectLater(
      send(item.id, (_) => throw StateError('must not send')),
      code('OPERATION_MISSING'),
    );
  });

  test('single commit is confirmed after restart without another offer, with explicit lost and expired outcomes', () async {
    Future<void> send(_Peer peer, {bool reliable = true}) =>
        FileApi(peer, session, recovery: () => reliable).uploadFiles(
          dmId: 'dm',
          text: 'caption',
          active: () => true,
          files: [
            (
              name: 'file.txt',
              length: 3,
              mime: 'text/plain',
              digest: null,
              open: () => Stream.value([1, 2, 3]),
            ),
          ],
        );
    Matcher code(String c) =>
        throwsA(isA<GrchatException>().having((e) => e.code, 'code', c));
    await expectLater(send(_Peer()..lose = true), code('BATCH_PENDING'));
    final negotiating = _Peer();
    await expectLater(
      send(negotiating, reliable: false),
      code('BATCH_PENDING'),
    );
    expect(negotiating.calls, isEmpty);
    final again = _Peer();
    await send(again);
    expect(again.calls, ['file_commit']);
    expect(again.fileId, 'existing-file');
    await expectLater(send(_Peer()..lose = true), code('BATCH_PENDING'));
    await expectLater(
      send(_Peer()..error = 'UPLOAD_LOST'),
      code('UPLOAD_LOST'),
    );
    final second = _Peer()..lose = true;
    await expectLater(send(second), code('BATCH_PENDING'));
    expect(second.calls.first, 'file_offer');
    for (var i = 0; i < 2; i++) {
      final expired = _Peer()..error = 'UPLOAD_EXPIRED';
      await expectLater(send(expired), code('UPLOAD_EXPIRED'));
      expect(expired.calls, ['file_commit']);
    }
  });
}
