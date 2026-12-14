import 'package:flutter/material.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:grchat_client/src/call/call_state.dart';
import 'package:grchat_client/src/call/call_surface.dart';
import 'package:grchat_client/src/secure/secure_call.dart';

void main() {
  final fingerprint =
      'a=fingerprint:sha-256 ${List.filled(32, 'CA').join(':')}';
  final audio =
      'v=0\r\nm=audio 9 UDP/TLS/RTP/SAVPF 111\r\n$fingerprint\r\n'
      'a=candidate:1 1 udp 1 127.0.0.1 5555 typ host\r\n';
  final video = '${audio}m=video 9 UDP/TLS/RTP/SAVPF 96\r\n$fingerprint\r\n';
  final offer = <String, dynamic>{
    'v': 1,
    'kind': 'offer',
    'id': 'cc18db5f-bcad-4201-801b-779841eb9dee',
    'sent': 100000,
    'from': 'b',
    'to': 'a',
    'epoch': 7,
    'sdp': video,
  };
  SecureSignal? parse(Map<String, dynamic> fields) => SecureSignal.receive(
    {...offer, ...fields},
    now: 100000,
    local: 'a',
    peer: 'b',
    epoch: 7,
  );
  test('Full MLS offer and answer bind the epoch and both devices', () {
    expect(parse({})?.sdp, video);
    expect(parse({'kind': 'answer', 'sdp': audio})?.sdp, audio);
    expect(parse({'kind': 'end', 'sdp': null})?.kind, 'end');
    for (final fields in [
      {'from': 'a'},
      {'to': 'c'},
      {'epoch': 8},
      {'kind': 'ice'},
      {'sent': 39999},
      {'sent': 111000},
      {'id': 'not-an-id'},
      {'v': 0},
      {'kind': 'end'},
      {'sdp': null},
    ]) {
      expect(parse(fields), isNull);
    }
  });
  test('Reject absent or mixed fingerprints and non-DTLS media', () {
    for (final sdp in [
      video.replaceFirst(fingerprint, ''),
      video.replaceFirst('sha-256', 'sha-1'),
      video.replaceFirst('CA:', 'BA:'),
      video.replaceFirst('UDP/TLS/RTP/SAVPF', 'RTP/AVP'),
      video.replaceFirst('a=candidate:', 'a=ignored:'),
      '${audio}a=crypto:1\r\n',
      '${audio}m=application 9 UDP/DTLS/SCTP webrtc-datachannel\r\n',
    ]) {
      expect(parse({'sdp': sdp}), isNull);
    }
  });
  test('Normal calls stay distinct, mute and minimize preserve protection', () {
    final ordinary = ActiveCall(
      callId: 'id',
      peerNick: 'test',
      video: true,
      outgoing: true,
      phase: CallPhase.active,
    );
    expect(ordinary.protection, isNull);
    final verified = ordinary.copyWith(protection: CallProtection.connected);
    expect(
      verified.copyWith(muted: true, minimized: true).protection,
      CallProtection.connected,
    );
  });
  testWidgets('Only a confirmed session shows a lock and opens details', (
    tester,
  ) async {
    for (final phase in CallProtection.values) {
      await tester.pumpWidget(
        MaterialApp(
          home: Scaffold(
            body: SizedBox(width: 170, child: CallProtectionBadge(phase)),
          ),
        ),
      );
      expect(
        find.byIcon(Icons.lock_outline),
        phase == CallProtection.connected ? findsOneWidget : findsNothing,
      );
      expect(find.text(phase.label), findsOneWidget);
      expect(find.byTooltip(phase.label), findsOneWidget);
      expect(tester.takeException(), isNull);
    }
    await tester.tap(find.byType(CallProtectionBadge));
    await tester.pumpAndSettle();
    expect(find.textContaining('DTLS-SRTP'), findsOneWidget);
  });
}
