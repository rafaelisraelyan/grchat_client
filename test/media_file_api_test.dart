import 'dart:async';
import 'dart:convert';
import 'dart:io';
import 'dart:typed_data';

import 'package:crypto/crypto.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:grchat_client/src/auth/auth_repository.dart';
import 'package:grchat_client/src/chat/file_api.dart';
import 'package:grchat_client/src/chat/models.dart';
import 'package:grchat_client/src/transport/grchat_connection.dart';

const _chunkSize = 24576;
const _uploadId = 'c47f1705-5418-4089-b1ad-4042ce7e01cb';

class _Connection extends GrchatConnection {
  final received = <({String type, Map<String, dynamic> fields})>[];
  final messages = StreamController<Map<String, dynamic>>.broadcast();
  late FutureOr<Map<String, dynamic>> Function(String type) respond;

  @override
  Stream<Map<String, dynamic>> get pushes => messages.stream;

  @override
  Future<Map<String, dynamic>> request(
    String type, {
    String? reqId,
    Map<String, dynamic> fields = const {},
  }) async {
    received.add((type: type, fields: fields));
    return respond(type);
  }
}

void main() {
  late Directory directory;
  late _Connection connection;
  late FileApi api;
  late File source;
  late Uint8List bytes;
  final media = MediaMessageMetadata.voice(
    durationMs: 1800,
    waveform: [0, 64, 255],
  );

  setUp(() async {
    directory = await Directory.systemTemp.createTemp('grchat_test_media');
    connection = _Connection();
    api = FileApi(connection, Session(userId: 'u', nick: 'n', token: 'test'));
    bytes = Uint8List.fromList(List.generate(_chunkSize + 17, (i) => i % 256));
    source = await File('${directory.path}${Platform.pathSeparator}source.m4a')
        .writeAsBytes(bytes);
  });

  tearDown(() async {
    await connection.messages.close();
    await connection.dispose();
    await source.delete();
    await directory.delete();
  });

  test('media support uses the negotiated pong capability', () async {
    connection.respond = (_) => {'type': 'pong'};
    expect(await api.supportsMedia(), isFalse);
    connection.respond = (_) => {'type': 'pong', 'media_v': 1};
    expect(await api.supportsMedia(), isTrue);
  });

  test('typed retry resumes at the acknowledged offset', () async {
    connection.respond = (type) => switch (type) {
      'file_offer' => {
        'file_id': 'f',
        'chunk_size': _chunkSize,
        'received_bytes': _chunkSize,
        'media_v': 1,
      },
      _ => {'type': 'ok'},
    };
    final progress = <double>[];
    await api.uploadMedia(
      channelId: null,
      dmId: 'd',
      file: source,
      media: media,
      uploadId: _uploadId,
      onProgress: progress.add,
    );
    expect(connection.received.map((request) => request.type), [
      'file_offer',
      'file_chunk',
      'file_commit',
    ]);
    final offer = connection.received.first.fields;
    expect(offer['upload_id'], _uploadId);
    expect(offer['mime'], 'audio/mp4');
    expect(offer['dm_id'], 'd');
    expect(offer['media'], {
      'v': 1,
      'kind': 'voice_message',
      'duration_ms': 1800,
      'waveform': [0, 64, 255],
      'sha256': sha256.convert(bytes).toString(),
    });
    final chunk = connection.received[1].fields;
    expect(chunk['index'], 1);
    expect(base64Decode(chunk['data'] as String), bytes.sublist(_chunkSize));
    expect(progress, [_chunkSize / bytes.length, 1]);
  });

  test(
    'typed retry after a lost commit response sends no extra chunks',
    () async {
      var offerCount = 0;
      connection.respond = (type) {
        if (type == 'file_offer') {
          return {
            'file_id': 'f',
            'chunk_size': _chunkSize,
            'received_bytes': 0,
            'media_v': 1,
            if (++offerCount > 1) 'committed': true,
          };
        }
        if (type == 'file_commit') throw TimeoutException('lost reply');
        return {'type': 'ok'};
      };
      Future<void> send() => api.uploadMedia(
        channelId: 'c',
        dmId: null,
        file: source,
        media: media,
        uploadId: _uploadId,
      );
      await expectLater(send(), throwsA(isA<TimeoutException>()));
      await send();
      expect(connection.received.map((request) => request.type), [
        'file_offer',
        'file_chunk',
        'file_chunk',
        'file_commit',
        'file_offer',
      ]);
    },
  );

  test('cancellation aborts staging and skips commit', () async {
    connection.respond = (type) => switch (type) {
      'file_offer' => {
        'file_id': 'f',
        'chunk_size': _chunkSize,
        'received_bytes': 0,
        'media_v': 1,
      },
      _ => {'type': 'ok'},
    };
    final cancellation = MediaTransferCancellation();
    await expectLater(
      api.uploadMedia(
        channelId: null,
        dmId: 'd',
        file: source,
        media: media,
        uploadId: _uploadId,
        onProgress: (progress) {
          if (progress > 0) cancellation.cancel();
        },
        cancellation: cancellation,
      ),
      throwsA(isA<MediaTransferCancelled>()),
    );
    expect(connection.received.map((request) => request.type), [
      'file_offer',
      'file_chunk',
      'file_abort',
    ]);
  });

  test('downloads chunk by chunk and validates the message digest', () async {
    final target = File(
      '${directory.path}${Platform.pathSeparator}receive.m4a',
    );
    addTearDown(() async {
      if (await target.exists()) await target.delete();
    });
    connection.respond = (type) {
      expect(type, 'file_get');
      scheduleMicrotask(() {
        connection.messages.add({
          'type': 'file_data',
          'file_id': 'f',
          'index': 0,
          'data': base64Encode(bytes.sublist(0, _chunkSize)),
        });
        connection.messages.add({
          'type': 'file_data',
          'file_id': 'f',
          'index': 1,
          'data': base64Encode(bytes.sublist(_chunkSize)),
        });
        connection.messages.add({'type': 'file_end', 'file_id': 'f'});
      });
      return {
        'type': 'file_begin',
        'file_id': 'f',
        'mime': 'audio/mp4',
        'size_bytes': bytes.length,
        'total_chunks': 2,
      };
    };
    final attachment = Attachment(
      fileId: 'f',
      filename: 'voice.m4a',
      sizeBytes: bytes.length,
      mime: 'audio/mp4',
    );
    final valid = MediaMessageMetadata.fromJson(
      media.toOfferJson(sha256.convert(bytes).toString()),
    )!;
    await api.downloadMedia(attachment, valid, target);
    expect(await target.readAsBytes(), bytes);
    final wrong = MediaMessageMetadata.fromJson(media.toOfferJson('0' * 64))!;
    await expectLater(
      api.downloadMedia(attachment, wrong, target),
      throwsA(
        isA<GrchatException>().having(
          (e) => e.code,
          'code',
          'MEDIA_HASH_MISMATCH',
        ),
      ),
    );
  });
}
