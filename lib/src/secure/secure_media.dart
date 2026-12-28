import 'dart:async';
import 'dart:convert';
import 'dart:io';
import 'dart:typed_data';

import 'package:cryptography/cryptography.dart';

import '../app/file_activity.dart';
import '../auth/auth_repository.dart';
import '../chat/file_api.dart';
import '../transport/client_request_id.dart';
import 'secure_dm.dart' show SecureRequest;

typedef MediaRecord = Map<String, dynamic>;
typedef SecureProgress = void Function(double fraction);

enum SecureMediaKind {
  image('Изображение'),
  video('Видео'),
  voice('Аудио'),
  circle('Видеокружок'),
  document('Документ');

  const SecureMediaKind(this.label);
  final String label;

  static SecureMediaKind detect(String name) =>
      switch (name.split('.').last.toLowerCase()) {
        'jpg' || 'jpeg' || 'png' || 'webp' || 'gif' => image,
        'mp4' || 'm4v' || 'mov' => video,
        'm4a' || 'mp3' || 'wav' || 'aac' => voice,
        _ => document,
      };
}

const int _partSize = 32768 - 12 - 16;
const int secureFileLimit = 1024 * _partSize;
const int secureAlbumLimit = 5;

int secureAlbumParts(Iterable<int> lengths) =>
    lengths.fold<int>(0, (n, size) => n + (size + _partSize - 1) ~/ _partSize);

/// Disposing the view interrupts I/O. Only a deliberate user action may
/// discard a committed resume snapshot.
final class AlbumCancellation extends MediaTransferCancellation {
  bool _discard = false;
  bool get discardRequested => _discard;
  void discard() {
    _discard = true;
    cancel();
  }
}

void _validate(bool valid) {
  // Do not include an untrusted filename, ciphertext or key in exceptions.
  if (!valid) throw const FormatException('Invalid secure attachment');
}

String secureDisplayName(String name) {
  final clean = name
      .replaceAll(
        RegExp(r'[\x00-\x1f\x7f<>:"/\\|?*\u202a-\u202e\u2066-\u2069]'),
        '_',
      )
      .trim();
  if (clean.isEmpty || clean == '.' || clean == '..') return 'file';
  return String.fromCharCodes(clean.runes.take(180));
}

class SecureUpload {
  SecureUpload(File file, String filename, this.size, {SecureMediaKind? kind})
    : _file = file,
      _bytes = null,
      name = secureDisplayName(filename),
      kind = kind ?? SecureMediaKind.detect(filename);

  /// The caller owns the buffer until transfer or staging has finished.
  SecureUpload.memory(Uint8List bytes, String filename, {SecureMediaKind? kind})
    : _file = null,
      _bytes = bytes,
      size = bytes.length,
      name = secureDisplayName(filename),
      kind = kind ?? SecureMediaKind.detect(filename);
  final File? _file;
  final Uint8List? _bytes;
  File get file => _file ?? (throw StateError('In-memory upload'));
  final String name;
  final int size;
  final SecureMediaKind kind;

  SecureUpload asCircle(bool value) {
    final type = value ? SecureMediaKind.circle : SecureMediaKind.video;
    return _bytes == null
        ? SecureUpload(file, name, size, kind: type)
        : SecureUpload.memory(_bytes, name, kind: type);
  }
}

class SecureAttachment {
  SecureAttachment._(this.id, this.name, this.size, this.kind, this._key);
  final String id;
  final String name;
  final int size;
  final SecureMediaKind kind;
  final String _key;

  static List<SecureAttachment> parse(MediaRecord record) {
    final files = record['files'];
    _validate(
      record['v'] == 1 &&
          files is List &&
          files.isNotEmpty &&
          files.length <= secureAlbumLimit,
    );
    final seen = <String>{};
    return [for (final item in files as List) _parse(item, seen)];
  }

  static SecureAttachment _parse(dynamic value, Set<String> seen) {
    _validate(value is MediaRecord);
    final item = value as MediaRecord;
    final id = item['id'];
    final name = item['name'];
    final size = item['size'];
    final key = item['key'];
    final kind = SecureMediaKind.values
        .where((k) => k.name == item['kind'])
        .firstOrNull;
    _validate(
      id is String &&
          RegExp(
            r'^[0-9a-f]{8}-[0-9a-f]{4}-4[0-9a-f]{3}-[89ab][0-9a-f]{3}-[0-9a-f]{12}$',
          ).hasMatch(id) &&
          seen.add(id) &&
          name is String &&
          name == secureDisplayName(name) &&
          size is int &&
          size > 0 &&
          size <= secureFileLimit &&
          kind != null &&
          key is String &&
          RegExp(r'^[a-zA-Z0-9+/]{43}=$').hasMatch(key),
    );
    return SecureAttachment._(
      id as String,
      name as String,
      size as int,
      kind!,
      key as String,
    );
  }

  MediaRecord _record() => {
    'id': id,
    'name': name,
    'size': size,
    'kind': kind.name,
    'key': _key,
  };
}

class SecureMediaTransfer {
  SecureMediaTransfer({
    required this.request,
    required this.group,
    required this.sender,
    required this.isCurrent,
    required this.cancel,
    this.progress,
  });

  final SecureRequest request;
  final String group;
  final String sender;
  final bool Function() isCurrent;
  final MediaTransferCancellation cancel;
  final SecureProgress? progress;
  final _cipher = AesGcm.with256bits();

  void _check() {
    if (cancel.isCancelled || !isCurrent()) {
      throw const MediaTransferCancelled();
    }
  }

  // A file has a fresh random AES key. Bind every part to its authenticated
  // manifest and its position, so truncation and reordering fail closed.
  List<int> _aad(SecureAttachment file, int part) => utf8.encode(
    jsonEncode([
      'grchat.secure-media.v1',
      group,
      sender,
      file.id,
      file.name,
      file.kind.name,
      file.size,
      part,
    ]),
  );

  Future<MediaRecord> _part(String type, MediaRecord fields) async {
    for (var attempt = 0; ; attempt++) {
      _check();
      try {
        final response = await request(type, fields);
        _check();
        if (response['type'] == 'error') {
          throw GrchatException(response['code'] as String? ?? 'UNKNOWN');
        }
        _validate(response['type'] == type);
        return response;
      } catch (error) {
        final transient =
            error is SocketException ||
            error is TimeoutException ||
            (error is GrchatException &&
                const {
                  'RATE_LIMITED',
                  'DISCONNECTED',
                  'TIMEOUT',
                }.contains(error.code));
        if (!transient || attempt >= 4) rethrow;
        // Repeat the same ciphertext and UUID after a lost receipt.
        await Future<void>.delayed(Duration(milliseconds: 250 << attempt));
      }
    }
  }

  // Freeze descriptors before any await. The caller still owns each source
  // buffer until staging completes; do not duplicate an entire album in RAM.
  static List<SecureUpload> _selection(List<SecureUpload> files) {
    _validate(files.isNotEmpty && files.length <= secureAlbumLimit);
    final selected = List<SecureUpload>.unmodifiable(files);
    _validate(selected.every((f) => f.size > 0 && f.size <= secureFileLimit));
    _validate(secureAlbumParts(selected.map((item) => item.size)) <= 4096);
    return selected;
  }

  Future<void> _encrypt(
    List<SecureUpload> files,
    List<MediaRecord> manifest,
    Future<void> Function(SecureAttachment, int, Uint8List, int) write,
  ) async {
    for (final source in files) {
      _check();
      final key = await _cipher.newSecretKey();
      try {
        final item = SecureAttachment._(
          newClientRequestId(),
          source.name,
          source.size,
          source.kind,
          base64Encode(await key.extractBytes()),
        );
        manifest.add(item._record());
        final file = await source._file?.open();
        try {
          if (file != null) _validate(await file.length() == item.size);
          for (var index = 0; index * _partSize < item.size; index++) {
            _check();
            final count = (item.size - index * _partSize).clamp(1, _partSize);
            final offset = index * _partSize;
            final plain = file == null
                ? source._bytes!.sublist(offset, offset + count)
                : await file.read(count);
            final SecretBox encrypted;
            try {
              _validate(plain.length == count);
              encrypted = await _cipher.encrypt(
                plain,
                secretKey: key,
                aad: _aad(item, index),
              );
            } finally {
              plain.fillRange(0, plain.length, 0);
            }
            await write(item, index, encrypted.concatenation(), count);
          }
          if (file != null) _validate(await file.length() == item.size);
        } finally {
          await file?.close();
        }
      } finally {
        key.destroy();
      }
    }
  }

  /// Persist only framed ciphertext before making the first network request.
  /// The returned resume record belongs exclusively in the protected vault.
  Future<MediaRecord> stage(List<SecureUpload> files, File spool) =>
      windowFiles.privateTransfer(() async {
        _check();
        final selected = _selection(files);
        final manifest = <MediaRecord>[];
        final handle = await spool.open(mode: FileMode.writeOnly);
        try {
          await _encrypt(selected, manifest, (_, _, bytes, _) async {
            await handle.writeFrom(bytes);
          });
          _check();
          await handle.flush();
          return {'v': 1, 'files': manifest};
        } finally {
          await handle.close();
        }
      });

  /// Replaying every part handles both lost acknowledgements and server expiry.
  /// Authenticate the local chunk before handing it back to the transport.
  Future<int> replay(File spool, MediaRecord manifest, String uploadId) =>
      windowFiles.privateTransfer(() async {
        _check();
        final items = SecureAttachment.parse(manifest);
        final total = items.fold<int>(0, (n, item) => n + item.size);
        final parts = secureAlbumParts(items.map((item) => item.size));
        _validate(parts <= 4096);
        final input = await spool.open();
        var sent = 0;
        try {
          _validate(await input.length() == total + parts * 28);
          for (final item in items) {
            final key = SecretKey(base64Decode(item._key));
            try {
              for (var index = 0; index * _partSize < item.size; index++) {
                _check();
                final count = (item.size - index * _partSize).clamp(
                  1,
                  _partSize,
                );
                final bytes = await input.read(count + 28);
                _validate(bytes.length == count + 28);
                final plain = await _cipher.decrypt(
                  SecretBox.fromConcatenation(
                    bytes,
                    nonceLength: 12,
                    macLength: 16,
                  ),
                  secretKey: key,
                  aad: _aad(item, index),
                );
                if (plain is Uint8List) plain.fillRange(0, plain.length, 0);
                final result = await _part('secure_blob_put', {
                  'upload_id': uploadId,
                  'blob_id': item.id,
                  'part': index,
                  'payload': base64Encode(bytes),
                });
                _validate(result['part'] == index);
                sent += count;
                progress?.call(sent / total);
              }
            } finally {
              key.destroy();
            }
          }
          _check();
          return parts;
        } finally {
          await input.close();
        }
      });

  /// Only publish the manifest through the protected MLS application channel.
  /// A pending or echoed operation owns its blobs even if the final sync failed.
  Future<void> upload(
    List<SecureUpload> files,
    Future<void> Function(MediaRecord media, void Function() queued) publish,
  ) => windowFiles.privateTransfer(() async {
    _check();
    final selected = _selection(files);
    final total = selected.fold<int>(0, (amount, f) => amount + f.size);
    var sent = 0;
    var queued = false;
    final manifest = <MediaRecord>[];
    try {
      await _encrypt(selected, manifest, (item, index, bytes, count) async {
        final result = await _part('secure_blob_put', {
          'blob_id': item.id,
          'part': index,
          'payload': base64Encode(bytes),
        });
        _validate(result['part'] == index);
        sent += count;
        progress?.call(sent / total);
      });
      _check();
      await publish({'v': 1, 'files': manifest}, () => queued = true);
      queued = true;
    } finally {
      if (!queued) {
        for (final item in manifest) {
          if (!isCurrent()) break;
          try {
            await request('secure_blob_cancel', {'blob_id': item['id']});
          } catch (_) {
            // Offline or revoked: only opaque, unpublished blocks remain.
          }
        }
      }
    }
  });

  Future<Uint8List> download(SecureAttachment file) =>
      windowFiles.privateTransfer(() async {
        _check();
        final data = Uint8List(file.size);
        final key = SecretKey(base64Decode(file._key));
        try {
          for (var part = 0; part * _partSize < file.size; part++) {
            final response = await _part('secure_blob_get', {
              'blob_id': file.id,
              'sender_device_id': sender,
              'part': part,
            });
            final encoded = response['payload'];
            _validate(encoded is String && encoded.length <= 43692);
            final bytes = base64Decode(encoded as String);
            final offset = part * _partSize;
            _validate(
              bytes.length == (file.size - offset).clamp(1, _partSize) + 28,
            );
            final box = SecretBox.fromConcatenation(
              bytes,
              nonceLength: 12,
              macLength: 16,
            );
            final plain = await _cipher.decrypt(
              box,
              secretKey: key,
              aad: _aad(file, part),
            );
            try {
              _check();
              data.setAll(offset, plain);
            } finally {
              if (plain is Uint8List) plain.fillRange(0, plain.length, 0);
            }
            progress?.call((offset + plain.length) / file.size);
          }
          _check();
          return data;
        } catch (_) {
          data.fillRange(0, data.length, 0);
          rethrow;
        } finally {
          key.destroy();
        }
      });
}
