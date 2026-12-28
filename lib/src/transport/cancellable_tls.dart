// Experimental Windows transport. All encryption, peer authentication and
// hostname checks are still performed by dart:io. A TCP socket is never
// exposed as a writer to the application, including on failed handshakes.
import 'dart:async';
import 'dart:collection';
import 'dart:convert';
import 'dart:io';
import 'dart:typed_data';

/// The common subset used by the existing JSONL reader and writer.
sealed class ConnectionWire {
  Stream<List<int>> get incoming;
  void write(String line);
  void destroy();
}

/// Keep the ordinary SecureSocket and existing injected connectors unchanged.
final class SocketWire implements ConnectionWire {
  SocketWire(this._socket);
  final Socket _socket;

  @override
  Stream<List<int>> get incoming => _socket.cast<List<int>>();

  @override
  void write(String line) => _socket.write(line);

  @override
  void destroy() => _socket.destroy();
}

/// One owner per dial. The task only cancels lookup/TCP. Keep the underlying
/// handle until the SDK has either authenticated the peer or failed.
final class PendingTls {
  ConnectionTask<RawSocket>? _connecting;
  RawSocket? _handshake;
  bool _cancelled = false;

  Future<ConnectionWire> connect(
    String host,
    int port,
    SecurityContext? context,
  ) async {
    final task = _connecting = await RawSocket.startConnect(host, port);
    if (_cancelled) task.cancel();
    final RawSocket tcp;
    try {
      tcp = await task.socket;
    } finally {
      _connecting = null;
    }
    _handshake = tcp;
    try {
      if (_cancelled) throw const SocketException('Connection retired');
      final socket = await RawSecureSocket.secure(
        tcp,
        host: host,
        context: context,
        onBadCertificate: (_) => false,
      );
      if (_cancelled) {
        unawaited(socket.close());
        throw const SocketException('Connection retired');
      }
      return TlsWire(socket);
    } catch (_) {
      await tcp.close();
      rethrow;
    } finally {
      _handshake = null;
    }
  }

  void cancel() {
    if (_cancelled) return;
    _cancelled = true;
    _connecting?.cancel();
    // In Dart 3.13 on Windows close() alone can leave secure() pending.
    // Stop reading first. readClosed lets dart:io settle the TLS future.
    _handshake?.shutdown(SocketDirection.receive);
  }
}

/// Reads and writes use only the authenticated RawSecureSocket. The platform
/// can accept a partial frame or zero bytes. Wait for write readiness before
/// continuing from the original offset, in FIFO order.
final class TlsWire implements ConnectionWire {
  TlsWire(this._socket) {
    _socket.writeEventsEnabled = false;
  }

  final RawSecureSocket _socket;
  final _outgoing = ListQueue<Uint8List>();
  int _offset = 0;
  int _bytes = 0;
  bool _closed = false;

  // Room for the transfer window and ordinary request queue together,
  // at one maximum 64 KiB JSONL request plus LF per slot.
  static const _maxFrames = 96 + 32;
  static const _maxBytes = _maxFrames * (64 * 1024 + 1);

  @override
  Stream<List<int>> get incoming async* {
    try {
      await for (final event in _socket) {
        if (_closed) return;
        if (event == RawSocketEvent.read) {
          final data = _socket.read();
          if (data != null && data.isNotEmpty) yield data;
        } else if (event == RawSocketEvent.write) {
          _flush();
        } else if (event == RawSocketEvent.closed ||
            event == RawSocketEvent.readClosed) {
          return;
        }
      }
    } finally {
      destroy();
    }
  }

  @override
  void write(String line) {
    if (_closed) throw const SocketException('Connection retired');
    final bytes = utf8.encode(line);
    if (_outgoing.length >= _maxFrames || _bytes + bytes.length > _maxBytes) {
      // Reject before admission. Do not lose or repeat an earlier frame.
      throw const SocketException('TLS write queue full');
    }
    _bytes += bytes.length;
    _outgoing.add(bytes);
    if (_outgoing.length == 1) {
      try {
        _flush();
      } catch (_) {
        destroy();
        rethrow;
      }
    }
  }

  void _flush() {
    while (_outgoing.isNotEmpty) {
      final buffer = _outgoing.first;
      final written = _socket.write(buffer, _offset);
      _offset += written;
      _bytes -= written;
      if (_offset < buffer.length) {
        _socket.writeEventsEnabled = true;
        return;
      }
      _outgoing.removeFirst();
      _offset = 0;
    }
  }

  @override
  void destroy() {
    if (_closed) return;
    _closed = true;
    _outgoing.clear();
    _bytes = 0;
    _offset = 0;
    unawaited(_socket.close());
  }
}
