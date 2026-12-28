import 'dart:async';
import 'dart:convert';
import 'dart:typed_data';

import 'package:crypto/crypto.dart';
import 'package:flutter_riverpod/flutter_riverpod.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:grchat_client/src/app/providers.dart';
import 'package:grchat_client/src/auth/auth_repository.dart';
import 'package:grchat_client/src/chat/file_api.dart';
import 'package:grchat_client/src/chat/social_moments.dart';
import 'package:grchat_client/src/transport/grchat_connection.dart';

typedef _Json = Map<String, dynamic>;
typedef _Answer = FutureOr<_Json> Function(String type, _Json args);

class _Peer extends GrchatConnection {
  _Peer(this.answer, {this.support = true});
  final _Answer answer;
  final bool support;
  final events = StreamController<_Json>.broadcast(sync: true);
  final statuses = StreamController<ConnStatus>.broadcast(sync: true);
  final calls = <(String, _Json)>[];
  int generation = 1;

  @override
  int get socketGeneration => generation;
  @override
  Stream<_Json> get pushes => events.stream;
  @override
  Stream<ConnStatus> get status => statuses.stream;

  @override
  Future<_Json> request(
    String type, {
    String? reqId,
    _Json fields = const {},
  }) async {
    if (type == 'ping') {
      return {'type': 'pong', if (support) 'social_moments_v': 1};
    }
    calls.add((type, fields));
    final result = await answer(type, fields);
    return {'type': '${type}_ok', ...result};
  }

  @override
  Future<void> dispose() async {
    await events.close();
    await statuses.close();
    await super.dispose();
  }
}

_Json _item({
  String id = 'moment',
  bool mine = false,
  String? audience,
  Uint8List? bytes,
  String? mime,
  int version = 1,
  int remaining = 3500000,
  String text = 'Hello',
}) => {
  'id': id,
  'version': version,
  'author_id': mine ? 'one' : 'author',
  'nick': 'Author',
  'kind': bytes == null ? 'status' : 'story',
  'text': text,
  'mine': mine,
  'audience': audience ?? (mine ? 'self' : 'friends'),
  'created_at': '2026-01-01T10:00:00Z',
  'expires_at': '2026-01-01T11:00:00Z',
  'expires_in_ms': remaining,
  'hours': 1,
  if (bytes != null) 'mime': mime ?? 'image/png',
  'size_bytes': bytes?.length ?? 0,
  if (bytes != null) 'sha256': sha256.convert(bytes).toString(),
};

ProviderContainer _open(_Peer peer) {
  final scope = ProviderContainer(
    overrides: [connectionProvider.overrideWithValue(peer)],
  );
  addTearDown(peer.dispose);
  addTearDown(scope.dispose);
  scope
      .read(sessionProvider.notifier)
      .set(Session(userId: 'one', nick: 'one', token: 'one-session'));
  return scope;
}

_Json _media(String type, _Json fields, _Json item, Uint8List bytes) {
  if (type == 'moment_page') {
    return {
      'items': [item],
    };
  }
  if (type == 'moment_get') return {'item': item};
  if (type == 'moment_read') {
    final index = fields['index'] as int;
    return {
      'index': index,
      'data': base64Encode(
        bytes.sublist(
          index * 24576,
          ((index + 1) * 24576).clamp(0, bytes.length),
        ),
      ),
      'expires_in_ms': item['expires_in_ms'],
    };
  }
  fail(type);
}

void main() {
  final provider = socialMomentsRepositoryProvider;

  test('legacy server cannot receive drafts, text or media', () async {
    final peer = _Peer((_, _) => fail('legacy write'), support: false);
    final repo = _open(peer).read(provider);
    expect(await repo.supported(), isFalse);
    await expectLater(
      repo.publish(kind: MomentKind.status, text: 'private'),
      throwsA(isA<GrchatException>()),
    );
    expect(peer.calls, isEmpty);
  });

  test('self by default, explicit friend status, exact version, author-only deletion', () async {
    final peer = _Peer((type, args) {
      switch (type) {
        case 'moment_begin':
          expect(args['audience'], 'self');
          expect(args['hours'], 1);
          expect(args['size_bytes'], 0);
          return {'id': 'moment', 'part_bytes': 24576};
        case 'moment_publish':
          return {'item': _item(mine: true)};
        case 'moment_edit':
          expect(args['version'], 1);
          expect(args['audience'], 'friends');
          expect(args.containsKey('hours'), isFalse);
          return {
            'item': _item(
              mine: true,
              audience: 'friends',
              version: 2,
              text: 'Edited',
            ),
          };
        case 'moment_delete':
          expect(args['version'], 2);
          return {'id': 'moment'};
        case 'moment_page':
          return {
            'items': [_item()],
          };
        default:
          fail(type);
      }
    });
    final repo = _open(peer).read(provider);
    final mine = await repo.publish(
      kind: MomentKind.status,
      text: 'Hello',
      hours: 1,
    );
    final edited = await repo.edit(
      mine,
      text: 'Edited',
      audience: MomentAudience.friends,
    );
    expect(edited.text, 'Edited');
    expect(edited.expiresAt, mine.expiresAt);
    await repo.remove(edited);
    final other = await repo.statusFor('author');
    expect(peer.calls.last.$2['kind'], 'status');
    await expectLater(repo.remove(other!), throwsA(isA<GrchatException>()));
    expect(peer.calls.where((c) => c.$1 == 'moment_delete'), hasLength(1));
  });

  test('upload supports a single explicit gate rejection and does not replay a lost publish', () async {
    final input = Uint8List.fromList(List.generate(24590, (i) => i % 256))
      ..setRange(4, 8, 'ftyp'.codeUnits);
    var puts = 0, commits = 0, aborts = 0;
    final peer = _Peer((verb, args) {
      switch (verb) {
        case 'moment_begin':
          expect(args['sha256'], sha256.convert(input).toString());
          return {'id': 'draft', 'part_bytes': 24576};
        case 'moment_put':
          puts++;
          if (puts == 1) {
            return {
              'type': 'error',
              'code': 'RATE_LIMITED',
              'rate_scope': 'moment_parts',
              'retry_after_ms': 1,
            };
          }
          final index = args['index'] as int;
          final bytes = base64Decode(args['data'] as String);
          expect(index, puts - 2);
          expect(
            bytes,
            orderedEquals(index == 0 ? input.take(24576) : input.skip(24576)),
          );
          return {'received': index * 24576 + bytes.length};
        case 'moment_publish':
          commits++;
          throw TimeoutException('no receipt');
        case 'moment_abort':
          expect(args['id'], 'draft');
          aborts++;
          return {};
        default:
          fail(verb);
      }
    });
    final repo = _open(peer).read(provider);
    await expectLater(
      repo.publish(
        kind: MomentKind.story,
        media: input,
        mime: 'video/mp4',
        confirmVideoMetadata: (_) async => true,
      ),
      throwsA(isA<TimeoutException>()),
    );
    expect((puts, commits, aborts), (3, 1, 1));
    expect(input.last, 24589 % 256);
  });

  test(
    'cancellation and malformed receipts never publish incomplete media',
    () async {
      for (final cancel in [true, false]) {
        var cancelled = false;
        final peer = _Peer((verb, args) {
          if (verb == 'moment_begin') {
            return {'id': 'draft', 'part_bytes': 24576};
          }
          if (verb == 'moment_put') {
            cancelled = cancel;
            return {'received': 1};
          }
          if (verb == 'moment_abort') return {};
          fail(verb);
        });
        final repo = _open(peer).read(provider);
        await expectLater(
          repo.publish(
            kind: MomentKind.story,
            media: Uint8List(20)..setRange(4, 8, 'ftyp'.codeUnits),
            mime: 'video/mp4',
            confirmVideoMetadata: (_) async => true,
            cancelled: () => cancelled,
          ),
          cancel
              ? throwsA(isA<MediaTransferCancelled>())
              : throwsFormatException,
        );
        expect(peer.calls.map((c) => c.$1), [
          'moment_begin',
          'moment_put',
          'moment_abort',
        ]);
      }
    },
  );

  test('media held in RAM only, sensitive invalidation clears bytes and active playback', () async {
    final bytes = Uint8List.fromList(List.generate(30000, (i) => i % 255));
    final item = _item(bytes: bytes);
    final peer = _Peer((verb, args) => _media(verb, args, item, bytes));
    final repo = _open(peer).read(provider);
    final story = (await repo.page()).items.single;
    final lease = await repo.media(story);
    final buffer = lease.bytes;
    expect(buffer, orderedEquals(bytes));
    peer.events.add({'type': 'moments_changed', 'privacy': false});
    expect(lease.valid, isTrue);
    peer.events.add({'type': 'social_changed', 'privacy': true});
    await lease.revoked;
    expect(lease.valid, isFalse);
    expect(buffer.every((b) => b == 0), isTrue);
    expect(() => lease.bytes, throwsStateError);
    expect(peer.calls.map((c) => c.$1), [
      'moment_page',
      'moment_read',
      'moment_read',
      'moment_get',
    ]);
  });

  test(
    'privacy loss mid-read discards the page without exposing the next part',
    () async {
      final bytes = Uint8List(31000);
      final item = _item(bytes: bytes);
      late final _Peer peer;
      peer = _Peer((verb, args) {
        if (verb == 'moment_read') peer.events.add({'type': 'moments_changed'});
        return _media(verb, args, item, bytes);
      });
      final repo = _open(peer).read(provider);
      final story = (await repo.page()).items.single;
      await expectLater(repo.media(story), throwsStateError);
      expect(peer.calls.where((c) => c.$1 == 'moment_read'), hasLength(1));
    },
  );

  test('friendship removal while a part is pending discards an otherwise successful read', () async {
    final bytes = Uint8List.fromList(List.generate(60000, (i) => i % 255));
    final item = _item(bytes: bytes);
    final requested = Completer<void>();
    final release = Completer<void>();
    final peer = _Peer((verb, args) async {
      final result = _media(verb, args, item, bytes);
      if (verb == 'moment_read' && args['index'] == 1) {
        requested.complete();
        await release.future;
      }
      return result;
    });
    final repo = _open(peer).read(provider);
    final story = (await repo.page()).items.single;
    final done = expectLater(repo.media(story), throwsStateError);
    await requested.future.timeout(const Duration(seconds: 2));
    peer.events.add({'type': 'social_changed', 'privacy': false});
    release.complete();
    await done;
    expect(
      [
        for (final call in peer.calls)
          if (call.$1 == 'moment_read') call.$2['index'],
      ],
      [0, 1],
    );
  });

  test('changed digest, self audience of another actor and wrong expiry are rejected', () async {
    final bytes = Uint8List(5);
    final item = _item(bytes: bytes);
    final peer = _Peer(
      (verb, args) =>
          _media(verb, args, item, Uint8List.fromList([1, 2, 3, 4, 5])),
    );
    final repo = _open(peer).read(provider);
    final story = (await repo.page()).items.single;
    await expectLater(repo.media(story), throwsFormatException);
    item['audience'] = 'self';
    await expectLater(repo.page(), throwsFormatException);
    item['audience'] = 'friends';
    item['expires_in_ms'] = 3600001;
    await expectLater(repo.page(), throwsFormatException);
  });

  test('reactions and explicit reply carry only approved fields with no destination override', () async {
    final peer = _Peer((verb, args) {
      if (verb == 'moment_page') {
        return {
          'items': [_item(bytes: Uint8List(2))],
        };
      }
      if (verb == 'moment_react') return {};
      if (verb == 'moment_reply') {
        expect(
          args.keys,
          unorderedEquals(['id', 'version', 'text', 'session_token']),
        );
        expect(args['text'], 'Nice!');
        return {'dm_id': 'direct'};
      }
      fail(verb);
    });
    final repo = _open(peer).read(provider);
    final story = (await repo.page()).items.single;
    await repo.react(story, 'like');
    await repo.react(story, null);
    await expectLater(repo.react(story, 'unknown'), throwsArgumentError);
    expect(await repo.reply(story, 'Nice!'), 'direct');
    expect(peer.calls.where((c) => c.$1 == 'moment_reply'), hasLength(1));
  });

  test(
    'expiry timer removes stale cards and revokes an open view with its buffer',
    () async {
      final bytes = Uint8List.fromList([1, 2]);
      final item = _item(bytes: bytes, remaining: 300);
      final peer = _Peer((verb, args) => _media(verb, args, item, bytes));
      final scope = _open(peer);
      scope.listen(socialMomentsProvider, (_, _) {}, fireImmediately: true);
      await pumpEventQueue();
      final story = scope.read(socialMomentsProvider).items.single;
      final lease = await scope.read(provider).media(story);
      final data = lease.bytes;
      await lease.revoked.timeout(const Duration(seconds: 2));
      await pumpEventQueue();
      expect(data, [0, 0]);
      expect(scope.read(socialMomentsProvider).items, isEmpty);
      await expectLater(
        scope.read(provider).get(story),
        throwsA(isA<GrchatException>()),
      );
    },
  );

  test(
    'account replacement closes a lease and prevents stale profile lookup',
    () async {
      final bytes = Uint8List.fromList([3, 5]);
      final item = _item(bytes: bytes);
      final peer = _Peer((verb, args) => _media(verb, args, item, bytes));
      final scope = _open(peer);
      final repo = scope.read(provider);
      final story = (await repo.page()).items.single;
      final lease = await repo.media(story);
      final data = lease.bytes;
      scope
          .read(sessionProvider.notifier)
          .set(Session(userId: 'two', nick: 'two', token: 'two-session'));
      final next = scope.read(provider);
      await lease.revoked;
      expect(data, [0, 0]);
      await expectLater(next.get(story), throwsA(isA<GrchatException>()));
      await expectLater(repo.page(), throwsStateError);
    },
  );

  test(
    'bounded media, duration and audience validation before sending',
    () async {
      final peer = _Peer((_, _) => fail('invalid media sent'));
      final repo = _open(peer).read(provider);
      await expectLater(
        repo.publish(kind: MomentKind.story),
        throwsArgumentError,
      );
      await expectLater(
        repo.publish(kind: MomentKind.status, text: 'x', hours: 25),
        throwsArgumentError,
      );
      await expectLater(
        repo.publish(kind: MomentKind.status, text: 'x' * 281),
        throwsArgumentError,
      );
      await expectLater(
        repo.publish(
          kind: MomentKind.status,
          media: Uint8List(2),
          mime: 'video/mp4',
        ),
        throwsArgumentError,
      );
      await expectLater(
        repo.publish(
          kind: MomentKind.story,
          media: Uint8List(8 * 1024 * 1024 + 1),
          mime: 'video/mp4',
        ),
        throwsArgumentError,
      );
      expect(peer.calls, isEmpty);
    },
  );
}
