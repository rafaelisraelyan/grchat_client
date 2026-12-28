import 'dart:async';
import 'dart:convert';
import 'dart:math' show max, min;

typedef WireResponse = Map<String, dynamic>;
typedef WireSender = Future<WireResponse> Function(
  String type, {
  String? reqId,
  required Map<String, dynamic> fields,
});
typedef _ReadKey = (String, String);

/// One scheduler per socket. The server remains authoritative, especially for
/// account limits shared with other sessions. Reset before retiring a socket.
class RequestBudget {
  RequestBudget({int Function()? nowMs})
    : _now = nowMs ?? (() => _clock.elapsedMilliseconds);

  static final _clock = Stopwatch()..start();
  final int Function() _now;
  final _connection = _Credits(500); // 20 per 10 s
  final _messages = _Credits(1250); // 8 per 10 s
  final _waiting = <_Request>[];
  final _running = <_Request>{};
  final _ids = <String>{};
  final _reads = <_ReadKey, _Request>{};
  Timer? _timer;
  int _blockedUntil = 0;

  bool hasExplicitId(String id) => _ids.contains(id);

  // Only side-effect-free reads can share an in-flight reply or retry a
  // definite rate rejection. In particular, missed_calls consumes records.
  static const _metadata = {
    'list_my_communities',
    'list_my_channels',
    'dm_list',
    'notification_list',
    'community_members',
    'voice_members',
    'read_state',
    'post_state',
    'message_pins',
    'community_channel_acl',
    'community_voice_acl',
    'community_roles',
    'community_layout',
  };
  static const _readsOnly = {
    ..._metadata,
    'ping',
    'history',
    'message_context',
    'post_comments',
    'post_get',
    'post_search',
    'content_search',
    'social_notifications',
    'social_publications',
    'moment_page',
    'moment_get',
    'account_get',
    'avatar_get',
    'community_avatar',
  };
  static const _separate = {
    'file_chunk',
    'file_read',
    'moment_read',
    'moment_put',
    'secure_blob_get',
    'secure_blob_put',
    'secure_status',
    'secure_page',
    'secure_group_page',
  };
  static const _signaling = {
    'call_offer',
    'call_answer',
    'call_resume',
    'call_renegotiate',
    'call_hangup',
    'ice',
    'turn_credentials',
    'livekit_token',
    'voice_token',
    'voice_join',
    'voice_leave',
  };

  Future<WireResponse> request(
    String type, {
    String? reqId,
    Map<String, dynamic> fields = const {},
    required WireSender send,
  }) {
    if (fields.containsKey('type') ||
        fields.containsKey('req_id') ||
        fields.containsKey('v')) {
      return Future.error(ArgumentError('Reserved envelope field'));
    }
    if (reqId != null && _ids.contains(reqId)) {
      return Future.error(StateError('request already pending: $reqId'));
    }
    final separate = _separate.contains(type);
    final safe = _readsOnly.contains(type);
    final priority = _signaling.contains(type)
        ? 0
        : _metadata.contains(type)
        ? 2
        : 1;
    // Include all arguments, including session and pagination. Never log keys,
    // cache completed reads or merge requests with caller-chosen identities.
    final key = safe && reqId == null ? (type, jsonEncode(fields)) : null;
    final shared = _reads[key];
    if (shared != null) return shared.result.future;
    if (separate
        ? _running.length >= 96
        : _waiting.length >= (priority == 0 ? 32 : 28)) {
      return Future.value(_busy(reqId));
    }
    if (!safe && !separate) invalidateReads();
    final call = _Request(
      type,
      reqId,
      fields,
      send,
      key,
      priority,
      _now() + (type == 'typing' ? 500 : 10000),
    );
    if (key != null) _reads[key] = call;
    if (reqId != null) _ids.add(reqId);
    if (separate) {
      // Bulk transfers have their own protocol windows and server buckets.
      _start(call);
    } else {
      _waiting.add(call);
      _drain();
    }
    return call.result.future;
  }

  static WireResponse _busy(String? reqId) => {
    'type': 'error',
    'code': 'RATE_LIMITED',
    'rate_scope': 'client_queue',
    'retry_after_ms': 500,
    'req_id': ?reqId,
  };

  /// A push or mutation can make an earlier snapshot stale while still in
  /// flight. A caller requesting a refresh after it needs a new response.
  void invalidateReads() => _reads.clear();

  void reset() {
    _timer?.cancel();
    _timer = null;
    for (final call in _waiting.followedBy(_running)) {
      call.result.completeError(StateError('connection closed'));
    }
    _waiting.clear();
    _running.clear();
    _reads.clear();
    _ids.clear();
    _connection.reset();
    _messages.reset();
    _blockedUntil = 0;
  }

  void _drain() {
    _timer?.cancel();
    _timer = null;
    final now = _now();
    _waiting.removeWhere((call) {
      if (call.expires > now) return false;
      _release(call);
      call.result.complete(_busy(call.reqId));
      return true;
    });
    while (_waiting.isNotEmpty) {
      // FIFO within a lane. Reserve one credit for signaling and another
      // two for user actions when a background refresh fans out.
      var first = _waiting.first;
      var wake = first.expires;
      for (final call in _waiting) {
        if (call.priority < first.priority) first = call;
        wake = min(wake, call.expires);
      }
      if (_running.length < 64) {
        // An exhausted message quota must not freeze unrelated reads. Keep
        // writes FIFO and wake when the blocked batch becomes affordable.
        final messageWait = _messages.waitMs(now, first.cost);
        if (messageWait > 0) {
          wake = min(wake, now + messageWait);
          _Request? read;
          for (final candidate in _waiting) {
            if (_readsOnly.contains(candidate.type) &&
                (read == null || candidate.priority < read.priority)) {
              read = candidate;
            }
          }
          if (read != null) first = read;
        }
        final reserve = switch (first.priority) {
          0 => 0,
          1 => 1,
          _ => 3,
        };
        final delay = max(
          _blockedUntil - now,
          max(
            _connection.waitMs(now, 1 + reserve),
            _messages.waitMs(now, first.cost),
          ),
        );
        if (delay == 0) {
          _waiting.remove(first);
          _connection.consume(1);
          _messages.consume(first.cost);
          _start(first);
          continue;
        }
        wake = min(wake, now + delay);
      }
      _timer = Timer(Duration(milliseconds: wake - now), _drain);
      break;
    }
  }

  void _start(_Request call) {
    _running.add(call);
    unawaited(_dispatch(call));
  }

  Future<void> _dispatch(_Request call) async {
    try {
      final reply = await call.send(
        call.type,
        reqId: call.reqId,
        fields: call.fields,
      );
      if (!_running.remove(call)) return; // retired generation
      if (reply['type'] == 'error' && reply['code'] == 'RATE_LIMITED') {
        final scope = reply['rate_scope'];
        final now = _now();
        final delay = reply['retry_after_ms'];
        if (scope == 'connection' ||
            (scope == null && _readsOnly.contains(call.type))) {
          final wait = delay is int && delay > 0 ? delay : 500;
          _blockedUntil = max(_blockedUntil, now + wait.clamp(1, 10000));
          // A legacy server has no scope or hint. Retry only an explicit
          // read rejection, once. Never replay a failed or ambiguous write.
          if (_readsOnly.contains(call.type) &&
              !call.retried &&
              wait < call.expires - now &&
              _waiting.length < 28) {
            call.retried = true;
            _waiting.add(call);
            _drain();
            return;
          }
        }
      }
      _release(call);
      call.result.complete(reply);
    } catch (error, stack) {
      if (!_running.remove(call)) return;
      _release(call);
      call.result.completeError(error, stack);
    }
    _drain();
  }

  void _release(_Request call) {
    if (call.key != null && identical(_reads[call.key], call)) {
      _reads.remove(call.key);
    }
    if (call.reqId != null) _ids.remove(call.reqId);
  }
}

class _Credits {
  _Credits(this.intervalMs);
  final int intervalMs;
  int _credit = 10000;
  int? _last;

  int waitMs(int now, int count) {
    _credit = min(10000, _credit + max(0, now - (_last ?? now)));
    _last = now;
    return max(0, count * intervalMs - _credit);
  }

  void consume(int count) => _credit -= count * intervalMs;

  void reset() {
    _credit = 10000;
    _last = null;
  }
}

class _Request {
  _Request(
    this.type,
    this.reqId,
    Map<String, dynamic> input,
    this.send,
    this.key,
    this.priority,
    this.expires,
  ) : fields = input.isEmpty ? const {} : _snapshot(input);

  final String type;
  final String? reqId;
  final Map<String, dynamic> fields;
  final WireSender send;
  final _ReadKey? key;
  final int priority;
  final int expires;
  final result = Completer<WireResponse>();
  bool retried = false;

  int get cost => switch (type) {
    'message_send' || 'post_comment_send' || 'moment_reply' => 1,
    'message_forward' =>
      ((fields['source_message_ids'] is List
                  ? (fields['source_message_ids'] as List).length
                  : 1) +
              (fields['comment'] == null ? 0 : 1))
          .clamp(1, 8),
    _ => 0,
  };

  static dynamic _snapshot(dynamic item) => switch (item) {
    Map map => <String, dynamic>{
      for (final entry in map.entries)
        entry.key as String: _snapshot(entry.value),
    },
    List list => list.map(_snapshot).toList(growable: false),
    _ => item,
  };
}
