import 'dart:async';
import 'dart:io';

import '../media/video_thumbnail_capture.dart';

/// One local Media Foundation decode at a time, across simultaneous uploads.
/// A pending job holds a path only. Previews never block the original upload
/// on an unsupported codec or an already full queue.
final _queue = VideoThumbnailQueue(extractVideoThumbnail);

/// Only used for ordinary attachments in the cleartext file offer protocol.
Future<String?> boundedVideoThumbnail(File file) => _queue.extract(file);

class VideoThumbnailQueue {
  VideoThumbnailQueue(this._extract);
  final VideoThumbnailExtractor _extract;
  Future<void> _tail = Future<void>.value();
  int _scheduled = 0;

  Future<String?> extract(File file) async {
    if (_scheduled >= 5) return null;
    _scheduled++;
    final previous = _tail;
    final done = Completer<void>();
    _tail = done.future;
    try {
      await previous;
      return (await _extract(file))?.toWire();
    } catch (_) {
      return null;
    } finally {
      _scheduled--;
      done.complete();
    }
  }
}
