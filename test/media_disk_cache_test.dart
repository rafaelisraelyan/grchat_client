import 'dart:async';
import 'dart:convert';
import 'dart:io';

import 'package:crypto/crypto.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:grchat_client/src/media/media_disk_cache.dart';

void main() {
  late Directory root;
  late DateTime now;
  late List<MediaFileLease> leases;
  late int downloads;

  setUp(() async {
    root = await Directory.systemTemp.createTemp('grchat-cache-test-');
    now = DateTime.utc(2026, 12, 9);
    leases = [];
    downloads = 0;
  });

  tearDown(() async {
    for (final lease in leases) {
      await lease.release();
    }
    await root.delete(recursive: true);
  });

  MediaDiskCache cache({
    int bytes = 100,
    Duration ttl = const Duration(hours: 1),
  }) => MediaDiskCache(
    root: () async => root,
    maxBytes: bytes,
    ttl: ttl,
    clock: () => now,
  );

  Future<MediaFileLease> read(
    MediaDiskCache cache,
    String id, {
    String user = 'local-server/u1',
    String data = 'abc',
    MediaCacheFormat format = MediaCacheFormat.voiceM4a,
    Future<void> Function(File target)? download,
  }) async {
    final bytes = utf8.encode(data);
    final lease = await cache.acquire(
      accountId: user,
      attachmentId: id,
      sha256: sha256.convert(bytes).toString(),
      sizeBytes: bytes.length,
      format: format,
      download: (target) async {
        downloads++;
        if (download != null) {
          await download(target);
        } else {
          await target.writeAsBytes(bytes, flush: true);
        }
      },
    );
    leases.add(lease);
    return lease;
  }

  test(
    'verified bytes are reused across cache instances for the same account',
    () async {
      final first = await read(cache(), 'file1');
      await first.release();
      final warm = await read(cache(), 'file1');
      final separate = await read(cache(), 'file1', user: 'local-server/u2');
      final changed = await read(cache(), 'file1', data: 'def');
      expect(warm.file.path, first.file.path);
      expect(separate.file.path, isNot(first.file.path));
      expect(changed.file.path, isNot(first.file.path));
      expect(await changed.file.readAsString(), 'def');
      expect(downloads, 3);
    },
  );

  test(
    'a shared smaller budget governs in-flight downloads and active leases',
    () async {
      final playbackCache = cache();
      final settingsCache = cache();
      final active = await read(playbackCache, 'active');
      final released = await read(playbackCache, 'released');
      await released.release();

      final started = Completer<void>();
      final proceed = Completer<void>();
      final downloading = read(
        playbackCache,
        'in-flight',
        download: (target) async {
          started.complete();
          await proceed.future;
          await target.writeAsString('abc');
        },
      );
      await started.future;
      await settingsCache.resize(2);
      expect(await released.file.exists(), isFalse);
      expect(await active.file.exists(), isTrue);
      final secondHolder = await read(settingsCache, 'active');
      expect(secondHolder.file.path, active.file.path);

      proceed.complete();
      final temporary = await downloading;
      expect(temporary.file.parent.path, contains('stage-'));
      await temporary.release();
      expect(await temporary.file.exists(), isFalse);
      await active.release();
      expect(await secondHolder.file.exists(), isTrue);
      await secondHolder.release();
      expect(await active.file.exists(), isFalse);

      await settingsCache.resize(9);
      final retained = await read(playbackCache, 'fits-restored-budget');
      expect(retained.file.parent.path, isNot(contains('stage-')));
    },
  );

  test('warm-only leases never wait for an in-flight download', () async {
    final disk = cache();
    final started = Completer<void>();
    final proceed = Completer<void>();
    final bytes = utf8.encode('abc');
    Future<MediaFileLease?> acquireCached({String user = 'local-server/u1'}) =>
        disk.acquireCached(
          accountId: user,
          attachmentId: 'file1',
          sha256: sha256.convert(bytes).toString(),
          sizeBytes: bytes.length,
          format: MediaCacheFormat.voiceM4a,
        );

    expect(await acquireCached(), isNull);
    final downloading = read(
      disk,
      'file1',
      download: (target) async {
        started.complete();
        await proceed.future;
        await target.writeAsBytes(bytes);
      },
    );
    await started.future;
    expect(await acquireCached(), isNull);
    proceed.complete();
    final downloaded = await downloading;
    final warm = await acquireCached();
    expect(warm?.file.path, downloaded.file.path);
    expect(await acquireCached(user: 'local-server/u2'), isNull);
    expect(downloads, 1);
    await warm?.release();
  });

  test('an overlapping acquire waits for one verified publication', () async {
    final disk = cache();
    final started = Completer<void>();
    final proceed = Completer<void>();
    final downloading = read(
      disk,
      'file1',
      download: (target) async {
        started.complete();
        await proceed.future;
        await target.writeAsString('abc');
      },
    );
    await started.future;
    final concurrent = read(disk, 'file1');
    proceed.complete();
    final pair = await Future.wait([downloading, concurrent]);
    expect(downloads, 1);
    expect(pair[0].file.path, pair[1].file.path);
    await Future.wait([pair[0].release(), pair[0].release()]);
    expect(await pair[1].file.exists(), isTrue);
  });

  test('manual clear preserves active files and other accounts', () async {
    final disk = cache();
    final old = await read(disk, 'file1');
    final otherAccount = await read(disk, 'file1', user: 'other/u1');
    await otherAccount.release();
    await cache().clearAccount('local-server/u1');
    expect(await old.file.exists(), isTrue);
    expect(await otherAccount.file.exists(), isTrue);

    final current = await read(disk, 'file1');
    expect(current.file.path, isNot(old.file.path));
    await old.release();
    expect(await old.file.exists(), isFalse);
    expect(await current.file.readAsString(), 'abc');
  });

  test(
    'clear during download cannot repopulate the cleared generation',
    () async {
      final disk = cache();
      final started = Completer<void>();
      final proceed = Completer<void>();
      final downloading = read(
        disk,
        'file1',
        download: (target) async {
          started.complete();
          await proceed.future;
          await target.writeAsString('abc');
        },
      );
      await started.future;
      await disk.clearAccount('local-server/u1');
      proceed.complete();
      final temporary = await downloading;
      final next = await read(disk, 'file1');
      expect(temporary.file.parent.path, contains('stage-'));
      expect(next.file.parent.path, isNot(temporary.file.parent.path));
      expect(downloads, 2);
      await temporary.release();
      expect(await temporary.file.parent.exists(), isFalse);
    },
  );

  test(
    'LRU updates on use and cache budgets account for physical bytes',
    () async {
      final disk = cache(bytes: 6);
      final first = await read(disk, 'first');
      await first.release();
      now = now.add(const Duration(seconds: 1));
      final soonEvicted = await read(disk, 'second');
      await soonEvicted.release();
      now = now.add(const Duration(seconds: 1));
      await (await read(disk, 'first')).release();
      now = now.add(const Duration(seconds: 1));
      final third = await read(
        disk,
        'third',
        format: MediaCacheFormat.videoMp4,
      );
      expect(await first.file.exists(), isTrue);
      expect(await soonEvicted.file.exists(), isFalse);
      expect(third.file.path, endsWith('.mp4'));
      expect(downloads, 3);
    },
  );

  test(
    'oversize or all-pinned entries use a file scoped to the lease',
    () async {
      final disk = cache(bytes: 3);
      final cached = await read(disk, 'first');
      final second = await read(disk, 'second');
      final oversize = await read(disk, 'oversize', data: 'much larger');
      expect(cached.file.parent.path, isNot(contains('stage-')));
      expect(second.file.parent.path, contains('stage-'));
      expect(oversize.file.parent.path, contains('stage-'));
      expect(await cached.file.exists(), isTrue);
      await second.release();
      await oversize.release();
      expect(await second.file.exists(), isFalse);
      expect(await oversize.file.exists(), isFalse);
    },
  );

  test('startup expires idle files and removes abandoned staging', () async {
    final first = await read(cache(), 'file1');
    final account = first.file.parent;
    await first.release();
    final abandoned = await account.createTemp('stage-');
    await File.fromUri(abandoned.uri.resolve('clip.m4a'))
        .writeAsString('partial');
    now = now.add(const Duration(hours: 2));
    final latest = await read(cache(), 'new');
    expect(await first.file.exists(), isFalse);
    expect(await abandoned.exists(), isFalse);
    expect(await latest.file.readAsString(), 'abc');
  });

  test(
    'failed digest verification and size mismatch leave no cache hit',
    () async {
      final disk = cache();
      await expectLater(
        read(
          disk,
          'file1',
          download: (target) async {
            await target.writeAsString('bad');
            throw const FormatException('SHA mismatch signaled by FileApi');
          },
        ),
        throwsFormatException,
      );
      await expectLater(
        read(
          disk,
          'file1',
          download: (target) {
            return target.writeAsString('truncated or too long');
          },
        ),
        throwsFormatException,
      );
      final valid = await read(disk, 'file1');
      expect(downloads, 3);
      expect(await valid.file.readAsString(), 'abc');
      final orphaned = await valid.file.parent
          .list()
          .where((entry) => entry is Directory && entry.path.contains('stage-'))
          .toList();
      expect(orphaned, isEmpty);
    },
  );
}
