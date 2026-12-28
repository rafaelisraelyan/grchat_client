import 'dart:convert';
import 'dart:io';
import 'dart:typed_data';
import 'dart:ui' as ui;

import 'package:crypto/crypto.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:grchat_client/src/auth/auth_repository.dart';
import 'package:grchat_client/src/chat/file_api.dart';
import 'package:grchat_client/src/chat/social_moments.dart';
import 'package:grchat_client/src/transport/grchat_connection.dart';

typedef _Json = Map<String, dynamic>;

class _Upload extends GrchatConnection {
  int requests = 0;
  late _Json begin;
  final parts = BytesBuilder();
  @override
  int get socketGeneration => 1;
  @override
  Future<_Json> request(
    String type, {
    String? reqId,
    _Json fields = const {},
  }) async {
    requests++;
    switch (type) {
      case 'ping':
        return {'type': 'pong', 'social_moments_v': 1};
      case 'moment_begin':
        begin = fields;
        return {'type': 'moment_begin_ok', 'id': 'photo', 'part_bytes': 24576};
      case 'moment_put':
        parts.add(base64Decode(fields['data'] as String));
        return {'type': 'moment_put_ok', 'received': parts.length};
      case 'moment_publish':
        expect(sha256.convert(parts.toBytes()).toString(), begin['sha256']);
        return {
          'type': 'moment_publish_ok',
          'item': {
            'id': 'photo',
            'version': 1,
            'author_id': 'me',
            'nick': 'me',
            'mine': true,
            'kind': 'story',
            'text': '',
            'audience': 'self',
            'hours': 24,
            'created_at': '2026-01-01T10:00:00Z',
            'expires_at': '2026-01-02T10:00:00Z',
            'expires_in_ms': 80000000,
            'size_bytes': parts.length,
            'mime': begin['mime'],
            'sha256': begin['sha256'],
          },
        };
      default:
        fail(type);
    }
  }
}

Future<({int w, int h, Uint8List data})> _rgba(Uint8List bytes) async {
  final codec = await ui.instantiateImageCodec(bytes);
  final frame = await codec.getNextFrame();
  try {
    final image = frame.image;
    final data = (await image.toByteData())!;
    return (w: image.width, h: image.height, data: data.buffer.asUint8List());
  } finally {
    frame.image.dispose();
    codec.dispose();
  }
}

Future<Uint8List> _transparent(int width, int height) async {
  final recorder = ui.PictureRecorder();
  final canvas = ui.Canvas(recorder);
  canvas.drawColor(const ui.Color(0x78886655), ui.BlendMode.src);
  final picture = recorder.endRecording();
  final image = await picture.toImage(width, height);
  try {
    final data = (await image.toByteData(format: ui.ImageByteFormat.png))!;
    return data.buffer.asUint8List(data.offsetInBytes, data.lengthInBytes);
  } finally {
    image.dispose();
    picture.dispose();
  }
}

void main() {
  TestWidgetsFlutterBinding.ensureInitialized();
  late _Upload wire;
  late SocialMomentsRepository repo;
  setUp(() {
    wire = _Upload();
    repo = SocialMomentsRepository(
      wire,
      Session(userId: 'me', nick: 'me', token: 'fixture'),
    );
    addTearDown(wire.dispose);
    addTearDown(repo.dispose);
  });

  test(
    'JPEG EXIF orientation is applied to pixels, source headers are omitted',
    () async {
      final source = await File('tool/redesign_media/route.jpg').readAsBytes();
      // Little-endian TIFF orientation 6 means a clockwise quarter-turn.
      final selected = Uint8List.fromList([
        255,
        216,
        255,
        225,
        0,
        34,
        ...ascii.encode('Exif'),
        0,
        0,
        73,
        73,
        42,
        0,
        8,
        0,
        0,
        0,
        1,
        0,
        18,
        1,
        3,
        0,
        1,
        0,
        0,
        0,
        6,
        0,
        0,
        0,
        0,
        0,
        0,
        0,
        ...source.skip(2),
      ]);
      final before = await _rgba(source);
      final result = await repo.publish(
        kind: MomentKind.story,
        media: selected,
        mime: 'image/jpeg',
      );
      expect(result.mime, 'image/png');
      expect(wire.begin.containsKey('original_video_confirmed'), isFalse);
      final sent = wire.parts.toBytes();
      final encoded = latin1.decode(sent);
      expect(encoded, isNot(contains('Exif')));
      expect(encoded, isNot(contains('Lavc')));
      final after = await _rgba(sent);
      expect((after.w, after.h), (before.h, before.w));
      int correct = 0, unrotated = 0;
      for (int y = 0; y < before.h; y++) {
        for (int x = 0; x < before.w; x++) {
          final old = (y * before.w + x) * 4;
          final rotated = (x * after.w + after.w - y - 1) * 4;
          for (var c = 0; c < 3; c++) {
            final value = before.data[old + c];
            correct += (value - after.data[rotated + c]).abs();
            unrotated += (value - after.data[old + c]).abs();
          }
        }
      }
      expect(unrotated, greaterThan(100));
      expect(correct, lessThan(unrotated ~/ 4));
    },
  );

  test('phone-size photo preserves transparency and aspect ratio within wire limits', () async {
    final source = await _transparent(4032, 3024);
    final result = await repo.publish(
      kind: MomentKind.story,
      media: source,
      mime: 'image/png',
    );
    expect(result.sizeBytes, lessThanOrEqualTo(2 * 1024 * 1024));
    final after = await _rgba(wire.parts.toBytes());
    expect((after.w, after.h), (2048, 1536));
    expect(after.data[3], 120);
    expect(after.data.last, 120);
  });

  test(
    'invalid, oversized or mislabeled originals stop before the first request',
    () async {
      for (final data in [
        Uint8List(20),
        Uint8List(24 * 1024 * 1024 + 1),
        await _transparent(8193, 1),
      ]) {
        await expectLater(
          repo.publish(kind: MomentKind.story, media: data, mime: 'image/png'),
          throwsA(isA<MomentMediaException>()),
        );
      }
      await expectLater(
        repo.publish(
          kind: MomentKind.story,
          media: await _transparent(1, 1),
          mime: 'image/jpeg',
        ),
        throwsA(isA<MomentMediaException>()),
      );
      expect(wire.requests, 0);
    },
  );

  test('MP4 requires a fresh explicit confirmation before transfer', () async {
    final movie = await File('tool/redesign_media/route.mp4').readAsBytes();
    await expectLater(
      repo.publish(kind: MomentKind.story, media: movie, mime: 'video/mp4'),
      throwsA(isA<MomentMediaException>()),
    );
    await expectLater(
      repo.publish(
        kind: MomentKind.story,
        media: movie,
        mime: 'video/mp4',
        confirmVideoMetadata: (message) async {
          expect(message, contains('место'));
          expect(message, contains('метаданные'));
          expect(message, contains('резервных копиях'));
          return false;
        },
      ),
      throwsA(isA<MediaTransferCancelled>()),
    );
    expect(wire.requests, 0);
    final result = await repo.publish(
      kind: MomentKind.story,
      media: movie,
      mime: 'video/mp4',
      confirmVideoMetadata: (_) async => true,
    );
    expect(wire.begin['original_video_confirmed'], isTrue);
    expect(result.sizeBytes, movie.length);
    expect(wire.parts.toBytes(), orderedEquals(movie));
  });
}
