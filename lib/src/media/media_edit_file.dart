import 'dart:io';

// Some Windows Media Foundation URL resolvers reject extended-length paths
// even when Dart can open them. Leave room for their internal URI handling.
const _windowsNativePathLimit = 240;

Future<Directory> createMediaTemporaryDirectory({
  Directory? preferredRoot,
}) async {
  final system = Directory.systemTemp.absolute;
  final preferred = preferredRoot?.absolute ?? system;
  final root = !Platform.isWindows || _fitsTemporaryPath(preferred)
      ? preferred
      : system;
  if (Platform.isWindows && !_fitsTemporaryPath(root)) {
    throw const FileSystemException(
      'No short native media temporary directory',
    );
  }
  return root.createTemp('grm-');
}

bool _fitsTemporaryPath(Directory root) =>
    root.path.length <= _windowsNativePathLimit - 24;

class NativeMediaFile {
  NativeMediaFile._(this.file, this._temporary);

  final File file;
  final Directory? _temporary;
  Future<void>? _release;

  Future<void> release() =>
      _release ??= removeMediaTemporaryDirectory(_temporary);

  static Future<NativeMediaFile> open(
    File source, {
    required bool video,
    required int maxBytes,
    String? audioExtension,
    bool Function()? cancelled,
  }) async {
    final absolute = source.absolute;
    if (!Platform.isWindows ||
        absolute.path.length <= _windowsNativePathLimit) {
      return NativeMediaFile._(absolute, null);
    }
    final length = await absolute.length();
    if (length <= 0 || length > maxBytes || cancelled?.call() == true) {
      throw const FileSystemException('Native media source is unavailable');
    }
    final extension = video ? 'mp4' : audioExtension ?? 'm4a';
    if (!const {
      'mp4',
      'm4a',
      'mp3',
      'wav',
      'flac',
      'ogg',
    }.contains(extension)) {
      throw const FileSystemException('Unsupported native media format');
    }
    final directory = await createMediaTemporaryDirectory();
    final target = File.fromUri(directory.uri.resolve('m.$extension'));
    try {
      await _copyBounded(absolute, target, length, cancelled);
      return NativeMediaFile._(target, directory);
    } catch (_) {
      await removeMediaTemporaryDirectory(directory);
      rethrow;
    }
  }

  static Future<void> _copyBounded(
    File source,
    File target,
    int length,
    bool Function()? cancelled,
  ) async {
    final output = await target.open(mode: FileMode.writeOnly);
    try {
      var copied = 0;
      await for (final chunk in source.openRead()) {
        if (cancelled?.call() == true || copied + chunk.length > length) {
          throw const FileSystemException('Native media source changed');
        }
        await output.writeFrom(chunk);
        copied += chunk.length;
      }
      if (copied != length || cancelled?.call() == true) {
        throw const FileSystemException('Native media source changed');
      }
    } finally {
      await output.close();
    }
  }
}

Future<void> removeMediaTemporaryDirectory(Directory? directory) async {
  if (directory == null) return;
  try {
    await directory.delete(recursive: true);
  } on FileSystemException {
    // A native backend may already have removed its temporary media.
  }
}
