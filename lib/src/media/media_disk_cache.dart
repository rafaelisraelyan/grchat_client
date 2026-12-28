import 'dart:async';
import 'dart:convert';
import 'dart:io';
import 'dart:math';

import 'package:crypto/crypto.dart';

enum MediaCacheFormat {
  voiceM4a('m4a'),
  musicMp3('mp3'),
  musicWav('wav'),
  musicOgg('ogg'),
  musicFlac('flac'),
  videoMp4('mp4');

  const MediaCacheFormat(this.extension);

  final String extension;
}

class MediaFileLease {
  MediaFileLease._(this.file, this._onRelease);

  final File file;
  final Future<void> Function() _onRelease;
  Future<void>? _released;

  /// Close the player/decoder before releasing its file.
  Future<void> release() => _released ??= _onRelease();
}

/// Lazily materialized files for playback. The published payload budget is
/// shared across accounts. Staging and any temporary playback fallback are
/// scoped to an active download or lease.
class MediaDiskCache {
  MediaDiskCache({
    required this._root,
    this.maxBytes = 128 * 1024 * 1024,
    this.maxEntries = 512,
    this.ttl = const Duration(days: 7),
    DateTime Function()? clock,
  }) : _clock = clock ?? DateTime.now {
    if (maxBytes < 0 || maxEntries < 0 || ttl.isNegative) {
      throw ArgumentError('Invalid disk media cache limits');
    }
  }

  final Future<Directory> Function() _root;
  final DateTime Function() _clock;
  final int maxBytes;
  final int maxEntries;
  final Duration ttl;

  static final _hashPattern = RegExp(r'^[0-9a-f]{64}$');
  static final _generationPattern = RegExp(r'^[0-9a-f]{32}$');
  static final _entryPattern = RegExp(
    r'^([0-9a-f]{32})-[0-9a-f]{64}\.(m4a|mp4|mp3|wav|ogg|flac)$',
  );
  static final _random = Random.secure();
  static const _sweepInterval = Duration(hours: 1);

  // POSIX advisory locks are process-wide. Cache clients in the same isolate
  // share one gate and one pin descriptor per path, then use lock files to
  // coordinate with other app processes.
  static final _metadataTails = <String, Future<void>>{};
  static final _pins = <String, _FilePin>{};
  static final _staging = <String>{};

  final _downloads = <String, Future<void>>{};
  late final Future<Directory> _directory = _root().then(
    (directory) => Directory.fromUri(directory.absolute.uri.normalizePath()),
  );
  DateTime? _lastSweep;

  /// [download] must close [File] and validate the attachment's SHA-256
  /// before completing successfully, as FileApi.downloadMedia does.
  /// This cache checks its exact size and publishes it without another copy.
  Future<MediaFileLease> acquire({
    required String accountId,
    required String attachmentId,
    required String sha256,
    required int sizeBytes,
    required MediaCacheFormat format,
    required Future<void> Function(File target) download,
  }) async {
    final (scope, identity) = _attachmentKey(
      accountId,
      attachmentId,
      sha256,
      sizeBytes,
      format,
    );
    while (true) {
      final prepared = await _withMetadata((root) async {
        await _sweepIfDue(root);
        final account = Directory.fromUri(root.uri.resolve('$scope/'));
        await _checkAccountDirectory(account);
        await account.create();
        final generation = await _generation(account);
        final file = File.fromUri(
          account.uri.resolve('$generation-$identity.${format.extension}'),
        );
        final cached = await _openCached(file, sizeBytes, account, generation);
        return (
          cached: cached,
          account: account,
          file: file,
          generation: generation,
        );
      });
      if (prepared.cached case final cached?) return cached;

      final downloadKey = _pathKey(prepared.file.path);
      final pending = _downloads[downloadKey];
      if (pending != null) {
        await pending;
        continue;
      }
      final settled = Completer<void>();
      _downloads[downloadKey] = settled.future;
      try {
        return await _download(
          account: prepared.account,
          destinationFor: () => prepared.file,
          generation: prepared.generation,
          sizeBytes: sizeBytes,
          format: format,
          download: download,
        );
      } finally {
        _downloads.remove(downloadKey);
        settled.complete();
      }
    }
  }

  /// Ordinary audio has no digest in message metadata. The addressed
  /// transfer verifies its final block before returning the SHA-256 of
  /// the closed staging file. Pin the account generation *before* I/O so
  /// clearAccount can retire that generation while the network is busy.
  Future<({MediaFileLease lease, String sha256})> acquireAudio({
    required String accountId,
    required String attachmentId,
    required int sizeBytes,
    required MediaCacheFormat format,
    required Future<String> Function(File target) download,
  }) async {
    if (accountId.isEmpty ||
        attachmentId.isEmpty ||
        sizeBytes <= 0 ||
        format == MediaCacheFormat.videoMp4) {
      throw ArgumentError('Invalid audio cache key');
    }
    final (account, generation) = await _withMetadata((root) async {
      await _sweepIfDue(root);
      final directory = Directory.fromUri(
        root.uri.resolve('${_key(accountId)}/'),
      );
      await _checkAccountDirectory(directory);
      await directory.create();
      return (directory, await _generation(directory));
    });
    late String digest;
    final lease = await _download(
      account: account,
      generation: generation,
      sizeBytes: sizeBytes,
      format: format,
      download: (target) async => digest = await download(target),
      destinationFor: () {
        final (_, identity) = _attachmentKey(
          accountId,
          attachmentId,
          digest,
          sizeBytes,
          format,
        );
        return File.fromUri(
          account.uri.resolve('$generation-$identity.${format.extension}'),
        );
      },
    );
    return (lease: lease, sha256: digest);
  }

  /// Returns an existing lease without starting or waiting for a download.
  Future<MediaFileLease?> acquireCached({
    required String accountId,
    required String attachmentId,
    required String sha256,
    required int sizeBytes,
    required MediaCacheFormat format,
  }) {
    final (scope, identity) = _attachmentKey(
      accountId,
      attachmentId,
      sha256,
      sizeBytes,
      format,
    );
    return _withMetadata((root) async {
      final account = Directory.fromUri(root.uri.resolve('$scope/'));
      await _checkAccountDirectory(account);
      if (!await account.exists()) return null;
      final generation = await _generation(account);
      final file = File.fromUri(
        account.uri.resolve('$generation-$identity.${format.extension}'),
      );
      return _openCached(file, sizeBytes, account, generation);
    });
  }

  static (String, String) _attachmentKey(
    String accountId,
    String attachmentId,
    String sha256,
    int sizeBytes,
    MediaCacheFormat format,
  ) {
    final digest = sha256.toLowerCase();
    if (accountId.isEmpty ||
        attachmentId.isEmpty ||
        !_hashPattern.hasMatch(digest) ||
        sizeBytes <= 0) {
      throw ArgumentError('Invalid media cache key');
    }
    final scope = _key(accountId);
    final identity = _key(
      jsonEncode([attachmentId, digest, sizeBytes, format.extension]),
    );
    return (scope, identity);
  }

  /// Publishes a shared limit under the metadata lock. Active files are
  /// reclaimed when their holders release the last lease.
  Future<void> resize(int bytes) {
    if (bytes < 0) throw ArgumentError.value(bytes, 'bytes');
    return _withMetadata((root) async {
      final next = File.fromUri(root.uri.resolve('.budget-next'));
      final pending = File.fromUri(root.uri.resolve('.budget-trim'));
      await next.writeAsString('$bytes', flush: true);
      await pending.create();
      await next.rename(File.fromUri(root.uri.resolve('.budget')).path);
      await _finishResize(root);
    });
  }

  Future<void> _finishResize(Directory root) async {
    final pending = File.fromUri(root.uri.resolve('.budget-trim'));
    if (await pending.exists() &&
        await _makeRoom(root, bytesToAdd: 0, entriesToAdd: 0)) {
      await _deleteFile(pending);
    }
  }

  Future<int> _budget(Directory root) async {
    final file = File.fromUri(root.uri.resolve('.budget'));
    if (!await file.exists()) return maxBytes;
    final bytes = int.tryParse(await file.readAsString());
    return bytes == null || bytes < 0 ? maxBytes : bytes;
  }

  /// Existing decoders keep their leases. Later acquires use the new
  /// generation and never republish an in-flight download from the old one.
  Future<void> clearAccount(String accountId) {
    if (accountId.isEmpty) throw ArgumentError.value(accountId, 'accountId');
    return _withMetadata((root) async {
      await _sweepIfDue(root);
      final account = Directory.fromUri(
        root.uri.resolve('${_key(accountId)}/'),
      );
      await _checkAccountDirectory(account);
      if (!await account.exists()) return;
      await _newGeneration(account);
      final obsolete = await _entries(account, '');
      for (final entry in obsolete) {
        await _tryDelete(entry.file);
      }
      await _cleanupStages(account);
    });
  }

  Future<MediaFileLease> _download({
    required Directory account,
    required File Function() destinationFor,
    required String generation,
    required int sizeBytes,
    required MediaCacheFormat format,
    required Future<void> Function(File target) download,
  }) async {
    final stage = await _withMetadata((_) async {
      final directory = await account.createTemp('stage-');
      try {
        final lock = await _lock(_stageLock(directory), FileLock.exclusive);
        _staging.add(_pathKey(directory.path));
        return _Stage(directory, lock);
      } catch (_) {
        await _deleteDirectory(directory);
        rethrow;
      }
    });
    final staged = File.fromUri(
      stage.directory.uri.resolve('clip.${format.extension}'),
    );
    var keepStage = false;
    try {
      await download(staged);
      if (await staged.length() != sizeBytes) {
        throw const FormatException('Downloaded media has the wrong size');
      }
      return await _withMetadata((root) async {
        if (await _generation(account) == generation) {
          final destination = destinationFor();
          final existing = await _openCached(
            destination,
            sizeBytes,
            account,
            generation,
          );
          if (existing != null) return existing;

          final destinationFree =
              !await destination.exists() || await _tryDelete(destination);
          if (destinationFree &&
              await _makeRoom(root, bytesToAdd: sizeBytes, entriesToAdd: 1)) {
            await staged.setLastModified(_clock());
            final file = await staged.rename(destination.path);
            return _lease(file, account, generation);
          }
        }
        keepStage = true;
        return MediaFileLease._(
          staged,
          () => _withMetadata((_) => _removeStage(stage)),
        );
      });
    } finally {
      if (!keepStage) await _withMetadata((_) => _removeStage(stage));
    }
  }

  Future<MediaFileLease?> _openCached(
    File file,
    int sizeBytes,
    Directory account,
    String generation,
  ) async {
    if (await FileSystemEntity.type(file.path, followLinks: false) !=
        FileSystemEntityType.file) {
      return null;
    }
    final stat = await file.stat();
    if (stat.type != FileSystemEntityType.file ||
        stat.size != sizeBytes ||
        _isExpired(stat.modified)) {
      return null;
    }
    try {
      await file.setLastModified(_clock());
    } on FileSystemException {
      // Some native players share read access without allowing metadata writes.
    }
    return _lease(file, account, generation);
  }

  Future<MediaFileLease> _lease(
    File file,
    Directory account,
    String generation,
  ) async {
    final key = _pathKey(file.path);
    final pin = _pins[key] ??= _FilePin(
      await _lock(_entryLock(file), FileLock.shared),
    );
    pin.readers++;
    return MediaFileLease._(
      file,
      () => _withMetadata((root) async {
        if (--pin.readers > 0) return;
        _pins.remove(key);
        await pin.lock.close();
        if (await _generation(account) != generation ||
            _isExpired((await file.stat()).modified)) {
          await _tryDelete(file);
        }
        await _finishResize(root);
      }),
    );
  }

  Future<void> _sweepIfDue(Directory root) async {
    final now = _clock();
    final last = _lastSweep;
    if (last != null && now.difference(last) < _sweepInterval) return;
    await for (final account in _accounts(root)) {
      await _cleanupStages(account);
    }
    await _makeRoom(root, bytesToAdd: 0, entriesToAdd: 0);
    _lastSweep = now;
  }

  Future<bool> _makeRoom(
    Directory root, {
    required int bytesToAdd,
    required int entriesToAdd,
  }) async {
    final budget = await _budget(root);
    if (bytesToAdd > budget || entriesToAdd > maxEntries) return false;
    final entries = <_CacheEntry>[];
    await for (final account in _accounts(root)) {
      entries.addAll(await _entries(account, await _generation(account)));
    }
    entries.sort((a, b) {
      if (a.obsolete != b.obsolete) return a.obsolete ? -1 : 1;
      return a.modified.compareTo(b.modified);
    });
    var bytes = bytesToAdd;
    var count = entriesToAdd + entries.length;
    for (final entry in entries) {
      bytes += entry.bytes;
    }
    bool hasRoom() => bytes <= budget && count <= maxEntries;
    for (final entry in entries) {
      if (!entry.obsolete && hasRoom()) break;
      if (await _tryDelete(entry.file)) {
        bytes -= entry.bytes;
        count--;
      }
    }
    return hasRoom();
  }

  Stream<Directory> _accounts(Directory root) async* {
    await for (final entity in root.list(followLinks: false)) {
      if (entity is Directory && _hashPattern.hasMatch(_basename(entity))) {
        yield entity;
      }
    }
  }

  Future<List<_CacheEntry>> _entries(
    Directory account,
    String generation,
  ) async {
    final entries = <_CacheEntry>[];
    await for (final entity in account.list(followLinks: false)) {
      if (entity is! File) continue;
      final match = _entryPattern.firstMatch(_basename(entity));
      if (match == null) continue;
      final stat = await entity.stat();
      if (stat.type == FileSystemEntityType.file) {
        entries.add(
          _CacheEntry(
            entity,
            stat.size,
            stat.modified,
            match.group(1) != generation || _isExpired(stat.modified),
          ),
        );
      }
    }
    return entries;
  }

  Future<String> _generation(Directory account) async {
    final state = File.fromUri(account.uri.resolve('.generation'));
    if (await state.exists()) {
      final value = await state.readAsString();
      if (_generationPattern.hasMatch(value)) return value;
    }
    return _newGeneration(account);
  }

  Future<String> _newGeneration(Directory account) async {
    final generation = List.generate(
      16,
      (_) => _random.nextInt(256),
    ).map((byte) => byte.toRadixString(16).padLeft(2, '0')).join();
    final next = File.fromUri(account.uri.resolve('.generation-next'));
    await next.writeAsString(generation, flush: true);
    await next.rename(File.fromUri(account.uri.resolve('.generation')).path);
    return generation;
  }

  bool _isExpired(DateTime modified) => _clock().difference(modified) >= ttl;

  Future<bool> _tryDelete(File file) async {
    if (_pins.containsKey(_pathKey(file.path))) return false;
    final lockFile = _entryLock(file);
    RandomAccessFile? lock;
    try {
      lock = await _lock(lockFile, FileLock.exclusive);
      if (await file.exists()) await file.delete();
    } on FileSystemException {
      return false;
    } finally {
      await lock?.close();
    }
    await _deleteFile(lockFile);
    return true;
  }

  Future<void> _cleanupStages(Directory account) async {
    await for (final directory in account.list(followLinks: false)) {
      if (directory is! Directory ||
          !_basename(directory).startsWith('stage-') ||
          _staging.contains(_pathKey(directory.path))) {
        continue;
      }
      try {
        final abandoned = await _lock(
          _stageLock(directory),
          FileLock.exclusive,
        );
        await abandoned.close();
        await _deleteDirectory(directory);
      } on FileSystemException {
        // A live process owns the staging directory.
      }
    }
  }

  Future<void> _removeStage(_Stage stage) async {
    _staging.remove(_pathKey(stage.directory.path));
    try {
      await stage.lock.close();
    } on FileSystemException {
      // The next sweep checks the filesystem lock before retrying cleanup.
    }
    await _deleteDirectory(stage.directory);
  }

  Future<void> _deleteDirectory(Directory directory) async {
    try {
      // Only delete a cache-owned staging directory. Never follow links.
      await directory.delete(recursive: true);
    } on FileSystemException {
      // A failed cleanup is retried by the next sweep.
    }
  }

  Future<void> _deleteFile(File file) async {
    try {
      await file.delete();
    } on FileSystemException {
      // A missing file or a deferred cleanup does not invalidate a lease.
    }
  }

  Future<T> _withMetadata<T>(Future<T> Function(Directory root) work) async {
    final resolved = await _directory;
    final key = _pathKey(resolved.path);
    final previous = _metadataTails[key];
    final finished = Completer<void>();
    _metadataTails[key] = finished.future;
    try {
      await previous;
      await resolved.create(recursive: true);
      final lock = await _lock(
        File.fromUri(resolved.uri.resolve('.metadata')),
        FileLock.blockingExclusive,
      );
      try {
        return await work(resolved);
      } finally {
        await lock.close();
      }
    } finally {
      if (identical(_metadataTails[key], finished.future)) {
        _metadataTails.remove(key);
      }
      finished.complete();
    }
  }

  static Future<RandomAccessFile> _lock(File source, FileLock mode) async {
    final file = await source.open(mode: FileMode.append);
    try {
      return await file.lock(mode);
    } catch (_) {
      await file.close();
      rethrow;
    }
  }

  static Future<void> _checkAccountDirectory(Directory account) async {
    final type = await FileSystemEntity.type(account.path, followLinks: false);
    if (type != FileSystemEntityType.directory &&
        type != FileSystemEntityType.notFound) {
      throw FileSystemException('Invalid media cache directory', account.path);
    }
  }

  static File _entryLock(File file) => File('${file.path}.pin');
  static File _stageLock(Directory directory) =>
      File.fromUri(directory.uri.resolve('.pin'));
  static String _key(String value) =>
      sha256.convert(utf8.encode(value)).toString();
  static String _basename(FileSystemEntity entity) =>
      entity.uri.pathSegments.lastWhere((segment) => segment.isNotEmpty);
  static String _pathKey(String value) =>
      Platform.isWindows ? value.toLowerCase() : value;
}

class _Stage {
  _Stage(this.directory, this.lock);

  final Directory directory;
  final RandomAccessFile lock;
}

class _FilePin {
  _FilePin(this.lock);

  final RandomAccessFile lock;
  int readers = 0;
}

class _CacheEntry {
  _CacheEntry(this.file, this.bytes, this.modified, this.obsolete);

  final File file;
  final int bytes;
  final DateTime modified;
  final bool obsolete;
}
