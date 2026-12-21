part of 'redesign_demo_data.dart';

/// Explicitly opt in before login. The regular demo retains its old capabilities.
/// The caller provides a synthetic PNG. No file or network access occurs here.
extension DemoMoments on DemoConnection {
  void enableDemoMoments({
    required Uint8List image,
    Duration lifetime = const Duration(hours: 23, minutes: 40),
  }) {
    if (image.isEmpty ||
        image.length > 2 * 1024 * 1024 ||
        lifetime <= Duration.zero ||
        lifetime > const Duration(hours: 24)) {
      throw ArgumentError('Invalid synthetic fixture');
    }
    _demoMoments?.dispose();
    _demoMoments = _DemoMoments(this, image, lifetime);
  }

  /// For synthetic tests only. Never used by a production transport.
  void revokeDemoMoments() => _demoMoments?.revoke();
}

class _DemoMoments {
  _DemoMoments(this.owner, Uint8List picture, Duration lifetime) {
    final date = DateTime.now()
        .toUtc()
        .add(lifetime)
        .subtract(const Duration(hours: 24));
    for (final (id, kind, text) in const [
      ('demo-status', 'status', 'Сегодня работаю над новым проектом'),
      ('demo-view', 'story', 'Северный маршрут'),
    ]) {
      final story = kind == 'story';
      _items[id] = {
        'id': id,
        'author_id': 'lena',
        'nick': 'Лена',
        'mine': false,
        'audience': 'friends',
        'text': text,
        'kind': kind,
        'version': 1,
        'hours': 24,
        'size_bytes': story ? picture.length : 0,
        if (story) ...{
          'mime': 'image/png',
          'sha256': sha256.convert(picture).toString(),
        },
        'created_at': date.toIso8601String(),
        'expires_at': date.add(const Duration(hours: 24)).toIso8601String(),
      };
    }
    _files['demo-view'] = Uint8List.fromList(picture);
  }

  final DemoConnection owner;
  final _items = <String, _Json>{};
  final _files = <String, Uint8List>{};
  final _drafts = <String, _Json>{};
  final _received = <String, int>{};
  static const _refused = {'type': 'error', 'code': 'BAD_REQUEST'};
  static const _conflict = {'type': 'error', 'code': 'CONFLICT'};
  static const _missing = {'type': 'error', 'code': 'NOT_FOUND'};
  static const _part = 24576;

  void _changed({bool privacy = true}) {
    if (!owner._events.isClosed) {
      owner._events.add({'type': 'moments_changed', 'privacy': privacy});
    }
  }

  void _drop(String id) {
    _items.remove(id);
    _drafts.remove(id);
    _received.remove(id);
    final bytes = _files.remove(id);
    bytes?.fillRange(0, bytes.length, 0);
  }

  void revoke() {
    for (final id in _items.keys.toList()) {
      if (_items[id]!['mine'] == false) _drop(id);
    }
    _changed();
  }

  void dispose() {
    for (final id in {..._items.keys, ..._drafts.keys}) {
      _drop(id);
    }
  }

  int _remaining(_Json row) =>
      DateTime.parse(row['expires_at'] as String)
          .difference(DateTime.now().toUtc())
          .inMilliseconds;

  bool _allowed(_Json row) =>
      row['mine'] == true ||
      (!owner._demoBlocked.contains(row['author_id']) &&
          owner._demoSocial.edges.any(
            (edge) =>
                edge['user_id'] == row['author_id'] &&
                edge['kind'] == 'friend' &&
                edge['status'] == 'accepted',
          ));

  _Json _view(_Json row) => {...row, 'expires_in_ms': _remaining(row)};

  _Json? command(String verb, _Json fields) {
    if (!verb.startsWith('moment_')) return null;
    _Json ok([_Json data = const {}]) => {'type': '${verb}_ok', ...data};
    for (final record in [..._items.values, ..._drafts.values]) {
      if (_remaining(record) <= 0) _drop(record['id'] as String);
    }
    final id = fields['id'] as String? ?? '';
    final index = fields['index'] as int? ?? -1;
    final row = _items[id];
    final draft = _drafts[id];
    switch (verb) {
      case 'moment_page':
        return ok({
          'items': [
            for (final entry in _items.values.toList().reversed)
              if (_allowed(entry) &&
                  (!fields.containsKey('kind') ||
                      fields['kind'] == entry['kind']) &&
                  (!fields.containsKey('profile_id') ||
                      fields['profile_id'] == entry['author_id']))
                _view(entry),
          ],
        });
      case 'moment_begin':
        final size = fields['size_bytes'] as int;
        final mime = fields['mime'];
        final photo = mime == 'image/png' && size > 0 && size <= 2097152;
        final video =
            mime == 'video/mp4' &&
            fields['kind'] == 'story' &&
            fields['original_video_confirmed'] == true &&
            size > 0 &&
            size <= 8388608;
        final status =
            mime == null &&
            size == 0 &&
            fields['kind'] == 'status' &&
            (fields['text'] as String).trim().isNotEmpty;
        if (!(photo || video || status) ||
            !const {'self', 'friends'}.contains(fields['audience']) ||
            !const {1, 6, 12, 24}.contains(fields['hours'])) {
          return _refused;
        }
        if (_drafts.length >= 2 ||
            _items.values.where((e) => e['mine'] == true).length +
                    _drafts.length >=
                12 ||
            _files.entries
                    .where((e) => e.key != 'demo-view')
                    .fold<int>(size, (total, e) => total + e.value.length) >
                25165824) {
          return {'type': 'error', 'code': 'LIMIT_REACHED'};
        }
        final key = owner._id('demo-moment');
        _drafts[key] = {
          'id': key,
          'author_id': DemoConnection.selfId,
          'nick': DemoConnection.selfName,
          'version': 1,
          'mine': true,
          for (final field in [
            'kind',
            'audience',
            'text',
            'hours',
            'mime',
            'sha256',
            'size_bytes',
          ])
            if (fields.containsKey(field)) field: fields[field],
          'expires_at': DateTime.now()
              .toUtc()
              .add(const Duration(minutes: 15))
              .toIso8601String(),
        };
        _received[key] = 0;
        _files[key] = Uint8List(size);
        return ok({'id': key, 'part_bytes': _part});
      case 'moment_put':
        if (draft == null) return _missing;
        final offset = _received[id]!;
        final bytes = _files[id]!;
        if (offset >= bytes.length || index * _part != offset) return _conflict;
        final chunk = base64Decode(fields['data'] as String);
        if (chunk.length != (bytes.length - offset).clamp(0, _part)) {
          return _refused;
        }
        bytes.setRange(offset, offset + chunk.length, chunk);
        _received[id] = offset + chunk.length;
        return ok({'received': _received[id]});
      case 'moment_abort':
        if (draft == null) return _missing;
        _drop(id);
        return ok();
      case 'moment_publish':
        if (draft == null) return _missing;
        final bytes = _files[id]!;
        if (_received[id] != bytes.length ||
            (bytes.isNotEmpty &&
                sha256.convert(bytes).toString() != draft['sha256'])) {
          return _refused;
        }
        if (draft['kind'] == 'status') {
          final old = _items.values
              .where((e) => e['kind'] == 'status' && e['mine'] == true)
              .firstOrNull;
          if (old?['id'] != fields['replaces'] ||
              old?['version'] != fields['replaces_version']) {
            return _conflict;
          }
          if (old != null) _drop(old['id'] as String);
        }
        final now = DateTime.now().toUtc();
        draft['created_at'] = now.toIso8601String();
        draft['expires_at'] = now
            .add(Duration(hours: draft['hours'] as int))
            .toIso8601String();
        _items[id] = draft;
        _drafts.remove(id);
        _received.remove(id);
        _changed();
        return ok({'item': _view(draft)});
    }
    if (row == null || !_allowed(row) || row['version'] != fields['version']) {
      return _missing;
    }
    switch (verb) {
      case 'moment_get':
        return ok({'item': _view(row)});
      case 'moment_read':
        final bytes = _files[id];
        final start = index * _part;
        if (bytes == null || start < 0 || start >= bytes.length) {
          return _missing;
        }
        return ok({
          'data': base64Encode(
            Uint8List.sublistView(
              bytes,
              start,
              (start + _part).clamp(start, bytes.length),
            ),
          ),
          'index': index,
          'expires_in_ms': _remaining(row),
        });
      case 'moment_delete':
        if (row['mine'] != true) return _missing;
        _drop(id);
        _changed();
        return ok();
      case 'moment_edit':
        if (row['mine'] != true || row['kind'] != 'status') return _missing;
        row['text'] = fields['text'];
        row['audience'] = fields['audience'];
        row['version'] = (row['version'] as int) + 1;
        _changed();
        return ok({'item': _view(row)});
      case 'moment_react':
      case 'moment_reply':
        if (row['mine'] == true || row['kind'] != 'story') return _missing;
        if (verb == 'moment_react') {
          row['my_reaction'] = fields['reaction'];
          _changed(privacy: false);
          return ok();
        }
        final dm = row['author_id'] as String;
        if (owner._blockedDirect(dm) || fields.containsKey('dm_id')) {
          return _missing;
        }
        final now = DateTime.now();
        final message = _message(
          owner._id('message'),
          DemoConnection.selfId,
          fields['text'] as String,
          dm,
          now.hour,
          now.minute,
          direct: true,
        )..['created_at'] = now.toUtc().toIso8601String();
        (owner._messages[dm] ??= []).add(message);
        owner._events.add({...message, 'type': 'message_new'});
        return ok({'dm_id': dm});
    }
    return _refused;
  }
}
