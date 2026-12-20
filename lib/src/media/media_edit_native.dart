import 'dart:ffi';
import 'dart:isolate';

import 'package:ffi/ffi.dart';
import 'package:path/path.dart' as p;

/// WinRT StorageFile rejects dot segments and mixed separators accepted by
/// dart:io. Leave verbatim device paths alone: their segments are literal.
String windowsMediaPath(String source) {
  if (source.contains('\u0000')) throw ArgumentError('Invalid media path');
  if (source.startsWith(r'\\?\') || source.startsWith(r'\\.\')) return source;
  return p.windows.normalize(source);
}

typedef NativeMediaEdit = ({
  int durationMs,
  int width,
  int height,
  List<int> waveform,
});

Future<NativeMediaEdit> trimNativeMedia({
  required String source,
  required String destination,
  required bool video,
  required int startMs,
  required int endMs,
  required int width,
  required int height,
  required int maxDurationMs,
}) => Isolate.run(
  () => _trim(
    source,
    destination,
    video,
    startMs,
    endMs,
    width,
    height,
    maxDurationMs,
  ),
);

NativeMediaEdit _trim(
  String source,
  String destination,
  bool video,
  int startMs,
  int endMs,
  int width,
  int height,
  int maxDurationMs,
) {
  final trim = DynamicLibrary.executable()
      .lookupFunction<_TrimNative, _TrimDart>('GrchatTrimMedia');
  return using((arena) {
    final metadata = arena<Uint32>(4);
    final peaks = arena<Uint8>(96);
    final status = trim(
      windowsMediaPath(source).toNativeUtf16(allocator: arena),
      windowsMediaPath(destination).toNativeUtf16(allocator: arena),
      video ? 1 : 0,
      startMs,
      endMs,
      width,
      height,
      maxDurationMs,
      metadata,
      peaks,
    );
    if (status != 0 || metadata[3] > 96) {
      throw StateError(
        'Windows media export failed (0x${status.toUnsigned(32).toRadixString(16)})',
      );
    }
    return (
      durationMs: metadata[0],
      width: metadata[1],
      height: metadata[2],
      waveform: List.of(peaks.asTypedList(metadata[3])),
    );
  });
}

typedef _TrimNative = Int32 Function(
  Pointer<Utf16>,
  Pointer<Utf16>,
  Uint32,
  Uint32,
  Uint32,
  Uint32,
  Uint32,
  Uint32,
  Pointer<Uint32>,
  Pointer<Uint8>,
);
typedef _TrimDart = int Function(
  Pointer<Utf16>,
  Pointer<Utf16>,
  int,
  int,
  int,
  int,
  int,
  int,
  Pointer<Uint32>,
  Pointer<Uint8>,
);

Future<void> joinVideoSegments(String target, int count) => Isolate.run(() {
  final join = DynamicLibrary.executable()
      .lookupFunction<
        Int32 Function(Pointer<Utf16>, Uint32),
        int Function(Pointer<Utf16>, int)
      >('GrchatJoinSegments');
  final path = target.replaceAll('/', '\\').toNativeUtf16();
  try {
    final result = join(path, count);
    if (result != 0) throw StateError('Video composition failed ($result)');
  } finally {
    malloc.free(path);
  }
});
