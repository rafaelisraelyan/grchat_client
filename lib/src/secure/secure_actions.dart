part of 'secure_dm.dart';

class _ObsoleteAction implements Exception {
  const _ObsoleteAction();
}

const secureReactions = ['👍', '❤', '🔥', '👏', '😂', '😢'];

/// Kept inside the MLS application body. An older reader gets a short
/// compatible description, never an editor's replacement or call parameters.
void _validateExtra(_Map extra, String? reply) {
  if (extra.isEmpty) return;
  final control = extra['action'];
  if (extra.containsKey('call')) {
    _require(
      reply == null &&
          extra.length == 1 &&
          extra['call'] is _Map &&
          utf8.encode(jsonEncode(extra['call'])).length <= 24576,
    );
  } else if (control != null) {
    _require(
      reply == null &&
          extra['target'] is String &&
          RegExp(r'^[0-9a-f-]{36}/[0-9a-f-]{36}$')
              .hasMatch(extra['target'] as String),
    );
    final value = extra['value'];
    _require(switch (control) {
      'edit' =>
        value is String &&
            value.trim().isNotEmpty &&
            utf8.encode(value).length <= 4096,
      'delete' => value == null,
      'pin' => value is bool,
      'react' => value == null || secureReactions.contains(value),
      _ => false,
    });
  } else {
    final quote = extra['quote'];
    final media = extra['media'];
    _require(
      quote == null ||
          (reply != null &&
              quote is String &&
              quote.trim().isNotEmpty &&
              quote.length <= 1024),
    );
    _require(
      media == null ||
          (media is _Map && utf8.encode(jsonEncode(media)).length <= 12288),
    );
  }
}

extension SecureActions on SecureDm {
  Future<void> markRead(int through) => _run(() async {
    if (!readable || through != revision || unread == 0) return;
    _data['read_through'] = through;
    _data['unread'] = 0;
    await _save();
  }, requiresExchange: false);

  Future<void> _change(SecureText target, String action, Object? value) async {
    if (target.id == null ||
        target.deleted ||
        (!target.mine && (action == 'edit' || action == 'delete'))) {
      throw const _ObsoleteAction();
    }
    final data = <String, dynamic>{
      'action': action,
      'target': target.id,
      'value': value,
    };
    _validateExtra(data, null);
    await _sendApp(
      'Действие с сообщением · нужен GRChat R3.2',
      target: target,
      extra: data,
    );
  }

  Future<void> edit(SecureText item, String text) =>
      _change(item, 'edit', text);
  Future<void> delete(SecureText item) => _change(item, 'delete', null);
  Future<void> react(SecureText item, String? reaction) =>
      _change(item, 'react', reaction);
  Future<void> setPinned(SecureText item, bool pinned) =>
      _change(item, 'pin', pinned);

  Future<void> forwardText(SecureText item, SecureDm destination) async {
    if (!readable ||
        destination.dmId == dmId ||
        destination.accountId != accountId ||
        destination.phase != SecurePhase.protected ||
        item.media != null ||
        item.deleted ||
        !await containsMessage(item)) {
      throw const _ObsoleteAction();
    }
    // Re-encrypt as an independent copy. Never transfer the original's ID,
    // reply, media key, identity or source-group metadata.
    await destination.send(item.text);
  }

  Future<void> sendCall(Map<String, dynamic> signal) =>
      _sendApp('Сигнал звонка · нужен GRChat R3.2', extra: {'call': signal});

  Future<Uint8List> exportCallKey(String callId) async {
    late Uint8List key;
    if (callId.trim().isEmpty || callId.length > 128) {
      throw const _ObsoleteAction();
    }
    await _run(() async {
      await _sync();
      if (_phase != SecurePhase.protected || pending) {
        throw const _ObsoleteAction();
      }
      await _checkRoster();
      key = await _engine!.exportSecret(
        groupIdBytes: _gid,
        label: 'grchat/secure-call/v1',
        context: utf8.encode(jsonEncode([dmId, groupId, epoch, callId])),
        keyLength: 32,
      );
      if (_closed || key.length != 32) {
        key.fillRange(0, key.length, 0);
        throw const _ObsoleteAction();
      }
    });
    return key;
  }

  Future<Map<String, dynamic>> mediaRequest(
    String type,
    Map<String, dynamic> fields,
  ) async {
    if (!supportsMedia ||
        !const {
          'secure_blob_put',
          'secure_blob_get',
          'secure_blob_cancel',
        }.contains(type) ||
        fields.keys.any(
          (key) => !const {
            'blob_id',
            'upload_id',
            'payload',
            'part',
            'sender_device_id',
          }.contains(key),
        )) {
      throw GrchatException('UNSUPPORTED_FORMAT');
    }
    final identity = (groupId, deviceId, peerDevice);
    final response = await _call(type, {
      ...fields,
      'device_id': deviceId,
      'peer_device_id': peerDevice,
      'group_id': groupId,
      'format': 'mls1',
    });
    if (!supportsMedia || identity != (groupId, deviceId, peerDevice)) {
      throw GrchatException('DEVICE_CHANGED');
    }
    return response;
  }

  Future<void> _applyAction(_Map data, bool mine) async {
    final target = data['target'] as String;
    final value = data['value'];
    bool change(_Map item) {
      if (item['deleted'] == true) return false;
      final author = item['mine'] == mine;
      switch (data['action']) {
        case 'edit':
          if (!author) return false;
          item['text'] = value;
          item['edited'] = true;
        case 'delete':
          if (!author) return false;
          final seq = item['seq'] as int? ?? 0;
          if (!mine &&
              seq > readThrough &&
              (_data['unread'] as int? ?? 0) > 0) {
            _data['unread'] = (_data['unread'] as int) - 1;
          }
          item
            ..clear()
            ..addAll({
              'id': target,
              'mine': mine,
              'deleted': true,
              'text': '',
              'seq': seq,
            });
        case 'react':
          item[mine ? 'my_reaction' : 'peer_reaction'] = value;
        case 'pin':
          item['pinned'] = value;
        default:
          return false;
      }
      return true;
    }

    await _mutateRecord(target, change);
  }
}
