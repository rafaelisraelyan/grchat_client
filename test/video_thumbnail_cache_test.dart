import 'dart:convert';
import 'dart:io';
import 'dart:typed_data';

import 'package:flutter/material.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:grchat_client/src/app/theme.dart';
import 'package:grchat_client/src/chat/models.dart';
import 'package:grchat_client/src/chat/widgets/media_thumbnail.dart';
import 'package:grchat_client/src/media/video_thumbnail.dart';

void main() {
  final bytes = File('tool/redesign_media/route.jpg').readAsBytesSync();
  final wire = base64Encode(bytes);
  Attachment attachment() => Attachment.fromJson({
    'file_id': 'same-file',
    'filename': 'clip.mp4',
    'mime': 'video/mp4',
    'size_bytes': 45678,
    'thumbnail_jpeg': wire,
  });

  test('poster cache keys compare the complete immutable JPEG', () {
    final first = attachment().thumbnail!;
    final second = attachment().thumbnail!;
    expect(identical(first.jpeg, second.jpeg), isFalse);
    expect(MemoryImage(first.jpeg), isNot(equals(MemoryImage(second.jpeg))));
    final a = VideoThumbnailImage(first);
    final b = VideoThumbnailImage(second);
    expect(a, b);
    expect(a.hashCode, b.hashCode);
    expect(a, isNot(equals(MemoryImage(first.jpeg))));
    expect(() => a.bytes.first = 0, throwsUnsupportedError);

    // Insert a valid JPEG APP15 segment. No message ID or sampled prefix
    // should make this changed content reuse the previous cache entry.
    final variant = Uint8List.fromList([
      ...bytes.take(2),
      0xff,
      0xef,
      0,
      3,
      5,
      ...bytes.skip(2),
    ]);
    final c = VideoThumbnailImage(VideoNoteThumbnail.fromBytes(variant)!);
    variant[6] = 9;
    final d = VideoThumbnailImage(VideoNoteThumbnail.fromBytes(variant)!);
    expect(c.bytes[6], 5);
    expect({a, b, c, d}, hasLength(3));
  });

  testWidgets('a fresh attachment page reuses the same decoded poster', (
    tester,
  ) async {
    Future<ImageProvider> load() async {
      await tester.pumpWidget(
        MaterialApp(
          theme: grchatDark,
          home: SizedBox.square(
            dimension: 180,
            child: VideoAttachmentPreview(attachment()),
          ),
        ),
      );
      return tester.widget<Image>(find.byType(Image)).image;
    }

    final first = await load();
    final cache = PaintingBinding.instance.imageCache;
    final key = await first.obtainKey(ImageConfiguration.empty);
    expect(cache.containsKey(key), isTrue);
    final completer = cache.putIfAbsent(
      key,
      () => throw StateError('missing poster'),
    );
    await tester.pumpWidget(const SizedBox.shrink());
    final second = await load();
    final secondKey = await second.obtainKey(ImageConfiguration.empty);
    expect(key, secondKey);
    expect(
      cache.putIfAbsent(secondKey, () => throw StateError('duplicate decode')),
      same(completer),
    );
    await tester.pumpWidget(const SizedBox.shrink());
    await first.evict();
  });
}
