import 'dart:async';
import 'dart:convert';
import 'dart:io';
import 'dart:typed_data';

import 'package:cryptography/cryptography.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:grchat_client/src/chat/file_api.dart';
import 'package:grchat_client/src/secure/secure_media.dart';
import 'package:grchat_client/src/secure/secure_media_source.dart';

void main() {
  test('NIST GCM-AES256 example 1', () async {
    // https://csrc.nist.gov/CSRC/media/Projects/Cryptographic-Standards-and-Guidelines/documents/examples/AES_GCM.pdf
    List<int> hex(String text) => [
      for (var i = 0; i < text.length; i += 2)
        int.parse(text.substring(i, i + 2), radix: 16),
    ];
    final box = await AesGcm.with256bits().encrypt(
      const [],
      secretKey: SecretKey(hex('FEFFE9928665731C6D6A8F9467308308' * 2)),
      nonce: hex('CAFEBABEFACEDBADDECAF888'),
    );
    expect(box.mac.bytes, hex('FD2CAA16A5832E76AA132C1453EEDA7E'));
  });

  late Directory directory;
  late SecureUpload fixture;
  late Uint8List data;
  late Map<String, Map<int, String>> blocks;
  late MediaTransferCancellation cancellation;
  late List<String> sent;
  var loseReceipt = false;
  setUp(() async {
    directory = await Directory.systemTemp.createTemp('gr-b04-');
    data = Uint8List.fromList(List.generate(66921, (i) => i % 256));
    final file = await File.fromUri(directory.uri.resolve('input.bin'))
        .writeAsBytes(data);
    fixture = SecureUpload(file, 'synthetic-title.bin', data.length);
    blocks = {};
    cancellation = MediaTransferCancellation();
    sent = [];
    loseReceipt = false;
  });
  tearDown(() async {
    await directory.delete(recursive: true);
  });

  Future<MediaRecord> request(String type, MediaRecord fields) async {
    final id = fields['blob_id'] as String;
    final part = fields['part'] as int?;
    expect(jsonEncode(fields), isNot(contains('synthetic-title')));
    switch (type) {
      case 'secure_blob_put':
        expect(fields.keys, unorderedEquals(['blob_id', 'part', 'payload']));
        final payload = fields['payload'] as String;
        expect(base64Decode(payload).length, lessThanOrEqualTo(32768));
        sent.add(payload);
        (blocks[id] ??= {})[part!] = payload;
        if (loseReceipt) {
          loseReceipt = false;
          throw TimeoutException('lost');
        }
        return {'type': type, 'part': part};
      case 'secure_blob_get':
        return {'type': type, 'payload': blocks[id]![part]!};
      case 'secure_blob_cancel':
        blocks.remove(id);
        return {'type': type, 'cancelled': true};
    }
    throw StateError('Ordinary transport called');
  }

  SecureMediaTransfer transfer({
    String group = 'group',
    String sender = 'one',
    SecureProgress? progress,
  }) => SecureMediaTransfer(
    request: request,
    group: group,
    sender: sender,
    isCurrent: () => true,
    cancel: cancellation,
    progress: progress,
  );
  Future<MediaRecord> send() async {
    late MediaRecord manifest;
    await transfer().upload([fixture], (record, queued) async {
      manifest = record;
      queued();
    });
    return manifest;
  }

  test(
    'Album uses five independent keys and retries identical ciphertext',
    () async {
      loseReceipt = true;
      late MediaRecord manifest;
      await transfer().upload(
        [
          for (final kind in SecureMediaKind.values)
            SecureUpload(fixture.file, fixture.name, fixture.size, kind: kind),
        ],
        (record, queued) async {
          manifest = record;
          queued();
        },
      );
      expect(sent[0], sent[1]);
      expect(blocks.length, 5);
      expect(
        (manifest['files'] as List).map((e) => e['key']).toSet().length,
        5,
      );
      for (final item in SecureAttachment.parse(manifest)) {
        expect(await transfer().download(item), data);
      }
      expect(directory.listSync(), hasLength(1));
    },
  );

  test('Changing order, identity, group, manifest, or ciphertext invalidates media', () async {
    final manifest = await send();
    final item = SecureAttachment.parse(manifest).single;
    final failed = throwsA(isA<SecretBoxAuthenticationError>());
    await expectLater(transfer(group: 'different').download(item), failed);
    await expectLater(transfer(sender: 'other').download(item), failed);
    (manifest['files'] as List).first['name'] = 'changed.pdf';
    await expectLater(
      transfer().download(SecureAttachment.parse(manifest).single),
      failed,
    );
    final parts = blocks[item.id]!;
    final original = parts[0]!;
    parts[0] = parts[1]!;
    await expectLater(transfer().download(item), failed);
    final corrupt = base64Decode(original);
    corrupt[13] ^= 1;
    parts[0] = base64Encode(corrupt);
    await expectLater(transfer().download(item), failed);
    parts[0] = base64Encode(corrupt.sublist(1));
    await expectLater(transfer().download(item), throwsFormatException);
  });

  test(
    'Cancelled upload discards unpublished parts and does not send MLS',
    () async {
      await expectLater(
        transfer(progress: (_) => cancellation.cancel())
            .upload([fixture], (_, _) async {
              fail('operation must not be sent');
            }),
        throwsA(isA<MediaTransferCancelled>()),
      );
      expect(blocks, isEmpty);
    },
  );

  test('Lost MLS receipt keeps all queued parts', () async {
    await expectLater(
      transfer().upload([fixture], (_, queued) async {
        queued();
        throw TimeoutException('lost');
      }),
      throwsA(isA<TimeoutException>()),
    );
    expect(blocks.values.single.length, 3);
  });

  test('Malformed metadata is rejected before loading', () async {
    final manifest = await send();
    final files = manifest['files'] as List;
    expect(
      () => SecureAttachment.parse({
        'v': 1,
        'files': [files.first, files.first],
      }),
      throwsFormatException,
    );
    files.first['size'] = secureFileLimit + 1;
    expect(() => SecureAttachment.parse(manifest), throwsFormatException);
    expect(secureDisplayName(r'../a\b.exe'), isNot(contains('/')));
  });

  test('Private loopback source supports range, refuses foreign paths and clears its buffer', () async {
    final source = await SecureVideoSource.open(data);
    final client = HttpClient()..findProxy = (_) => 'DIRECT';
    try {
      final get = await client.getUrl(source.uri);
      get.headers.set('Range', 'bytes=32-55');
      final reply = await get.close();
      expect(reply.statusCode, 206);
      expect(reply.headers.value('cache-control'), contains('no-store'));
      expect(
        await reply.expand((bytes) => bytes).toList(),
        data.sublist(32, 56),
      );
      final invalid = await client.getUrl(source.uri.replace(path: '/other'));
      final error = await invalid.close();
      expect(error.statusCode, 404);
      await error.drain<void>();
      final cross = await client.getUrl(source.uri);
      cross.headers.set('Origin', 'https://invalid.example');
      final forbidden = await cross.close();
      expect(forbidden.statusCode, 404);
      await forbidden.drain<void>();
    } finally {
      client.close(force: true);
      await source.close();
    }
    expect(data.every((b) => b == 0), isTrue);
  }, skip: !Platform.isWindows);
  test('Staging freezes the selected album before opening the spool', () async {
    final files = [SecureUpload.memory(data, 'chosen.mp4').asCircle(true)];
    final staging = transfer().stage(files, File('${directory.path}/album'));
    files[0] = SecureUpload.memory(data, 'other.mp4');
    final staged = SecureAttachment.parse(await staging).single;
    expect(staged.name, 'chosen.mp4');
    expect(staged.kind, SecureMediaKind.circle);
  });

  test('Upload cannot switch a later file during the first PUT', () async {
    final files = [fixture, SecureUpload.memory(data, 'chosen.wav')];
    late MediaRecord manifest;
    await transfer(
      progress: (_) {
        files[1] = SecureUpload.memory(data, 'other.wav');
      },
    ).upload(files, (record, queued) async {
      manifest = record;
      queued();
    });
    expect(SecureAttachment.parse(manifest).last.name, 'chosen.wav');
  });

  test('Oversized selection fails before touching the spool', () async {
    final spool = File('${directory.path}/album');
    final invalid = SecureUpload(fixture.file, 'large', secureFileLimit + 1);
    await expectLater(
      transfer().stage([invalid], spool),
      throwsFormatException,
    );
    expect(await spool.exists(), isFalse);
  });

  test('Loopback video seeks by suffix for trailing MP4 metadata', () async {
    final source = await SecureVideoSource.open(data);
    final client = HttpClient()..findProxy = (_) => 'DIRECT';
    try {
      for (final suffix in [1, 200, data.length + 1]) {
        final request = await client.getUrl(source.uri);
        request.headers.set('Range', 'bytes=-$suffix');
        final response = await request.close();
        final start = (data.length - suffix).clamp(0, data.length);
        expect(response.statusCode, 206);
        expect(
          response.headers.value('content-range'),
          'bytes $start-${data.length - 1}/${data.length}',
        );
        expect(await response.expand((b) => b).toList(), data.sublist(start));
      }
      for (final range in [
        'bytes=-0',
        'bytes=-',
        'bytes=6-2',
        'bytes=0-4,9-20',
      ]) {
        final request = await client.getUrl(source.uri);
        request.headers.set('Range', range);
        final response = await request.close();
        expect(response.statusCode, 416);
        expect(await response.expand((b) => b).toList(), isEmpty);
      }
    } finally {
      client.close(force: true);
      await source.close();
    }
  }, skip: !Platform.isWindows);
}
