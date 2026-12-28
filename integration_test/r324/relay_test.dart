// Windows-only native transport probe. No UI, external ICE server, SDP log or
// recording. The media mode publishes disabled audio tracks (silence) and
// requires actual inbound and outbound RTP at both peers over selected relays.
import 'dart:async';
import 'dart:convert';
import 'dart:io';

import 'package:flutter/foundation.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:flutter_webrtc/flutter_webrtc.dart';
import 'package:grchat_client/src/call/call_diagnostics.dart';
import 'package:grchat_client/src/call/ice_server_plan.dart';
import 'package:grchat_client/src/call/room_options.dart';
import 'package:integration_test/integration_test.dart';
import 'package:livekit_client/livekit_client.dart' as lk;

part 'sfu.dart';

class _Fixture {
  _Fixture(this.process)
    : _lines = StreamIterator(
        process.stdout.transform(utf8.decoder).transform(const LineSplitter()),
      );

  final Process process;
  final StreamIterator<String> _lines;

  Future<Map<String, dynamic>> read([String? command]) async {
    if (command != null) process.stdin.writeln(command);
    if (!await _lines.moveNext().timeout(const Duration(seconds: 8))) {
      final code = await process.exitCode.timeout(const Duration(seconds: 3));
      throw StateError('The local TURN fixture closed, exit=$code');
    }
    return jsonDecode(_lines.current) as Map<String, dynamic>;
  }

  Future<void> close() async {
    try {
      process.stdin.writeln('close');
      await process.stdin.close();
      await process.exitCode.timeout(const Duration(seconds: 5));
    } catch (_) {
      process.kill();
    } finally {
      await _lines.cancel();
    }
  }
}

// Query read-only Windows state in a separate process scoped to this test PID.
Future<_Fixture?> _captureMonitor(bool enabled, String report) async {
  final env = Platform.environment;
  final path = env['GRCHAT_QA_OBSERVER'];
  if (!enabled || path == null) return null;
  final monitor = _Fixture(
    await Process.start(env['GRCHAT_QA_PWSH']!, [
      '-MTA',
      '-NoLogo',
      '-NoProfile',
      '-WindowStyle',
      'Hidden',
      '-File',
      path,
      '-TargetPid',
      '$pid',
    ]),
  );
  try {
    final before = await monitor.read();
    debugPrint('$report phase=before os=${jsonEncode(before)}');
    return monitor;
  } catch (_) {
    await monitor.close();
    rethrow;
  }
}

Future<void> _releaseMonitor(_Fixture? monitor, String report) async {
  if (monitor == null) return;
  try {
    for (var i = 0; i < 10; i++) {
      await Future<void>.delayed(const Duration(milliseconds: 250));
      final result = await monitor.read('sample');
      if (result['captureSessions'] == 0 && result['microphone'] != 'active' ||
          i == 9) {
        debugPrint('$report phase=released os=${jsonEncode(result)}');
        return;
      }
    }
  } finally {
    await monitor.close();
  }
}

Future<void> _until(bool Function() done, Duration budget) async {
  final watch = Stopwatch()..start();
  while (!done() && watch.elapsed < budget) {
    await Future<void>.delayed(const Duration(milliseconds: 100));
  }
}

Set<String> _credentials(RTCSessionDescription sdp) => {
  for (final line in const LineSplitter().convert(sdp.sdp!))
    if (line.startsWith('a=ice-ufrag:')) line,
};

Future<void> _run(
  String executable,
  String mode,
  String transport,
  bool media,
) async {
  final virtual = mode == 'virtual';
  final host = virtual
      ? Platform.environment['GRCHAT_QA_LOCAL_V4']
      : '127.0.0.1';
  if (host == null ||
      InternetAddress.tryParse(host)?.type != InternetAddressType.IPv4) {
    throw StateError('Numeric IPv4 fixture address required');
  }
  final fixture = _Fixture(
    await Process.start(
      executable,
      [mode, transport],
      environment: {
        'GRCHAT_QA_LOCAL_V4': host,
        'SystemRoot': Platform.environment['SystemRoot']!,
      },
      includeParentEnvironment: false,
    ),
  );
  final peers = <RTCPeerConnection>[];
  final streams = <MediaStream>[];
  final report = 'ICE $mode $transport media=$media';
  _Fixture? monitor;
  try {
    final config = await fixture.read();
    monitor = await _captureMonitor(media, report);
    final url = 'turn:$host:${config['port']}?transport=$transport';
    final turn = {
      'username': config['username'],
      'password': config['credential'],
      'urls': [url],
    };
    final production = await IceServerPlan.load(
      fetch: () async => turn,
      loopback: true,
    );
    // The local production policy must still reject any non-loopback control
    // endpoint. Only this test process can directly configure the virtual one.
    if (virtual && production.servers.isNotEmpty) {
      throw StateError('Unexpected acceptance of a non-loopback endpoint');
    }
    final Map<String, dynamic> options = virtual
        ? {
            'iceServers': [
              {
                'urls': url,
                'username': config['username'],
                'credential': config['credential'],
              },
            ],
            'sdpSemantics': 'unified-plan',
            'iceTransportPolicy': 'relay',
          }
        : production.configuration(forceRelay: true);

    Future<RTCPeerConnection> open() async {
      final pc = await createPeerConnection(options);
      peers.add(pc);
      if (media) {
        final stream = await navigator.mediaDevices.getUserMedia({
          'audio': true,
          'video': false,
        });
        streams.add(stream);
        final track = stream.getAudioTracks().single;
        track.enabled = false;
        await pc.addTrack(track, stream);
      }
      return pc;
    }

    Future<RTCSessionDescription?> gather(
      RTCPeerConnection pc,
      RTCSessionDescription description,
    ) async {
      await pc.setLocalDescription(description);
      final elapsed = Stopwatch()..start();
      while (elapsed.elapsed < Duration(seconds: virtual ? 16 : 7)) {
        await Future<void>.delayed(const Duration(milliseconds: 150));
        final local = (await pc.getLocalDescription())!;
        final lines = const LineSplitter()
            .convert(local.sdp!)
            .where((line) => line.startsWith('a=candidate:'));
        if (lines.any(
          (line) =>
              !line.contains(' typ relay') || !line.contains(' 127.0.0.1 '),
        )) {
          throw StateError('Relay-only loopback data policy violated');
        }
        if (lines.isNotEmpty) return local;
        if (pc.iceGatheringState ==
            RTCIceGatheringState.RTCIceGatheringStateComplete) {
          break;
        }
      }
      return null;
    }

    final a = await open();
    final outbound = await a.createDataChannel('qa', RTCDataChannelInit());
    final first = await gather(a, await a.createOffer({}));
    if (first == null) {
      debugPrint(
        '$report noCandidate stats=${jsonEncode(await fixture.read("stats"))}',
      );
      if (virtual) throw StateError('Missing relay allocation');
      return;
    }
    final b = await open();
    var replies = 0;
    b.onDataChannel = (channel) {
      channel.onMessage = (message) async {
        if (message.text == 'ping') {
          await channel.send(RTCDataChannelMessage('pong'));
        }
      };
    };
    outbound.onMessage = (message) {
      if (message.text == 'pong') replies++;
    };
    Future<void> exchange(RTCSessionDescription offer) async {
      await b.setRemoteDescription(offer);
      final answer = await gather(b, await b.createAnswer({}));
      if (answer == null) throw StateError('Missing second allocation');
      await a.setRemoteDescription(answer);
      await _until(
        () =>
            outbound.state == RTCDataChannelState.RTCDataChannelOpen &&
            peers.every(
              (p) =>
                  p.connectionState ==
                  RTCPeerConnectionState.RTCPeerConnectionStateConnected,
            ),
        const Duration(seconds: 14),
      );
    }

    Future<void> roundTrip() async {
      final previous = replies;
      await outbound.send(RTCDataChannelMessage('ping'));
      await _until(() => replies > previous, const Duration(seconds: 6));
      expect(replies, greaterThan(previous));
    }

    Future<List<StatsSummary>> stats() async => [
      for (final pc in peers) StatsSummary.summarize(await pc.getStats()),
    ];

    Future<void> verifyRtp(String phase) async {
      final before = await stats();
      await Future<void>.delayed(const Duration(seconds: 2));
      if (monitor != null) {
        debugPrint(
          '$report phase=$phase os=${jsonEncode(await monitor.read("sample"))}',
        );
      }
      final after = await stats();
      for (var i = 0; i < after.length; i++) {
        final now = after[i], old = before[i];
        final sent = now.outboundAudioPackets - old.outboundAudioPackets;
        final received = now.inboundAudioPackets - old.inboundAudioPackets;
        debugPrint(
          '$report phase=$phase peer=$i route=${now.selectedCandidateType} tx=$sent rx=$received',
        );
        expect(now.selectedCandidateType, 'relay');
        if (media) {
          expect(sent, greaterThan(0));
          expect(received, greaterThan(0));
          expect(now.inboundAudioBytes, greaterThan(old.inboundAudioBytes));
        }
      }
    }

    await exchange(first);
    await roundTrip();
    await verifyRtp('connected');
    final active = await fixture.read('stats');
    expect(active['allocations'], greaterThanOrEqualTo(2));
    expect(active['packets'], greaterThan(0));
    if (media) expect(active['rtp'], greaterThan(0));
    await fixture.read('pause');
    await outbound.send(RTCDataChannelMessage('discard-during-outage'));
    await Future<void>.delayed(const Duration(seconds: 2));
    final resumed = await fixture.read('resume');
    expect(resumed['dropped'], greaterThan(0));
    await roundTrip();
    await verifyRtp('resumed');
    // Match CallState._renegotiateVideo. On Windows the option alone is
    // insufficient. RestartIce must be signalled before creating the offer.
    await a.restartIce();
    final next = await gather(a, await a.createOffer({'iceRestart': true}));
    if (next == null ||
        _credentials(next).isEmpty ||
        _credentials(next).intersection(_credentials(first)).isNotEmpty) {
      throw StateError('No fresh ICE username fragment');
    }
    await exchange(next);
    await roundTrip();
    await verifyRtp('restarted');
    debugPrint(
      '$report dataReplies=$replies stats=${jsonEncode(await fixture.read("stats"))}',
    );
  } finally {
    try {
      await Future.wait(peers.map((peer) => peer.dispose()));
    } finally {
      try {
        await Future.wait(
          streams.map((stream) async {
            try {
              for (final track in stream.getTracks().toList()) {
                await track.stop();
                // Windows trackDispose already removes the native track from
                // every stream. Remove only the local Dart reference after it.
                await stream.removeTrack(track, removeFromNative: false);
              }
            } finally {
              await stream.dispose();
            }
          }),
        );
      } finally {
        try {
          await _releaseMonitor(monitor, report);
        } finally {
          await fixture.close();
        }
      }
    }
  }
}

void main() {
  IntegrationTestWidgetsFlutterBinding.ensureInitialized();
  const executable = String.fromEnvironment('GRCHAT_QA_TURN_EXE');
  const media = bool.fromEnvironment('GRCHAT_QA_MUTED_MEDIA');
  if (const bool.fromEnvironment('GRCHAT_QA_LIVEKIT')) {
    for (final transport in ['udp', 'tcp']) {
      testWidgets('Native relay sfu $transport', (tester) async {
        if (!kDebugMode ||
            !Platform.isWindows ||
            !media ||
            !await File(executable).exists()) {
          throw StateError(
            'Use the isolated debug fixture launcher with muted media',
          );
        }
        await _roomTest(executable, transport, true);
        await _roomTest(executable, transport, false);
      });
    }
    return;
  }
  for (final mode in ['loopback', 'virtual']) {
    for (final transport in ['udp', 'tcp']) {
      testWidgets('Native relay $mode $transport', (tester) async {
        if (!kDebugMode ||
            !Platform.isWindows ||
            !await File(executable).exists()) {
          throw StateError('Use the isolated debug fixture launcher');
        }
        await _run(executable, mode, transport, media);
      });
    }
  }
}
