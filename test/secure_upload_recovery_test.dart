import 'dart:convert';
import 'dart:io';
import 'dart:typed_data';

import 'package:cryptography/cryptography.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:grchat_client/src/chat/file_api.dart';
import 'package:grchat_client/src/secure/secure_media.dart';

void main() {
  test('Album quota rounds up each file before staging', () {
    const p = 32740;
    final sizes = [1024 * p, 1024 * p, 1024 * p, 1023 * p, 1];
    expect(secureAlbumParts(sizes), 4096);
    sizes[3]++;
    expect(secureAlbumParts(sizes), 4097);
  });

  test('Leaving the page pauses, only user cancellation discards', () {
    final leave = AlbumCancellation()..cancel();
    expect(leave.isCancelled, isTrue);
    expect(leave.discardRequested, isFalse);
    final stop = AlbumCancellation()
      ..discard()
      ..cancel();
    expect(stop.isCancelled, isTrue);
    expect(stop.discardRequested, isTrue);
  });

  late Directory root;
  late File spool;
  late Uint8List sample;
  late List<MediaRecord> puts;
  late MediaTransferCancellation cancel;
  setUp(() async {
    root = await Directory.systemTemp.createTemp('gr321-');
    spool = File('${root.path}/queue.upload');
    sample = Uint8List.fromList(utf8.encode('synthetic media snapshot' * 3100));
    puts = [];
    cancel = MediaTransferCancellation();
  });
  tearDown(() async => root.delete(recursive: true));

  SecureMediaTransfer transfer({
    String group = 'room',
    bool interrupt = false,
    bool stop = false,
  }) => SecureMediaTransfer(
    group: group,
    sender: 'one',
    cancel: cancel,
    isCurrent: () => true,
    request: (type, fields) async {
      expect(type, 'secure_blob_put');
      expect(
        fields.keys,
        unorderedEquals(['blob_id', 'upload_id', 'part', 'payload']),
      );
      puts.add(fields);
      if (interrupt) throw const HttpException('transport closed');
      if (stop) cancel.cancel();
      return {'type': type, 'part': fields['part']};
    },
  );

  Future<MediaRecord> snapshot() => transfer().stage([
    SecureUpload.memory(sample, 'private.wav'),
    SecureUpload.memory(Uint8List.fromList([1, 2, 3]), 'note.bin'),
  ], spool);

  test(
    'Restart replays identical encrypted bytes without the original source',
    () async {
      final manifest = await snapshot();
      expect(puts, isEmpty);
      final raw = latin1.decode(await spool.readAsBytes());
      expect(raw, isNot(contains('synthetic media snapshot')));
      expect(raw, isNot(contains('private.wav')));
      sample.fillRange(0, sample.length, 0);
      await expectLater(
        transfer(interrupt: true).replay(spool, manifest, 'batch'),
        throwsA(isA<HttpException>()),
      );
      final reloaded = jsonDecode(jsonEncode(manifest)) as MediaRecord;
      expect(await transfer().replay(File(spool.path), reloaded, 'batch'), 4);
      expect(puts[0], puts[1]);
      expect(puts.skip(1).map((e) => e['part']), [0, 1, 2, 0]);
      expect(puts.every((e) => e['upload_id'] == 'batch'), isTrue);
      expect(root.listSync(), hasLength(1));
    },
  );
  test(
    'Changed group, modified or truncated spool cannot be published',
    () async {
      final manifest = await snapshot();
      final fails = throwsA(isA<SecretBoxAuthenticationError>());
      await expectLater(
        transfer(group: 'other').replay(spool, manifest, 'batch'),
        fails,
      );
      final raw = await spool.readAsBytes();
      raw[4] ^= 1;
      await spool.writeAsBytes(raw);
      await expectLater(transfer().replay(spool, manifest, 'batch'), fails);
      await spool.writeAsBytes(raw.sublist(1));
      await expectLater(
        transfer().replay(spool, manifest, 'batch'),
        throwsFormatException,
      );
      expect(puts, isEmpty);
    },
  );
  test('Stop between blocks prevents subsequent PUTs', () async {
    final manifest = await snapshot();
    await expectLater(
      transfer(stop: true).replay(spool, manifest, 'batch'),
      throwsA(isA<MediaTransferCancelled>()),
    );
    expect(puts, hasLength(1));
  });
}
