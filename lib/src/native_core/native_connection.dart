import 'dart:async';
import 'dart:convert';
import 'dart:io';

import 'package:flutter/foundation.dart';
import 'package:flutter_rust_bridge/flutter_rust_bridge_for_generated.dart'
    show ExternalLibrary;

import '../transport/grchat_connection.dart';
import '../transport/request_budget.dart';
import '../transport/server_sign.dart';
import 'generated/api.dart';
import 'generated/frb_generated.dart';
import 'windows_library.dart';

/// Selected once before a connection exists. A failed operation is never
/// retried by switching implementations.
const nativeCoreEnabled = bool.fromEnvironment('GRCHAT_NATIVE_CORE');

GrchatConnection applicationConnection() =>
    nativeCoreEnabled ? NativeGrchatConnection() : GrchatConnection();

typedef _Reply = Map<String, dynamic>;
typedef _Opener = Future<Transport> Function(String host, int port, int limit);

_Reply _decode(String line) => jsonDecode(line) as _Reply;

Future<void>? _library;

Future<void> ensureCoreLibrary() => _library ??= _loadLibrary();

Future<void> _loadLibrary() async {
  if (!Platform.isWindows || kReleaseMode) {
    throw UnsupportedError('GRChat Core is not qualified for this build');
  }
  await WindowsLibrary.core.initialize(
    (path) => GrchatNative.init(externalLibrary: ExternalLibrary.open(path)),
  );
}

Future<Transport> _open(String host, int port, int limit) async {
  await ensureCoreLibrary();
  const caPath = String.fromEnvironment('GRCHAT_DEV_CA');
  Uint8List? ca;
  if (shouldTrustDevCa(isDebug: kDebugMode, caPath: caPath)) {
    if (host != '127.0.0.1' && host != '::1') {
      throw const HandshakeException('Debug CA requires loopback');
    }
    final file = File(caPath);
    if (await file.length() > 65536) {
      throw const HandshakeException('Debug CA exceeds fixture limit');
    }
    ca = await file.readAsBytes();
  }
  return openTransport(
    host: host,
    port: port,
    publicKey: serverSignPublicKeyHex,
    requireSigned: const bool.fromEnvironment('GRCHAT_REQUIRE_SIGNED'),
    fixtureCaPem: ca,
    maxQueued: limit,
  );
}

Object _failure(TransportFault fault) => switch (fault) {
  TransportFault.offline => NotConnectedException('no live connection'),
  TransportFault.timedOut => TimeoutException('server response deadline'),
  TransportFault.tls => const HandshakeException('TLS verification failed'),
  TransportFault.network => const SocketException('network unavailable'),
  _ => StateError('GRChat Core: $fault'),
};

/// The Rust handle owns all physical sockets and retry sleeps. This adapter
/// exposes the existing high-level API and shares its per-socket scheduler.
final class NativeGrchatConnection extends GrchatConnection {
  NativeGrchatConnection({super.maxQueuedEnvelopes}) : _opener = _open;

  @visibleForTesting
  NativeGrchatConnection.testing(this._opener, {super.maxQueuedEnvelopes});

  final _Opener _opener;
  final _requests = RequestBudget();
  final _pending = <int, Completer<_Reply>>{};
  final _messages = StreamController<(int, _Reply)>.broadcast();
  final _states = StreamController<(int, ConnStatus)>.broadcast();

  Transport? _client;
  Future<void>? _reader;
  Future<void> _transition = Future.value();
  Completer<void>? _first;
  (String, int)? _target;
  int _epoch = 0;
  int _wire = 0;
  int _generation = 0;

  @override
  bool get isOpen => _wire != 0 && _client?.liveGeneration() == _wire;

  @override
  int get socketGeneration => isOpen ? _generation : 0;

  /// File offers and commits remain coordinated by FileApi. Only an already
  /// authorized cursor may enter Rust, on the same socket as its offer.
  Future<NativeTransfer> openFileTransfer({
    required int generation,
    required String token,
    required String fileId,
    required int size,
    required Future<NativeTransfer> Function(
      Transport client,
      TransferScope scope,
    )
    start,
  }) async {
    final client = _client;
    if (client == null || generation == 0 || generation != socketGeneration) {
      throw TransportFault.offline;
    }
    if (size <= 0 || size > 0xffffffff) throw TransportFault.oversized;
    return start(
      client,
      TransferScope(
        generation: _wire,
        token: token,
        fileId: fileId,
        size: size,
      ),
    );
  }

  @override
  String? get cacheEndpoint {
    final target = _target;
    if (target == null) return null;
    return Uri(
      scheme: 'tls',
      host: target.$1.toLowerCase(),
      port: target.$2,
    ).authority;
  }

  @override
  Stream<Map<String, dynamic>> get pushes => _messages.stream
      .where((pair) => pair.$1 == socketGeneration)
      .map((pair) => pair.$2);

  @override
  Stream<ConnStatus> get status =>
      _states.stream.where((pair) => pair.$1 == _epoch).map((pair) => pair.$2);

  @override
  Future<void> connect(String host, int port) {
    if (port < 1 ||
        port > 65535 ||
        host.isEmpty ||
        maxQueuedEnvelopes < 1 ||
        maxQueuedEnvelopes > 512) {
      return Future.error(ArgumentError('Invalid transport configuration'));
    }
    final epoch = ++_epoch;
    _target = (host, port);
    final retired = _detach();
    final ready = _first = Completer<void>();
    _transition = _transition
        .then((_) async {
          await retired;
          if (_epoch != epoch) return;
          final client = await _opener(host, port, maxQueuedEnvelopes);
          if (_epoch != epoch) {
            await _close(client, null);
            return;
          }
          _client = client;
          _reader = _read(epoch, client);
        })
        .catchError((Object error) {
          if (_epoch != epoch) return;
          _states.add((epoch, ConnStatus.offline));
          _finishFirst(error is TransportFault ? _failure(error) : error);
        });
    return ready.future;
  }

  void _finishFirst([Object? error]) {
    final first = _first;
    _first = null;
    if (first == null) return;
    if (error == null) {
      first.complete();
    } else {
      first.completeError(error);
    }
  }

  @override
  Future<void> retryNow() async {
    final target = _target;
    if (target == null || isOpen) return;
    try {
      await connect(target.$1, target.$2);
    } catch (_) {
      // The retry button observes status. The new Rust supervisor owns retry.
    }
  }

  Future<void> _read(int epoch, Transport client) async {
    try {
      while (_epoch == epoch) {
        final batch = await client.nextBatch();
        if (batch.isEmpty) break;
        for (final event in batch) {
          if (_epoch != epoch) return;
          await _dispatch(epoch, event);
        }
      }
    } catch (error) {
      if (epoch == _epoch) {
        _finishFirst(
          error is TransportFault
              ? _failure(error)
              : StateError('Native event stream failed'),
        );
      }
    } finally {
      if (_epoch == epoch) {
        _client = null;
        _reader = null;
        _retireRequests();
        _finishFirst(StateError('Native event stream closed'));
        _states.add((epoch, ConnStatus.offline));
        await _close(client, null);
      }
    }
  }

  Future<void> _dispatch(int epoch, TransportEvent event) async {
    switch (event.kind) {
      case TransportKind.connecting:
        _states.add((epoch, ConnStatus.connecting));
      case TransportKind.connected:
        if (_client?.liveGeneration() != event.generation) return;
        _wire = event.generation;
        _generation++;
        _states.add((epoch, ConnStatus.connected));
        _finishFirst();
      case TransportKind.disconnected:
        if (_wire != 0 && event.generation != _wire) return;
        _retireRequests();
        _states.add((epoch, ConnStatus.offline));
        _finishFirst(_failure(event.fault!));
      case TransportKind.rejected:
        if (_wire != event.generation) return;
        _pending.remove(event.ticket)?.completeError(_failure(event.fault!));
      case TransportKind.reply:
      case TransportKind.push:
        if (_wire == 0 || _wire != event.generation) return;
        final line = event.line!;
        final _Reply message;
        try {
          message = line.length > 65536
              ? await compute(_decode, line)
              : _decode(line);
        } catch (_) {
          if (_epoch == epoch && event.ticket != null) {
            _pending
                .remove(event.ticket)
                ?.completeError(
                  const FormatException('Invalid native response'),
                );
          }
          return;
        }
        if (_epoch != epoch || _wire != event.generation || !isOpen) return;
        if (event.kind == TransportKind.reply) {
          _pending.remove(event.ticket)?.complete(message);
        } else {
          _requests.invalidateReads();
          _messages.add((_generation, message));
        }
    }
  }

  @override
  Future<Map<String, dynamic>> request(
    String type, {
    String? reqId,
    Map<String, dynamic> fields = const {},
  }) {
    if (!isOpen) return Future.error(_failure(TransportFault.offline));
    return _requests.request(
      type,
      reqId: reqId,
      fields: fields,
      send: _requestWire,
    );
  }

  Future<_Reply> _requestWire(
    String type, {
    String? reqId,
    required Map<String, dynamic> fields,
  }) {
    final client = _client;
    if (client == null || _wire == 0) {
      return Future.error(_failure(TransportFault.offline));
    }
    try {
      final ticket = _submit(client, type, fields, reqId);
      return (_pending[ticket] = Completer<_Reply>()).future;
    } on TransportFault catch (error) {
      return Future.error(_failure(error));
    }
  }

  // Select a typed command only after RequestBudget has admitted it. A
  // caller-supplied identity or extension field must survive unchanged.
  int _submit(Transport client, String type, _Reply fields, String? reqId) {
    if (reqId == null) {
      switch ((type, fields)) {
        case (
              'read_state',
              {'session_token': String token, 'scopes': List scopes},
            )
            when fields.length == 2:
          final keys = <String>[];
          for (final scope in scopes) {
            if (scope is! Map || scope.length != 1) break;
            if (scope['dm_id'] case final String id) {
              keys.add('d:$id');
            } else if (scope['channel_id'] case final String id) {
              keys.add('c:$id');
            } else {
              break;
            }
          }
          if (keys.length == scopes.length) {
            return client.submitReads(
              generation: _wire,
              token: token,
              keys: keys,
            );
          }
        case (
              'read_mark',
              {'session_token': String token, 'message_id': String mark},
            )
            when fields.length == 3:
          final dm = fields['dm_id'];
          final channel = fields['channel_id'];
          if (dm is String || channel is String) {
            return client.submitReads(
              generation: _wire,
              token: token,
              keys: [dm is String ? 'd:$dm' : 'c:$channel'],
              mark: mark,
            );
          }
        case ('login', {'login': String login, 'password': String password})
            when fields.length == 2:
          return client.submitLogin(
            generation: _wire,
            login: login,
            password: password,
          );
        case (
              'dm_list' || 'list_my_communities',
              {'session_token': String token},
            )
            when fields.length == 1:
          return client.submitListing(
            generation: _wire,
            token: token,
            listing: type == 'dm_list'
                ? NativeListing.dialogs
                : NativeListing.communities,
          );
        case ('history', {'session_token': String token, 'limit': int limit})
            when limit >= 1 && limit <= 100:
          final dm = fields['dm_id'];
          final channel = fields['channel_id'];
          final before = fields['before_id'];
          if ((dm is String) != (channel is String) &&
              (before == null || before is String) &&
              fields.length == (before == null ? 3 : 4)) {
            return client.submitHistory(
              generation: _wire,
              token: token,
              target: dm is String ? NativeTarget.dialog : NativeTarget.channel,
              targetId: dm is String ? dm : channel as String,
              limit: limit,
              beforeId: before as String?,
            );
          }
      }
    }
    return client.submit(
      generation: _wire,
      verb: type,
      reqId: reqId,
      fields: jsonEncode(fields),
    );
  }

  /// Never give the bridge a copy of the account's full conversation list.
  /// The native cursor owns indices only. Each page must still pass through
  /// request() for rate limiting, coalescing and generation retirement.
  Future<void> readWindows(
    List<String> keys,
    bool Function() current,
    Future<void> Function(List<String>) visit,
  ) async {
    final client = _client;
    final generation = socketGeneration;
    if (client == null || generation == 0) {
      throw _failure(TransportFault.offline);
    }
    NativeReadPlan? plan;
    try {
      plan = client.readPlan(generation: _wire, count: keys.length);
      while (current() && socketGeneration == generation) {
        final window = plan.nextWindow();
        if (window == null) break;
        await visit(keys.sublist(window.start, window.end));
      }
    } on TransportFault catch (error) {
      throw _failure(error);
    } finally {
      plan?.dispose();
    }
  }

  /// Unsplit pages take one normal roundtrip. On a confirmed frame limit,
  /// Rust chooses subsequent cursors. Every physical page still goes through
  /// the socket's read budget and the same ordered verifier.
  Future<List<T>> readHistory<T>({
    required Map<String, String> fields,
    required int limit,
    String? beforeId,
    required List<T> Function(Map<String, dynamic>) decode,
    required String Function(T) messageId,
  }) async {
    final client = _client;
    final generation = socketGeneration;
    if (client == null || generation == 0) {
      throw _failure(TransportFault.offline);
    }
    void check() {
      if (generation != socketGeneration) {
        throw StateError('connection changed during history pagination');
      }
    }

    NativeHistoryPlan? plan;
    var size = limit;
    var cursor = beforeId;
    final pages = <List<T>>[];
    try {
      while (true) {
        check();
        final response = await request(
          'history',
          fields: {...fields, 'limit': size, 'before_id': ?cursor},
        );
        check();
        final oversized =
            response['type'] == 'error' &&
            response['code'] == 'FRAME_TOO_LARGE';
        List<String>? ids;
        if (oversized) {
          plan ??= client.splitHistory(
            generation: _wire,
            limit: limit,
            beforeId: beforeId,
          );
        } else {
          final page = decode(response);
          if (plan == null) return page;
          pages.add(page);
          ids = page.map(messageId).toList(growable: false);
        }
        final HistoryStep? step;
        try {
          step = plan.advance(ids: ids);
        } on TransportFault catch (error) {
          // Preserve the server's original error once the split limit is hit.
          if (oversized && error == TransportFault.oversized) {
            return decode(response);
          }
          rethrow;
        }
        if (step == null) {
          return [for (final page in pages.reversed) ...page];
        }
        size = step.limit;
        cursor = step.beforeId;
      }
    } on TransportFault catch (fault) {
      throw _failure(fault);
    } finally {
      plan?.dispose();
    }
  }

  void _retireRequests() {
    _wire = 0;
    _requests.reset();
    for (final pending in _pending.values) {
      pending.completeError(StateError('connection closed'));
    }
    _pending.clear();
  }

  Future<void> _detach() {
    final client = _client;
    final reader = _reader;
    _client = null;
    _reader = null;
    _retireRequests();
    // GrchatConnection.connect also resolves a superseded attempt quietly.
    // Only the live epoch can publish connected or own a socket.
    _finishFirst();
    return client == null ? Future.value() : _close(client, reader);
  }

  Future<void> _close(Transport client, Future<void>? reader) async {
    try {
      await client.close();
      await reader;
    } finally {
      client.dispose();
    }
  }

  @override
  Future<void> dispose() async {
    _epoch++;
    _target = null;
    final retired = _detach();
    await Future.wait([_transition, retired]);
  }
}
