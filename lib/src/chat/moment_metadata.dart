part of 'social_moments.dart';

/// Show the warning in a separate confirmation step for each selected video.
/// The callback must return false on dismissal or cancellation.
typedef MomentVideoConfirmation = Future<bool> Function(String warning);

const momentVideoMetadataWarning =
    'В исходном MP4 могут остаться место и время съёмки, сведения об устройстве '
    'и другие метаданные. Сервер и выбранные получатели получат файл целиком. '
    'У получателей и в резервных копиях он может сохраниться после окончания истории. '
    'Отправить исходное видео?';

class MomentMediaException implements Exception {
  const MomentMediaException(this.message);
  final String message;
  @override
  String toString() => message;
}

const _invalidPhoto = MomentMediaException(
  'Не удалось безопасно подготовить фото. Выберите другое неподвижное изображение PNG или JPEG.',
);
const _photoTooLarge = MomentMediaException(
  'После удаления метаданных фото больше 2 МиБ. Выберите изображение меньшего размера.',
);
const _signature = [137, 80, 78, 71, 13, 10, 26, 10];

bool _png(Uint8List bytes) {
  if (bytes.length < _signature.length) return false;
  for (var i = 0; i < _signature.length; i++) {
    if (bytes[i] != _signature[i]) return false;
  }
  return true;
}

/// Only copy the codec's required pixel chunks, palette and transparency.
/// Do not propagate ICC, private chunks, acquisition time or textual metadata.
Uint8List _pixelsOnly(ByteData encoded) {
  final bytes = encoded.buffer.asUint8List(
    encoded.offsetInBytes,
    encoded.lengthInBytes,
  );
  if (!_png(bytes)) throw _invalidPhoto;
  if (bytes.length > 2 * _mib) throw _photoTooLarge;
  final parts = BytesBuilder(copy: false)..add(Uint8List.fromList(_signature));
  var pixels = false;
  for (int i = 8; i + 12 <= bytes.length;) {
    final length = encoded.getUint32(i);
    final end = i + 12 + length;
    if (end > bytes.length) throw _invalidPhoto;
    final type = String.fromCharCodes(bytes, i + 4, i + 8);
    if ((i == 8) != (type == 'IHDR')) throw _invalidPhoto;
    switch (type) {
      case 'IHDR':
      case 'PLTE':
      case 'tRNS':
      case 'IDAT':
      case 'IEND':
        parts.add(Uint8List.sublistView(bytes, i, end));
        if (type == 'IDAT') pixels = true;
        if (type == 'IEND') {
          if (!pixels || length != 0 || end != bytes.length) {
            throw _invalidPhoto;
          }
          return parts.takeBytes();
        }
      default:
        if ((bytes[i + 4] & 32) == 0) throw _invalidPhoto;
    }
    i = end;
  }
  throw _invalidPhoto;
}

/// Decode a single still image in memory, apply the decoder's orientation,
/// and re-encode its pixels. Do not copy source headers, paths or filenames.
Future<Uint8List> _cleanPhoto(Uint8List input, String mime) async {
  final jpeg =
      input.length >= 4 &&
      input[0] == 255 &&
      input[1] == 216 &&
      input[input.length - 2] == 255 &&
      input.last == 217;
  if (mime == 'image/png' ? !_png(input) : mime != 'image/jpeg' || !jpeg) {
    throw _invalidPhoto;
  }
  ui.ImmutableBuffer? memory;
  ui.ImageDescriptor? descriptor;
  try {
    memory = await ui.ImmutableBuffer.fromUint8List(input);
    descriptor = await ui.ImageDescriptor.encoded(memory);
    final w = descriptor.width;
    final h = descriptor.height;
    // Bound the encoded input before allocating it and the pixel count before
    // creating a decoder. Allow a normal 12 or 48 MP phone JPEG for sampling.
    final pixelLimit = jpeg ? 48000000 : 16000000;
    if (w < 1 || h < 1 || w > 8192 || h > 8192 || w * h > pixelLimit) {
      throw _invalidPhoto;
    }
    final edge = w > h ? w : h;
    var previous = 0;
    for (final bound in [2048, 1536, 1152, 896, 640]) {
      final target = edge < bound ? edge : bound;
      if (previous == target) continue;
      previous = target;
      final codec = await descriptor.instantiateCodec(
        targetWidth: (w * target / edge).round().clamp(1, 2048),
        targetHeight: (h * target / edge).round().clamp(1, 2048),
      );
      ui.Image? image;
      try {
        if (codec.frameCount != 1) throw _invalidPhoto;
        image = (await codec.getNextFrame()).image;
        final encoded = await image.toByteData(format: ui.ImageByteFormat.png);
        if (encoded == null) throw _invalidPhoto;
        if (encoded.lengthInBytes <= 2 * _mib) return _pixelsOnly(encoded);
      } finally {
        image?.dispose();
        codec.dispose();
      }
    }
    throw _photoTooLarge;
  } on MomentMediaException {
    rethrow;
  } catch (_) {
    throw _invalidPhoto;
  } finally {
    descriptor?.dispose();
    memory?.dispose();
  }
}

Future<Uint8List> _prepareMomentMedia(
  Uint8List selection,
  String mime,
  MomentVideoConfirmation? confirm,
) async {
  final input = Uint8List.fromList(selection);
  try {
    if (mime == 'video/mp4') {
      if (input.length < 16 || String.fromCharCodes(input, 4, 8) != 'ftyp') {
        throw const MomentMediaException('Выберите поддерживаемое видео MP4.');
      }
      if (confirm == null) {
        throw const MomentMediaException(momentVideoMetadataWarning);
      }
      if (!await confirm(momentVideoMetadataWarning)) {
        throw const MediaTransferCancelled();
      }
      // Ownership passes to the transfer. Its finally block clears the copy.
      return input;
    }
    return await _cleanPhoto(input, mime);
  } catch (_) {
    if (mime == 'video/mp4') input.fillRange(0, input.length, 0);
    rethrow;
  } finally {
    if (mime != 'video/mp4') input.fillRange(0, input.length, 0);
  }
}
