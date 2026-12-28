import 'dart:io';
import 'dart:typed_data';

import 'media_capture_backend.dart';

/// Media Foundation can finalize a playable MP4 without audio when its AAC
/// output type is unavailable. Check track handlers without decoding or
/// buffering the media payload.
Future<void> requireVideoNoteTracks(File file) async {
  final reader = await file.open();
  try {
    final boxes = _Mp4Boxes(reader);
    final length = await reader.length();
    final trackTypes = <String>{};
    await for (final movie in boxes.named('moov', 0, length)) {
      await for (final track in boxes.named('trak', movie.start, movie.end)) {
        await for (final media in boxes.named('mdia', track.start, track.end)) {
          await for (final handler in boxes.named(
            'hdlr',
            media.start,
            media.end,
          )) {
            // Version/flags, component type, then the four-byte handler.
            if (handler.end - handler.start < 12) continue;
            await reader.setPosition(handler.start + 8);
            trackTypes.add(String.fromCharCodes(await reader.read(4)));
          }
        }
      }
    }
    if (!trackTypes.contains('vide')) {
      throw const MediaCaptureException(
        'Файл видеосообщения не содержит видео',
      );
    }
    if (!trackTypes.contains('soun')) {
      throw const MediaCaptureException(
        'Видеосообщение записалось без звука. Проверьте микрофон',
      );
    }
  } finally {
    await reader.close();
  }
}

class _Mp4Boxes {
  _Mp4Boxes(this._reader);

  final RandomAccessFile _reader;
  int _remaining = 4096;

  Stream<({int start, int end})> named(String type, int start, int end) async* {
    var cursor = start;
    while (cursor + 8 <= end) {
      if (_remaining-- <= 0) _invalid();
      await _reader.setPosition(cursor);
      final header = await _reader.read(8);
      if (header.length != 8) _invalid();
      final boxType = String.fromCharCodes(header, 4);
      var length = ByteData.sublistView(header).getUint32(0);
      var headerSize = 8;
      if (length == 1) {
        final extended = await _reader.read(8);
        if (extended.length != 8) _invalid();
        length = ByteData.sublistView(extended).getUint64(0);
        headerSize = 16;
      } else if (length == 0) {
        length = end - cursor;
      }
      if (length < headerSize || length > end - cursor) _invalid();
      if (boxType == type) {
        yield (start: cursor + headerSize, end: cursor + length);
      }
      cursor += length;
    }
  }

  Never _invalid() =>
      throw const MediaCaptureException('Файл видеосообщения повреждён');
}
