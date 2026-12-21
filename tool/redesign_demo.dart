import 'dart:io';

import 'package:flutter/foundation.dart';
import 'package:flutter/material.dart';
import 'package:flutter_riverpod/flutter_riverpod.dart';
import 'package:shared_preferences/shared_preferences.dart';
import 'package:window_manager/window_manager.dart';

import 'package:grchat_client/main.dart' show GrchatApp;
import 'package:grchat_client/src/desktop/shell/native_caption.dart';
import 'package:grchat_client/src/app/appearance.dart';
import 'package:grchat_client/src/app/providers.dart';
import 'package:grchat_client/src/auth/auth_screen.dart' show authHintsProvider;
import 'package:grchat_client/src/call/call_state.dart';
import 'package:grchat_client/src/chat/home_state.dart';
import 'package:grchat_client/src/chat/pending_operations.dart';
import 'package:grchat_client/src/media/media_cache_provider.dart';
import 'package:grchat_client/src/media/media_disk_cache.dart';
import 'package:grchat_client/src/voice/voice_state.dart';

import 'redesign_demo_data.dart';

Future<void> main(List<String> args) async {
  if (!Platform.isWindows ||
      (!kDebugMode && !const bool.fromEnvironment('GRCHAT_ATLAS31_DEMO'))) {
    throw UnsupportedError('GRChat demo needs an explicit Windows demo build');
  }
  WidgetsFlutterBinding.ensureInitialized();
  // Demo state is independent of the installed app and its account.
  // ignore: invalid_use_of_visible_for_testing_member
  SharedPreferences.setMockInitialValues({
    if (args.contains('--light')) AppearanceState.preferenceKey: 'light',
  });
  final preferences = await loadAppearancePreferences();
  await windowManager.ensureInitialized();
  await windowManager.setTitle('GRChat · Демонстрация');
  if (args.contains('--compact')) {
    await windowManager.setSize(const Size(680, 690));
  }

  final caption = NativeCaption();
  await caption.start();
  final data = DemoConnection();
  await data.seedMedia();
  if (args.contains('--long-feed')) data.extendPublicationFixture();
  final container = await createDemoContainer(
    data,
    preferences: preferences,
    welcome: args.contains('--welcome'),
  );
  runApp(
    UncontrolledProviderScope(
      container: container,
      child: GrchatApp(enableDesktopIntegrations: false, caption: caption),
    ),
  );
}

// Both the default launch and --welcome use the same login contract. In
// particular, the repository must own the exact session seen by settings.
Future<ProviderContainer> createDemoContainer(
  DemoConnection data, {
  SharedPreferences? preferences,
  bool welcome = false,
}) async {
  final container = ProviderContainer(
    overrides: [
      authHintsProvider.overrideWithValue(
        () => (
          login:
              'Демо · Логин demo, пароль ${data.demoPassword}. Используй только тестовые данные.',
          register: 'Демо · Ник demo, имя Мира, почта demo@atlas.invalid, пароль atlas1234. Письма не отправляются.',
          address:
              'Демо · Используй demo@atlas.invalid. Письма не отправляются.',
          code: 'Демо · Код 123456 для demo@atlas.invalid. Письма не отправляются.',
          reset: 'Демо · Код 123456, новый пароль atlas1234. Письма не отправляются.',
        ),
      ),
      connectionProvider.overrideWith((ref) {
        ref.onDispose(data.dispose);
        return data;
      }),
      appearancePreferencesProvider.overrideWithValue(preferences),
      callStateProvider.overrideWith(DemoCalls.new),
      voiceSessionProvider.overrideWith(DemoVoice.new),
      pendingOperationsProvider.overrideWithValue(
        const PendingOperations.preferences(),
      ),
      mediaDiskCacheProvider.overrideWith((ref) {
        Directory? root;
        return MediaDiskCache(
          root: () async => root ??= await Directory.systemTemp.createTemp(
            'grchat-redesign-',
          ),
        );
      }),
    ],
  );
  try {
    if (!welcome) {
      final session = await container
          .read(authRepositoryProvider)
          .login(login: 'demo', password: 'atlas');
      container.read(sessionProvider.notifier).set(session);
    }
    return container;
  } catch (_) {
    container.dispose();
    rethrow;
  }
}

class DemoCalls extends CallState {
  @override
  void ensureListening() {}

  @override
  Future<void> startCall({
    String? peerNick,
    String? dmId,
    required bool video,
  }) async {
    if (state != null) return;
    state = ActiveCall(
      callId: 'demo-call',
      peerNick: peerNick ?? 'Лена',
      video: video,
      outgoing: true,
      phase: CallPhase.active,
    );
  }

  @override
  void toggleMute() => state = state?.copyWith(muted: !(state?.muted ?? false));

  @override
  Future<void> toggleCamera() async =>
      state = state?.copyWith(cameraOff: !(state?.cameraOff ?? true));

  @override
  Future<void> hangup() async => state = null;

  @override
  Future<void> endAll({String? exceptPendingId}) async => state = null;
}

class DemoVoice extends VoiceSessionState {
  @override
  VoiceSession? build() => null;

  @override
  Future<void> join({required String channelId, required String title}) async {
    state = VoiceSession(
      channelId: channelId,
      title: title,
      room: 'demo-room',
      muted: true,
      userLimit: 8,
      peers: [
        VoicePeer(
          id: 'lena',
          nick: 'Лена',
          speaking: false,
          muted: false,
          self: false,
        ),
        VoicePeer(
          id: DemoConnection.selfId,
          nick: DemoConnection.selfName,
          speaking: false,
          muted: true,
          self: true,
        ),
      ],
    );
  }

  @override
  Future<void> leave() async => state = null;

  @override
  Future<void> toggleMute() async {
    if (state case final room?) state = room.copyWith(muted: !room.muted);
  }

  @override
  Future<void> toggleDeafen() async {
    if (state case final room?) state = room.copyWith(deafened: !room.deafened);
  }

  @override
  Future<void> toggleCamera() async {
    if (state case final room?) {
      state = room.copyWith(cameraOff: !room.cameraOff);
    }
  }

  @override
  void setMinimized(bool minimized) =>
      state = state?.copyWith(minimized: minimized);
}
