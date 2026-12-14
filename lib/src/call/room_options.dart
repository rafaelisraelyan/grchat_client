import 'dart:typed_data';

import 'package:livekit_client/livekit_client.dart';

/// Single place for LiveKit room tuning (group calls and voice channels).
///
/// - adaptiveStream: subscribers request only the resolution their tile
///   actually renders, so a thumbnail never pulls a 720p layer.
/// - dynacast: publishers stop sending simulcast layers nobody subscribes
///   to, which saves uplink and server egress.
/// Both are OFF by default in livekit_client, so they must be set here.
/// Simulcast publishing stays on (the package default).
///
Room newRoom({E2EEOptions? encryption}) => Room(
  roomOptions: RoomOptions(
    adaptiveStream: true,
    dynacast: true,
    encryption: encryption,
  ),
);

/// Research provisioning only. Group and voice rooms have no authenticated MLS
/// roster yet and must not present themselves as protected rooms.
class SecureRoomLease {
  SecureRoomLease._(this.room, this._provider);
  final Room room;
  final BaseKeyProvider _provider;
  bool _closed = false;

  /// [export] must use the MLS call exporter, never a password or a JWT.
  static Future<SecureRoomLease> prepare({
    required Future<Uint8List> Function(String) export,
    required String callId,
    required bool Function() trusted,
  }) async {
    if (!lkPlatformSupportsE2EE() || callId.isEmpty || !trusted()) {
      throw StateError('Secure room unavailable');
    }
    final provider = await BaseKeyProvider.create(
      discardFrameWhenCryptorNotReady: true,
      failureTolerance: 0,
    );
    try {
      final bytes = await export(callId);
      try {
        if (bytes.length != 32 || !trusted()) throw StateError('Trust changed');
        await provider.keyProvider.setSharedKey(key: bytes);
        if (!trusted()) throw StateError('Trust changed');
        return SecureRoomLease._(
          newRoom(encryption: E2EEOptions(keyProvider: provider)),
          provider,
        );
      } finally {
        bytes.fillRange(0, bytes.length, 0);
      }
    } catch (_) {
      await provider.keyProvider.dispose();
      throw StateError('Secure room setup failed');
    }
  }

  Future<void> close() async {
    if (_closed) return;
    _closed = true;
    try {
      // An unjoined SDK room never emits EngineDisconnectedEvent.
      if (room.connectionState != ConnectionState.disconnected) {
        await room.disconnect();
      }
    } finally {
      try {
        await room.dispose();
      } finally {
        await _provider.keyProvider.dispose();
      }
    }
  }
}
