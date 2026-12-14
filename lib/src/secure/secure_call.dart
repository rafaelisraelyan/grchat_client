import 'dart:convert';

import '../transport/client_request_id.dart';
import 'secure_dm.dart';

enum CallProtection {
  establishing('Устанавливаем защиту'),
  connected('Защищённый звонок'),
  verify('Проверьте устройство'),
  failed('Защита не установлена');

  const CallProtection(this.label);
  final String label;
}

/// Only used inside authenticated MLS application messages. Never pass SDP,
/// ICE or the device binding to the ordinary call API or to diagnostics.
class SecureSignal {
  SecureSignal._(this.id, this.kind, this.sdp);
  final String id;
  final String kind;
  final String? sdp;

  static final _id = RegExp(
    r'^[0-9a-f]{8}-[0-9a-f]{4}-4[0-9a-f]{3}-[89ab][0-9a-f]{3}-[0-9a-f]{12}$',
  );
  static final _fingerprint = RegExp(
    r'^a=fingerprint:sha-256 (?:[0-9a-fA-F]{2}:){31}[0-9a-fA-F]{2}$',
  );

  /// Libwebrtc enforces DTLS against the authenticated remote description.
  /// Constrain the supported profile to one certificate on every media line.
  static bool supportsSdp(String sdp) {
    if (sdp.length > 23000 || !sdp.startsWith('v=0\r\n')) return false;
    final media = <String>{};
    String? certificate;
    var hasFingerprint = false;
    var candidate = false;
    for (final line in const LineSplitter().convert(sdp)) {
      if (line.startsWith('m=')) {
        if (media.isNotEmpty && !hasFingerprint) return false;
        final parts = line.split(' ');
        if (parts.length < 4 ||
            !const {'m=audio', 'm=video'}.contains(parts.first) ||
            !media.add(parts.first) ||
            parts[1] == '0' ||
            parts[2] != 'UDP/TLS/RTP/SAVPF') {
          return false;
        }
        hasFingerprint = false;
      } else if (line.startsWith('a=fingerprint:')) {
        if (media.isEmpty ||
            hasFingerprint ||
            !_fingerprint.hasMatch(line) ||
            (certificate != null && certificate != line)) {
          return false;
        }
        certificate = line;
        hasFingerprint = true;
      } else if (line.startsWith('a=crypto:')) {
        return false;
      } else if (line.startsWith('a=candidate:')) {
        candidate = true;
      }
    }
    return hasFingerprint && candidate && media.contains('m=audio');
  }

  static SecureSignal? receive(
    Map<String, dynamic> signal, {
    required int now,
    required String local,
    required String peer,
    required int epoch,
  }) {
    final id = signal['id'];
    final sent = signal['sent'];
    final kind = signal['kind'];
    final sdp = signal['sdp'];
    if (signal['v'] != 1 ||
        signal['from'] != peer ||
        signal['to'] != local ||
        signal['epoch'] != epoch ||
        id is! String ||
        !_id.hasMatch(id) ||
        sent is! int ||
        sent > now + 10000 ||
        sent < now - 60000 ||
        kind is! String ||
        !const {'offer', 'answer', 'end'}.contains(kind)) {
      return null;
    }
    if (kind == 'end') {
      return sdp == null ? SecureSignal._(id, kind, null) : null;
    }
    if (sdp is! String || !supportsSdp(sdp)) return null;
    return SecureSignal._(id, kind, sdp);
  }
}

/// Pinned to a specific verified leaf pair, epoch and screen lifetime.
class SecureCallBinding {
  SecureCallBinding(this.dm, this.send, this.peerLabel)
    : local = dm.deviceId!,
      peer = dm.peerDevice!,
      epoch = dm.epoch;

  final SecureDm dm;
  final Future<void> Function(Map<String, dynamic>) send;
  final String local;
  final String peer;
  final String peerLabel;
  final int epoch;
  bool closed = false;
  bool get trusted =>
      !closed &&
      dm.phase == SecurePhase.protected &&
      dm.epoch == epoch &&
      dm.deviceId == local &&
      dm.peerDevice == peer;

  Future<void> transmit(String id, String kind, [String? sdp]) async {
    if (!trusted ||
        (kind != 'end' && (sdp == null || !SecureSignal.supportsSdp(sdp)))) {
      throw StateError('Secure call unavailable');
    }
    await send({
      'v': 1,
      'kind': kind,
      'id': id,
      'sent': DateTime.now().millisecondsSinceEpoch,
      'from': local,
      'to': peer,
      'epoch': epoch,
      'sdp': ?sdp,
    });
  }

  SecureSignal? receive(Map<String, dynamic> data) => trusted
      ? SecureSignal.receive(
          data,
          now: DateTime.now().millisecondsSinceEpoch,
          local: local,
          peer: peer,
          epoch: epoch,
        )
      : null;

  String newId() => newClientRequestId();
}
