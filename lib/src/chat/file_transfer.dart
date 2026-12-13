part of 'file_api.dart';

extension AddressedDownloads on FileApi {
  Future<Uint8List> receiveAddressed(
    String fileId,
    MediaTransferCancellation cancellation, {
    void Function(double)? onProgress,
  }) => _withDownload(fileId, () async {
    cancellation._check();
    if (_transfers?.call() != true) return _receiveFile(fileId);
    final output = BytesBuilder(copy: false);
    await _pull(fileId, cancellation, output.add, onProgress: onProgress);
    return output.takeBytes();
  });

  /// The caller owns an unpublished temporary path and its cleanup.
  Future<void> downloadTo(
    Attachment attachment,
    File target,
    MediaTransferCancellation cancellation, {
    void Function(double)? onProgress,
  }) => _withDownload(attachment.fileId, () async {
    cancellation._check();
    if (_transfers?.call() != true) {
      if (attachment.sizeBytes > 64 * 1024 * 1024) {
        throw GrchatException('INVALID_MEDIA_DOWNLOAD');
      }
      final bytes = await _receiveFile(attachment.fileId);
      cancellation._check();
      if (bytes.length != attachment.sizeBytes) {
        throw GrchatException('INCOMPLETE_DOWNLOAD');
      }
      await target.writeAsBytes(bytes, flush: true);
      onProgress?.call(1);
      return;
    }
    final output = await target.open(mode: FileMode.write);
    try {
      await _pull(
        attachment.fileId,
        cancellation,
        output.writeFrom,
        attachment: attachment,
        onProgress: onProgress,
      );
      await output.flush();
      cancellation._check();
    } finally {
      await output.close();
    }
  });

  Future<void> _pull(
    String fileId,
    MediaTransferCancellation? cancellation,
    FutureOr<void> Function(Uint8List) consume, {
    Attachment? attachment,
    void Function(double)? onProgress,
  }) async {
    final transfer = newClientRequestId();
    final generation = _conn.socketGeneration;
    final auth = {..._auth, 'transfer_id': transfer};
    bool finished = false;
    try {
      final begin = await _conn.request(
        'file_get',
        fields: {...auth, 'file_id': fileId},
      );
      _throwIfError(begin);
      final length = begin['size_bytes'] as int;
      final count = (length + _chunkSize - 1) ~/ _chunkSize;
      if (begin['type'] != 'file_begin' ||
          begin['transfer_id'] != transfer ||
          begin['file_id'] != fileId ||
          length < 1 ||
          begin['total_chunks'] != count ||
          (attachment == null
              ? length > 64 * 1024 * 1024
              : length != attachment.sizeBytes ||
                    begin['mime'] != attachment.mime)) {
        throw GrchatException('INVALID_MEDIA_DOWNLOAD');
      }
      final window = begin['window'] == 4 ? 4 : 1;
      final digest = _TransferDigest();
      final sink = sha256.startChunkedConversion(digest);
      var received = 0;
      for (var index = 0; index < count; index += window) {
        cancellation?._check();
        if (generation != _conn.socketGeneration) {
          throw const MediaTransferCancelled();
        }
        final response = await _conn.request(
          'file_read',
          fields: {...auth, 'index': index, if (window > 1) 'window': window},
        );
        cancellation?._check();
        if (_conn.socketGeneration != generation) {
          throw const MediaTransferCancelled();
        }
        _throwIfError(response);
        final expected = (length - received).clamp(0, window * _chunkSize);
        final encoded = response['data'];
        if (response['type'] != 'file_data' ||
            response['transfer_id'] != transfer ||
            response['file_id'] != fileId ||
            response['index'] != index ||
            response['end'] != (index + window >= count) ||
            encoded is! String ||
            encoded.length != ((expected + 2) ~/ 3) * 4) {
          throw GrchatException('INVALID_MEDIA_CHUNK');
        }
        final bytes = base64Decode(encoded);
        if (bytes.length != expected) {
          throw GrchatException('INVALID_MEDIA_CHUNK');
        }
        sink.add(bytes);
        if (response['end'] == true) {
          sink.close();
          if (begin['hash'] == 'sha256' &&
              response['sha256'] != digest.value?.toString()) {
            throw GrchatException('MEDIA_HASH_MISMATCH');
          }
        }
        await consume(bytes);
        cancellation?._check();
        received += bytes.length;
        onProgress?.call(received / length);
      }
      finished = true;
    } finally {
      if (!finished && _conn.socketGeneration == generation) {
        try {
          await _conn.request('file_cancel', fields: auth);
        } catch (_) {
          // A disconnected connection cannot retain a cursor.
        }
      }
    }
  }
}

class _TransferDigest implements Sink<Digest> {
  Digest? value;
  @override
  void add(Digest data) {
    value = data;
  }

  @override
  void close() {}
}
