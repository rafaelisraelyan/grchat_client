import 'dart:async';
import 'dart:convert';
import 'dart:io';
import 'dart:math';
import 'dart:typed_data';

/// Short-lived loopback source for the Windows video player. Its public API
/// accepts paths and URLs only. No path, decryption key or filename is logged.
class SecureVideoSource {
  SecureVideoSource._(this._server, this._data, this._path) {
    _server.idleTimeout = const Duration(seconds: 10);
    _server.listen(_serve, onError: (Object _) => unawaited(close()));
    _expiry = Timer(const Duration(minutes: 15), close);
  }
  final HttpServer _server;
  final Uint8List _data;
  final String _path;
  Timer? _expiry;
  Future<void>? _closing;
  Uri get uri =>
      Uri(scheme: 'http', host: '127.0.0.1', port: _server.port, path: _path);

  static Future<SecureVideoSource> open(Uint8List bytes) async {
    if (!Platform.isWindows || bytes.isEmpty) {
      throw UnsupportedError('Video source unavailable');
    }
    final rng = Random.secure();
    final token = base64UrlEncode(List.generate(32, (_) => rng.nextInt(256)));
    final server = await HttpServer.bind(InternetAddress.loopbackIPv4, 0);
    return SecureVideoSource._(server, bytes, '/$token.mp4');
  }

  Future<void> _serve(HttpRequest request) async {
    final response = request.response;
    try {
      response.headers.set(
        HttpHeaders.cacheControlHeader,
        'no-store, private, max-age=0',
      );
      response.headers.set('Cross-Origin-Resource-Policy', 'same-origin');
      if (_closing != null ||
          request.uri.path != _path ||
          request.uri.hasQuery ||
          request.headers.host != '127.0.0.1' ||
          request.headers.port != _server.port ||
          request.headers['origin'] != null ||
          request.connectionInfo?.remoteAddress.isLoopback != true ||
          (request.method != 'HEAD' && request.method != 'GET')) {
        response.statusCode = HttpStatus.notFound;
        return;
      }
      final length = _data.length;
      var start = 0;
      var end = length - 1;
      final range = request.headers.value(HttpHeaders.rangeHeader);
      if (range != null) {
        // A decoder may probe the trailing MP4 index before seeking.
        // Accept a single bounded range only, including a suffix request.
        final suffix = RegExp(r'^bytes=-([0-9]{1,10})$').firstMatch(range);
        if (suffix != null) {
          start = max(0, length - int.parse(suffix[1]!));
        } else {
          final match = RegExp(r'^bytes=([0-9]{1,10})-([0-9]{0,10})$')
              .firstMatch(range);
          start = int.tryParse(match?[1] ?? '') ?? -1;
          end = min(end, int.tryParse(match?[2] ?? '') ?? end);
        }
        if (start < 0 || start > end) {
          response.statusCode = HttpStatus.requestedRangeNotSatisfiable;
          response.headers.set(
            HttpHeaders.contentRangeHeader,
            'bytes */$length',
          );
          return;
        }
        response.statusCode = HttpStatus.partialContent;
        response.headers.set(
          HttpHeaders.contentRangeHeader,
          'bytes $start-$end/$length',
        );
      }
      response.headers.set(HttpHeaders.acceptRangesHeader, 'bytes');
      response.headers.contentType = ContentType('video', 'mp4');
      response.contentLength = end - start + 1;
      if (request.method == 'GET') {
        response.add(Uint8List.sublistView(_data, start, end + 1));
      }
    } catch (_) {
      // Decoders may abort an in-flight range on seek or release.
    } finally {
      try {
        await response.close();
      } catch (_) {}
    }
  }

  Future<void> close() => _closing ??= _release();

  Future<void> _release() async {
    _expiry?.cancel();
    try {
      await _server.close(force: true);
    } finally {
      _data.fillRange(0, _data.length, 0);
    }
  }
}
