import 'dart:async';
import 'dart:convert';

import 'package:flutter_test/flutter_test.dart';
import 'package:grchat_client/src/auth/auth_repository.dart';
import 'package:grchat_client/src/chat/file_api.dart';
import 'package:grchat_client/src/chat/models.dart';
import 'package:grchat_client/src/transport/grchat_connection.dart';
import 'package:shared_preferences/shared_preferences.dart';

class _Peer extends GrchatConnection {
  _Peer(this.cacheEndpoint, {this.loseAck = false, this.reject = false});
  @override
  final String cacheEndpoint;
  final bool loseAck, reject;
  final calls = <String>[];
  List<String>? committed;
  String? position;
  int counter = 0;

  @override
  Future<Map<String, dynamic>> request(
    String type, {
    String? reqId,
    Map<String, dynamic> fields = const {},
  }) async {
    calls.add(type);
    switch (type) {
      case 'file_offer':
        return {
          'type': 'file_offered',
          'file_id': '${++counter}'.padLeft(32, '0'),
        };
      case 'file_chunk':
        return {
          'type': 'file_chunk_ok',
          'received_bytes': base64Decode(fields['data']).length,
        };
      case 'file_commit_many':
        position = fields['caption_side'] as String?;
        committed = List<String>.of(fields['file_ids'] as List<String>);
        if (loseAck) throw TimeoutException('lost reply');
        if (reject) return {'type': 'error', 'code': 'NOT_MEMBER'};
        return {'type': 'message_sent', 'message_id': 'saved'};
      default:
        throw StateError('unexpected $type');
    }
  }
}

Future<void> _submit(
  _Peer peer, {
  String account = 'account-A',
  String target = 'room-A',
  String text = 'private-caption',
  bool silent = true,
  CaptionSide? side,
  bool reverse = false,
  int byte = 1,
}) {
  final files = <AttachmentSource>[
    for (final value in [1, 2])
      (
        name: 'private-file-$value.txt',
        length: 1,
        mime: 'text/plain',
        digest: null,
        open: () => Stream<List<int>>.value([value == 1 ? byte : value]),
      ),
  ];
  return FileApi(
    peer,
    Session(userId: account, nick: 'user', token: 'session-secret'),
  ).uploadFiles(
    channelId: target,
    text: text,
    silent: silent,
    captionSide: side,
    active: () => true,
    files: reverse ? files.reversed.toList() : files,
  );
}

void main() {
  setUp(() => SharedPreferences.setMockInitialValues({}));
  final pending = throwsA(
    isA<GrchatException>().having((e) => e.code, 'code', 'BATCH_PENDING'),
  );

  test('caption placement is part of the retry identity', () async {
    final peer = _Peer('endpoint', loseAck: true);
    await expectLater(_submit(peer, side: CaptionSide.above), pending);
    expect(peer.position, 'above');
    final changed = _Peer('endpoint');
    await _submit(changed, side: CaptionSide.below);
    expect(changed.position, 'below');
    expect(changed.calls.first, 'file_offer');
    final original = _Peer('endpoint');
    await _submit(original, side: CaptionSide.above);
    expect(original.calls, ['file_commit_many']);
    final legacy = _Peer('endpoint');
    await _submit(legacy);
    expect(legacy.position, isNull);
  });

  test('lost ACK and a later refusal preserve the original keys across client recreation', () async {
    final first = _Peer('chat.test:123', loseAck: true);
    addTearDown(first.dispose);
    await expectLater(_submit(first), pending);
    expect(first.calls, [
      'file_offer',
      'file_chunk',
      'file_offer',
      'file_chunk',
      'file_commit_many',
    ]);
    final prefs = await SharedPreferences.getInstance();
    final key = prefs.getKeys().single;
    final saved = prefs.getStringList(key)!;
    final stored = jsonEncode({key: saved});
    for (final value in [
      'private-file',
      'private-caption',
      'session-secret',
      'chat.test',
      'account-A',
      'room-A',
    ]) {
      expect(stored, isNot(contains(value)));
    }
    SharedPreferences.setMockInitialValues({key: saved});
    final denied = _Peer('chat.test:123', reject: true);
    addTearDown(denied.dispose);
    await expectLater(_submit(denied), pending);
    expect(denied.calls, ['file_commit_many']);
    expect(denied.committed, first.committed);
    final replacement = _Peer('chat.test:123');
    addTearDown(replacement.dispose);
    await _submit(replacement);
    expect(replacement.calls, ['file_commit_many']);
    expect(replacement.committed, first.committed);
    expect((await SharedPreferences.getInstance()).getKeys(), isEmpty);
  });

  test('endpoint, account, destination, order, bytes, caption and silence separate receipts', () async {
    final first = _Peer('chat.test:123', loseAck: true);
    addTearDown(first.dispose);
    await expectLater(_submit(first), pending);
    for (final change in [
      'endpoint',
      'account',
      'target',
      'order',
      'bytes',
      'caption',
      'silent',
    ]) {
      final peer = _Peer(
        change == 'endpoint' ? 'chat.test:124' : 'chat.test:123',
      );
      addTearDown(peer.dispose);
      await _submit(
        peer,
        account: change == 'account' ? 'account-B' : 'account-A',
        target: change == 'target' ? 'room-B' : 'room-A',
        text: change == 'caption' ? 'different' : 'private-caption',
        silent: change != 'silent',
        reverse: change == 'order',
        byte: change == 'bytes' ? 3 : 1,
      );
      expect(peer.calls.first, 'file_offer', reason: change);
      expect((await SharedPreferences.getInstance()).getKeys(), hasLength(1));
    }
    final original = _Peer('chat.test:123');
    addTearDown(original.dispose);
    await _submit(original);
    expect(original.calls, ['file_commit_many']);
  });
}
