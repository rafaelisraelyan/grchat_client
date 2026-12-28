import 'dart:async';

import 'package:flutter_riverpod/flutter_riverpod.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:grchat_client/src/call/call_state.dart';
import 'package:grchat_client/src/call/call_tones.dart';
import 'package:grchat_client/src/secure/secure_call.dart';
import 'package:grchat_client/src/secure/secure_call_hub.dart';
import 'package:grchat_client/src/secure/secure_dm.dart';

import 'package:grchat_client/src/app/providers.dart';
import 'package:grchat_client/src/auth/auth_repository.dart';
import 'package:grchat_client/src/chat/home_state.dart';
import 'package:grchat_client/src/secure/secure_navigation.dart';
import 'package:grchat_client/src/transport/grchat_connection.dart';

import 'call_state_ringing_test.dart' show FakeTones;

class _Inbox extends GrchatConnection {
  int polls = 0;
  bool emptyFirst = false;
  @override
  Future<Map<String, dynamic>> request(
    String type, {
    String? reqId,
    Map<String, dynamic> fields = const {},
  }) async {
    if (type != 'secure_inbox') throw StateError('Unexpected $type');
    polls++;
    if (emptyFirst && polls == 1) return {'type': type, 'items': []};
    return {
      'type': type,
      'items': [
        {
          'dm_id': 'one',
          'own': true,
          'peer': true,
          'sealed': false,
          'last_seq': 1,
        },
        {
          'dm_id': 'two',
          'own': true,
          'peer': true,
          'sealed': true,
          'last_seq': 2,
        },
      ],
    };
  }
}

class _Dm extends Fake implements SecureDm {
  _Dm(this.dmId);
  @override
  final String dmId;
  @override
  String accountId = 'user';
  @override
  SecurePhase phase = SecurePhase.protected;
  @override
  int epoch = 5;
  @override
  String groupId = 'group';
  @override
  String deviceId = 'a';
  @override
  String peerDevice = 'b';
  @override
  String peerFingerprint = 'peer-key';
  @override
  String localFingerprint = 'local-key';
  @override
  int revision = 1;

  void Function()? onSync;
  int syncs = 0;
  bool revokeOnSync = false;
  @override
  Future<void> sync() async {
    syncs++;
    onSync?.call();
    if (revokeOnSync) phase = SecurePhase.revoked;
  }

  final events = StreamController<Map<String, dynamic>>.broadcast();
  @override
  Stream<Map<String, dynamic>> get callSignals => events.stream;
  int closes = 0;
  @override
  Future<void> close() async {
    closes++;
    await events.close();
  }

  void signal(String kind, {int? sent, int? at}) {
    final fp = List.filled(32, 'CA').join(':');
    events.add({
      'v': 1,
      'kind': kind,
      'id': 'ab1844ed-adbb-47de-919b-7ecb8e63c322',
      'sent': sent ?? DateTime.now().millisecondsSinceEpoch,
      'from': 'b',
      'to': 'a',
      'epoch': at ?? epoch,
      if (kind != 'end')
        'sdp':
            'v=0\r\nm=audio 9 UDP/TLS/RTP/SAVPF 111\r\na=fingerprint:sha-256 $fp\r\na=candidate:1 1 udp 1 127.0.0.1 5555 typ host\r\n',
    });
  }
}

Future<void> _drain() => Future<void>.delayed(Duration.zero);

void main() {
  late ProviderContainer container;
  late SecureCallHub hub;
  late Map<String, _Dm> opened;
  late void Function(_Dm) onFirstSync;

  Future<bool> Function(String)? probe;
  setUp(() {
    probe = null;
    container = ProviderContainer(
      overrides: [callTonesProvider.overrideWith((_) => FakeTones())],
    );
    opened = {};
    onFirstSync = (_) {};
    hub = SecureCallHub(
      calls: container.read(callStateProvider.notifier),
      destinations: () => {
        'one': 'First',
        'two': 'Second',
        'no-local': 'Third',
      },
      hasLocal: (id) async =>
          probe != null ? await probe!(id) : id != 'no-local',
      open: (id, attach) async {
        final dm = _Dm(id);
        expect(opened[id]?.closes ?? 1, 1);
        opened[id] = dm;
        attach(dm);
        onFirstSync(dm);
        return dm;
      },
    );
  });

  tearDown(() async {
    hub.dispose();
    await _drain();
    container.dispose();
  });

  testWidgets('A first offer does not wait for an idle 20-second poll', (
    tester,
  ) async {
    final connection = _Inbox()..emptyFirst = true;
    final work = ProviderContainer(
      overrides: [
        connectionProvider.overrideWithValue(connection),
        messageFeaturesProvider.overrideWith(
          (_) async => {'secure_dm_v', 'secure_inbox_v'},
        ),
      ],
    );
    work
        .read(sessionProvider.notifier)
        .set(Session(userId: 'user', nick: 'Me', token: 'fixture'));
    try {
      await work.read(messageFeaturesProvider.future);
      final listener = work.listen(secureInboxProvider, (_, _) {});
      await tester.pump();
      expect(connection.polls, experimentalMlsBuild ? 1 : 0);
      await tester.pump(const Duration(seconds: 4));
      await work.read(secureInboxProvider.future);
      expect(connection.polls, experimentalMlsBuild ? 2 : 0);
      listener.close();
    } finally {
      work.dispose();
      connection.dispose();
    }
  });

  test('Workspace inbox only wakes a registered pair in Research', () async {
    final connection = _Inbox();
    final work = ProviderContainer(
      overrides: [
        secureCallHubProvider.overrideWithValue(hub),
        connectionProvider.overrideWithValue(connection),
        messageFeaturesProvider.overrideWith(
          (_) async => {'secure_dm_v', 'secure_inbox_v'},
        ),
      ],
    );
    addTearDown(connection.dispose);
    addTearDown(work.dispose);
    work
        .read(sessionProvider.notifier)
        .set(Session(userId: 'user', nick: 'Me', token: 'fixture'));
    await work.read(messageFeaturesProvider.future);
    final owner = work.listen(secureCallHubProvider, (_, _) {});
    addTearDown(owner.close);
    onFirstSync = (dm) => dm.signal('offer');
    await work.read(secureInboxProvider.future);
    await _drain();
    expect(connection.polls, experimentalMlsBuild ? 1 : 0);
    expect(opened.keys, experimentalMlsBuild ? ['one'] : isEmpty);
    expect(
      container.read(callStateProvider)?.phase,
      experimentalMlsBuild ? CallPhase.ringing : null,
    );
    opened['one']?.signal('end');
    await _drain();
  });

  test(
    'A first-sync offer rings while a different DM owns the foreground',
    () async {
      final other = await hub.acquire('two', 'Second');
      onFirstSync = (dm) {
        dm.signal('offer');
        dm.signal('offer');
      };
      await hub.discover({'one': 1});
      final ring = container.read(callStateProvider);
      expect(ring?.phase, CallPhase.ringing);
      expect(ring?.outgoing, isFalse);
      expect(ring?.protection, CallProtection.establishing);
      expect(ring?.peerNick, 'First');
      expect(container.read(callStateProvider.notifier).localRenderer, isNull);
      hub.release(other);
      final owner = opened['one']!;
      final foreground = await hub.acquire('one', 'First');
      expect(identical(owner, foreground), isTrue);
      hub.release(foreground);
      expect(owner.closes, 0);
      owner.signal('end');
      await _drain();
      expect(container.read(callStateProvider), isNull);
      hub.dispose();
      await _drain();
      expect(owner.closes, 1);
    },
  );

  test(
    'Unknown, unavailable and stale inbox hints cannot grant access',
    () async {
      onFirstSync = (dm) {
        dm.signal('offer', sent: 0);
        dm.signal('offer', at: 4);
      };
      await hub.discover({'one': 1, 'two': 0, 'no-local': 1, 'unknown': 1});
      await _drain();
      expect(opened.keys, ['one']);
      final dm = opened['one']!;
      expect(dm.closes, 1);
      expect(container.read(callStateProvider), isNull);
      await hub.discover({'one': 1});
      expect(opened['one'], same(dm));
    },
  );

  test(
    'A ring is rejected if the device was revoked before acceptance',
    () async {
      onFirstSync = (dm) => dm.signal('offer');
      await hub.discover({'one': 1});
      expect(container.read(callStateProvider)?.phase, CallPhase.ringing);
      final dm = opened['one']!..revokeOnSync = true;
      await container.read(callStateProvider.notifier).acceptIncoming();
      await _drain();
      expect(dm.syncs, 1);
      expect(container.read(callStateProvider), isNull);
      expect(container.read(callStateProvider.notifier).localRenderer, isNull);
    },
  );

  test('The same device IDs cannot keep a call after a key change', () async {
    onFirstSync = (dm) => dm.signal('offer');
    await hub.discover({'one': 1});
    final dm = opened['one']!;
    final link = hub.binding(dm)!;
    expect(link.trusted, isTrue);
    dm.peerFingerprint = 'replaced';
    hub.revalidate(dm);
    expect(link.trusted, isFalse);
    await _drain();
    expect(container.read(callStateProvider), isNull);
  });

  test(
    'Concurrent readers share a vault and logout releases it once',
    () async {
      final a = hub.acquire('one', 'First');
      final b = hub.acquire('one', 'First');
      expect(await a, same(await b));
      hub.release(await a);
      expect(opened['one']!.closes, 0);
      hub.dispose();
      hub.release(await b);
      await _drain();
      expect(opened['one']!.closes, 1);
      await expectLater(hub.acquire('one', 'First'), throwsStateError);
    },
  );

  test('Pending and unverified devices never show an incoming call', () async {
    onFirstSync = (dm) {
      dm.phase = SecurePhase.verify;
      dm.signal('offer');
    };
    await hub.discover({'one': 1});
    expect(container.read(callStateProvider), isNull);
  });
  group('Overlapping directory hints', () {
    late Completer<void> gate;
    late Completer<void> probing;
    late List<String> probes;
    setUp(() {
      gate = Completer<void>();
      probing = Completer<void>();
      probes = [];
      probe = (id) async {
        probes.add(id);
        if (!probing.isCompleted) probing.complete();
        await gate.future;
        return true;
      };
    });

    test('A: a second snapshot rings without another inbox poll', () async {
      onFirstSync = (dm) {
        if (dm.dmId == 'two') dm.signal('offer');
      };
      final first = hub.discover({'one': 1});
      await probing.future;
      await hub.discover({'one': 1, 'two': 1});
      expect(opened, isEmpty);
      gate.complete();
      await first;
      expect(probes, ['one', 'two']);
      expect(opened['one']!.closes, 1);
      expect(container.read(callStateProvider)?.peerNick, 'Second');
      expect(container.read(callStateProvider)?.phase, CallPhase.ringing);
      opened['two']!.signal('end');
      await _drain();
    });

    test('B: newest pending revision survives an older snapshot', () async {
      // A foreground lease reaches revision 2 during the first probe.
      final dm = await hub.acquire('one', 'First') as _Dm;
      final first = hub.discover({'one': 1});
      await probing.future;
      await hub.discover({'one': 3});
      await hub.discover({'one': 2});
      dm.revision = 2;
      dm.onSync = () {
        dm.revision = 3;
        dm.signal('offer');
      };
      gate.complete();
      await first;
      expect(dm.syncs, 1);
      expect(container.read(callStateProvider)?.phase, CallPhase.ringing);
      dm.signal('end');
      await _drain();
      hub.release(dm);
    });

    test('C: logout cancels the suspended probe and queued work', () async {
      onFirstSync = (dm) => dm.signal('offer');
      final first = hub.discover({'one': 1});
      await probing.future;
      await hub.discover({'two': 1});
      hub.dispose();
      gate.complete();
      await first;
      await hub.discover({'one': 2});
      expect(probes, ['one']);
      expect(opened, isEmpty);
      expect(container.read(callStateProvider), isNull);
    });

    test('D: duplicate snapshots retain just one ringing lease', () async {
      var offers = 0;
      onFirstSync = (dm) {
        offers++;
        dm.signal('offer');
      };
      final first = hub.discover({'one': 1});
      await probing.future;
      for (var i = 0; i < 50; i++) {
        await hub.discover({'one': 1});
      }
      gate.complete();
      await first;
      await hub.discover({'one': 1});
      expect(probes, ['one']);
      expect(offers, 1);
      expect(container.read(callStateProvider)?.phase, CallPhase.ringing);
      final owner = opened['one']!;
      owner.signal('end');
      await _drain();
      hub.dispose();
      await _drain();
      expect(owner.closes, 1);
      expect(owner.events.hasListener, isFalse);
    });

    test('E: an unreachable hint retries only on a fresh scan', () async {
      final first = hub.discover({'one': 99});
      await probing.future;
      await hub.discover({'one': 99});
      await hub.discover({'one': 98});
      gate.complete();
      await first.timeout(const Duration(seconds: 3));
      await _drain();
      expect(probes, ['one']);
      final dm = opened['one']!;
      expect(dm.syncs, 1);
      expect(dm.closes, 1);
      await hub.discover({'one': 1});
      expect(probes, ['one']);
      await hub.discover({'one': 99});
      await _drain();
      expect(probes, ['one', 'one']);
      expect(opened['one']!.syncs, 1);
      expect(opened['one']!.closes, 1);
      expect(container.read(callStateProvider), isNull);
    });
  });
}
