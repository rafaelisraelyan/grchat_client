import 'dart:async';
import 'dart:typed_data';

import 'package:flutter/foundation.dart'
    show ValueListenable, visibleForTesting;
import 'package:livekit_client/livekit_client.dart';

import '../secure/group_channel.dart';
import 'ordinary_room_fallback.dart'
    if (dart.library.io) 'ordinary_room_io.dart'
    show createOrdinaryRoom;
import 'secure_room_policy.dart';

/// Ordinary group calls and voice channels. Never a secure-room fallback.
Room newRoom() =>
    createOrdinaryRoom(const RoomOptions(adaptiveStream: true, dynacast: true));

/// One MLS epoch, one native provider and one private Room. No public media
/// operations until the Windows transport can protect the very first frame.
final class SecureRoomLease {
  SecureRoomLease._(this._room, this._provider, this._trusted, this._callId);
  final String _callId;
  bool Function()? _checkConnected;
  final Room _room;
  final BaseKeyProvider _provider;
  final bool Function() _trusted;
  final _done = Completer<void>();
  EventsListener<RoomEvent>? _events;
  void Function()? _detach;
  Timer? _guard;
  bool _closed = false;
  bool _started = false;

  bool get closed => _closed;
  Future<void> get done => _done.future;
  bool get configured {
    final options = _room.roomOptions;
    return !_closed &&
        options.encryption?.encryptionType == EncryptionType.kGcm &&
        identical(options.encryption?.keyProvider, _provider) &&
        !options.fastPublish &&
        !options.defaultVideoPublishOptions.backupVideoCodec.enabled &&
        _provider.options.discardFrameWhenCryptorNotReady &&
        _provider.options.failureTolerance == 0 &&
        _provider.options.keyRingSize == 1;
  }

  /// [authorized] must reflect independent local approval for this specific
  /// call and drop before logout, directory edits or loss of trust.
  static Future<SecureRoomLease> forGroup({
    required GroupChannel group,
    required String callId,
    required ValueListenable<bool> authorized,
  }) async {
    final epoch = group.epoch;
    final revision = group.mediaRevision;
    final version = revision.value;
    final roster = group.approved();
    bool revoked = false;
    SecureRoomLease? active;
    void revoke() {
      revoked = true;
      active?._stop();
    }

    void detach() {
      revision.removeListener(revoke);
      authorized.removeListener(revoke);
    }

    revision.addListener(revoke);
    authorized.addListener(revoke);
    try {
      final lease = await _prepare(
        callId: callId,
        export: group.roomKey,
        trusted: () =>
            !revoked &&
            authorized.value &&
            epoch > 0 &&
            group.epoch == epoch &&
            revision.value == version &&
            roster.same(group.approved()),
      );
      active = lease;
      lease._detach = detach;
      if (!lease._valid()) {
        await lease.close();
        throw StateError('Secure room authorization changed');
      }
      lease._guard = Timer.periodic(const Duration(milliseconds: 250), (_) {
        try {
          if (!lease._valid() || lease._checkConnected?.call() == false) {
            lease._stop();
          }
        } catch (_) {
          lease._stop();
        }
      });
      return lease;
    } catch (_) {
      detach();
      throw StateError('Secure room unavailable');
    }
  }

  /// Provision only. Cannot join or publish with an arbitrary exporter.
  @visibleForTesting
  static Future<SecureRoomLease> prepare({
    required Future<Uint8List> Function(String) export,
    required String callId,
    required bool Function() trusted,
  }) => _prepare(export: export, callId: callId, trusted: trusted);

  static Future<SecureRoomLease> _prepare({
    required Future<Uint8List> Function(String) export,
    required String callId,
    required bool Function() trusted,
  }) async {
    BaseKeyProvider? provider;
    try {
      if (!lkPlatformSupportsE2EE() ||
          callId.trim().isEmpty ||
          callId.length > 128 ||
          !trusted()) {
        throw StateError('Unavailable');
      }
      provider = await BaseKeyProvider.create(
        discardFrameWhenCryptorNotReady: true,
        failureTolerance: 0,
        keyRingSize: 1,
        ratchetWindowSize: 0,
      );
      if (!trusted()) throw StateError('Trust changed');
      final bytes = await export(callId);
      try {
        if (bytes.length != 32 || !trusted()) throw StateError('Trust changed');
        // Raw bytes only. SDK setRawKey creates an immutable String copy.
        await provider.keyProvider.setSharedKey(key: bytes);
        if (!trusted()) throw StateError('Trust changed');
      } finally {
        bytes.fillRange(0, bytes.length, 0);
      }
      final room = Room(
        roomOptions: RoomOptions(
          adaptiveStream: true,
          dynacast: true,
          fastPublish: false,
          defaultVideoPublishOptions: const VideoPublishOptions(
            backupVideoCodec: BackupVideoCodec(enabled: false),
          ),
          encryption: E2EEOptions(keyProvider: provider),
        ),
      );
      return SecureRoomLease._(room, provider, trusted, callId);
    } catch (_) {
      try {
        await provider?.keyProvider.dispose();
      } finally {
        throw StateError('Secure room setup failed');
      }
    }
  }

  bool _valid() {
    try {
      return configured && _trusted();
    } catch (_) {
      return false;
    }
  }

  /// Research signaling only. Use a room-scoped token with media and data
  /// permissions denied. No FastConnect, no automatic subscription or resume.
  Future<void> inspectSignaling({
    required Uri endpoint,
    required String token,
    required String expectedRoom,
  }) async {
    if (_started ||
        _detach == null ||
        !_valid() ||
        endpoint.scheme != 'wss' ||
        endpoint.host.isEmpty ||
        endpoint.userInfo.isNotEmpty ||
        endpoint.hasQuery ||
        endpoint.hasFragment ||
        token.isEmpty ||
        expectedRoom != _callId) {
      await close();
      throw StateError('Secure room unavailable');
    }
    _started = true;
    bool connected = false;
    bool acceptable() {
      final local = _room.localParticipant;
      final manager = _room.e2eeManager;
      return _valid() &&
          _room.name == expectedRoom &&
          _room.connectionState == ConnectionState.connected &&
          !_room.connectOptions.autoSubscribe &&
          !_room.isRecording &&
          manager != null &&
          manager.isDataChannelEncryptionEnabled &&
          identical(manager.keyProvider, _provider) &&
          local != null &&
          local.trackPublications.isEmpty &&
          !local.permissions.canPublish &&
          !local.permissions.canSubscribe &&
          !local.permissions.canPublishData &&
          _room.remoteParticipants.values.every(
            (participant) => participant.trackPublications.values.every(
              (p) =>
                  !p.subscribed &&
                  p.track == null &&
                  secureAnnouncement(p.kind, p.mimeType, p.encryptionType),
            ),
          );
    }

    try {
      _events = _room.createListener()
        ..listen((event) {
          try {
            if (stopSecureInspection(event) || (connected && !acceptable())) {
              _stop();
            }
          } catch (_) {
            _stop();
          }
        });
      await _room.connect(
        endpoint.toString(),
        token,
        connectOptions: const ConnectOptions(autoSubscribe: false),
      );
      connected = true;
      _checkConnected = acceptable;
      if (!acceptable()) throw StateError('Invalid SDK state');
    } catch (_) {
      await close();
      throw StateError('Secure room connection failed');
    }
  }

  void _stop() {
    // close() reports native cleanup failure to callers awaiting done.
    unawaited(close().catchError((Object _) {}));
  }

  Future<void> close() {
    if (!_closed) {
      _closed = true;
      _guard?.cancel();
      _checkConnected = null;
      _detach?.call();
      _done.complete(_release());
    }
    return done;
  }

  Future<void> _release() async {
    try {
      try {
        // An unjoined SDK room never emits EngineDisconnectedEvent.
        if (_room.connectionState != ConnectionState.disconnected) {
          await _room.disconnect().timeout(const Duration(seconds: 5));
        }
      } finally {
        try {
          await _events?.dispose();
        } finally {
          try {
            await _room.dispose();
          } finally {
            await _provider.keyProvider.dispose();
          }
        }
      }
    } catch (_) {
      throw StateError('Secure room cleanup failed');
    }
  }
}
