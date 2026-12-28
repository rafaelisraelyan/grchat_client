import 'dart:ffi';
import 'dart:io';
import 'dart:isolate';
import 'dart:typed_data';

import 'package:ffi/ffi.dart';

import 'video_thumbnail.dart';

typedef VideoThumbnailExtractor = Future<VideoNoteThumbnail?> Function(File);
typedef VideoTimelineFrame = ({Duration position, VideoNoteThumbnail image});

/// Reads the first video frame from a local MP4 without creating a player.
Future<VideoNoteThumbnail?> extractVideoThumbnail(File file) async {
  if (!Platform.isWindows) return null;
  final path = file.absolute.path;
  try {
    final bytes = await Isolate.run(() => _extractWindowsThumbnail(path));
    return bytes == null ? null : VideoNoteThumbnail.fromBytes(bytes);
  } on ArgumentError {
    // The Flutter tester and older Windows runners do not export this symbol.
    return null;
  }
}

/// Decodes a bounded set of frames on one worker and one native reader.
Future<List<VideoTimelineFrame>> extractVideoThumbnailTimeline(
  File file,
  List<Duration> positions,
) async {
  if (!Platform.isWindows || positions.isEmpty) return const [];
  if (positions.length > 12 ||
      positions.any((position) => position.isNegative)) {
    throw ArgumentError('Invalid video timeline');
  }
  final path = file.absolute.path;
  final milliseconds = positions
      .map((position) => position.inMilliseconds)
      .toList();
  try {
    final frames = await Isolate.run(
      () => _windowsTimeline(path, milliseconds),
    );
    final result = <VideoTimelineFrame>[];
    final timestamps = <int>{};
    for (final frame in frames) {
      final image = VideoNoteThumbnail.fromBytes(frame.jpeg);
      if (image != null && timestamps.add(frame.milliseconds)) {
        result.add((
          position: Duration(milliseconds: frame.milliseconds),
          image: image,
        ));
      }
    }
    return List.unmodifiable(result);
  } on ArgumentError {
    return const [];
  }
}

typedef _NativeTimelineFrame = ({int milliseconds, Uint8List jpeg});
typedef _TimelineNative = Uint32 Function(
  Pointer<Utf16>,
  Pointer<Uint32>,
  Uint32,
  Pointer<Uint8>,
  Pointer<Uint32>,
  Pointer<Uint32>,
);
typedef _TimelineDart = int Function(
  Pointer<Utf16>,
  Pointer<Uint32>,
  int,
  Pointer<Uint8>,
  Pointer<Uint32>,
  Pointer<Uint32>,
);

List<_NativeTimelineFrame> _windowsTimeline(
  String path,
  List<int> milliseconds,
) {
  final extract = DynamicLibrary.executable()
      .lookupFunction<_TimelineNative, _TimelineDart>(
        'GrchatExtractVideoTimeline',
      );
  return using((arena) {
    const capacity = VideoNoteThumbnail.maxBytes;
    final count = milliseconds.length;
    final times = arena<Uint32>(count);
    final lengths = arena<Uint32>(count);
    final samples = arena<Uint32>(count);
    final bytes = arena<Uint8>(count * capacity);
    times.asTypedList(count).setAll(0, milliseconds);
    if (extract(
          path.toNativeUtf16(allocator: arena),
          times,
          count,
          bytes,
          lengths,
          samples,
        ) ==
        0) {
      return const [];
    }
    return [
      for (var index = 0; index < count; index++)
        if (lengths[index] > 0 && lengths[index] <= capacity)
          (
            milliseconds: samples[index],
            jpeg: Uint8List.fromList(
              (bytes + index * capacity).asTypedList(lengths[index]),
            ),
          ),
    ];
  });
}

Uint8List? _extractWindowsThumbnail(String path) {
  final extract = DynamicLibrary.executable()
      .lookupFunction<
        Uint32 Function(Pointer<Utf16>, Pointer<Uint8>, Uint32),
        int Function(Pointer<Utf16>, Pointer<Uint8>, int)
      >('GrchatExtractVideoThumbnail');
  return using((arena) {
    final nativePath = path.toNativeUtf16(allocator: arena);
    final buffer = arena<Uint8>(VideoNoteThumbnail.maxBytes);
    final length = extract(nativePath, buffer, VideoNoteThumbnail.maxBytes);
    return length > 0 && length <= VideoNoteThumbnail.maxBytes
        ? Uint8List.fromList(buffer.asTypedList(length))
        : null;
  });
}
