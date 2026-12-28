import 'dart:async';
import 'dart:convert';
import 'dart:io';
import 'dart:typed_data';

import 'package:crypto/crypto.dart';
import 'package:shared_preferences/shared_preferences.dart';

import '../app/file_activity.dart';
import '../auth/auth_repository.dart';
import '../native_core/generated/api.dart' show NativeTransfer, TransportFault;
import '../native_core/native_connection.dart';
import '../transport/grchat_connection.dart';
import 'models.dart';
import 'video_thumbnail.dart';
import '../transport/client_request_id.dart';

part 'file_batch.dart';
part 'file_transfer.dart';

const _chunkSize = 24576;

class MediaTransferCancellation {
  bool _cancelled = false;
  final _listeners = <void Function()>{};

  bool get isCancelled => _cancelled;

  void cancel() {
    if (_cancelled) return;
    _cancelled = true;
    for (final notify in _listeners.toList()) {
      notify();
    }
    _listeners.clear();
  }

  void _check() {
    if (_cancelled) throw const MediaTransferCancelled();
  }
}

class MediaTransferCancelled implements Exception {
  const MediaTransferCancelled();
}

/// File upload (offer/chunk/commit) and download (begin/data/end) .
class FileApi {
  FileApi(this._conn, this._session, {this._transfers, this.recovery});
  final bool Function()? recovery;
  final bool Function()? _transfers;
  final GrchatConnection _conn;
  final Session _session;
  final _downloads = <String, Future<void>>{};

  Map<String, String> get _auth => {'session_token': _session.token};

  Future<bool> supportsMedia() async {
    final response = await _conn.serverFeatures();
    return response['type'] == 'pong' && response['media_v'] == 1;
  }

  void _throwIfError(Map<String, dynamic> r) {
    if (r['type'] == 'error') {
      throw GrchatException(r['code']?.toString() ?? 'UNKNOWN', r);
    }
  }

  Future<void> upload({
    required String? channelId,
    required String? dmId,
    required String filename,
    required Uint8List bytes,
    required String mime,
    String text = '',
    void Function(double progress)? onProgress,
  }) => windowFiles.track(FileDirection.upload, (onProgress) async {
    final scope = channelId != null
        ? {'channel_id': channelId}
        : {'dm_id': dmId};
    final offer = await _conn.request(
      'file_offer',
      fields: {
        ..._auth,
        ...scope,
        'filename': filename,
        'size_bytes': bytes.length,
        'mime': mime,
      },
    );
    _throwIfError(offer);
    final fileId = offer['file_id'] as String;
    try {
      final total = (bytes.length + _chunkSize - 1) ~/ _chunkSize;
      for (var i = 0; i < total; i++) {
        final from = i * _chunkSize;
        final to = (from + _chunkSize).clamp(0, bytes.length);
        final r = await _conn.request(
          'file_chunk',
          fields: {
            ..._auth,
            'file_id': fileId,
            'index': i,
            'data': base64Encode(bytes.sublist(from, to)),
          },
        );
        _throwIfError(r);
        onProgress((i + 1) / total);
      }
      final done = await _conn.request(
        'file_commit',
        fields: {..._auth, 'file_id': fileId, 'text': text},
      );
      _throwIfError(done);
    } catch (e) {
      try {
        await _conn.request(
          'file_abort',
          fields: {..._auth, 'file_id': fileId},
        );
      } catch (_) {}
      rethrow;
    }
  }, onProgress: onProgress);

  /// Requires the same [uploadId] on retry. The server may already have the
  /// complete message or an acknowledged prefix of this exact file.
  Future<void> uploadMedia({
    required String? channelId,
    required String? dmId,
    required File file,
    required MediaMessageMetadata media,
    required String uploadId,
    String text = '',
    void Function(double progress)? onProgress,
    MediaTransferCancellation? cancellation,
  }) => windowFiles.track(FileDirection.upload, (onProgress) async {
    if ((channelId == null) == (dmId == null)) {
      throw ArgumentError('Provide exactly one destination');
    }
    if (!media.valid) throw GrchatException('INVALID_MEDIA_METADATA');
    cancellation?._check();
    final size = await file.length();
    if (size <= 0 || size > media.kind.maxBytes) {
      throw GrchatException('INVALID_MEDIA_SIZE');
    }
    final digest = await _mediaDigest(file, cancellation);
    cancellation?._check();
    final generation = _conn.socketGeneration;
    final offer = await _conn.request(
      'file_offer',
      fields: {
        ..._auth,
        if (channelId != null) 'channel_id': channelId else 'dm_id': dmId,
        'filename': '${media.kind.wireName}.${media.kind.extension}',
        'size_bytes': size,
        'mime': media.kind.mime,
        'upload_id': uploadId,
        'media': media.toOfferJson(digest),
      },
    );
    _throwIfError(offer);
    final fileId = offer['file_id'];
    if (fileId is! String || fileId.isEmpty) {
      throw GrchatException('INVALID_MEDIA_OFFER');
    }
    if (offer['media_v'] != 1) {
      await _abortUpload(fileId);
      throw GrchatException('MEDIA_NOT_SUPPORTED');
    }
    if (offer['committed'] == true) {
      onProgress(1);
      return;
    }
    try {
      cancellation?._check();
      final chunkSize = offer['chunk_size'];
      final receivedBytes = offer['received_bytes'];
      if (chunkSize is! int ||
          chunkSize <= 0 ||
          chunkSize > _chunkSize ||
          receivedBytes is! int ||
          receivedBytes < 0 ||
          receivedBytes > size ||
          (receivedBytes != size && receivedBytes % chunkSize != 0)) {
        throw GrchatException('INVALID_MEDIA_OFFER');
      }

      if (_conn case final NativeGrchatConnection native) {
        onProgress(receivedBytes / size);
        await _nativeBlocks(
          generation: generation,
          size: size,
          cancellation: cancellation,
          onProgress: onProgress,
          open: () => native.openFileTransfer(
            generation: generation,
            token: _session.token,
            fileId: fileId,
            size: size,
            start: (client, scope) => client.startUpload(
              scope: scope,
              path: file.absolute.path,
              chunkSize: chunkSize,
              received: receivedBytes,
              sha256: digest,
            ),
          ),
        );
      } else {
        final input = await file.open();
        try {
          await input.setPosition(receivedBytes);
          var sent = receivedBytes;
          var index = sent ~/ chunkSize;
          onProgress(sent / size);
          while (sent < size) {
            cancellation?._check();
            final expected = (size - sent).clamp(0, chunkSize);
            final chunk = await input.read(expected);
            if (chunk.length != expected) {
              throw GrchatException('MEDIA_FILE_CHANGED');
            }
            cancellation?._check();
            final ack = await _conn.request(
              'file_chunk',
              fields: {
                ..._auth,
                'file_id': fileId,
                'index': index,
                'data': base64Encode(chunk),
              },
            );
            _throwIfError(ack);
            sent += chunk.length;
            index++;
            onProgress(sent / size);
          }
        } finally {
          await input.close();
        }
      }
      cancellation?._check();
      if (_conn.socketGeneration != generation) {
        throw const MediaTransferCancelled();
      }
      // Commit is the point of no return. A lost acknowledgement is recovered
      // by the next offer with the same upload ID.
      final response = await _conn.request(
        'file_commit',
        fields: {..._auth, 'file_id': fileId, 'text': text},
      );
      _throwIfError(response);
    } on MediaTransferCancelled {
      if (_conn.socketGeneration == generation) await _abortUpload(fileId);
      rethrow;
    } on GrchatException catch (error) {
      if (_conn.socketGeneration == generation &&
          (error.code == 'MEDIA_FILE_CHANGED' ||
              cancellation?.isCancelled == true)) {
        await _abortUpload(fileId);
      }
      rethrow;
    }
  }, onProgress: onProgress);

  Future<void> _abortUpload(String fileId) async {
    try {
      await _conn.request('file_abort', fields: {..._auth, 'file_id': fileId});
    } catch (_) {
      // The server expires abandoned staging files after disconnection.
    }
  }

  Future<String> _mediaDigest(
    File file,
    MediaTransferCancellation? cancellation,
  ) async {
    final chunks = file.openRead().map((chunk) {
      cancellation?._check();
      return chunk;
    });
    return (await sha256.bind(chunks).first).toString();
  }

  /// Side-panel attachments index: newest first, paginated, independent
  /// of chat history paging. Exactly one of [dmId]/[channelId].
  Future<AttachmentsIndex> attachmentsIndex({
    String? dmId,
    String? channelId,
    String kind = 'all',
    int limit = 30,
    String? beforeId,
  }) async {
    final r = await _conn.request(
      'attachments_index',
      fields: {
        ..._auth,
        if (dmId case final d) 'dm_id': d,
        if (channelId case final c) 'channel_id': c,
        'kind': kind,
        'limit': limit,
        if (beforeId case final b) 'before_id': b,
      },
    );
    _throwIfError(r);
    return AttachmentsIndex(
      items: ((r['attachments'] as List?) ?? const [])
          .map((a) => AttachmentIndexEntry.fromJson(a as Map<String, dynamic>))
          .toList(),
      hasMore: (r['has_more'] ?? false) as bool,
    );
  }

  Future<Uint8List> download(String fileId) => _transfers?.call() == true
      ? receiveAddressed(fileId, MediaTransferCancellation())
      : _withDownload(fileId, (_) => _receiveFile(fileId));

  Future<Uint8List> _receiveFile(String fileId) async {
    final chunks = <int, List<int>>{};
    final done = Completer<void>();
    final sub = _conn.pushes.listen((message) {
      if (message['file_id'] != fileId || done.isCompleted) return;
      switch (message['type']) {
        case 'file_data':
          chunks[message['index'] as int] = base64Decode(
            message['data'] as String,
          );
        case 'file_end':
          done.complete();
      }
    });
    try {
      final begin = await _conn.request(
        'file_get',
        fields: {..._auth, 'file_id': fileId},
      );
      _throwIfError(begin);
      final total = (begin['total_chunks'] as num).toInt();
      await done.future.timeout(const Duration(seconds: 60));
      final out = BytesBuilder();
      for (var index = 0; index < total; index++) {
        final bytes = chunks[index];
        if (bytes == null) throw GrchatException('INCOMPLETE_DOWNLOAD');
        out.add(bytes);
      }
      return out.toBytes();
    } finally {
      await sub.cancel();
    }
  }

  /// Downloads to a caller-owned temporary file, with memory bounded by one
  /// decoded chunk. The caller publishes this file only after validation.
  Future<void> downloadMedia(
    Attachment attachment,
    MediaMessageMetadata media,
    File target, {
    MediaTransferCancellation? cancellation,
  }) => _withDownload(attachment.fileId, (_) {
    cancellation?._check();
    return _receiveMedia(attachment, media, target, cancellation);
  });

  // Legacy file_data and file_end carry a file ID but no request ID.
  Future<T> _withDownload<T>(
    String fileId,
    Future<T> Function(void Function(double)) receive, {
    void Function(double)? onProgress,
  }) => windowFiles.track(FileDirection.download, (progress) async {
    while (true) {
      final previous = _downloads[fileId];
      if (previous == null) break;
      await previous;
    }
    final finished = Completer<void>();
    _downloads[fileId] = finished.future;
    try {
      return await receive(progress);
    } finally {
      _downloads.remove(fileId);
      finished.complete();
    }
  }, onProgress: onProgress);

  Future<void> _receiveMedia(
    Attachment attachment,
    MediaMessageMetadata media,
    File target,
    MediaTransferCancellation? cancellation,
  ) async {
    if (attachment.sizeBytes <= 0 ||
        attachment.sizeBytes > media.kind.maxBytes ||
        attachment.mime != media.kind.mime ||
        media.sha256 == null) {
      throw GrchatException('INVALID_MEDIA_ATTACHMENT');
    }
    cancellation?._check();
    final fileId = attachment.fileId;
    if (_transfers?.call() == true) {
      if (_conn is NativeGrchatConnection) {
        await _pull(
          fileId,
          cancellation,
          null,
          attachment: attachment,
          nativeTarget: target,
          expectedSha256: media.sha256,
        );
        return;
      }
      final output = await target.open(mode: FileMode.write);
      try {
        await _pull(
          fileId,
          cancellation,
          output.writeFrom,
          attachment: attachment,
        );
      } finally {
        await output.close();
      }
      if (await _mediaDigest(target, cancellation) != media.sha256) {
        throw GrchatException('MEDIA_HASH_MISMATCH');
      }
      return;
    }
    final output = await target.open(mode: FileMode.write);
    final done = Completer<void>();
    var bytes = 0;
    var nextIndex = 0;
    Object? streamError;
    final sub = _conn.pushes.listen((message) {
      if (message['file_id'] != fileId || done.isCompleted) return;
      if (message['type'] == 'file_end') {
        done.complete();
        return;
      }
      if (message['type'] != 'file_data' ||
          cancellation?.isCancelled == true ||
          streamError != null) {
        return;
      }
      try {
        final encoded = message['data'];
        final expected = (attachment.sizeBytes - bytes).clamp(0, _chunkSize);
        if (message['index'] != nextIndex ||
            encoded is! String ||
            encoded.length != ((expected + 2) ~/ 3) * 4 ||
            expected == 0) {
          throw GrchatException('INVALID_MEDIA_CHUNK');
        }
        final chunk = base64Decode(encoded);
        if (chunk.length != expected) {
          throw GrchatException('INVALID_MEDIA_CHUNK');
        }
        // A synchronous, bounded write keeps this broadcast subscription
        // from accumulating queued chunks during asynchronous disk writes.
        output.writeFromSync(chunk);
        bytes += chunk.length;
        nextIndex++;
      } catch (error) {
        streamError = error;
      }
    });
    final status = _conn.status.listen((value) {
      if (value != ConnStatus.connected && !done.isCompleted) {
        streamError = NotConnectedException('download interrupted');
        done.complete();
      }
    });
    try {
      cancellation?._check();
      final begin = await _conn.request(
        'file_get',
        fields: {..._auth, 'file_id': fileId},
      );
      _throwIfError(begin);
      final expectedChunks =
          (attachment.sizeBytes + _chunkSize - 1) ~/ _chunkSize;
      if (begin['type'] != 'file_begin' ||
          begin['file_id'] != fileId ||
          begin['mime'] != attachment.mime ||
          begin['size_bytes'] != attachment.sizeBytes ||
          begin['total_chunks'] != expectedChunks) {
        throw GrchatException('INVALID_MEDIA_DOWNLOAD');
      }
      await done.future.timeout(const Duration(seconds: 60));
      cancellation?._check();
      if (streamError case final error?) throw error;
      if (bytes != attachment.sizeBytes || nextIndex != expectedChunks) {
        throw GrchatException('INCOMPLETE_MEDIA_DOWNLOAD');
      }
    } finally {
      await sub.cancel();
      await status.cancel();
      await output.close();
    }
    if (await _mediaDigest(target, cancellation) != media.sha256) {
      throw GrchatException('MEDIA_HASH_MISMATCH');
    }
  }
}
