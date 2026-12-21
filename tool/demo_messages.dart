part of 'redesign_demo_data.dart';

/// Session-local data only. Message IDs are unique across the demo threads.
class _DemoMessageState {
  final read = <String>{};
  final preferences = <String, bool>{'d:sasha': true};
  final pinnedDms = <String>{'lena'};
  final pins = <String, List<_Json>>{};
  final copySources = <String, String>{};
  final fingerprints = <(String, String, String), String>{};
  final sent = <(String, String, String), _Json>{};
}

extension _DemoMessages on DemoConnection {
  _Json? _messageCommand(String type, _Json fields) {
    switch (type) {
      case 'notification_list':
      case 'notification_set':
        return _demoPreferences(type, fields);
      case 'read_state':
        return {
          'type': 'read_state',
          'states': [
            for (final scope in (fields['scopes'] as List).cast<_Json>())
              _demoReadState(scope),
          ],
        };
      case 'message_edit':
      case 'message_delete':
        // The existing handler updates the original and emits its usual event.
        _updateMessageReferences(
          fields['message_id'] as String,
          type == 'message_delete' ? null : fields['text'] as String,
        );
        return null;
      case 'message_send':
        if (fields['reply_to_id'] == null) return null;
      case 'forward_preview':
      case 'forward_profile':
      case 'message_forward':
      case 'message_react':
      case 'message_pins':
      case 'message_pin':
      case 'read_mark':
      case 'message_context':
        break;
      default:
        return null;
    }

    final dm = fields['dm_id'] as String?;
    final channel = fields['channel_id'] as String?;
    if ((dm == null) == (channel == null)) return DemoConnection._missing;
    final key = dm ?? channel!;
    final scope = <String, dynamic>{dm != null ? 'dm_id' : 'channel_id': key};
    final messages = _messages[key] ?? const <_Json>[];
    final id = fields['message_id'];
    final index = messages.indexWhere((m) => m['message_id'] == id);
    // The viewer also opens context in broadcast feeds. Only return items
    // from the requested conversation and keep their media descriptors.
    if (type == 'message_context') {
      if (index < 0 ||
          messages[index]['dm_id'] != dm ||
          messages[index]['channel_id'] != channel) {
        return DemoConnection._missing;
      }
      final start = (index - 20).clamp(0, index);
      return {
        'type': 'message_context',
        ...scope,
        'messages': [
          for (final item in messages.skip(start).take(index - start + 21))
            {...item},
        ],
      };
    }
    if (dm != null) {
      if (dm != 'saved' && !_direct.any((thread) => thread['dm_id'] == dm)) {
        return DemoConnection._missing;
      }
    } else if (!(key == 'journal' &&
            const {
              'message_forward',
              'forward_preview',
              'forward_profile',
            }.contains(type)) &&
        ![...DemoConnection._communities, ..._demoCommunities]
            .expand((group) => (group['channels'] as List).cast<_Json>())
            .any(
              (room) => room['channel_id'] == key && room['type'] == 'text',
            )) {
      return DemoConnection._missing;
    }
    if (type == 'forward_profile') {
      if (index < 0 || _blockedDirect(dm)) return DemoConnection._missing;
      final profile = messages[index]['forward_origin'];
      if (profile is! _Json || _demoBlocked.contains(profile['author_id'])) {
        return DemoConnection._missing;
      }
      return {'type': 'forward_profile', ...profile};
    }
    if (type == 'message_forward' || type == 'forward_preview') {
      return _forwardDemoMessages(type, fields, key, dm != null);
    }
    if (type == 'message_send') {
      return _deliverDemoMessage(type, fields, key, dm != null, messages);
    }
    if (index < 0 && type != 'message_pins') return DemoConnection._missing;
    switch (type) {
      case 'message_pins':
      case 'message_pin':
        final canPin = dm != null
            ? !_blockedDirect(dm)
            : [...DemoConnection._communities, ..._demoCommunities].any(
                (server) =>
                    const {'owner', 'admin'}.contains(server['role']) &&
                    (server['channels'] as List).any(
                      (room) => room['channel_id'] == channel,
                    ),
              );
        if (type == 'message_pin' && !canPin) return DemoConnection._denied;
        final pins = _demoMessages.pins.putIfAbsent(key, () => []);
        if (type == 'message_pin') {
          final item = messages[index];
          if (fields['pinned'] == true) {
            if (!pins.contains(item)) {
              if (pins.length >= 20) {
                return {'type': 'error', 'code': 'PIN_LIMIT'};
              }
              pins.insert(0, item);
            }
          } else {
            pins.remove(item);
          }
          _events.add({'type': 'message_pins_changed', ...scope});
        }
        return {
          'type': 'message_pins',
          ...scope,
          'can_pin': canPin,
          'pins': [
            for (final item in pins) {...item},
          ],
        };
      case 'read_mark':
        for (final item in messages.take(index + 1)) {
          _demoMessages.read.add(item['message_id'] as String);
        }
        _events.add({'type': 'read_changed', ...scope});
        return {
          'type': 'read_marked',
          'states': [_demoReadState(scope)],
        };
      case 'message_react':
        final item = messages[index];
        final reaction = fields['reaction'] as String?;
        final update = {
          'reaction_version': (item['reaction_version'] as int? ?? 0) + 1,
          'my_reaction': reaction,
          'counts': <String, int>{?reaction: 1},
        };
        item.addAll(update);
        final event = {
          'type': 'message_reaction_changed',
          ...scope,
          'message_id': id,
          ...update,
        };
        _events.add(event);
        return event;
    }
    return null;
  }

  _Json _demoReadState(_Json scope) {
    final key = scope['dm_id'] ?? scope['channel_id'];
    final incoming = (_messages[key] ?? const <_Json>[]).where(
      (m) =>
          m['author_id'] != DemoConnection.selfId &&
          m['kind'] != 'post' &&
          m['kind'] != 'call' &&
          m['dm_id'] == scope['dm_id'] &&
          !_demoMessages.read.contains(m['message_id']),
    );
    return {
      ...scope,
      'unread': incoming.length,
      'first_unread_id': incoming.firstOrNull?['message_id'],
    };
  }

  _Json _demoPreferences(String type, _Json fields) {
    final preferences = _demoMessages.preferences;
    final keys = <String>[];
    if (type == 'notification_set') {
      final key = fields['scope'] as String;
      keys.add(key);
      if (fields['import'] != true || !preferences.containsKey(key)) {
        preferences[key] = fields['muted'] as bool;
        _events.add({'type': 'notifications_changed', 'scope': key});
      }
    } else {
      keys.addAll((fields['scopes'] as List).cast<String>());
    }
    return {
      'type': 'notifications',
      'preferences': {
        for (final key in keys)
          if (preferences.containsKey(key)) key: preferences[key]!,
      },
    };
  }

  _Json _forwardDemoMessages(
    String type,
    _Json fields,
    String key,
    bool direct,
  ) {
    final ids = fields['source_message_ids'] ?? [fields['source_message_id']];
    if (ids is! List ||
        ids.isEmpty ||
        ids.length > 7 ||
        ids.toSet().length != ids.length) {
      return DemoConnection._missing;
    }
    final request = fields['request_id'] as String?;
    final operation = (type, key, request ?? '');
    final versions = fields['expected_edited_at'];
    final fingerprint = jsonEncode([
      direct,
      ids,
      versions,
      fields['hide_author'],
      fields['remove_caption'],
      fields['comment'],
    ]);
    if (request != null && _demoMessages.sent.containsKey(operation)) {
      if (_demoMessages.fingerprints[operation] != fingerprint) {
        return {'type': 'error', 'code': 'REQUEST_CONFLICT'};
      }
      return _demoMessages.sent[operation]!;
    }
    final sources = <_Json>[];
    final origins = <_Json?>[];
    for (final id in ids) {
      final source = _messages.values
          .expand((items) => items)
          .where((m) => m['message_id'] == id)
          .firstOrNull;
      if (source == null || source['kind'] == 'call') {
        return DemoConnection._missing;
      }
      if (_blockedDirect(source['dm_id']) || _blockedDirect(fields['dm_id'])) {
        return DemoConnection._denied;
      }
      if (versions != null &&
          (versions is! List ||
              versions.length != ids.length ||
              versions[sources.length] != source['edited_at'])) {
        return {'type': 'error', 'code': 'VERSION_CONFLICT'};
      }
      if (sources.isNotEmpty &&
          (source['dm_id'] != sources.first['dm_id'] ||
              source['channel_id'] != sources.first['channel_id'])) {
        return DemoConnection._denied;
      }
      sources.add(source);
      final origin = source['forwarded'] == true
          ? source['forward_origin'] as _Json?
          : <String, dynamic>{
              'author_id': source['author_id'],
              'author_nick': source['author_nick'],
            };
      final visible =
          origin != null &&
          !_demoBlocked.contains(origin['author_id']) &&
          (origin['author_id'] != DemoConnection.selfId ||
              _demoAccount.profile['forward_visibility'] == 'everyone');
      origins.add(visible ? origin : null);
    }
    final allowed = !origins.contains(null);
    if (type == 'forward_preview') {
      return {'type': type, 'can_show_author': allowed};
    }
    final copies = <_Json>[];
    final now = DateTime.now().toUtc();
    _Json create(String text, String kind) =>
        _message(
            _id('message'),
            DemoConnection.selfId,
            text,
            key,
            now.hour,
            now.minute,
            direct: direct,
            kind: key == 'journal' ? 'post' : kind,
          )
          ..['created_at'] = now
              .add(Duration(microseconds: copies.length))
              .toIso8601String();
    for (final (i, source) in sources.indexed) {
      final files = <_Json>[];
      for (final file
          in (source['attachments'] as List? ?? const []).cast<_Json>()) {
        final old = file['file_id'] as String;
        final id = _id('forward');
        final data = _files[old];
        if (data != null) _files[id] = data;
        _mime[id] = file['mime'] as String;
        files.add({...file, 'file_id': id});
      }
      final text = fields['remove_caption'] == true && files.isNotEmpty
          ? ''
          : source['text'] as String;
      final copy = create(
        text,
        source['media'] == null ? 'text' : source['kind'] as String,
      );
      copy.addAll({
        'forwarded': true,
        if (allowed && fields['hide_author'] != true)
          'forward_origin': origins[i],
        if (files.isNotEmpty) 'attachments': files,
        if (source['media'] != null) 'media': source['media'],
      });
      _demoMessages.copySources[copy['message_id'] as String] =
          source['message_id'] as String;
      copies.add(copy);
    }
    final comment = fields['comment'] as String?;
    if (comment != null && comment.trim().isNotEmpty) {
      copies.add(create(comment.trim(), 'text'));
    }
    (_messages[key] ??= []).addAll(copies);
    for (final m in copies) {
      _events.add({
        ...m,
        'type': 'message_new',
        if (key == 'saved') 'is_saved': true,
      });
    }
    final result = <String, dynamic>{
      'type': 'message_sent',
      'message_id': copies.first['message_id'],
      'message_ids': [
        for (final m in copies.take(sources.length)) m['message_id'],
      ],
      if (copies.length > sources.length)
        'comment_id': copies.last['message_id'],
    };
    if (request != null) {
      _demoMessages.sent[operation] = result;
      _demoMessages.fingerprints[operation] = fingerprint;
    }
    return result;
  }

  _Json _deliverDemoMessage(
    String type,
    _Json fields,
    String key,
    bool direct,
    List<_Json> messages,
  ) {
    final request = fields['request_id'] as String?;
    if (request != null) {
      final previous = _demoMessages.sent[(type, key, request)];
      if (previous != null) return previous;
    }
    final originId = fields['reply_to_id'];
    final source = messages
        .where((m) => m['message_id'] == originId)
        .firstOrNull;
    if (source == null ||
        source['kind'] == 'post' ||
        source['kind'] == 'call') {
      return DemoConnection._missing;
    }
    final now = DateTime.now().toUtc();
    final message = _message(
      _id('message'),
      DemoConnection.selfId,
      fields['text'] as String,
      key,
      now.hour,
      now.minute,
      direct: direct,
    )..['created_at'] = now.toIso8601String();
    {
      message['reply_to_id'] = originId;
      final selected = fields['quote_text'] as String?;
      if (selected != null &&
          (selected.trim().isEmpty ||
              selected.length > 1024 ||
              !(source['text'] as String).contains(selected))) {
        return {'type': 'error', 'code': 'BAD_REQUEST'};
      }
      message['quote'] = selected == null
          ? _demoQuote(source['author_nick'], source['text'])
          : {
              'author_nick': source['author_nick'],
              'text': selected,
              'selected': true,
            };
    }
    (_messages[key] ??= []).add(message);
    _events.add({...message, 'type': 'message_new'});
    final result = {
      'type': 'message_sent',
      'message_id': message['message_id'],
    };
    if (request != null) _demoMessages.sent[(type, key, request)] = result;
    return result;
  }

  _Json _demoQuote(String author, String text) => {
    'author_nick': author,
    'text': String.fromCharCodes(text.runes.take(140)),
  };

  void _updateMessageReferences(String id, String? text) {
    if (text == null) {
      for (final pins in _demoMessages.pins.values) {
        pins.removeWhere((m) => m['message_id'] == id);
      }
      _demoMessages.read.remove(id);
    }
    for (final message in _messages.values.expand((thread) => thread)) {
      if (text == null &&
          _demoMessages.copySources[message['message_id']] == id) {
        message.remove('forward_origin');
      }
      if (message['reply_to_id'] != id) continue;
      if (text == null) {
        message.remove('quote');
        message.remove('reply_to_id');
        message['reply_unavailable'] = true;
      } else {
        message['quote'] = _demoQuote(message['quote']['author_nick'], text);
      }
    }
  }
}
