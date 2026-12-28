part of 'social_moments_strip.dart';

/// The picker grants ownership of its in-memory copy to the editor. It accepts
/// no URL and never exports a file name to a chat or to the server.
typedef MomentSelection = ({Uint8List bytes, String mime});
final momentMediaPickerProvider =
    Provider<Future<MomentSelection?> Function(bool)>((_) => _pickMoment);

Future<MomentSelection?> _pickMoment(bool videoAllowed) async {
  final file = await FilePicker.pickFile(
    type: FileType.custom,
    dialogTitle: videoAllowed
        ? 'Изображение или видео истории'
        : 'Изображение статуса',
    allowedExtensions: ['png', 'jpg', 'jpeg', if (videoAllowed) 'mp4'],
  );
  if (file == null) return null;
  final mime = switch (file.name.split('.').last.toLowerCase()) {
    'jpg' || 'jpeg' => 'image/jpeg',
    'png' => 'image/png',
    'mp4' when videoAllowed => 'video/mp4',
    _ => throw const MomentMediaException(
      'Выберите фото PNG или JPEG либо видео MP4 для истории.',
    ),
  };
  final video = mime == 'video/mp4';
  final limit = (video ? 8 : 24) * 1024 * 1024;
  final size = await file.xFile.length();
  if (size <= 0 || size > limit) {
    throw MomentMediaException(
      video
          ? 'Выберите MP4 не больше 8 МиБ.'
          : 'Выберите фото не больше 24 МиБ.',
    );
  }
  final data = Uint8List(size);
  var offset = 0;
  try {
    await for (final chunk in file.readAsByteStream()) {
      if (offset + chunk.length > size) throw const FormatException();
      data.setRange(offset, offset + chunk.length, chunk);
      offset += chunk.length;
    }
    if (offset != size) throw const FormatException();
    return (bytes: data, mime: mime);
  } catch (_) {
    data.fillRange(0, data.length, 0);
    throw const MomentMediaException(
      'Файл недоступен или изменился. Выберите его заново.',
    );
  }
}

// Display one decoded frame without populating Flutter's shared ImageCache.
// Bound both the original and the sampled dimensions before decoding.
Future<ui.Image> _decodeMoment(
  Uint8List bytes,
  String mime, {
  bool local = false,
}) async {
  const invalid = MomentMediaException(
    'Не удалось показать это фото. Выберите неподвижное изображение PNG или JPEG.',
  );
  final jpeg = local && mime == 'image/jpeg';
  if (bytes.length < 8 || bytes.length > (local ? 24 : 2) * 1024 * 1024) {
    throw invalid;
  }
  if (jpeg) {
    if (bytes.first != 255 ||
        bytes[1] != 216 ||
        bytes[bytes.length - 2] != 255 ||
        bytes.last != 217) {
      throw invalid;
    }
  } else {
    const png = [137, 80, 78, 71, 13, 10, 26, 10];
    for (var i = 0; i < png.length; i++) {
      if (bytes[i] != png[i]) throw invalid;
    }
  }
  ui.ImmutableBuffer? memory;
  ui.ImageDescriptor? descriptor;
  ui.Codec? codec;
  try {
    memory = await ui.ImmutableBuffer.fromUint8List(bytes);
    descriptor = await ui.ImageDescriptor.encoded(memory);
    final width = descriptor.width;
    final height = descriptor.height;
    final maxEdge = local ? 8192 : 2048;
    if (width < 1 ||
        height < 1 ||
        width > maxEdge ||
        height > maxEdge ||
        width * height > (jpeg ? 48000000 : 16000000)) {
      throw invalid;
    }
    final ratio = math.min(1.0, 1280 / math.max(width, height));
    codec = await descriptor.instantiateCodec(
      targetWidth: math.max(1, (width * ratio).round()),
      targetHeight: math.max(1, (height * ratio).round()),
    );
    if (codec.frameCount != 1) throw invalid;
    return (await codec.getNextFrame()).image;
  } catch (_) {
    throw invalid;
  } finally {
    codec?.dispose();
    descriptor?.dispose();
    memory?.dispose();
  }
}

/// Mirror the server's self-contained data reference check before submitting
/// a local preview to the native player. Unknown or external dref is rejected.
bool _localVideo(Uint8List bytes) {
  if (bytes.length < 24 || bytes.length > 8 * 1024 * 1024) return false;
  final data = ByteData.sublistView(bytes);
  if (data.getUint32(4) != 0x66747970) return false;
  const path = [0x7472616b, 0x6d646961, 0x6d696e66, 0x64696e66, 0x64726566];
  int tracks(int start, int limit, int level) {
    var count = 0;
    var video = false;
    for (var p = start; p < limit;) {
      if (limit - p < 8) return -1;
      final size = data.getUint32(p);
      if (size < 8 || size > limit - p) return -1;
      final kind = data.getUint32(p + 4);
      if (level == 2 && kind == 0x68646c72 && size >= 20) {
        video = data.getUint32(p + 16) == 0x76696465;
      }
      if (kind == path[level]) {
        if (level == 4) {
          if (size != 28 ||
              data.getUint32(p + 12) != 1 ||
              data.getUint32(p + 16) != 12 ||
              data.getUint32(p + 20) != 0x75726c20 ||
              data.getUint32(p + 24) != 1) {
            return -1;
          }
          count++;
        } else {
          final nested = tracks(p + 8, p + size, level + 1);
          if (nested < 0) return -1;
          count += nested;
        }
      }
      p += size;
    }
    if (level == 2 && count != 1) return -1;
    return level == 2 && !video ? 0 : count;
  }

  var video = false;
  var payload = false;
  for (var p = 0; p < bytes.length;) {
    if (bytes.length - p < 8) return false;
    final size = data.getUint32(p);
    if (size < 8 || size > bytes.length - p || (p == 0 && size < 16)) {
      return false;
    }
    final kind = data.getUint32(p + 4);
    if (kind == 0x6d646174 && size > 8) payload = true;
    if (kind == 0x6d6f6f76) {
      final count = tracks(p + 8, p + size, 0);
      if (count < 0) return false;
      if (count > 0) video = true;
    }
    p += size;
  }
  return video && payload;
}

/// The local preview borrows the existing private decoder. It has no upload
/// side effects and cannot stop a later playback session.
class _VideoPreview {
  _VideoPreview(this.decoder);
  final MediaPlayback decoder;
  final id = 'moment-preview:${newClientRequestId()}';
  final _revoked = Completer<void>();
  Timer? _timer;
  bool get valid => !_revoked.isCompleted;

  Future<void> start(Uint8List bytes) async {
    if (!Platform.isWindows) {
      throw UnsupportedError('Video playback unavailable');
    }
    if (!_localVideo(bytes)) {
      throw const MomentMediaException(
        'Выберите MP4 без внешних ссылок и размером до 8 МиБ.',
      );
    }
    final copy = Uint8List.fromList(bytes);
    try {
      await decoder.openSecureAttachment(
        id,
        copy,
        voice: false,
        permitted: () => valid,
        revoked: _revoked.future,
      );
      if (!valid) {
        await decoder.stopMessage(id);
        throw const MediaTransferCancelled();
      }
      _timer = Timer(const Duration(minutes: 14, seconds: 59), close);
    } catch (_) {
      copy.fillRange(0, copy.length, 0);
      rethrow;
    }
  }

  void close() {
    if (!valid) return;
    _timer?.cancel();
    _revoked.complete();
    scheduleMicrotask(() => decoder.stopMessage(id));
  }
}

class _MomentImage extends StatelessWidget {
  const _MomentImage(this.image);
  final ui.Image image;
  @override
  Widget build(BuildContext context) => Semantics(
    image: true,
    label: 'Фото',
    child: RawImage(
      image: image,
      fit: BoxFit.contain,
      width: double.infinity,
      height: double.infinity,
    ),
  );
}

class _MomentVideoFrame extends StatelessWidget {
  const _MomentVideoFrame(this.controller);
  final VideoPlayerController controller;
  @override
  Widget build(BuildContext context) => Center(
    child: AspectRatio(
      aspectRatio: controller.value.aspectRatio,
      child: VideoPlayer(controller),
    ),
  );
}
