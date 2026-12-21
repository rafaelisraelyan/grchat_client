import 'dart:async';
import 'dart:convert';
import 'dart:io';

import 'package:crypto/crypto.dart';
import 'package:path_provider/path_provider.dart';
import 'package:shared_preferences/shared_preferences.dart';

import '../auth/auth_repository.dart';

typedef PendingScope = (
  String endpoint,
  String account,
  String? channel,
  String? dm,
);

class PendingOperation {
  const PendingOperation(this.key, this.id, this.since, this.kind, this._scope);

  final String key;
  final String id;
  final DateTime since;
  final String kind;
  final String _scope;

  List<String> toJson() => [id, since.toIso8601String(), kind, _scope];

  static PendingOperation? fromJson(String key, Object? raw) {
    if (raw is! List ||
        (raw.length != 2 && raw.length != 4) ||
        raw.any((v) => v is! String)) {
      return null;
    }
    final id = raw[0] as String;
    final since = DateTime.tryParse(raw[1] as String);
    if (since == null || id.isEmpty) return null;
    return PendingOperation(
      key,
      id,
      since,
      raw.length == 4 ? raw[2] as String : '',
      raw.length == 4 ? raw[3] as String : '',
    );
  }
}

/// Stores identifiers and hashes, never payloads, recipient names or credentials.
/// The application uses a profile-local file. The preference-only constructor
/// retains the storage contract for callers of the standalone repository.
class PendingOperations {
  const PendingOperations.preferences() : _root = null;
  const PendingOperations.profile([
    this._root = getApplicationSupportDirectory,
  ]);

  final Future<Directory> Function()? _root;
  static const _prefix = 'grchat.pending.v2.';
  static const _limit = 128;
  static final _active = <String>{};
  // Do not retain a completed Future (including its Zone) between batches.
  static Future<void>? _tail;

  static String _hash(List<Object?> items) =>
      sha256.convert(utf8.encode(jsonEncode(items))).toString();

  static String _scopeKey(PendingScope scope) {
    final (endpoint, account, channel, dm) = scope;
    return _hash([endpoint, account, channel, dm]);
  }

  String intentKey(
    PendingScope scope,
    String action,
    String? origin,
    String? text, {
    String? quote,
  }) {
    final (endpoint, account, channel, dm) = scope;
    // Keep the R3 fingerprint to recover existing request IDs.
    return _hash([
      endpoint,
      account,
      action,
      channel,
      dm,
      origin,
      text,
      ?quote,
    ]);
  }

  Future<List<PendingOperation>> entries(PendingScope scope) => _access((rows) {
    final key = _scopeKey(scope);
    return rows.entries
        .map((e) => PendingOperation.fromJson(e.key, e.value))
        .whereType<PendingOperation>()
        .where((operation) => operation._scope == key)
        .toList()
      ..sort((a, b) => b.since.compareTo(a.since));
  });

  Future<void> forget(PendingScope scope, PendingOperation operation) =>
      _withIntent(
        operation.key,
        () => _access((rows) {
          final current = PendingOperation.fromJson(
            operation.key,
            rows[operation.key],
          );
          if (current?.id != operation.id ||
              current?._scope != _scopeKey(scope)) {
            throw GrchatException('OPERATION_MISSING');
          }
          rows.remove(operation.key);
        }),
      );

  Future<Map<String, dynamic>> run({
    required PendingScope? scope,
    required String action,
    required String? origin,
    required String? text,
    String? quote,
    required String proposed,
    required Future<Map<String, dynamic>> Function(String id) send,
    String? expected,
    bool legacy = false,
  }) async {
    if (scope == null) {
      if (expected != null) throw GrchatException('OPERATION_MISSING');
      return send(proposed);
    }
    final key = intentKey(scope, action, origin, text, quote: quote);
    return _withIntent(key, () async {
      final (id, created) = await _access((rows) {
        final hasPrevious = rows.containsKey(key);
        final previous = PendingOperation.fromJson(key, rows[key]);
        if (expected != null && previous?.id != expected) {
          throw GrchatException('OPERATION_MISSING');
        }
        if (hasPrevious && (legacy || previous == null)) {
          throw GrchatException('OPERATION_PENDING');
        }
        if (legacy) return (proposed, false);
        if (!hasPrevious && rows.length >= _limit) {
          throw GrchatException('OPERATION_LIMIT');
        }
        final id = previous?.id ?? proposed;
        if (previous == null || previous._scope.isEmpty) {
          rows[key] = PendingOperation(
            key,
            id,
            previous?.since ?? DateTime.now().toUtc(),
            action == 'message_forward'
                ? 'forward'
                : origin == null
                ? 'send'
                : 'reply',
            _scopeKey(scope),
          ).toJson();
        }
        return (id, !hasPrevious);
      });
      // The server tombstone determines expiry. Never substitute a new ID.
      final response = await send(id);
      if (legacy) return response;
      final confirmed =
          response['type'] == 'message_sent' &&
          response['message_id'] is String;
      final rejectedFirst =
          created &&
          response['type'] == 'error' &&
          const {
            'BAD_REQUEST',
            'BAD_TEXT',
            'BAD_MEDIA',
            'QUOTA_EXCEEDED',
            'VERSION_CONFLICT',
            'NOT_MEMBER',
            'NOT_FOUND',
            'RATE_LIMITED',
            'DUPLICATE',
            'NO_PERMISSION',
          }.contains(response['code']);
      if (confirmed || rejectedFirst) {
        await _access((rows) {
          if (PendingOperation.fromJson(key, rows[key])?.id == id) {
            rows.remove(key);
          }
        });
      } else if (response['type'] != 'error') {
        throw GrchatException('OPERATION_PENDING');
      }
      return response;
    });
  }

  Future<T> _withIntent<T>(String key, Future<T> Function() task) async {
    if (!_active.add(key)) throw GrchatException('OPERATION_PENDING');
    RandomAccessFile? lease;
    try {
      final root = _root;
      if (root != null) {
        final dir = await _directory(root);
        // A fixed set of buckets keeps lock files bounded. Keep the handle
        // until the operation finishes; an exited process releases its lease.
        final file = File.fromUri(
          dir.uri.resolve('intent-${key.substring(0, 2)}.lock'),
        );
        lease = await file.open(mode: FileMode.append);
        try {
          await lease.lock(FileLock.exclusive);
        } on FileSystemException {
          throw GrchatException('OPERATION_PENDING');
        }
      }
      return await task();
    } finally {
      try {
        await lease?.close();
      } finally {
        _active.remove(key);
      }
    }
  }

  Future<Directory> _directory(Future<Directory> Function() root) async =>
      Directory.fromUri((await root()).uri.resolve('pending-operations/'))
          .create(recursive: true);

  Future<T> _access<T>(T Function(Map<String, Object?>) use) async {
    final previous = _tail;
    final next = Completer<void>();
    _tail = next.future;
    try {
      if (previous != null) await previous;
      final root = _root;
      if (root == null) {
        final prefs = await SharedPreferences.getInstance();
        final rows = _fromPreferences(prefs);
        final before = Map.of(rows);
        final result = use(rows);
        for (final key in {...before.keys, ...rows.keys}) {
          if (identical(before[key], rows[key])) continue;
          final value = rows[key];
          final saved = value == null
              ? await prefs.remove('$_prefix$key')
              : await prefs.setStringList(
                  '$_prefix$key',
                  (value as List).cast<String>(),
                );
          if (!saved) throw GrchatException('BATCH_NOT_SAVED');
        }
        return result;
      }
      final dir = await _directory(root);
      final lock = await File.fromUri(dir.uri.resolve('journal.lock'))
          .open(mode: FileMode.append);
      try {
        await lock.lock(FileLock.blockingExclusive);
        final file = File.fromUri(dir.uri.resolve('journal.json'));
        final exists = await file.exists();
        final Map<String, Object?> rows;
        if (exists) {
          if (await file.length() > 262144) {
            throw GrchatException('BATCH_NOT_SAVED');
          }
          final decoded = jsonDecode(await file.readAsString());
          if (decoded is! Map<String, Object?>) {
            throw GrchatException('BATCH_NOT_SAVED');
          }
          rows = decoded;
        } else {
          final prefs = await SharedPreferences.getInstance();
          await prefs.reload();
          rows = _fromPreferences(prefs);
        }
        final before = jsonEncode(rows);
        final result = use(rows);
        final after = jsonEncode(rows);
        if (!exists || before != after) {
          // One writer holds the lock. Replace an interrupted staging file on
          // the next write, while the last committed journal remains readable.
          final stage = File.fromUri(dir.uri.resolve('journal.tmp'));
          await stage.writeAsString(after, flush: true);
          await stage.rename(file.path);
        }
        return result;
      } finally {
        await lock.close();
      }
    } on GrchatException {
      rethrow;
    } on Exception {
      throw GrchatException('BATCH_NOT_SAVED');
    } finally {
      if (identical(_tail, next.future)) _tail = null;
      next.complete();
    }
  }

  Map<String, Object?> _fromPreferences(SharedPreferences prefs) => {
    for (final key in prefs.getKeys())
      if (key.startsWith(_prefix))
        key.substring(_prefix.length): prefs.get(key),
  };
}
