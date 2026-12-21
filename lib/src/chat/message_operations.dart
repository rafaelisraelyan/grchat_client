part of 'chat_repository.dart';

extension MessageOperations on ChatRepository {
  Future<DmThread> openSaved() async {
    final r = await _conn.request('saved_open', fields: _auth);
    _throwIfError(r);
    final id = r['dm_id'];
    final members = r['members'];
    if (r['type'] != 'saved_opened' ||
        r['is_saved'] != true ||
        id is! String ||
        id.isEmpty ||
        r['is_group'] == true ||
        members is! List ||
        members.length != 1 ||
        members.first['user_id'] != _session.userId) {
      throw GrchatException('NO_PERMISSION');
    }
    return DmThread(
      id: id,
      isGroup: false,
      isSaved: true,
      members: [DmMember(userId: _session.userId, nick: _session.nick)],
    );
  }

  Map<String, String> _forwardTarget(String target) {
    if (target.length <= 2 ||
        !(target.startsWith('d:') || target.startsWith('c:'))) {
      throw ArgumentError('Invalid destination');
    }
    return {
      target.startsWith('d:') ? 'dm_id' : 'channel_id': target.substring(2),
    };
  }

  Future<ForwardOrigin?> forwardProfile(String target, String messageId) async {
    final r = await _conn.request(
      'forward_profile',
      fields: {..._auth, ..._forwardTarget(target), 'message_id': messageId},
    );
    _throwIfError(r);
    if (r['type'] != 'forward_profile') return null;
    return ForwardOrigin.parse({
      'author_id': r['author_id'],
      'author_nick': r['author_nick'],
    });
  }

  Map<String, dynamic> _forwardSources(List<Message> messages) {
    final ids = messages.map((m) => m.id).toList(growable: false);
    if (ids.isEmpty ||
        ids.length > 7 ||
        ids.toSet().length != ids.length ||
        messages.any(
          (m) =>
              m.id.isEmpty ||
              m.isCall ||
              m.dmId != messages.first.dmId ||
              m.channelId != messages.first.channelId,
        )) {
      throw ArgumentError('Invalid forward selection');
    }
    // Avoid the legacy single-ID shape, which could silently discard privacy flags.
    return {
      'source_message_ids': ids,
      'expected_edited_at': [for (final m in messages) m.editedAt],
    };
  }

  Future<bool> previewForward(String target, List<Message> messages) async {
    final r = await _conn.request(
      'forward_preview',
      fields: {
        ..._auth,
        ..._forwardTarget(target),
        ..._forwardSources(messages),
      },
    );
    _throwIfError(r);
    if (r['type'] != 'forward_preview' || r['can_show_author'] is! bool) {
      throw GrchatException('BAD_RESPONSE');
    }
    return r['can_show_author'] == true;
  }

  Future<void> forwardBatch({
    required String target,
    required List<Message> messages,
    required String requestId,
    required bool hideAuthor,
    required bool removeCaption,
    required String comment,
    bool directSave = false,
    void Function(String)? onConfirmed,
  }) async {
    final dest = _forwardTarget(target);
    final payload = {
      ..._forwardSources(messages),
      'hide_author': hideAuthor,
      'remove_caption': removeCaption,
      if (comment.trim().isNotEmpty) 'comment': comment.trim(),
    };
    final generation = _conn.socketGeneration;
    final result = await _pending.run(
      scope: _pendingScope(dest['channel_id'], dest['dm_id']),
      action: 'message_forward',
      origin: messages.first.id,
      // PendingOperations persists only the digest, scoped to endpoint/account/destination.
      // A retry of the one-click bookmark keeps the same receipt even if
      // the preview permission changed during an ambiguous network failure.
      // The server rejects a changed payload rather than sending a duplicate.
      text: jsonEncode(
        directSave
            ? {...payload, 'hide_author': null, 'direct_save': true}
            : payload,
      ),
      proposed: requestId,
      send: (id) {
        if (generation != _conn.socketGeneration) {
          throw GrchatException('OPERATION_PENDING');
        }
        return _conn.request(
          'message_forward',
          fields: {..._auth, ...dest, ...payload, 'request_id': id},
        );
      },
    );
    _throwIfError(result);
    if (result['type'] != 'message_sent' || result['message_id'] is! String) {
      throw GrchatException('OPERATION_PENDING');
    }
    onConfirmed?.call(result['message_id'] as String);
  }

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
