part of 'secure_dm.dart';

/// One unpublished album per conversation. Only the encrypted payload goes
/// outside the DPAPI record. The existing profile lease guards both files.
extension SecureUploadJournal on SecureDm {
  _Map? get _staged => _data['staged_upload'] as _Map?;
  bool get hasStagedUpload => _staged != null;
  bool get supportsStaging => supportsMedia && _stageEnabled;
  String? get stagedCaption => _staged?['caption'] as String?;
  List<SecureAttachment> get stagedFiles => hasStagedUpload
      ? SecureAttachment.parse(_staged!['media'] as _Map)
      : const [];

  File get _spool => File('${_vault.directory.path}/${_vault.key}.upload');
  Future<void> _dropSpool() async {
    try {
      if (await _spool.exists()) await _spool.delete();
    } on FileSystemException {
      // Retry orphan cleanup on next open. The vault no longer holds the key.
    }
  }

  bool _matchesUpload(String id) =>
      !_closed &&
      !_failed &&
      _staged?['id'] == id &&
      _staged?['group'] == groupId &&
      _staged?['sender'] == deviceId &&
      _staged?['peer'] == peerDevice;

  /// Call with no files to explicitly resume the saved snapshot. Never read
  /// from the original path again, even if the file still has the same size.
  Future<void> sendAlbum({
    List<SecureUpload>? files,
    String? caption,
    required MediaTransferCancellation cancel,
    SecureProgress? progress,
    void Function()? onQueued,
  }) async {
    // A prior operation or directory sync can delay this send.
    if (files != null && files.length > secureAlbumLimit) {
      throw const FormatException('Invalid secure attachment');
    }
    final selection = files == null
        ? null
        : List<SecureUpload>.unmodifiable(files);
    Object? localFailure;
    await _run(() async {
      await _sync();
      if (!supportsStaging ||
          pending ||
          (selection == null) != hasStagedUpload) {
        throw const _ObsoleteAction();
      }
      final group = groupId!;
      final sender = deviceId!;
      final peer = peerDevice!;
      final transfer = SecureMediaTransfer(
        request: mediaRequest,
        group: group,
        sender: sender,
        cancel: cancel,
        isCurrent: () =>
            !_closed &&
            supportsStaging &&
            groupId == group &&
            deviceId == sender &&
            peerDevice == peer,
        progress: progress,
      );
      if (selection != null) {
        final title = caption?.trim() ?? '';
        if (utf8.encode(title).length > 4096) throw const _ObsoleteAction();
        final _Map manifest;
        try {
          manifest = await transfer.stage(selection, _spool);
        } catch (error) {
          await _dropSpool();
          localFailure = error;
          return;
        }
        _data['staged_upload'] = <String, dynamic>{
          'id': newClientRequestId(),
          'media': manifest,
          'caption': title.isEmpty ? 'Вложения · ${selection.length}' : title,
          'group': group,
          'sender': sender,
          'peer': peer,
        };
        await _save();
      }
      final stage = _staged!;
      final id = stage['id'] as String;
      if (!_matchesUpload(id)) throw const _ObsoleteAction();
      final media = stage['media'] as _Map;
      try {
        stage['parts'] = await transfer.replay(_spool, media, id);
      } catch (error) {
        // Closing the window or losing connectivity leaves a resumable job.
        // Only a deliberate cancellation while live retires the snapshot.
        if (cancel is AlbumCancellation &&
            cancel.discardRequested &&
            _matchesUpload(id)) {
          await _discardUpload();
        }
        if (error is GrchatException &&
            const {
              'DEVICE_CHANGED',
              'DEVICE_REVOKED',
              'STREAM_SEALED',
              'NOT_MEMBER',
              'MLS_DISABLED',
            }.contains(error.code)) {
          rethrow;
        }
        localFailure = error;
        return;
      }
      await _publishApp(
        stage['caption'] as String,
        extra: {'media': media},
        upload: id,
        onQueued: onQueued,
      );
    });
    if (localFailure != null) throw localFailure!;
  }

  Future<void> discardUpload() => _run(_discardUpload);

  Future<void> _discardUpload() async {
    if (pending ||
        !hasStagedUpload ||
        !_matchesUpload(_staged!['id'] as String)) {
      throw const _ObsoleteAction();
    }
    final files = stagedFiles;
    _data.remove('staged_upload');
    await _save();
    await _dropSpool();
    for (final item in files) {
      try {
        await mediaRequest('secure_blob_cancel', {'blob_id': item.id});
      } catch (_) {
        // The relay expires abandoned staged parts independently.
      }
    }
  }

  Future<_Map> _sendQueued(_Map out) async {
    final id = out['op_id'] as String;
    if (_staged?['id'] != id) return _call('secure_send', out);
    if (!_stageEnabled || !_matchesUpload(id)) throw const _ObsoleteAction();
    final count = _staged!['parts'] as int;
    final fields = {...out, 'staged_parts': count};
    try {
      return await _call('secure_send', fields);
    } on GrchatException catch (error) {
      if (error.code != 'PARTS_REQUIRED') rethrow;
    }
    // The outbox can outlive the relay TTL. Restore ciphertext for the same
    // envelope only after a definitive missing-parts response.
    final transfer = SecureMediaTransfer(
      group: groupId!,
      sender: deviceId!,
      cancel: MediaTransferCancellation(),
      isCurrent: () => _matchesUpload(id),
      request: (type, part) => _call(type, {
        ...part,
        'device_id': deviceId,
        'peer_device_id': peerDevice,
        'group_id': groupId,
        'format': 'mls1',
      }),
    );
    _require(
      await transfer.replay(_spool, _staged!['media'] as _Map, id) == count,
    );
    return _call('secure_send', fields);
  }
}
