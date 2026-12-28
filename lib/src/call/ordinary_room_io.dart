import 'dart:async';
import 'dart:io' show Platform;

import 'package:flutter_webrtc/flutter_webrtc.dart' as rtc;
// The public WebRTC factory constructs a concrete native peer. Keep these
// version-specific imports local to the Windows room adapter.
// ignore: implementation_imports
import 'package:flutter_webrtc/src/native/rtc_peerconnection_impl.dart'
    as native;
import 'package:livekit_client/livekit_client.dart';
// ignore: implementation_imports
import 'package:livekit_client/src/core/engine.dart' as sdk;

Room createOrdinaryRoom(RoomOptions options) {
  if (!Platform.isWindows) return Room(roomOptions: options);
  return Room(
    roomOptions: options,
    engine: sdk.Engine(
      connectOptions: const ConnectOptions(),
      roomOptions: options,
      peerConnectionCreate: createOrdinaryWindowsPeer,
    ),
  );
}

/// Windows ordinary rooms only. Both publisher and subscriber receive the
/// original LiveKit configuration, including all relay and ICE restrictions.
Future<rtc.RTCPeerConnection> createOrdinaryWindowsPeer(
  Map<String, dynamic> configuration, [
  Map<String, dynamic> constraints = const {},
]) async {
  // Keep the method contract and default constraints of the locked
  // flutter_webrtc 1.6.2+hotfix.4 factory. Recheck on SDK upgrades.
  final result = await rtc.WebRTC.invokeMethod<Map<Object?, Object?>, void>(
    'createPeerConnection',
    <String, dynamic>{
      'configuration': configuration,
      'constraints': constraints.isEmpty
          ? <String, dynamic>{
              'mandatory': <String, dynamic>{},
              'optional': [
                <String, bool>{'DtlsSrtpKeyAgreement': true},
              ],
            }
          : constraints,
    },
  );
  final id = result?['peerConnectionId'];
  if (id is! String || id.isEmpty) {
    throw StateError('Windows WebRTC did not return a peer identifier');
  }
  return _OrdinaryWindowsPeer(id, configuration);
}

// LiveKit 2.13.1 calls close then dispose. On Windows the plugin removes
// the peer from its registry in close, yet needs it to dispose channels
// and unregister its observer. Let the native wrapper drain those first.
final class _OrdinaryWindowsPeer extends native.RTCPeerConnectionNative {
  _OrdinaryWindowsPeer(super.id, super.configuration);

  Future<void>? _closing;

  @override
  Future<void> close() {
    final pending = _closing;
    if (pending != null) return pending;
    final done = Completer<void>();
    // A data channel can synchronously re-enter via onDataChannelState.
    _closing = done.future;
    done.complete(_release());
    return done.future;
  }

  @override
  Future<void> dispose() => close();

  Future<void> _release() async {
    try {
      await super.dispose();
    } finally {
      await super.close();
    }
  }
}
