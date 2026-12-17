part of 'chat_repository.dart';

extension MessageOperations on ChatRepository {
  Future<Map<String, dynamic>> ordinaryPins({
    required String key,
    String? messageId,
    bool pinned = true,
  }) async {
    final result = await _conn.request(
      messageId == null ? 'message_pins' : 'message_pin',
      fields: {
        ..._auth,
        key.startsWith('d:') ? 'dm_id' : 'channel_id': key.substring(2),
        if (messageId != null) ...{'message_id': messageId, 'pinned': pinned},
      },
    );
    _throwIfError(result);
    return result;
  }

  Future<Map<String, int>> readCounts(
    List<String> keys, {
    String? mark,
    Map<String, String>? first,
  }) async {
    Map<String, String> scope(String key) => {
      key.startsWith('d:') ? 'dm_id' : 'channel_id': key.substring(2),
    };
    final result = await _conn.request(
      mark == null ? 'read_state' : 'read_mark',
      fields: {
        ..._auth,
        if (mark == null)
          'scopes': keys.map(scope).toList()
        else ...{
          ...scope(keys.single),
          'message_id': mark,
        },
      },
    );
    _throwIfError(result);
    final counts = <String, int>{};
    for (final item in result['states'] as List) {
      final key = item['dm_id'] != null
          ? 'd:${item['dm_id']}'
          : 'c:${item['channel_id']}';
      if (keys.contains(key)) {
        counts[key] = item['unread'] as int;
        if (item['first_unread_id'] case final String id) first?[key] = id;
      }
    }
    return counts;
  }

  Future<Map<String, bool>> notifications(
    List<String> keys, {
    bool? muted,
    bool importing = false,
  }) async {
    final result = await _conn.request(
      muted == null ? 'notification_list' : 'notification_set',
      fields: {
        ..._auth,
        if (muted == null)
          'scopes': keys
        else ...{
          'scope': keys.single,
          'muted': muted,
          if (importing) 'import': true,
        },
      },
    );
    _throwIfError(result);
    return Map<String, bool>.from(result['preferences'] as Map);
  }

  Future<void> sendSilentPost(String channelId, String text) async {
    _throwIfError(
      await _conn.request(
        'message_send',
        fields: {
          ..._auth,
          'channel_id': channelId,
          'text': text,
          'silent': true,
        },
      ),
    );
  }

  Future<List<Message>> messageContext(
    String messageId, {
    String? channelId,
    String? dmId,
  }) async {
    final result = await _conn.request(
      'message_context',
      fields: {
        ..._auth,
        'channel_id': ?channelId,
        'dm_id': ?dmId,
        'message_id': messageId,
      },
    );
    _throwIfError(result);
    return (result['messages'] as List)
        .map((item) => Message.fromJson(item as Map<String, dynamic>))
        .toList();
  }

  PendingScope? _pendingScope(String? channelId, String? dmId) {
    final endpoint = _conn.cacheEndpoint;
    return endpoint == null
        ? null
        : (endpoint, _session.userId, channelId, dmId);
  }

  Future<List<PendingOperation>> pendingMessages({
    String? channelId,
    String? dmId,
  }) async {
    final scope = _pendingScope(channelId, dmId);
    return scope == null ? const [] : _pending.entries(scope);
  }

  String? pendingTextIntent(
    String text, {
    String? channelId,
    String? dmId,
    String? replyTo,
    String? quote,
  }) {
    final scope = _pendingScope(channelId, dmId);
    return scope == null
        ? null
        : _pending.intentKey(
            scope,
            'message_send',
            replyTo,
            text,
            quote: quote,
          );
  }

  Future<void> forgetPendingMessage(
    PendingOperation operation, {
    String? channelId,
    String? dmId,
  }) async {
    final scope = _pendingScope(channelId, dmId);
    if (scope == null) throw GrchatException('OPERATION_MISSING');
    await _pending.forget(scope, operation);
  }

  Future<Map<String, dynamic>> messageAction(
    String action, {
    required String requestId,
    String? channelId,
    String? dmId,
    String? text,
    String? origin,
    String? quote,
    String? reaction,
    bool legacyPlainText = false,
    String? expectedPendingId,
  }) async {
    if (quote != null &&
        (action != 'message_send' ||
            origin == null ||
            quote.trim().isEmpty ||
            quote.length > 1024)) {
      throw ArgumentError('Invalid reply selection');
    }
    if (legacyPlainText && (action != 'message_send' || origin != null)) {
      throw ArgumentError('Legacy compatibility is limited to plain messages');
    }
    final generation = _conn.socketGeneration;
    if (quote != null) {
      // Recheck on the actual socket, including after a pending send resumes.
      final pong = await _conn.request('ping');
      if (generation != _conn.socketGeneration ||
          pong['type'] != 'pong' ||
          pong['message_reply_v'] != 1 ||
          pong['message_quote_v'] != 1) {
        throw GrchatException('QUOTE_UNAVAILABLE');
      }
    }
    Future<Map<String, dynamic>> send(String id) {
      if (_conn.socketGeneration != generation) {
        throw GrchatException('OPERATION_PENDING');
      }
      return _conn.request(
        action,
        fields: {
          ..._auth,
          'channel_id': ?channelId,
          'dm_id': ?dmId,
          if (!legacyPlainText) 'request_id': id,
          if (action == 'message_send') ...{
            'reply_to_id': ?origin,
            'quote_text': ?quote,
            'text': text,
          },
          if (action == 'message_react') ...{
            'message_id': origin,
            'reaction': reaction,
          },
          if (action == 'message_forward') 'source_message_id': origin,
        },
      );
    }

    final result = action == 'message_react'
        ? await send(requestId)
        : await _pending.run(
            scope: _pendingScope(channelId, dmId),
            action: action,
            origin: origin,
            text: text,
            quote: quote,
            proposed: requestId,
            legacy: legacyPlainText,
            send: send,
            expected: expectedPendingId,
          );
    _throwIfError(result);
    return result;
  }
}
