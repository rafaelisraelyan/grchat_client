part of 'global_player.dart';

/// The player owns references to authenticated attachments, never a body,
/// a plaintext secure attachment, an arbitrary remote URL or a transfer token.
class _PlayerSources {
  _PlayerSources(this.account, this.cache, this.api, this.chat);

  final String account;
  final MediaDiskCache cache;
  final FileApi api;
  final ChatRepository chat;

  // Ordinary attachments have no digest in history. Keep receipts only in
  // memory, only after an addressed transfer, and never across sessions.
  final _receipts = <String, String>{};
  final _cached = <String, PlayerTrack>{};

  Stream<List<AttachmentIndexEntry>> index(
    _Handle track,
    bool Function() alive,
  ) async* {
    final visited = <String>{};
    String? cursor;
    while (alive()) {
      final result = await api.attachmentsIndex(
        dmId: track.dmId,
        channelId: track.channelId,
        kind: 'file',
        limit: 100,
        beforeId: cursor,
      );
      if (!alive() || result.items.isEmpty) return;
      yield result.items;
      if (!result.hasMore) return;
      cursor = result.items.last.attachmentId;
      if (cursor.isEmpty || !visited.add(cursor)) return;
    }
  }

  /// A file hit alone never confers access. Before playing, resuming or
  /// navigating, re-read this exact item with the authenticated repository.
  /// Returns whether an ordinary message context may also be revealed.
  Future<bool> authorize(
    PlayerTrack track,
    bool Function() alive, {
    bool navigating = false,
  }) async {
    if (!alive()) throw const MediaTransferCancelled();
    try {
      final rows = await chat.messageContext(
        track.messageId,
        channelId: track.channelId,
        dmId: track.dmId,
      );
      if (!alive()) throw const MediaTransferCancelled();
      if (rows.any(track._matches)) return true;
    } on GrchatException catch (error) {
      // Older servers only expose context for standalone posts without
      // metadata. Their authenticated index still identifies typed voices.
      if (navigating ||
          error.code != 'NOT_FOUND' ||
          !track.isVoice ||
          track.channelId == null ||
          track._communityId != null) {
        rethrow;
      }
      await for (final page in index(_handle(track), alive)) {
        if (page.any(
          (item) =>
              item.messageKind == 'post' &&
              item.mediaKind == MediaMessageKind.voice.wireName &&
              item.messageId == track.messageId &&
              item.fileId == track.fileId &&
              item.mime == track._file.mime &&
              item.filename == track._file.filename &&
              item.sizeBytes == track._file.sizeBytes,
        )) {
          return false;
        }
      }
    }
    throw GrchatException('NOT_FOUND');
  }

  static Future<String> _digest(
    File file,
    int expected,
    void Function() check,
  ) async {
    var count = 0;
    Stream<List<int>> bytes() async* {
      await for (final chunk in file.openRead()) {
        check();
        count += chunk.length;
        if (count > expected) throw const FormatException('Invalid audio size');
        yield chunk;
      }
    }

    final result = await sha256.bind(bytes()).first;
    check();
    if (count != expected) throw const FormatException('Invalid audio size');
    return result.toString();
  }

  Future<PlaybackSource> open(
    PlayerTrack track,
    MediaTransferCancellation token,
    bool Function() alive,
  ) async {
    void check() {
      if (token.isCancelled || !alive()) throw const MediaTransferCancelled();
    }

    check();
    final file = track._file;
    final format = _format(file.mime)!;
    final voice = track._voice;
    String? digest = voice?.sha256 ?? _receipts[track.id];
    MediaFileLease? lease;
    try {
      if (digest != null) {
        lease = await cache.acquireCached(
          accountId: account,
          attachmentId: file.fileId,
          sha256: digest,
          sizeBytes: file.sizeBytes,
          format: format,
        );
        check();
      }
      if (lease == null && voice != null) {
        lease = await cache.acquire(
          accountId: account,
          attachmentId: file.fileId,
          sha256: voice.sha256!,
          sizeBytes: file.sizeBytes,
          format: format,
          download: (target) async {
            check();
            await api.downloadMedia(file, voice, target, cancellation: token);
            check();
          },
        );
      } else if (lease == null) {
        final loaded = await cache.acquireAudio(
          accountId: account,
          attachmentId: file.fileId,
          sizeBytes: file.sizeBytes,
          format: format,
          download: (target) async {
            check();
            await api.downloadTo(file, target, token);
            check();
            return _digest(target, file.sizeBytes, check);
          },
        );
        lease = loaded.lease;
        digest = loaded.sha256;
      }
      check();
      // The shared cache may predate this controller. Size alone cannot
      // distinguish a modified same-size file or a concurrent publication.
      if (await _digest(lease.file, file.sizeBytes, check) != digest) {
        await purge();
        throw GrchatException('MEDIA_HASH_MISMATCH');
      }
      check();
      if (_cached.isNotEmpty &&
          _cached.length >= cache.maxEntries &&
          !_cached.containsKey(track.id)) {
        _receipts.remove(_cached.keys.first);
        _cached.remove(_cached.keys.first);
      }
      _cached[track.id] = track;
      if (!track.isVoice) _receipts[track.id] = digest!;
      return (path: lease.file.path, release: lease.release);
    } catch (_) {
      await lease?.release();
      rethrow;
    }
  }

  bool holds(bool Function(PlayerTrack) affected) =>
      _cached.values.any(affected);

  Future<void> purge() async {
    _receipts.clear();
    _cached.clear();
    // Pins survive until decoder disposal. A generation swap also retires
    // downloads already running in another media cache provider instance.
    await cache.clearAccount(account);
  }
}
