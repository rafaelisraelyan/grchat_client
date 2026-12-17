import 'dart:convert';
import 'dart:typed_data';

/// A bounded still carried with a video note's version 1 metadata.
class VideoNoteThumbnail {
  VideoNoteThumbnail._(Uint8List bytes) : jpeg = bytes.asUnmodifiableView();

  static const dimension = 128;
  static const maxBytes = 8 * 1024;
  static const _maxWireLength = ((maxBytes + 2) ~/ 3) * 4;

  final Uint8List jpeg;

  String toWire() => base64Encode(jpeg);

  static VideoNoteThumbnail? fromWire(Object? value) {
    if (value is! String || value.length > _maxWireLength) return null;
    try {
      final bytes = base64Decode(value);
      if (base64Encode(bytes) != value || !_isThumbnail(bytes)) return null;
      return VideoNoteThumbnail._(bytes);
    } on FormatException {
      return null;
    }
  }

  static VideoNoteThumbnail? fromBytes(Uint8List bytes) => _isThumbnail(bytes)
      ? VideoNoteThumbnail._(Uint8List.fromList(bytes))
      : null;

  // Check frame dimensions before giving untrusted pixels to the image codec.
  static bool _isThumbnail(Uint8List bytes) {
    if (bytes.length < 14 || bytes.length > maxBytes) return false;
    final end = bytes.length - 2;
    if (bytes[0] != 0xff ||
        bytes[1] != 0xd8 ||
        bytes[end] != 0xff ||
        bytes[end + 1] != 0xd9) {
      return false;
    }
    var offset = 2;
    var foundFrame = false;
    while (offset + 3 < end && bytes[offset] == 0xff) {
      final marker = bytes[offset + 1];
      if (marker == 0xff) {
        offset++;
        continue;
      }
      final lengthOffset = offset + 2;
      final length = (bytes[lengthOffset] << 8) | bytes[lengthOffset + 1];
      final next = lengthOffset + length;
      if (length < 2 || next > end) {
        return false;
      }
      if (marker == 0xda) return foundFrame && length >= 6 && next < end;
      final frameMarker =
          marker >= 0xc0 &&
          marker <= 0xcf &&
          marker != 0xc4 &&
          marker != 0xc8 &&
          marker != 0xcc;
      if (frameMarker) {
        // Baseline, extended sequential and progressive Huffman-coded JPEG.
        if (foundFrame || marker > 0xc2 || length < 8) return false;
        final height = (bytes[offset + 5] << 8) | bytes[offset + 6];
        final width = (bytes[offset + 7] << 8) | bytes[offset + 8];
        if (bytes[offset + 4] != 8 ||
            width != dimension ||
            height != dimension) {
          return false;
        }
        foundFrame = true;
      }
      offset = next;
    }
    return false;
  }
}
