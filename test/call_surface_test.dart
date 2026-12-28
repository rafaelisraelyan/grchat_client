import 'package:flutter/material.dart';
import 'package:flutter/services.dart';
import 'package:flutter_riverpod/flutter_riverpod.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:flutter_webrtc/flutter_webrtc.dart';
import 'package:grchat_client/src/call/call_state.dart';
import 'package:grchat_client/src/call/call_surface.dart';

import 'find_action_hint.dart';

class _FakeCall extends CallState {
  _FakeCall(this._c);
  ActiveCall? _c;

  @override
  ActiveCall? build() => _c;

  @override
  Future<void> hangup() async {
    _c = null;
    state = null;
  }

  @override
  Future<void> decline() async {
    _c = null;
    state = null;
  }
}

ActiveCall _call({
  bool outgoing = false,
  bool video = false,
  CallPhase phase = CallPhase.ringing,
  bool remoteVideo = false,
  bool linkDown = false,
  bool minimized = false,
}) => ActiveCall(
  callId: 'c1',
  peerNick: 'Masha',
  video: video,
  outgoing: outgoing,
  phase: phase,
  remoteVideo: remoteVideo,
  linkDown: linkDown,
  minimized: minimized,
);

Future<void> _pumpHost(WidgetTester t, ActiveCall? call) async {
  await t.pumpWidget(
    ProviderScope(
      overrides: [callStateProvider.overrideWith(() => _FakeCall(call))],
      child: const MaterialApp(
        home: Scaffold(
          body: Stack(children: [Placeholder(), CallOverlayHost()]),
        ),
      ),
    ),
  );
  await t.pump();
}

void main() {
  group('CallSurface', () {
    testWidgets('resizing an expanded audio call keeps the same window', (
      t,
    ) async {
      t.view.devicePixelRatio = 1;
      addTearDown(t.view.resetDevicePixelRatio);
      addTearDown(t.view.resetPhysicalSize);
      t.view.physicalSize = const Size(1440, 900);
      await _pumpHost(t, _call(outgoing: true, phase: CallPhase.active));
      final window = t.element(find.byType(CallWindow));
      for (final width in [900.0, 400.0, 1280.0]) {
        t.view.physicalSize = Size(width, 600);
        await t.pump();
        await t.pump(const Duration(milliseconds: 250));
        expect(t.takeException(), isNull);
        expect(t.element(find.byType(CallWindow)), same(window));
        expect(find.byIcon(Icons.call_end), findsOneWidget);
      }
    });

    testWidgets('incoming audio is centered, chat stays behind', (t) async {
      await _pumpHost(t, _call(video: false));
      expect(find.text('Входящий аудиозвонок'), findsOneWidget);
      expect(
        find.ancestor(
          of: find.text('Входящий аудиозвонок'),
          matching: find.byType(Center),
        ),
        findsWidgets,
      );
      // Workspace still mounted behind the window.
      expect(find.byType(Placeholder), findsOneWidget);
    });

    testWidgets('incoming video label', (t) async {
      await _pumpHost(t, _call(video: true));
      expect(find.text('Входящий видеозвонок'), findsOneWidget);
    });

    testWidgets('outgoing shows calling state', (t) async {
      await _pumpHost(t, _call(outgoing: true, video: false));
      expect(find.text('Вызов…'), findsOneWidget);
    });

    testWidgets('active audio keeps the camera reachable (late enable)', (
      t,
    ) async {
      await _pumpHost(
        t,
        _call(outgoing: true, video: false, phase: CallPhase.active),
      );
      expect(find.text('Подключено · 00:00'), findsOneWidget);
      expect(find.byIcon(Icons.mic), findsOneWidget);
      expect(find.byIcon(Icons.call_end), findsOneWidget);
      // Voice-channel behavior: the camera button is present in an
      // audio-only call, pressing it renegotiates the device in.
      expect(find.byIcon(Icons.videocam), findsOneWidget);
      expect(findActionHint('Включить камеру'), findsOneWidget);
    });

    testWidgets('incoming video card offers answer-with-camera toggle', (
      t,
    ) async {
      await _pumpHost(t, _call(video: true));
      // Three controls: decline, camera intent toggle, accept.
      expect(findActionHint('Отклонить'), findsOneWidget);
      expect(findActionHint('Выключить камеру'), findsOneWidget);
      expect(findActionHint('Принять'), findsOneWidget);
      // Toggling is an intent, not an accept: the card stays put.
      await t.tap(findActionHint('Выключить камеру'));
      await t.pump();
      expect(find.text('Входящий видеозвонок'), findsOneWidget);
      // Off intent now flips the affordance.
      expect(findActionHint('Включить камеру'), findsOneWidget);
      expect(findActionHint('Принять'), findsOneWidget);
    });

    testWidgets('self preview renders only for a real local camera', (t) async {
      await _pumpHost(
        t,
        _call(outgoing: true, video: true, phase: CallPhase.active),
      );
      // Video-active without a local capture renders no self-view at
      // all: no RTCVideoView anywhere (hero is the avatar) — no black
      // box, no camera-off placeholder. The overlay host itself mounts
      // only when a local renderer exists.
      expect(find.byType(RTCVideoView), findsNothing);
      expect(
        find.byKey(const ValueKey('self-video-area-stack')),
        findsOneWidget,
      );
    });

    testWidgets('video without remote track shows avatar', (t) async {
      await _pumpHost(
        t,
        _call(outgoing: true, video: true, phase: CallPhase.active),
      );
      expect(find.text('Подключение видео…'), findsOneWidget);
    });

    testWidgets('linkDown shows reconnect banner', (t) async {
      await _pumpHost(
        t,
        _call(
          outgoing: true,
          video: false,
          phase: CallPhase.active,
          linkDown: true,
        ),
      );
      expect(find.text('Переподключение…'), findsOneWidget);
    });

    testWidgets('minimize keeps the call, restore brings it back', (t) async {
      await _pumpHost(
        t,
        _call(outgoing: true, video: false, phase: CallPhase.active),
      );
      await t.tap(findActionHint('Свернуть'));
      // Single-object morph: mid-flight there is neither the window nor
      // the pill — one surface flying to the corner.
      // (Flush pump: the tap resolves a frame after the gesture.)
      await t.pump();
      await t.pump(const Duration(milliseconds: 150));
      expect(find.byKey(const ValueKey('morph-surface')), findsOneWidget);
      expect(find.byType(CallWindow), findsNothing);
      expect(find.byType(MiniCallCard), findsNothing);
      await t.pump(const Duration(milliseconds: 500));
      // Mini pill visible, session alive (no hangup).
      expect(findActionHint('Развернуть звонок'), findsOneWidget);
      expect(find.text('Подключено · 00:00'), findsNothing);
      // Free-area bar is a drag handle now: restore via expand button.
      await t.tap(findActionHint('Развернуть звонок'));
      await t.pump();
      await t.pump(const Duration(milliseconds: 500));
      // Timer text keeps ticking under the pumps: match the prefix.
      expect(find.textContaining('Подключено ·'), findsOneWidget);
    });

    testWidgets('Esc minimizes instead of hanging up', (t) async {
      await _pumpHost(
        t,
        _call(outgoing: true, video: true, phase: CallPhase.active),
      );
      await t.sendKeyEvent(LogicalKeyboardKey.escape);
      await t.pump();
      await t.pump(const Duration(milliseconds: 500));
      expect(findActionHint('Развернуть звонок'), findsOneWidget);
      expect(findActionHint('Завершить звонок'), findsOneWidget);
    });

    testWidgets('hangup ends the session', (t) async {
      await _pumpHost(
        t,
        _call(outgoing: true, video: false, phase: CallPhase.active),
      );
      await t.tap(findActionHint('Завершить'));
      await t.pump();
      expect(find.byType(CallWindow), findsNothing);
      expect(find.byType(MiniCallOverlay), findsNothing);
    });

    testWidgets('decline ends incoming', (t) async {
      await _pumpHost(t, _call(video: false));
      await t.tap(findActionHint('Отклонить'));
      await t.pump();
      expect(find.byType(CallWindow), findsNothing);
    });
  });
}
