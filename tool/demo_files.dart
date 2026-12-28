part of 'redesign_demo_data.dart';

/// All staged bytes, cursors and receipts belong to this offline connection.
class _DemoFileState {
  static const capacity = 64 * 1024 * 1024;
  int reserved = 0;
  final reads = <String, ({String file, int next})>{};
  final receipts = <String, ({String fingerprint, _Json response})>{};
  final uploads = <String, ({String file, String fingerprint})>{};
  final timers = <String, Timer>{};

  void dispose() {
    for (final timer in timers.values) {
      timer.cancel();
    }
    timers.clear();
    reads.clear();
  }
}

extension _DemoFiles on DemoConnection {
  static const _badRequest = {'type': 'error', 'code': 'BAD_REQUEST'};
  static const _badIndex = {'type': 'error', 'code': 'BAD_INDEX'};
  static const _limit = {'type': 'error', 'code': 'OPERATION_LIMIT'};
  static const _chunk = DemoConnection._chunkBytes;

  _Json? _fileCommand(String type, _Json fields) {
    switch (type) {
      case 'attachments_index':
        return _fileIndex(fields);
      case 'file_get':
        return _fileBegin(fields);
      case 'file_read':
        return _readWindow(fields);
      case 'file_cancel':
        _demoFiles.reads.remove(fields['transfer_id']);
        return DemoConnection._ok;
      case 'file_offer':
        return _offerFile(fields);
      case 'file_chunk':
        return _appendChunk(fields);
      case 'file_abort':
        final id = fields['file_id'];
        final entry = _attachments.remove(id);
        if (entry != null) {
          _chunks.remove(id);
          _demoFiles.reserved -= entry['size_bytes'] as int;
          _demoFiles.uploads.removeWhere((_, value) => value.file == id);
        }
        return DemoConnection._ok;
      case 'file_commit':
      case 'file_commit_many':
        return _commitFiles(type, fields);
      case 'post_schedule_create':
      case 'post_schedule_edit':
      case 'post_schedule_list':
      case 'post_schedule_cancel':
        return _queuePost(type, fields);
      default:
        return null;
    }
  }

  _Json _fileIndex(_Json fields) {
    final key = fields['channel_id'] ?? fields['dm_id'];
    final messages = _messages[key] ?? const <_Json>[];
    final kind = fields['kind'] ?? 'all';
    final limit = (fields['limit'] as int? ?? 30).clamp(1, 100);
    final rows = <_Json>[];
    var afterCursor = fields['before_id'] == null;
    for (final message in messages.reversed) {
      if (message['channel_id'] != fields['channel_id'] ||
          message['dm_id'] != fields['dm_id']) {
        continue;
      }
      for (final file
          in (message['attachments'] as List? ?? const []).cast<_Json>()) {
        final id = file['file_id'];
        if (!afterCursor) {
          afterCursor = id == fields['before_id'];
          continue;
        }
        final mime = file['mime'] as String;
        final media = (message['media'] as Map?)?['kind'];
        final gallery =
            media == null &&
            (mime.startsWith('image/') || mime.startsWith('video/'));
        if (kind == 'media' && !gallery || kind == 'files' && gallery) continue;
        if (rows.length == limit) {
          return {'attachments': rows, 'has_more': true};
        }
        rows.add({
          ...file,
          'attachment_id': id,
          'message_id': message['message_id'],
          'author_nick': message['author_nick'],
          'created_at': message['created_at'],
          'message_kind': message['kind'],
          'media_kind': media,
        });
      }
    }
    return {'attachments': rows, 'has_more': false};
  }

  // Pending posts and removed messages must not become readable by file ID.
  Uint8List? _visibleBytes(String id) {
    for (final thread in _messages.values) {
      for (final message in thread) {
        final files = message['attachments'] as List?;
        if (files != null && files.any((a) => a['file_id'] == id)) {
          return _files[id];
        }
      }
    }
    return null;
  }

  _Json _fileBegin(_Json fields) {
    final id = fields['file_id'];
    if (id is! String) return _badRequest;
    final bytes = _visibleBytes(id);
    if (bytes == null || bytes.isEmpty) return DemoConnection._missing;
    final count = (bytes.length + _chunk - 1) ~/ _chunk;
    final transfer = fields['transfer_id'];
    if (transfer != null) {
      if (transfer is! String ||
          transfer.isEmpty ||
          transfer.length > 128 ||
          _demoFiles.reads.containsKey(transfer)) {
        return _badRequest;
      }
      if (_demoFiles.reads.length >= 16) return _limit;
      _demoFiles.reads[transfer] = (file: id, next: 0);
    } else {
      scheduleMicrotask(() {
        if (_events.isClosed) return;
        for (var i = 0; i < count; i++) {
          final start = i * _chunk;
          final end = (start + _chunk).clamp(0, bytes.length);
          _events.add({
            'type': 'file_data',
            'file_id': id,
            'index': i,
            'data': base64Encode(Uint8List.sublistView(bytes, start, end)),
          });
        }
        _events.add({'type': 'file_end', 'file_id': id});
      });
    }
    return {
      'type': 'file_begin',
      'file_id': id,
      'size_bytes': bytes.length,
      'total_chunks': count,
      'mime': _mime[id],
      if (transfer != null) ...{
        'transfer_id': transfer,
        'window': 4,
        'hash': 'sha256',
      },
    };
  }

  _Json _readWindow(_Json fields) {
    final transfer = fields['transfer_id'];
    final cursor = _demoFiles.reads[transfer];
    if (transfer is! String || cursor == null) return DemoConnection._missing;
    final window = fields['window'] ?? 1;
    if (window is! int ||
        cursor.next != fields['index'] ||
        (window != 1 && window != 4)) {
      return _badIndex;
    }
    final bytes = _visibleBytes(cursor.file);
    if (bytes == null) {
      _demoFiles.reads.remove(transfer);
      return DemoConnection._missing;
    }
    final start = cursor.next * _chunk;
    final next = cursor.next + window;
    final end = (next * _chunk).clamp(0, bytes.length);
    final done = end == bytes.length;
    if (done) {
      _demoFiles.reads.remove(transfer);
    } else {
      _demoFiles.reads[transfer] = (file: cursor.file, next: next);
    }
    return {
      'type': 'file_data',
      'transfer_id': transfer,
      'file_id': cursor.file,
      'index': cursor.next,
      'data': base64Encode(Uint8List.sublistView(bytes, start, end)),
      'end': done,
      if (done) 'sha256': sha256.convert(bytes).toString(),
    };
  }

  _Json _offerFile(_Json fields) {
    final length = fields['size_bytes'];
    final name = fields['filename'];
    final mime = fields['mime'];
    final target = fields['channel_id'] ?? fields['dm_id'];
    final thumb = fields['thumbnail_jpeg'];
    final uploadId = fields['upload_id'];
    if (length is! int ||
        length <= 0 ||
        name is! String ||
        name.isEmpty ||
        name.length > 512 ||
        mime is! String ||
        mime.length > 255 ||
        target is! String ||
        target.isEmpty ||
        target.length > 128 ||
        (fields['channel_id'] != null && fields['dm_id'] != null) ||
        thumb != null && (thumb is! String || thumb.length > 256 * 1024) ||
        uploadId != null && (uploadId is! String || uploadId.length > 128)) {
      return _badRequest;
    }
    final details = <String, dynamic>{
      'filename': name,
      'mime': mime,
      'size_bytes': length,
      'thumbnail_jpeg': ?thumb,
      'channel_id': ?fields['channel_id'],
      'dm_id': ?fields['dm_id'],
      'media': ?fields['media'],
    };
    final previous = _demoFiles.uploads[uploadId];
    final encoded = utf8.encode(jsonEncode(details));
    if (encoded.length > 300 * 1024) return _badRequest;
    final fingerprint = sha256.convert(encoded).toString();
    if (previous != null && previous.fingerprint != fingerprint) {
      return _badRequest;
    }
    final id = previous?.file ?? _id('file');
    if (previous == null) {
      if (_attachments.length >= 16 ||
          _files.length >= 256 ||
          _demoFiles.reserved + length > _DemoFileState.capacity) {
        return const {'type': 'error', 'code': 'QUOTA_EXCEEDED'};
      }
      _demoFiles.reserved += length;
      _chunks[id] = BytesBuilder(copy: false);
      _attachments[id] = details;
      if (uploadId is String) {
        _demoFiles.uploads[uploadId] = (file: id, fingerprint: fingerprint);
      }
    }
    return {
      'type': 'file_accepted',
      'file_id': id,
      'media_v': 1,
      'chunk_size': _chunk,
      'received_bytes': _chunks[id]?.length ?? length,
      'committed': _files.containsKey(id),
    };
  }

  _Json _appendChunk(_Json fields) {
    final id = fields['file_id'];
    final chunks = _chunks[id];
    final entry = _attachments[id];
    if (entry == null || chunks == null) return DemoConnection._missing;
    final encoded = fields['data'];
    final expected = ((entry['size_bytes'] as int) - chunks.length).clamp(
      0,
      _chunk,
    );
    if (fields['index'] != chunks.length ~/ _chunk ||
        expected == 0 ||
        encoded is! String ||
        encoded.length != (expected + 2) ~/ 3 * 4) {
      return _badIndex;
    }
    try {
      final bytes = base64Decode(encoded);
      if (bytes.length != expected) return _badIndex;
      chunks.add(bytes);
    } on FormatException {
      return _badRequest;
    }
    return {
      'type': 'file_ack',
      'file_id': id,
      'index': fields['index'],
      'received_bytes': chunks.length,
    };
  }

  // Validate the entire batch before moving any staged bytes or publishing.
  _Json _commitFiles(String type, _Json fields) {
    final raw = type == 'file_commit'
        ? [fields['file_id']]
        : fields['file_ids'];
    if (raw is! List ||
        raw.isEmpty ||
        raw.length > 5 ||
        raw.any((v) => v is! String || v.length > 128) ||
        raw.toSet().length != raw.length) {
      return _badRequest;
    }
    final ids = raw.cast<String>();
    final text = fields['text'] ?? '';
    if (text is! String || text.length > 65536) return _badRequest;
    final silent = fields['silent'] == true;
    final signature = sha256
        .convert(
          utf8.encode(
            jsonEncode([
              type,
              ids,
              text,
              silent,
              fields['channel_id'],
              fields['schedule_id'],
              fields['publish_at'],
            ]),
          ),
        )
        .toString();
    final receipt = _demoFiles.receipts[ids.first];
    if (receipt != null) {
      return receipt.fingerprint == signature ? receipt.response : _badRequest;
    }
    final first = _attachments[ids.first];
    const lost = {'type': 'error', 'code': 'UPLOAD_LOST'};
    if (first == null) return lost;
    if (_blockedDirect(first['dm_id'])) return DemoConnection._denied;
    final files = <_Json>[];
    for (final id in ids) {
      final item = _attachments[id];
      final chunks = _chunks[id];
      if (item == null ||
          chunks == null ||
          chunks.length != item['size_bytes']) {
        return lost;
      }
      if (item['channel_id'] != first['channel_id'] ||
          item['dm_id'] != first['dm_id']) {
        return _badRequest;
      }
      final media = item['media'];
      if (media != null) {
        if (ids.length != 1 || type != 'file_commit' || media is! Map) {
          return _badRequest;
        }
        if (sha256.convert(chunks.toBytes()).toString() != media['sha256']) {
          return const {'type': 'error', 'code': 'BAD_DIGEST'};
        }
      }
      files.add({
        'file_id': id,
        'filename': item['filename'],
        'mime': item['mime'],
        'size_bytes': item['size_bytes'],
        'thumbnail_jpeg': ?item['thumbnail_jpeg'],
      });
    }
    final scheduled = type == 'post_schedule_create';
    if (scheduled &&
        (fields['channel_id'] != first['channel_id'] ||
            first['channel_id'] == null)) {
      return _badRequest;
    }
    if (_demoFiles.receipts.length >= 256) return _limit;
    final response = scheduled
        ? _queuePost(type, fields, files: files)
        : _publishFiles({
            'channel_id': ?first['channel_id'],
            'dm_id': ?first['dm_id'],
            'attachments': files,
            'media': ?first['media'],
            'text': text,
            'silent': silent,
          });
    if (response['type'] == 'error') return response;
    for (final id in ids) {
      _mime[id] = _attachments.remove(id)!['mime'] as String;
      _files[id] = _chunks.remove(id)!.takeBytes();
    }
    final result = type == 'file_commit' && fields['reliable'] != true
        ? <String, dynamic>{
            ...response,
            'type': 'file_done',
            'file_id': ids.first,
          }
        : response;
    _demoFiles.receipts[ids.first] = (fingerprint: signature, response: result);
    return result;
  }

  _Json _publishFiles(_Json entry) {
    final now = DateTime.now().toUtc();
    final key = (entry['channel_id'] ?? entry['dm_id']) as String;
    final message =
        _message(
          _id('message'),
          DemoConnection.selfId,
          entry['text'] as String,
          key,
          now.hour,
          now.minute,
          direct: entry['dm_id'] != null,
          kind: key == 'journal' ? 'post' : 'text',
        )..addAll({
          'created_at': now.toIso8601String(),
          'attachments': ?entry['attachments'],
          'media': ?entry['media'],
          'silent': entry['silent'] == true,
        });
    (_messages[key] ??= []).add(message);
    _events.add({...message, 'type': 'message_new'});
    return {'type': 'message_sent', 'message_id': message['message_id']};
  }

  _Json _queuePost(String type, _Json fields, {List<_Json>? files}) {
    final channel = fields['channel_id'];
    if (channel is! String || channel.isEmpty || channel.length > 128) {
      return _badRequest;
    }
    final rows = _schedule.where((item) => item['channel_id'] == channel);
    if (type == 'post_schedule_list') {
      return {'type': 'post_schedule_list', 'scheduled': rows.toList()};
    }
    if (type == 'post_schedule_create' &&
        fields['file_ids'] != null &&
        files == null) {
      return _commitFiles(type, fields);
    }
    final id = fields['schedule_id'] ?? _id('schedule');
    if (id is! String || id.isEmpty || id.length > 128) return _badRequest;
    final previous = rows
        .where((item) => item['schedule_id'] == id)
        .firstOrNull;
    final key = jsonEncode([channel, id]);
    if (type != 'post_schedule_create' && previous?['status'] != 'pending') {
      return DemoConnection._missing;
    }
    if (type == 'post_schedule_cancel') {
      _demoFiles.timers.remove(key)?.cancel();
      _schedule.remove(previous);
      for (final file in (previous!['attachments'] as List? ?? const [])) {
        final fileId = file['file_id'];
        _mime.remove(fileId);
        _demoFiles.reserved -= _files.remove(fileId)?.length ?? 0;
      }
      return DemoConnection._ok;
    }
    final time = fields['publish_at'];
    final text = fields['text'] ?? '';
    if (text is! String ||
        text.length > 65536 ||
        time is! String ||
        time.length > 64) {
      return _badRequest;
    }
    final row = <String, dynamic>{
      'schedule_id': id,
      'channel_id': channel,
      'author_id': DemoConnection.selfId,
      'text': text,
      'publish_at': time,
      'status': 'pending',
      'silent': fields['silent'] ?? previous?['silent'] ?? false,
      'attachments': ?files ?? previous?['attachments'],
    };
    if (type == 'post_schedule_create' && previous != null) {
      if (jsonEncode(previous) != jsonEncode(row)) return _badRequest;
      return {'type': 'post_schedule_saved', 'schedule': previous};
    }
    final date = DateTime.tryParse(time);
    final delay = date?.difference(DateTime.now());
    if (delay == null || delay <= Duration.zero) {
      return const {'type': 'error', 'code': 'BAD_SCHEDULE_TIME'};
    }
    if (previous == null && _schedule.length >= 64) return _limit;
    _demoFiles.timers.remove(key)?.cancel();
    _schedule.remove(previous);
    _schedule.add(row);
    _schedule.sort(
      (a, b) =>
          (a['publish_at'] as String).compareTo(b['publish_at'] as String),
    );
    _armPublication(key, row, delay);
    return {'type': 'post_schedule_saved', 'schedule': row};
  }

  void _resumeDemoFiles() {
    for (final row in _schedule) {
      if (row['status'] != 'pending') continue;
      final key = jsonEncode([row['channel_id'], row['schedule_id']]);
      if (_demoFiles.timers.containsKey(key)) continue;
      final delay = DateTime.parse(row['publish_at'] as String)
          .difference(DateTime.now());
      _armPublication(key, row, delay);
    }
  }

  void _armPublication(String key, _Json row, Duration delay) {
    _demoFiles.timers[key] = Timer(delay, () {
      _demoFiles.timers.remove(key);
      if (_events.isClosed || !_schedule.contains(row)) return;
      final sent = _publishFiles(row);
      row['status'] = 'published';
      row['post_id'] = sent['message_id'];
    });
  }
}
