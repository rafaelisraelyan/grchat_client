import 'dart:io';
import 'dart:typed_data';

import 'package:crypto/crypto.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:grchat_client/src/app/providers.dart';
import 'package:grchat_client/src/auth/auth_repository.dart';
import 'package:grchat_client/src/call/call_state.dart';
import 'package:grchat_client/src/media/media_playback.dart'
    show mediaPlaybackProvider;
import 'package:grchat_client/src/media/player/global_player.dart';
import 'package:grchat_client/src/transport/grchat_connection.dart';
import 'package:integration_test/integration_test.dart';
import 'package:riverpod/riverpod.dart';

/// Mono 16-bit PCM silence. No device input, network, base64 fixture or
/// user media. Volume is also zeroed at the per-player level before play.
Uint8List _silence() {
  const size = 16000 * 2 * 3;
  final bytes = Uint8List(44 + size);
  final data = ByteData.sublistView(bytes);
  bytes.setRange(0, 4, 'RIFF'.codeUnits);
  bytes.setRange(8, 16, 'WAVEfmt '.codeUnits);
  bytes.setRange(36, 40, 'data'.codeUnits);
  data.setUint32(4, size + 36, Endian.little);
  data.setUint32(16, 16, Endian.little);
  data.setUint16(20, 1, Endian.little);
  data.setUint16(22, 1, Endian.little);
  data.setUint32(24, 16000, Endian.little);
  data.setUint32(28, 32000, Endian.little);
  data.setUint16(32, 2, Endian.little);
  data.setUint16(34, 16, Endian.little);
  data.setUint32(40, size, Endian.little);
  return bytes;
}

class _Busy extends CallState {
  void set(bool value) => state = value
      ? ActiveCall(
          callId: 'call',
          peerNick: 'test',
          video: false,
          outgoing: false,
          phase: CallPhase.ringing,
        )
      : null;
}

void main() {
  IntegrationTestWidgetsFlutterBinding.ensureInitialized();
  test('single native audio decoder, interruption and logout', () async {
    final connection = GrchatConnection();
    final busy = _Busy();
    final app = ProviderContainer(
      overrides: [
        connectionProvider.overrideWithValue(connection),
        callStateProvider.overrideWith(() => busy),
      ],
    );
    final folder = await Directory.systemTemp.createTemp('player-test-');
    final sample = _silence();
    final file = await File.fromUri(folder.uri.resolve('a.wav'))
        .writeAsBytes(sample);
    final other = await File.fromUri(folder.uri.resolve('b.wav'))
        .writeAsBytes(sample);
    app
        .read(sessionProvider.notifier)
        .set(Session(userId: 'test', nick: 'test', token: ''));
    final player = app.read(globalPlayerProvider.notifier);
    GlobalPlayerState state() => app.read(globalPlayerProvider);
    addTearDown(() async {
      await player.stop();
      app.dispose();
      await connection.dispose();
      await folder.delete(recursive: true);
    });
    Future<void> waitFor(bool Function() condition) async {
      for (var i = 0; i < 80 && !condition(); i++) {
        await Future<void>.delayed(const Duration(milliseconds: 50));
      }
      expect(
        condition(),
        isTrue,
        reason:
            'phase=${state().phase} '
            'decoder=${app.read(mediaPlaybackProvider).phase} '
            'position_ms=${state().position.inMilliseconds} call=${state().inCall}',
      );
    }

    await player.setVolume(0);
    expect(player.enqueueLocal(file), isTrue);
    expect(player.enqueueLocal(other), isTrue);
    expect(app.read(mediaPlaybackProvider).id, isNull);
    await player.toggle();
    expect(state().phase, MediaPlaybackPhase.playing);
    expect(state().duration.inMilliseconds, closeTo(3000, 20));
    expect(app.read(mediaPlaybackProvider).muted, isTrue);
    await waitFor(() => state().position.inMilliseconds > 200);
    final started = state().position.inMilliseconds;
    busy.set(true);
    await waitFor(
      () => app.read(mediaPlaybackProvider).phase == MediaPlaybackPhase.paused,
    );
    busy.set(false);
    await Future<void>.delayed(const Duration(milliseconds: 300));
    expect(state().phase, MediaPlaybackPhase.paused);
    await player.seek(const Duration(milliseconds: 1200));
    await player.toggle();
    await waitFor(() => state().position.inMilliseconds > 1300);
    final resumed = state().position.inMilliseconds;
    await player.next();
    expect(state().current?.title, 'b.wav');
    await waitFor(() => state().phase == MediaPlaybackPhase.complete);
    await Future<void>.delayed(const Duration(milliseconds: 250));
    expect(state().phase, MediaPlaybackPhase.complete);
    await player.previous();
    expect(state().phase, MediaPlaybackPhase.playing);
    // Exercise the existing in-memory viewer with synthetic PCM only. No
    // private account, MLS operations or user content participate here.
    final viewer = app.read(mediaPlaybackProvider.notifier);
    final privateSample = Uint8List.fromList(sample);
    await viewer.openSecureAttachment(
      'private:sample',
      privateSample,
      voice: true,
    );
    expect(app.read(mediaPlaybackProvider).phase, MediaPlaybackPhase.paused);
    expect(state().phase, MediaPlaybackPhase.paused);
    await player.toggle();
    expect(app.read(mediaPlaybackProvider).id, 'private:sample');
    await viewer.stop();
    expect(privateSample.every((byte) => byte == 0), isTrue);
    await player.toggle();
    expect(state().phase, MediaPlaybackPhase.playing);
    app.read(sessionProvider.notifier).set(null);
    await waitFor(
      () =>
          state().current == null && app.read(mediaPlaybackProvider).id == null,
    );
    await app.read(mediaPlaybackProvider.notifier).stop();
    for (final item in [file, other]) {
      expect(await sha256.bind(item.openRead()).first, sha256.convert(sample));
      await item.rename('${item.path}.closed');
    }
    // ignore: avoid_print
    print(
      'PLAYER native silence duration_ms=3000 started_ms=$started '
      'seek_ms=$resumed paused=true auto_next=false private_zero=true logout=true files_released=2',
    );
  }, skip: !Platform.isWindows);
}
