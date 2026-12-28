part of 'secure_dm.dart';

/// On Windows the plugin protects a shared file with user-scope DPAPI.
/// Serialize writes across processes as well as within a single engine.
class _Vault {
  _Vault(this.directory, this.key, this._lease);

  final Directory directory;
  final String key;
  final RandomAccessFile _lease;
  static const _storage = FlutterSecureStorage(
    wOptions: WindowsOptions(useBackwardCompatibility: false),
  );

  static String _scopeKey(List<String> scope) =>
      'dm_${sha256.convert(utf8.encode(jsonEncode(scope)))}';

  static Future<bool> hasLocalState(Directory app, List<String> scope) =>
      File('${app.path}/mls1/${_scopeKey(scope)}.lock').exists();

  static Future<_Vault> open(Directory app, List<String> scope) async {
    final root = await Directory('${app.path}/mls1').create(recursive: true);
    final key = _scopeKey(scope);
    final lease = await File('${root.path}/$key.lock')
        .open(mode: FileMode.append);
    try {
      await lease.lock(FileLock.exclusive);
      return _Vault(root, key, lease);
    } catch (_) {
      await lease.close();
      rethrow;
    }
  }

  String database(String id) =>
      '${directory.path}/${sha256.convert(utf8.encode(key + id))}.db';

  Future<T> _locked<T>(Future<T> Function() task) async {
    final lock = await File('${directory.path}/vault.lock')
        .open(mode: FileMode.append);
    try {
      await lock.lock(FileLock.blockingExclusive);
      return await task();
    } finally {
      await lock.close();
    }
  }

  Future<_Map> load() => _locked(() async {
    final raw = await _storage.read(key: key);
    return raw == null ? <String, dynamic>{} : jsonDecode(raw) as _Map;
  });

  Future<void> save(_Map state) => _locked(() async {
    final value = jsonEncode(state);
    await _storage.write(key: key, value: value);
    _require(await _storage.read(key: key) == value);
  });

  Future<void> erase() => _locked(() async {
    await _storage.delete(key: key);
    _require(await _storage.read(key: key) == null);
  });

  Future<void> close() => _lease.close();
}
