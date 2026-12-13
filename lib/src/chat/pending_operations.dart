import 'dart:convert';

import 'package:crypto/crypto.dart';
import 'package:shared_preferences/shared_preferences.dart';

import '../auth/auth_repository.dart';

/// Retry by user intent only. Never persist payload, search terms or credentials.
/// Unresolved records are never silently evicted to make room for a different action.
class PendingOperations {
  static const _prefix = 'grchat.pending.v2.';
  static final _active = <String>{};

  static Future<Map<String, dynamic>> run({
    required String? endpoint,
    required List<Object?> identity,
    required String proposed,
    required Future<Map<String, dynamic>> Function(String id) send,
    bool legacy = false,
  }) async {
    if (endpoint == null) return send(proposed);
    final hash = sha256.convert(
      utf8.encode(jsonEncode([endpoint, ...identity])),
    );
    final key = '$_prefix$hash';
    if (!_active.add(key)) throw GrchatException('OPERATION_PENDING');
    try {
      final prefs = await SharedPreferences.getInstance();
      final previous = prefs.getStringList(key);
      if (legacy) {
        if (previous != null) throw GrchatException('OPERATION_PENDING');
        return await send(proposed);
      }
      if (previous != null && previous.length != 2) {
        throw GrchatException('OPERATION_PENDING');
      }
      if (previous == null &&
          prefs.getKeys().where((k) => k.startsWith(_prefix)).length >= 128) {
        throw GrchatException('OPERATION_LIMIT');
      }
      final id = previous?.first ?? proposed;
      if (previous == null &&
          !await prefs.setStringList(key, [
            id,
            DateTime.now().toUtc().toIso8601String(),
          ])) {
        throw GrchatException('BATCH_NOT_SAVED');
      }
      // A retry after 30 days presents the same ID. The server has an
      // authoritative tombstone and must answer REQUEST_EXPIRED, not resend.
      final response = await send(id);
      if (response['type'] == 'message_sent' &&
          response['message_id'] is String) {
        await prefs.remove(key);
      } else if (response['type'] == 'error' &&
          previous == null &&
          const {
            'BAD_REQUEST',
            'BAD_TEXT',
            'NOT_MEMBER',
            'NOT_FOUND',
            'RATE_LIMITED',
            'DUPLICATE',
            'NO_PERMISSION',
          }.contains(response['code'])) {
        await prefs.remove(key);
      } else if (response['type'] != 'error') {
        throw GrchatException('OPERATION_PENDING');
      }
      return response;
    } finally {
      _active.remove(key);
    }
  }
}
