import 'dart:convert';

import 'package:crypto/crypto.dart';
import 'package:shared_preferences/shared_preferences.dart';

import '../transport/client_request_id.dart';
import '../auth/auth_repository.dart';

/// Keeps the create request stable if the server response is lost, including
/// after a restart. A separate draft text represents a separate request.
Future<bool> sendPendingPublication({
  required String account,
  required String channelId,
  required String text,
  bool silent = false,
  List<String>? files,
  required Future<DateTime?> Function() chooseTime,
  required Future<void> Function(String id, DateTime publishAt) send,
}) async {
  final preferences = await SharedPreferences.getInstance();
  final scope = sha256.convert(
    utf8.encode(
      jsonEncode([account, channelId, text, if (silent) true, ?files]),
    ),
  );
  final key = 'broadcast.schedule.v1.$scope';
  final stored = preferences.getString(key);

  late final String id;
  late final DateTime publishAt;
  if (stored != null) {
    final json = jsonDecode(stored) as Map<String, dynamic>;
    id = json['id'] as String;
    publishAt = DateTime.parse(json['publish_at'] as String);
  } else {
    final picked = await chooseTime();
    if (picked == null) return false;
    id = newClientRequestId();
    publishAt = picked.toUtc();
    final pending = jsonEncode({
      'id': id,
      'publish_at': publishAt.toIso8601String(),
    });
    if (!await preferences.setString(key, pending)) {
      throw StateError('Publication request was not saved');
    }
  }

  try {
    await send(id, publishAt);
  } on GrchatException catch (error) {
    if (error.code == 'BAD_SCHEDULE_TIME' || error.code == 'UPLOAD_LOST') {
      // The server checks an existing ID before rejecting a past date.
      await preferences.remove(key);
    }
    rethrow;
  }
  await preferences.remove(key);
  return true;
}
