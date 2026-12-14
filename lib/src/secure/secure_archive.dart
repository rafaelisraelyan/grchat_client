part of 'secure_dm.dart';

typedef PrivateMatches = ({
  List<SecureText> items,
  List<int> positions,
  int matches,
  int available,
});

/// The head and page key live in the same DPAPI record as the MLS cursor.
/// Write immutable authenticated pages before advancing that record. There
/// is no persistent plaintext index and no access to the MLS SQLCipher schema.
extension _LocalArchive on SecureDm {
  static final _cipher = AesGcm.with256bits();
  File _pageFile(String id) {
    _require(RegExp(r'^[0-9a-f-]{36}$').hasMatch(id));
    return File('${_vault.directory.path}/${_vault.key}_${deviceId}_$id.page');
  }

  List<int> _bindingFor(String id) =>
      utf8.encode(jsonEncode(['grchat.history.1', _vault.key, deviceId, id]));

  Future<void> _spill(List<dynamic> history) async {
    if (history.length <= 64) return;
    _data['head'] = await _writePage(
      history.take(32).toList(),
      _data['head'] as String?,
    );
    _data['archived'] = (_data['archived'] as int? ?? 0) + 32;
    history.removeRange(0, 32);
  }

  Future<String> _writePage(List<dynamic> items, String? previous) async {
    final id = newClientRequestId();
    if (_data['archive_key'] == null) {
      final generated = await _cipher.newSecretKey();
      try {
        _data['archive_key'] = base64Encode(await generated.extractBytes());
      } finally {
        generated.destroy();
      }
    }
    final key = SecretKey(base64Decode(_data['archive_key'] as String));
    try {
      final body = utf8.encode(
        jsonEncode({'previous': previous, 'items': items}),
      );
      final sealed = await _cipher.encrypt(
        body,
        secretKey: key,
        aad: _bindingFor(id),
      );
      final file = _pageFile(id);
      await file.create(exclusive: true);
      await file.writeAsBytes(sealed.concatenation(), flush: true);
      return id;
    } finally {
      key.destroy();
    }
  }

  // Copy on write. Old pages stay valid until _receive saves the new cursor
  // and head in one vault write. Keep only page IDs in memory while walking.
  Future<void> _mutateRecord(String target, bool Function(_Map) change) async {
    _Map? find(List rows) =>
        rows.cast<_Map>().where((r) => r['id'] == target).firstOrNull;
    final live = find(_data['history'] as List? ?? const []);
    if (live != null) {
      change(live);
      return;
    }
    var page = _data['head'] as String?;
    var left = _data['archived'] as int? ?? 0;
    final newer = <String>[];
    while (page != null && left >= 32) {
      final body = await _readPage(page);
      final rows = body['items'] as List;
      _require(rows.length == 32);
      final item = find(rows);
      final previous = body['previous'] as String?;
      if (item != null) {
        if (!change(item)) return;
        var head = await _writePage(rows, previous);
        for (final id in newer.reversed) {
          final next = await _readPage(id);
          head = await _writePage(next['items'] as List, head);
        }
        _data['head'] = head;
        _obsoletePages.addAll([...newer, page]);
        return;
      }
      newer.add(page);
      page = previous;
      left -= 32;
    }
  }

  Future<_Map> _readPage(String id) async {
    final file = _pageFile(id);
    _require(await file.length() <= 1024 * 1024);
    final box = SecretBox.fromConcatenation(
      await file.readAsBytes(),
      nonceLength: 12,
      macLength: 16,
    );
    final key = SecretKey(base64Decode(_data['archive_key'] as String));
    try {
      final bytes = await _cipher.decrypt(
        box,
        secretKey: key,
        aad: _bindingFor(id),
      );
      return jsonDecode(utf8.decode(bytes)) as _Map;
    } finally {
      key.destroy();
    }
  }

  Future<void> _removeLocalFiles(String id) async {
    // Drop keys first. Unlink only our device's files, never a shared vault.
    final db = _vault.database(id);
    final prefix = '${_vault.key}_${id}_';
    await for (final entry in _vault.directory.list(followLinks: false)) {
      if (entry is! File) continue;
      final name = entry.uri.pathSegments.last;
      if ((name.startsWith(prefix) && name.endsWith('.page')) ||
          [
            db,
            '$db-wal',
            '$db-shm',
            '$db-journal',
          ].map((p) => File(p).uri).contains(entry.uri)) {
        await entry.delete();
      }
    }
  }
}

extension LocalPrivateSearch on SecureDm {
  Future<int?> positionOf(String id) async {
    final at = revision;
    var position = 0;
    for (final m in messages.reversed) {
      if (m.id == id) return position;
      position++;
    }
    String? page = _data['head'] as String?;
    var remaining = _data['archived'] as int? ?? 0;
    while (page != null && remaining >= 32 && !_closed && readable) {
      final data = await _readPage(page);
      if (_closed || !readable || at != revision) return null;
      for (final item in (data['items'] as List).cast<_Map>().reversed) {
        if (item['id'] == id) return position;
        position++;
      }
      remaining -= 32;
      page = data['previous'] as String?;
    }
    return null;
  }

  Future<bool> containsMessage(SecureText value) async {
    if (!readable || value.id == null) return false;
    bool matches(SecureText item) =>
        !item.deleted &&
        item.id == value.id &&
        item.mine == value.mine &&
        item.text == value.text;
    if (messages.any(matches)) return true;
    String? page = _data['head'] as String?;
    var remaining = _data['archived'] as int? ?? 0;
    while (page != null && remaining >= 32 && !_closed && readable) {
      final data = await _readPage(page);
      if ((data['items'] as List)
          .cast<_Map>()
          .map(SecureText.fromRecord)
          .any(matches)) {
        return !_closed && readable;
      }
      remaining -= 32;
      page = data['previous'] as String?;
    }
    return false;
  }

  int get available =>
      (_data['archived'] as int? ?? 0) +
      (_data['history'] as List? ?? const []).length;

  /// Newest page first, chronological within the page. A changed cursor or
  /// lost authorization invalidates the entire read, including cached hits.
  Future<PrivateMatches> searchLocal(
    String query, {
    int offset = 0,
    int limit = 48,
    bool Function()? cancelled,
  }) async {
    final position = _cursor;
    final identity = deviceId;
    final total = available;
    final needle = query.trim().toLowerCase();
    _require(offset >= 0 && limit > 0 && limit <= 128);
    void check() => _require(
      !_closed &&
          readable &&
          position == _cursor &&
          identity == deviceId &&
          cancelled?.call() != true,
    );
    check();
    var count = 0;
    var scanned = 0;
    final positions = <int>[];
    final hits = <SecureText>[];
    void collect(Iterable<SecureText> items) {
      for (final item in items) {
        if (needle.isEmpty ||
            (!item.deleted && item.text.toLowerCase().contains(needle))) {
          if (count >= offset && hits.length < limit) {
            hits.add(item);
            positions.add(scanned);
          }
          count++;
        }
        scanned++;
      }
    }

    collect(messages.reversed);
    String? page = _data['head'] as String?;
    var remaining = _data['archived'] as int? ?? 0;
    while (page != null && (needle.isNotEmpty || hits.length < limit)) {
      check();
      _require(remaining >= 32);
      final data = await _readPage(page);
      check();
      final rows = (data['items'] as List).cast<_Map>();
      _require(rows.length == 32);
      collect(rows.reversed.map(SecureText.fromRecord));
      page = data['previous'] as String?;
      remaining -= 32;
    }
    if (page == null) _require(remaining == 0);
    check();
    return (
      items: hits.reversed.toList(),
      positions: positions.reversed.toList(),
      matches: needle.isEmpty ? total : count,
      available: total,
    );
  }
}
