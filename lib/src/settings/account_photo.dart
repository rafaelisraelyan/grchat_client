import 'dart:convert';
import 'dart:math' as math;
import 'dart:typed_data';
import 'dart:ui' as ui;

import 'package:file_picker/file_picker.dart';

import '../auth/auth_repository.dart';

Uint8List? decodeAccountPhoto(Object? data) {
  if (data == null || data == '') return null;
  if (data is! String || data.length > 54616) {
    throw GrchatException('BAD_AVATAR');
  }
  final bytes = base64Decode(data);
  if (bytes.length > 40960) throw GrchatException('BAD_AVATAR');
  return bytes;
}

Future<String?> pickAccountPhoto() async {
  final file = await FilePicker.pickFile(
    dialogTitle: 'Фото профиля',
    type: FileType.custom,
    allowedExtensions: const ['png', 'jpg', 'jpeg', 'webp'],
  );
  if (file == null) return null;
  const maxBytes = 8 * 1024 * 1024;
  final input = BytesBuilder(copy: false);
  if (await file.xFile.length() > maxBytes) throw GrchatException('BAD_AVATAR');
  await for (final chunk in file.readAsByteStream()) {
    if (input.length + chunk.length > maxBytes) {
      throw GrchatException('BAD_AVATAR');
    }
    input.add(chunk);
  }
  return encodeAccountPhoto(input.takeBytes());
}

Future<String> encodeAccountPhoto(Uint8List bytes) async {
  if (bytes.isEmpty || bytes.length > 8 * 1024 * 1024) {
    throw GrchatException('BAD_AVATAR');
  }
  final buffer = await ui.ImmutableBuffer.fromUint8List(bytes);
  ui.ImageDescriptor? descriptor;
  ui.Codec? codec;
  ui.Image? image;
  ui.Picture? picture;
  ui.Image? square;
  try {
    descriptor = await ui.ImageDescriptor.encoded(buffer);
    final w = descriptor.width;
    final h = descriptor.height;
    if (w * h > 16 * 1024 * 1024 || w > 8192 || h > 8192 || w < 1 || h < 1) {
      throw GrchatException('BAD_AVATAR');
    }
    const side = 96;
    final factor = math.min(1.0, side / math.min(w, h));
    codec = await descriptor.instantiateCodec(
      targetWidth: (w * factor).round(),
      targetHeight: (h * factor).round(),
    );
    if (codec.frameCount != 1) throw GrchatException('BAD_AVATAR');
    image = (await codec.getNextFrame()).image;
    final crop = math.min(image.width, image.height).toDouble();
    final recorder = ui.PictureRecorder();
    ui.Canvas(recorder).drawImageRect(
      image,
      ui.Rect.fromLTWH(
        (image.width - crop) / 2,
        (image.height - crop) / 2,
        crop,
        crop,
      ),
      const ui.Rect.fromLTWH(0, 0, 96, 96),
      ui.Paint()..filterQuality = ui.FilterQuality.medium,
    );
    picture = recorder.endRecording();
    square = await picture.toImage(side, side);
    final result = await square.toByteData(format: ui.ImageByteFormat.png);
    if (result == null || result.lengthInBytes > 40960) {
      throw GrchatException('BAD_AVATAR');
    }
    return base64Encode(
      result.buffer.asUint8List(result.offsetInBytes, result.lengthInBytes),
    );
  } catch (_) {
    throw GrchatException('BAD_AVATAR');
  } finally {
    square?.dispose();
    picture?.dispose();
    image?.dispose();
    codec?.dispose();
    descriptor?.dispose();
    buffer.dispose();
  }
}
