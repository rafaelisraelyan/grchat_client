import 'dart:async';
import 'dart:typed_data';

import 'package:flutter_test/flutter_test.dart';
import 'package:flutter_webrtc/flutter_webrtc.dart';
import 'package:grchat_client/src/call/room_options.dart';
import 'package:grchat_client/src/secure/secure_call.dart';
import 'package:integration_test/integration_test.dart';

Future<String> gather(
  RTCPeerConnection pc,
  RTCSessionDescription description,
) async {
  await pc.setLocalDescription(description);
  for (var i = 0; i < 60; i++) {
    if (pc.iceGatheringState ==
        RTCIceGatheringState.RTCIceGatheringStateComplete) {
      break;
    }
    await Future<void>.delayed(const Duration(milliseconds: 100));
  }
  final sdp = (await pc.getLocalDescription())!.sdp!;
  expect(SecureSignal.supportsSdp(sdp), isTrue);
  return sdp;
}

void main() {
  IntegrationTestWidgetsFlutterBinding.ensureInitialized();
  test(
    'Native non-trickle audio/video descriptions and DTLS, no capture',
    () async {
      final connected = <Future<void>>[];
      Future<RTCPeerConnection> peer() async {
        final pc = await createPeerConnection({
          'sdpSemantics': 'unified-plan',
          'iceServers': [],
        });
        addTearDown(() async {
          await pc.close();
          await pc.dispose();
        });
        final ready = Completer<void>();
        connected.add(ready.future);
        pc.onConnectionState = (s) {
          if (s == RTCPeerConnectionState.RTCPeerConnectionStateConnected &&
              !ready.isCompleted) {
            ready.complete();
          }
        };
        return pc;
      }

      final a = await peer();
      final b = await peer();
      for (final kind in [
        RTCRtpMediaType.RTCRtpMediaTypeAudio,
        RTCRtpMediaType.RTCRtpMediaTypeVideo,
      ]) {
        await a.addTransceiver(
          kind: kind,
          init: RTCRtpTransceiverInit(direction: TransceiverDirection.SendRecv),
        );
      }
      final offer = await gather(a, await a.createOffer({}));
      await b.setRemoteDescription(RTCSessionDescription(offer, 'offer'));
      final answer = await gather(b, await b.createAnswer({}));
      await a.setRemoteDescription(RTCSessionDescription(answer, 'answer'));
      await Future.wait(connected).timeout(const Duration(seconds: 15));
    },
  );
  test('LiveKit Windows key provisioning and cleanup, no SFU join', () async {
    final bytes = Uint8List.fromList(List.generate(32, (i) => i));
    final lease = await SecureRoomLease.prepare(
      export: (_) async => bytes,
      callId: 'synthetic-provisioning',
      trusted: () => true,
    );
    addTearDown(lease.close);
    expect(bytes.every((v) => v == 0), isTrue);
    expect(lease.room.roomOptions.encryption, isNotNull);
    await lease.close();
  });
}
