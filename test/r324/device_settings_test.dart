import 'dart:async';

import 'package:flutter/material.dart';
import 'package:flutter/services.dart';
import 'package:flutter_riverpod/flutter_riverpod.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:grchat_client/src/app/theme.dart';
import 'package:grchat_client/src/call/call_state.dart';
import 'package:grchat_client/src/call/group_call.dart';
import 'package:grchat_client/src/media/media_prefs.dart';
import 'package:grchat_client/src/settings/settings_screen.dart';
import 'package:grchat_client/src/voice/voice_state.dart';
import 'package:shared_preferences/shared_preferences.dart';

class _Direct extends CallState {
  final answer = Completer<bool>();
  final picks = <(String, bool)>[];

  @override
  ActiveCall build() => ActiveCall(
    callId: 'fixture',
    peerNick: 'Synthetic',
    video: true,
    outgoing: true,
    phase: CallPhase.active,
  );

  @override
  String get activeCameraId => 'camera-b';

  @override
  Future<bool> switchCamera(String deviceId, {bool auto = false}) {
    picks.add((deviceId, auto));
    return answer.future;
  }
}

class _Group extends GroupCallState {
  final picks = <String>[];

  @override
  GroupCall build() => GroupCall(
    dmId: 'g',
    title: 'Synthetic',
    room: 'room',
    video: true,
    outgoing: true,
    phase: GroupPhase.active,
  );

  @override
  Future<bool> switchMicDevice(String deviceId) async {
    picks.add(deviceId);
    throw StateError('Synthetic SDK exception');
  }
}

class _Voice extends VoiceSessionState {
  final picks = <String>[];

  @override
  VoiceSession build() => const VoiceSession(
    channelId: 'v',
    title: 'Synthetic',
    room: 'room',
    cameraOff: false,
  );

  @override
  Future<bool> switchVideoDevice(String deviceId) async {
    picks.add(deviceId);
    return true;
  }
}

Finder get _pickers => find.byType(DropdownButton<String>);

Future<void> _open(
  WidgetTester tester, {
  _Direct? direct,
  _Group? group,
  _Voice? voice,
}) async {
  SharedPreferences.setMockInitialValues({
    MediaPrefs.cameraKey: 'camera-a',
    MediaPrefs.micKey: 'mic-a',
  });
  const commands = MethodChannel('FlutterWebRTC.Method');
  const events = MethodChannel('FlutterWebRTC.Event');
  final messenger = tester.binding.defaultBinaryMessenger;
  final other = <String>[];
  messenger.setMockMethodCallHandler(events, (_) async => null);
  messenger.setMockMethodCallHandler(commands, (call) async {
    if (call.method == 'initialize') return null;
    if (call.method != 'getSources') {
      other.add(call.method);
      return null;
    }
    return {
      'sources': [
        for (final tag in ['a', 'b'])
          for (final camera in [true, false])
            {
              'kind': camera ? 'videoinput' : 'audioinput',
              'label': camera ? 'Camera $tag' : 'Mic $tag',
              'deviceId': camera ? 'camera-$tag' : 'mic-$tag',
              'groupId': 'g',
            },
      ],
    };
  });
  addTearDown(() {
    messenger.setMockMethodCallHandler(commands, null);
    messenger.setMockMethodCallHandler(events, null);
    expect(other, isEmpty);
  });
  tester.view.devicePixelRatio = 1;
  tester.view.physicalSize = const Size(1280, 800);
  addTearDown(tester.view.resetDevicePixelRatio);
  addTearDown(tester.view.resetPhysicalSize);
  await tester.pumpWidget(
    ProviderScope(
      overrides: [
        if (direct != null) callStateProvider.overrideWith(() => direct),
        if (group != null) groupCallProvider.overrideWith(() => group),
        if (voice != null) voiceSessionProvider.overrideWith(() => voice),
      ],
      child: MaterialApp(theme: grchatDark, home: const SettingsScreen()),
    ),
  );
  await tester.pumpAndSettle();
  await tester.tap(find.byKey(const ValueKey('settings-nav-audioVideo')));
  await tester.pumpAndSettle();
  await tester.tap(
    find.widgetWithText(OutlinedButton, 'Загрузить список устройств'),
  );
  await tester.pumpAndSettle();
  expect(_pickers, findsNWidgets(2));
}

Future<void> _pick(WidgetTester tester, int index, String label) async {
  await tester.tap(_pickers.at(index));
  await tester.pumpAndSettle();
  await tester.tap(find.text(label).last);
  await tester.pumpAndSettle();
}

void main() {
  testWidgets(
    'a pending camera choice excludes a second switch and a refusal retains the old choice',
    (tester) async {
      final direct = _Direct();
      final voice = _Voice();
      await _open(tester, direct: direct, voice: voice);
      await _pick(tester, 0, 'Camera b');
      expect(direct.picks, [('camera-b', false)]);
      expect(await MediaPrefs.cameraDeviceId(), 'camera-a');
      for (final menu in tester.widgetList<DropdownButton<String>>(_pickers)) {
        expect(menu.onChanged, isNull);
      }
      direct.answer.complete(false);
      await tester.pumpAndSettle();
      expect(voice.picks, isEmpty);
      expect(find.text('Не удалось сменить камеру.'), findsOneWidget);
      expect(await MediaPrefs.cameraDeviceId(), 'camera-a');
      expect(
        tester.widget<DropdownButton<String>>(_pickers.first).onChanged,
        isNotNull,
      );
    },
  );

  testWidgets('automatic selection keeps the actual fallback camera', (
    tester,
  ) async {
    final direct = _Direct()..answer.complete(true);
    await _open(tester, direct: direct);
    await _pick(tester, 0, 'Автоматически (сбросить выбор)');
    expect(direct.picks, [('camera-a', true)]);
    expect(await MediaPrefs.cameraDeviceId(), 'camera-b');
  });

  testWidgets('a LiveKit error leaves the previous microphone selected', (
    tester,
  ) async {
    final group = _Group();
    await _open(tester, group: group);
    await _pick(tester, 1, 'Mic b');
    expect(group.picks, ['mic-b']);
    expect(find.text('Не удалось сменить микрофон.'), findsOneWidget);
    expect(await MediaPrefs.micDeviceId(), 'mic-a');
  });

  testWidgets('voice room saves a successfully applied camera', (tester) async {
    final voice = _Voice();
    await _open(tester, voice: voice);
    await _pick(tester, 0, 'Camera b');
    expect(voice.picks, ['camera-b']);
    expect(await MediaPrefs.cameraDeviceId(), 'camera-b');
  });
}
