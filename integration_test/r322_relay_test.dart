import 'dart:convert';
import 'dart:io';

import 'package:flutter/foundation.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:flutter_webrtc/flutter_webrtc.dart';
import 'package:integration_test/integration_test.dart';
import 'package:shared_preferences/shared_preferences.dart';
import 'package:grchat_client/src/call/call_state.dart';
import 'package:grchat_client/src/call/ice_server_plan.dart';
import 'package:grchat_client/src/call/call_diagnostics.dart';

import 'media_fixture.dart';

/// Native connectivity without devices. No remote or public ICE endpoint.
void main() {
  IntegrationTestWidgetsFlutterBinding.ensureInitialized();
  testWidgets('TURN gathering from signed loopback fixture', (tester) async {
    const root = String.fromEnvironment('GRCHAT_FEATURE_FIXTURE');
    if (!Platform.isWindows || !kDebugMode || root.isEmpty) {
      fail('Windows debug fixture required');
    }
    SharedPreferences.setMockInitialValues({});
    final f = jsonDecode(
      await File('$root/ready.json').readAsString(),
    ) as Map<String, dynamic>;
    final app = await openMediaFixtureAccount(
      f,
      f['ports']['A'] as int,
      'RelayProbe',
    );
    addTearDown(app.dispose);
    final turn = await app.read(callApiProvider).turnCredentials();
    if (turn == null) fail('missing TURN');
    final results = <String, bool>{};
    for (final port in [58130, 58140, 58159]) {
      final urls = (turn['urls'] as List)
          .where(
            (u) =>
                u ==
                'turn:127.0.0.1:$port?transport=${port == 58140 ? "tcp" : "udp"}',
          )
          .toList();
      expect(urls.length, 1);
      final plan = await IceServerPlan.load(
        fetch: () async => {...turn, 'urls': urls},
        loopback: true,
      );
      final pcs = <RTCPeerConnection>[];
      Future<RTCPeerConnection> open() async {
        final pc = await createPeerConnection(
          plan.configuration(forceRelay: true),
        );
        pcs.add(pc);
        return pc;
      }

      Future<RTCSessionDescription> finish(
        RTCPeerConnection pc,
        RTCSessionDescription d,
      ) async {
        await pc.setLocalDescription(d);
        for (
          var i = 0;
          i < 300 &&
              pc.iceGatheringState !=
                  RTCIceGatheringState.RTCIceGatheringStateComplete;
          i++
        ) {
          await Future<void>.delayed(const Duration(milliseconds: 100));
        }
        final desc = (await pc.getLocalDescription())!;
        final lines = const LineSplitter()
            .convert(desc.sdp!)
            .where((v) => v.startsWith('a=candidate:'));
        debugPrint(
          'relay probe $port ${plan.diagnostic} candidates=${lines.length} complete=${pc.iceGatheringState == RTCIceGatheringState.RTCIceGatheringStateComplete}',
        );
        if (lines.any(
          (l) => !l.contains(' typ relay') || !l.contains(' 127.0.0.1 '),
        )) {
          fail('non-loopback relay candidate');
        }
        return desc;
      }

      try {
        final a = await open();
        await a.createDataChannel('probe', RTCDataChannelInit());
        final offer = await finish(a, await a.createOffer({}));
        final allocated = offer.sdp!.contains(' typ relay');
        if (!allocated || port == 58159) {
          results['$port'] =
              !allocated &&
              port == 58159 &&
              a.iceGatheringState ==
                  RTCIceGatheringState.RTCIceGatheringStateComplete;
          continue;
        }
        final b = await open();
        await b.setRemoteDescription(offer);
        await a.setRemoteDescription(await finish(b, await b.createAnswer({})));
        for (var i = 0; i < 50; i++) {
          await Future<void>.delayed(const Duration(milliseconds: 200));
          if (a.connectionState ==
              RTCPeerConnectionState.RTCPeerConnectionStateConnected) {
            break;
          }
        }
        final route = StatsSummary.summarize(await a.getStats())
            .selectedCandidateType;
        results['$port'] =
            route == 'relay' &&
            a.connectionState ==
                RTCPeerConnectionState.RTCPeerConnectionStateConnected;
        debugPrint('probe selected=$route connected=${results["$port"]}');
      } finally {
        for (final pc in pcs) {
          // dispose closes tracked channels before retiring the native peer.
          await pc.dispose();
        }
      }
    }
    debugPrint('probe outcomes $results');
    expect(results, {'58130': true, '58140': true, '58159': true});
  });
}
