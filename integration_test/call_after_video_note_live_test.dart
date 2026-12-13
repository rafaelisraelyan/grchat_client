import 'dart:convert';
import 'dart:io';
import 'dart:math';

import 'package:flutter_test/flutter_test.dart';
import 'package:integration_test/integration_test.dart';

import 'package:grchat_client/src/call/call_state.dart';
import 'package:grchat_client/src/media/media_capture.dart';

import 'media_fixture.dart';

const _fixtureRoot = String.fromEnvironment('GRCHAT_FEATURE_FIXTURE');

void main() {
  IntegrationTestWidgetsFlutterBinding.ensureInitialized();

  test(
    'Ordinary Windows video call receives live RTP after recording a video note',
    () async {
      final config = jsonDecode(
        await File('$_fixtureRoot/ready.json').readAsString(),
      ) as Map<String, dynamic>;
      final ports = config['ports'] as Map<String, dynamic>;
      final suffix = Random.secure().nextInt(0xffffff).toRadixString(16);
      final peerNick = 'video_call_b_$suffix';
      final a = await openMediaFixtureAccount(
        config,
        ports['A'] as int,
        'video_call_a_$suffix',
      );
      addTearDown(a.dispose);
      final b = await openMediaFixtureAccount(
        config,
        ports['B'] as int,
        peerNick,
      );
      addTearDown(b.dispose);

      final capture = a.read(mediaCaptureProvider.notifier);
      addTearDown(capture.cancel);
      final cameras = await capture.videoCameras();
      expect(cameras, isNotEmpty);
      await capture.startVideo(
        'd:call-after-recording',
        cameraId: cameras.first.id,
      );
      expect(a.read(mediaCaptureProvider).phase, MediaCapturePhase.recording);
      await Future<void>.delayed(const Duration(seconds: 2));
      await capture.stop();
      final draft = a.read(mediaCaptureProvider).draft;
      expect(draft, isNotNull);
      await capture.cancel();
      expect(await draft!.file.exists(), isFalse);

      final sender = a.read(callStateProvider.notifier)..ensureListening();
      final receiver = b.read(callStateProvider.notifier)..ensureListening();
      addTearDown(sender.hangup);
      addTearDown(receiver.hangup);
      await sender.startCall(peerNick: peerNick, video: true);
      for (
        var attempt = 0;
        attempt < 30 && b.read(callStateProvider) == null;
        attempt++
      ) {
        await Future<void>.delayed(const Duration(milliseconds: 150));
      }
      expect(b.read(callStateProvider)?.video, isTrue);
      // The receiver answers with its camera off on the single-camera host.
      receiver.toggleRingCamera();
      await receiver.acceptIncoming();
      expect(b.read(callStateProvider)?.phase, CallPhase.active);

      final inbound = RegExp(
        r'^RTP in: audio=(\d+)B/\d+p video=(\d+)B/',
        multiLine: true,
      );
      var previousVideoBytes = 0;
      var videoBytes = 0;
      var audioBytes = 0;
      for (var attempt = 0; attempt < 30; attempt++) {
        await Future<void>.delayed(const Duration(milliseconds: 500));
        final sample = inbound.firstMatch(await receiver.diagnosticsSummary());
        if (sample == null) continue;
        audioBytes = int.parse(sample[1]!);
        videoBytes = int.parse(sample[2]!);
        if (audioBytes > 0 &&
            previousVideoBytes > 0 &&
            videoBytes > previousVideoBytes) {
          break;
        }
        previousVideoBytes = videoBytes;
      }
      expect(a.read(callStateProvider)?.phase, CallPhase.active);
      expect(audioBytes, greaterThan(0));
      expect(previousVideoBytes, greaterThan(0));
      expect(videoBytes, greaterThan(previousVideoBytes));
      // ignore: avoid_print
      print(
        'CALL AFTER VIDEO NOTE: received audio $audioBytes B and video $previousVideoBytes to $videoBytes B',
      );
      await sender.hangup();
    },
    skip: !Platform.isWindows || _fixtureRoot.isEmpty,
    timeout: const Timeout(Duration(minutes: 2)),
  );
}
