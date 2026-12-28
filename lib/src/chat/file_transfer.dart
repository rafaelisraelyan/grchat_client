part of 'file_api.dart';

extension AddressedDownloads on FileApi {
  Future<Uint8List> receiveAddressed(
    String fileId,
    MediaTransferCancellation cancellation, {
    void Function(double)? onProgress,
  }) => _withDownload(fileId, (onProgress) async {
    cancellation._check();
    if (_transfers?.call() != true) return _receiveFile(fileId);
    final output = BytesBuilder(copy: false);
    await _pull(fileId, cancellation, output.add, onProgress: onProgress);
    return output.takeBytes();
  }, onProgress: onProgress);

  /// The caller owns an unpublished temporary path and its cleanup.
  Future<void> downloadTo(
    Attachment attachment,
    File target,
    MediaTransferCancellation cancellation, {
    void Function(double)? onProgress,
  }) => _withDownload(attachment.fileId, (onProgress) async {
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
      onProgress(1);
      return;
    }
    if (_conn is NativeGrchatConnection) {
      await _pull(
        attachment.fileId,
        cancellation,
        null,
        attachment: attachment,
        nativeTarget: target,
        onProgress: onProgress,
      );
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
  }, onProgress: onProgress);

  Future<void> _pull(
    String fileId,
    MediaTransferCancellation? cancellation,
    FutureOr<void> Function(Uint8List)? consume, {
    Attachment? attachment,
    File? nativeTarget,
    String? expectedSha256,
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
      if (_conn case final NativeGrchatConnection native) {
        await _nativeBlocks(
          generation: generation,
          size: length,
          writesFile: nativeTarget != null,
          cancellation: cancellation,
          consume: consume,
          onProgress: onProgress,
          open: () => native.openFileTransfer(
            generation: generation,
            token: _session.token,
            fileId: fileId,
            size: length,
            start: (client, scope) => client.startDownload(
              scope: scope,
              transferId: transfer,
              window: window,
              hash: begin['hash'] == 'sha256',
              path: nativeTarget?.absolute.path,
              expectedSha256: expectedSha256,
            ),
          ),
        );
        finished = true;
        return;
      }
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
        await consume!(bytes);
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

  Future<void> _nativeBlocks({
    required Future<NativeTransfer> Function() open,
    required int generation,
    required int size,
    required MediaTransferCancellation? cancellation,
    bool writesFile = false,
    void Function()? checkBatch,
    FutureOr<void> Function(Uint8List)? consume,
    void Function(double)? onProgress,
  }) async {
    void check() {
      cancellation?._check();
      checkBatch?.call();
      if (generation == 0 || generation != _conn.socketGeneration) {
        throw const MediaTransferCancelled();
      }
    }

    check();
    try {
      final cursor = await open();
      try {
        check();
        cancellation?._listeners.add(cursor.cancel);
        var completed = 0;
        while (true) {
          final batch = await cursor.advance();
          // A completed disk download already passed Rust's final checks and
          // no-clobber persist. Preserve that result across a late disconnect
          // or cancellation, including cancellation from the last progress
          // callback. Memory reads and uploads have no such commit point.
          if (writesFile && batch.done && batch.serverError == null) {
            if (batch.completed != size || batch.data.isNotEmpty) {
              throw GrchatException('INCOMPLETE_TRANSFER');
            }
            if (cancellation?.isCancelled != true &&
                _conn.socketGeneration == generation) {
              onProgress?.call(1);
            }
            return;
          }
          check();
          if (batch.serverError case final code?) throw GrchatException(code);
          if (batch.completed <= completed ||
              batch.completed > size ||
              batch.done != (batch.completed == size) ||
              (writesFile || consume == null
                  ? batch.data.isNotEmpty
                  : batch.data.length != batch.completed - completed)) {
            throw GrchatException('INCOMPLETE_TRANSFER');
          }
          completed = batch.completed;
          if (batch.data.isNotEmpty) await consume!(batch.data);
          check();
          onProgress?.call(batch.completed / size);
          check();
          if (batch.done) break;
        }
      } finally {
        cancellation?._listeners.remove(cursor.cancel);
        try {
          await cursor.close();
        } finally {
          cursor.dispose();
        }
      }
      check();
    } on TransportFault catch (fault) {
      check();
      if (fault == TransportFault.cancelled) {
        throw const MediaTransferCancelled();
      }
      if (fault == TransportFault.fileChanged) {
        throw GrchatException(
          checkBatch == null ? 'MEDIA_FILE_CHANGED' : 'BAD_DIGEST',
        );
      }
      if (fault == TransportFault.integrity) {
        throw GrchatException('MEDIA_HASH_MISMATCH');
      }
      if (fault == TransportFault.timedOut) {
        throw TimeoutException('file transfer deadline');
      }
      throw GrchatException('INCOMPLETE_TRANSFER');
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
