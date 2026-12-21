part of 'file_api.dart';

/// FileService validates the media family as well as the extension.
/// Unknown names are still subject to the server's allowlist.
String attachmentMime(String name) {
  final ext = name.contains('.') ? name.split('.').last.toLowerCase() : '';
  return switch (ext) {
    'png' => 'image/png',
    'jpg' || 'jpeg' => 'image/jpeg',
    'gif' => 'image/gif',
    'webp' => 'image/webp',
    'bmp' => 'image/bmp',
    'svg' => 'image/svg+xml',
    'ico' => 'image/x-icon',
    'heic' => 'image/heic',
    'heif' => 'image/heif',
    'mp3' => 'audio/mpeg',
    'wav' => 'audio/wav',
    'ogg' => 'audio/ogg',
    'm4a' => 'audio/mp4',
    'flac' => 'audio/flac',
    'mov' => 'video/quicktime',
    'avi' => 'video/x-msvideo',
    'mkv' => 'video/x-matroska',
    'webm' => 'video/webm',
    'mp4' => 'video/mp4',
    'pdf' => 'application/pdf',
    'txt' || 'md' => 'text/plain',
    'zip' => 'application/zip',
    _ => 'application/octet-stream',
  };
}

typedef AttachmentSource = ({
  String name,
  int length,
  String mime,
  Stream<List<int>> Function() open,
  Digest? digest,
});

// A restart retains only opaque attachment keys and digests. The user must
// explicitly select matching files again before any request can be replayed.
final _activeBatches = <String>{};

String _batchHash(Object value) =>
    sha256.convert(utf8.encode(jsonEncode(value))).toString();

Future<String> _digestSource(
  AttachmentSource file,
  void Function() check,
) async {
  var length = 0;
  final digest = await sha256
      .bind(
        file.open().map((part) {
          check();
          length += part.length;
          if (length > file.length) throw GrchatException('BAD_DIGEST');
          return part;
        }),
      )
      .single;
  if (length != file.length || file.digest != null && file.digest != digest) {
    throw GrchatException('BAD_DIGEST');
  }
  return digest.toString();
}

extension AttachmentBatch on FileApi {
  /// Only one decoded upload chunk and one source stream are live at a time.
  Future<void> uploadFiles({
    String? channelId,
    String? dmId,
    required String text,
    bool silent = false,
    CaptionSide? captionSide,
    required List<AttachmentSource> files,
    List<String?>? paths,
    ({String id, DateTime date})? schedule,
    required bool Function() active,
    void Function(double)? onProgress,
    void Function(String)? onConfirmed,
  }) => windowFiles.track(FileDirection.upload, (onProgress) async {
    if (files.isEmpty ||
        files.length > 5 ||
        (channelId == null) == (dmId == null)) {
      throw GrchatException('BAD_REQUEST');
    }
    final server = _conn.cacheEndpoint;
    final generation = _conn.socketGeneration;
    final many = files.length > 1;
    final reliable = recovery?.call() == true;
    if (schedule != null && (!reliable || channelId == null)) {
      throw GrchatException('BAD_REQUEST');
    }
    final scope = _batchHash([
      server,
      _session.userId,
      channelId,
      dmId,
      text,
      silent,
      if (captionSide != null) captionSide.name,
      if (schedule != null)
        [schedule.id, schedule.date.toUtc().toIso8601String()],
      for (final file in files) [file.name, file.mime, file.length],
    ]);
    final prefix = 'grchat.album.v1.$scope.';
    final durable = (many || reliable) && server != null;
    final total = files.fold<int>(0, (sum, item) => sum + item.length);
    final keys = <String>[];
    final digests = <String>[];
    final expected = <String>[];
    SharedPreferences? preferences;
    String? receipt;
    bool committing = false;
    bool replay = false;
    int sent = 0;
    bool sameConnection() =>
        server == _conn.cacheEndpoint && generation == _conn.socketGeneration;
    void check() {
      if (!active() || !sameConnection()) throw const MediaTransferCancelled();
    }

    Future<void> commit() async {
      check();
      committing = true;
      final done = await _conn.request(
        schedule != null
            ? 'post_schedule_create'
            : many
            ? 'file_commit_many'
            : 'file_commit',
        fields: {
          ..._auth,
          if (many || schedule != null)
            'file_ids': keys
          else
            'file_id': keys.single,
          if (schedule != null) ...{
            'schedule_id': schedule.id,
            'channel_id': channelId,
            'publish_at': schedule.date.toUtc().toIso8601String(),
          } else if (reliable)
            'reliable': true,
          'text': text,
          'caption_side': ?captionSide?.name,
          if (silent) 'silent': true,
        },
      );
      if (done['type'] == 'error') {
        // A rejection of a first attempt is final except for an ambiguous
        // server failure. A later rejection cannot disprove an earlier commit.
        if (done['code'] == 'UPLOAD_LOST' ||
            done['code'] == 'BAD_SCHEDULE_TIME') {
          if (receipt != null) await preferences?.remove(receipt);
          committing = false;
        } else if (done['code'] == 'UPLOAD_EXPIRED') {
          // Keep the receipt. An identical attempt must not silently send a second copy.
          committing = false;
          replay = true;
        } else if (!replay && done['code'] != 'SERVER_ERROR') {
          committing = false;
        }
        _throwIfError(done);
      }
      if (!replay &&
          schedule == null &&
          done['type'] == 'message_sent' &&
          done['message_id'] is String) {
        onConfirmed?.call(done['message_id'] as String);
      }
      if (durable) {
        if (schedule != null
            ? (done['type'] != 'post_schedule_saved' ||
                  done['schedule'] is! Map ||
                  done['schedule']['schedule_id'] != schedule.id)
            : done['type'] != 'message_sent' ||
                  done['message_id'] is! String ||
                  (done['message_id'] as String).isEmpty) {
          throw GrchatException('BATCH_PENDING');
        }
        // A confirmed send stays successful even if a stale receipt cannot
        // be removed. Replaying that receipt is safe on the server.
        try {
          await preferences!.remove(receipt!);
        } catch (_) {
          return;
        }
      }
    }

    check();
    if (server != null && !_activeBatches.add(scope)) {
      throw GrchatException('BATCH_PENDING');
    }
    try {
      if (server != null) {
        final prefs = await SharedPreferences.getInstance();
        preferences = prefs;
        if (prefs.getKeys().any((key) => key.startsWith(prefix))) {
          for (final file in files) {
            check();
            expected.add(await _digestSource(file, check));
          }
          receipt = '$prefix${_batchHash(expected)}';
          if (prefs.containsKey(receipt)) {
            // A reconnect may not yet have confirmed reliable single-file commits.
            if (!durable) throw GrchatException('BATCH_PENDING');
            final ids = prefs.getStringList(receipt);
            if (ids == null ||
                ids.length != files.length + 1 ||
                ids.last != _batchHash([receipt, ...ids.take(files.length)]) ||
                ids.take(files.length).toSet().length != files.length) {
              throw GrchatException('BATCH_PENDING');
            }
            keys.addAll(ids.take(files.length));
            replay = true;
            await commit();
            return;
          }
        }
      }
      if (durable &&
          preferences!
                  .getKeys()
                  .where((k) => k.startsWith('grchat.album.v1.'))
                  .length >=
              128) {
        throw GrchatException('OPERATION_LIMIT');
      }
      for (final file in files) {
        check();
        final path = paths != null && paths.length == files.length
            ? paths[keys.length]
            : null;
        // A picker path alone does not identify the selected bytes. Use the
        // reviewed fingerprint, the verified replay digest, or fingerprint
        // the picker stream before offering an ordinary attachment.
        final native = _conn;
        final fingerprint =
            native is NativeGrchatConnection &&
                path != null &&
                File(path).isAbsolute &&
                file.length > 0 &&
                file.length <= 24 * 1024 * 1024
            ? expected.isNotEmpty
                  ? expected[digests.length]
                  : file.digest?.toString() ?? await _digestSource(file, check)
            : null;
        check();
        final thumb = reliable && file.mime.startsWith('video/') && path != null
            ? await boundedVideoThumbnail(File(path))
            : null;
        check();
        final offered = await _conn.request(
          'file_offer',
          fields: {
            ..._auth,
            'channel_id': ?channelId,
            'dm_id': ?dmId,
            'filename': file.name,
            'size_bytes': file.length,
            'mime': file.mime,
            'thumbnail_jpeg': ?thumb,
          },
        );
        _throwIfError(offered);
        final id = offered['file_id'] as String;
        keys.add(id);
        if (native is NativeGrchatConnection &&
            fingerprint != null &&
            path != null &&
            offered['chunk_size'] == _chunkSize) {
          await _nativeBlocks(
            generation: generation,
            size: file.length,
            cancellation: null,
            checkBatch: check,
            onProgress: (done) =>
                onProgress((sent + done * file.length) / total),
            open: () => native.openFileTransfer(
              generation: generation,
              token: _session.token,
              fileId: id,
              size: file.length,
              start: (client, scope) => client.startAttachment(
                scope: scope,
                path: path,
                sha256: fingerprint,
              ),
            ),
          );
          sent += file.length;
          digests.add(fingerprint);
          continue;
        }
        var index = 0, received = 0;
        Stream<List<int>> send() async* {
          final buffer = Uint8List(_chunkSize);
          var offset = 0;
          await for (final part in file.open()) {
            check();
            if (received + part.length > file.length) {
              throw GrchatException('BAD_DIGEST');
            }
            var pos = 0;
            while (pos < part.length) {
              check();
              final size = (part.length - pos).clamp(0, buffer.length - offset);
              buffer.setRange(offset, offset + size, part, pos);
              offset += size;
              pos += size;
              received += size;
              if (offset == buffer.length || received == file.length) {
                final packet = Uint8List.sublistView(buffer, 0, offset);
                final result = await _conn.request(
                  'file_chunk',
                  fields: {
                    ..._auth,
                    'file_id': id,
                    'index': index++,
                    'data': base64Encode(packet),
                  },
                );
                _throwIfError(result);
                if (result['received_bytes'] != received) {
                  throw GrchatException('BAD_INDEX');
                }
                sent += offset;
                onProgress(sent / total);
                yield packet;
                offset = 0;
              }
            }
          }
        }

        final digest = await sha256.bind(send()).single;
        if (received != file.length ||
            expected.isNotEmpty &&
                expected[digests.length] != digest.toString() ||
            file.digest != null && file.digest != digest) {
          throw GrchatException('BAD_DIGEST');
        }
        digests.add(digest.toString());
      }
      check();
      if (durable) {
        receipt = '$prefix${_batchHash(digests)}';
        final saved = await preferences!.setStringList(receipt, [
          ...keys,
          _batchHash([receipt, ...keys]),
        ]);
        if (!saved) throw GrchatException('BATCH_NOT_SAVED');
      }
      await commit();
    } catch (_) {
      if (durable && committing) throw GrchatException('BATCH_PENDING');
      if (!replay && keys.isNotEmpty) {
        if (durable && receipt != null) await preferences!.remove(receipt);
        for (final id in keys) {
          if (!sameConnection()) break;
          await _abortUpload(id);
        }
      }
      rethrow;
    } finally {
      if (server != null) _activeBatches.remove(scope);
    }
  }, onProgress: onProgress);
}
