import 'dart:async';

import 'package:flutter_riverpod/flutter_riverpod.dart';

import '../app/providers.dart';
import '../auth/auth_repository.dart';
import '../call/call_state.dart';
import '../chat/home_state.dart';
import 'secure_call.dart';
import 'secure_dm.dart';

typedef _Map = Map<String, dynamic>;
typedef OpenCallDm = Future<SecureDm> Function(
  String id,
  void Function(SecureDm) beforeSync,
);

/// This lifetime is the signed-in workspace. It does not depend on the
/// selected conversation. Never retain a WidgetRef or an old account token.
final secureCallHubProvider = Provider.autoDispose<SecureCallHub?>((ref) {
  if (!experimentalMlsBuild) return null;
  final session = ref.watch(sessionProvider);
  final connection = ref.watch(connectionProvider);
  final endpoint = connection.cacheEndpoint;
  if (session == null || endpoint == null) return null;
  final account = session.userId;
  int? checked;
  var enabled = false;

  Future<_Map> request(String target, String type, _Map fields) async {
    final generation = connection.socketGeneration;
    bool current() =>
        ref.mounted &&
        generation != 0 &&
        generation == connection.socketGeneration &&
        connection.cacheEndpoint == endpoint &&
        ref.read(connectionProvider) == connection &&
        ref.read(sessionProvider) == session;
    if (!current() || fields['dm_id'] != target) {
      throw StateError('Secure scope changed');
    }
    if (checked != generation) {
      final reply = await connection.request('ping');
      if (!current() || reply['type'] != 'pong') {
        throw StateError('Secure capability unavailable');
      }
      enabled = reply['secure_dm_v'] == 1;
      checked = generation;
    }
    if (!enabled) throw GrchatException('MLS_DISABLED');
    final result = await connection.request(
      type,
      fields: {...fields, 'dm_id': target, 'session_token': session.token},
    );
    if (!current()) throw StateError('Secure session changed');
    return result;
  }

  final hub = SecureCallHub(
    calls: ref.read(callStateProvider.notifier),
    open: (id, listen) => SecureDm.open(
      serverId: endpoint,
      accountId: account,
      dmId: id,
      exchangeEnabled: true,
      request: (type, fields) => request(id, type, fields),
      beforeSync: listen,
    ),
    hasLocal: (id) => SecureDm.hasLocalState(
      serverId: endpoint,
      accountId: account,
      dmId: id,
    ),
    destinations: () => {
      for (final thread in ref.read(homeStateProvider).dms)
        if (!thread.isGroup &&
            thread.members.length == 2 &&
            thread.members.any((m) => m.userId == account))
          thread.id: thread.title(account),
    },
  );
  ref.onDispose(hub.dispose);
  return hub;
});

/// Exactly one DM owns a vault lock and the MLS cursor. A foreground reader,
/// a forward and a background poll borrow the same instance. A ringing or
/// connected call keeps its lease even if every widget has gone away.
class SecureCallHub {
  SecureCallHub({
    required this.calls,
    required this.open,
    required this.hasLocal,
    required this.destinations,
  });

  final CallState calls;
  final OpenCallDm open;
  final Future<bool> Function(String) hasLocal;
  final Map<String, String> Function() destinations;
  final _sessions = <String, _Session>{};
  final _closing = <String, Future<void>>{};
  final _through = <String, int>{};
  bool _disposed = false;
  final _requested = <String, int>{};
  final _pending = <String>{};
  bool _scanning = false;

  Future<SecureDm> acquire(String id, String label) async {
    while (_closing.containsKey(id)) {
      await _closing[id];
    }
    if (_disposed) throw StateError('Expired account');
    final slot = _sessions.putIfAbsent(id, () {
      final entry = _Session(calls, label, () => _releaseIdle(id));
      entry.ready = open(id, entry.attach);
      return entry;
    });
    slot.readers++;
    try {
      final dm = await slot.ready;
      if (_disposed) throw StateError('Expired account');
      return dm;
    } catch (_) {
      slot.readers--;
      if (slot.readers == 0 && !_disposed) _close(id);
      rethrow;
    }
  }

  SecureCallBinding? binding(SecureDm dm) => _sessions[dm.dmId]?.binding(dm);

  void revalidate(SecureDm dm) => _sessions[dm.dmId]?.check();

  void release(SecureDm dm) {
    final slot = _sessions[dm.dmId];
    if (slot == null || !identical(dm, slot.dm) || slot.readers == 0) return;
    slot.readers--;
    _releaseIdle(dm.dmId);
  }

  void _releaseIdle(String id) {
    final slot = _sessions[id];
    if (slot == null || slot.readers != 0 || slot.inCall) return;
    _close(id);
  }

  void _close(String id) {
    final slot = _sessions.remove(id)!;
    _closing[id] = slot.close().whenComplete(() {
      _closing.remove(id);
    });
  }

  /// The directory is only a wake-up hint. Never register or trust a device,
  /// accept an offer, mark text as read or persist an SDP on this basis.
  Future<void> discover(Map<String, int> revisions) async {
    if (_disposed || revisions.isEmpty) return;
    // Keep attempted hints for this drain only. Unreachable cursors and
    // locked vaults may be retried on a later poll, never in a tight loop.
    for (final item in revisions.entries) {
      final id = item.key;
      if (item.value <= (_requested[id] ?? 0)) continue;
      _requested[id] = item.value;
      _pending.add(id);
    }
    if (_scanning) return;
    _scanning = true;
    try {
      while (!_disposed && _pending.isNotEmpty) {
        final available = destinations();
        _through.removeWhere((key, _) => !available.containsKey(key));
        // Take each ID once per batch. A newer hint during its own probe
        // puts the ID back at the tail. A queued ID uses the latest value.
        for (final id in _pending.toList()) {
          if (_disposed) break;
          _pending.remove(id);
          final target = _requested[id]!;
          final label = available[id];
          if (label == null || (_through[id] ?? 0) >= target) continue;
          try {
            if (!await hasLocal(id) || _disposed) continue;
            final dm = await acquire(id, label);
            try {
              if (_disposed) break;
              if (dm.revision < target) await dm.sync();
              if (_disposed) break;
              if (dm.phase == SecurePhase.protected) _through[id] = dm.revision;
              // Deliver the final broadcast before retiring an idle lease.
              await Future<void>.delayed(Duration.zero);
            } finally {
              release(dm);
            }
          } catch (_) {
            // A different process may own this vault. Retry the next snapshot.
          }
        }
      }
    } finally {
      _pending.clear();
      _requested.clear();
      _scanning = false;
    }
  }

  void dispose() {
    _disposed = true;
    for (final id in _sessions.keys.toList()) {
      _close(id);
    }
    _through.clear();
    _requested.clear();
    _pending.clear();
  }
}

class _Session {
  _Session(this.calls, this.label, this.retire);
  final CallState calls;
  final String label;
  final void Function() retire;
  late final Future<SecureDm> ready;
  int readers = 0;
  SecureDm? dm;
  StreamSubscription<_Map>? _events;
  SecureCallBinding? _link;
  Timer? _timer;
  bool _checking = false;
  bool _closed = false;
  final _seen = <(String, String)>{};
  bool get inCall => _link != null && calls.ownsSecure(_link!);

  void attach(SecureDm value) {
    if (_closed) throw StateError('Expired session');
    dm = value;
    _events = value.callSignals.listen(
      (data) {
        final link = binding(value);
        if (link == null) return;
        final signal = link.receive(data);
        if (signal == null || !_seen.add((signal.id, signal.kind))) return;
        if (_seen.length > 128) _seen.remove(_seen.first);
        unawaited(calls.receiveSecure(link, signal));
      },
      onDone: _fail,
      onError: (Object _) => _fail(),
    );
    _timer = Timer.periodic(const Duration(seconds: 3), (_) => _tick());
  }

  SecureCallBinding? binding(SecureDm value) {
    if (_closed || !identical(dm, value)) return null;
    check();
    if (value.phase != SecurePhase.protected) return null;
    return _link ??= SecureCallBinding(value, value.sendCall, label);
  }

  void check() {
    if (_link != null && !_link!.trusted) _fail();
  }

  void _fail() {
    final old = _link;
    if (old == null) return;
    old.closed = true;
    _link = null;
    scheduleMicrotask(() => unawaited(calls.leaveSecure(old, failed: true)));
  }

  Future<void> _tick() async {
    if (_closed || _checking) return;
    if (!inCall) {
      retire();
      return;
    }
    _checking = true;
    try {
      await dm!.sync().timeout(const Duration(seconds: 10));
      check();
    } catch (_) {
      _fail();
    } finally {
      _checking = false;
    }
  }

  Future<void> close() async {
    _closed = true;
    _timer?.cancel();
    _fail();
    await _events?.cancel();
    try {
      await (await ready).close();
    } catch (_) {
      // SecureDm.open releases its own lock on failure. Never log bridge data.
    }
  }
}
