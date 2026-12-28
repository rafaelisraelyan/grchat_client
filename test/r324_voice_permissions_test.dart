// Real Riverpod, signalling parser and VoiceSessionState. Fake SDK device boundary.
import 'dart:async';
import 'dart:collection';

import 'package:flutter_test/flutter_test.dart';
import 'package:flutter_webrtc/flutter_webrtc.dart' as rtc;
import 'package:grchat_client/src/app/providers.dart';
import 'package:grchat_client/src/auth/auth_repository.dart';
import 'package:grchat_client/src/call/call_state.dart' show callNoticeProvider;
import 'package:grchat_client/src/call/call_tones.dart';
import 'package:grchat_client/src/call/group_call.dart';
import 'package:grchat_client/src/call/room_options.dart';
import 'package:grchat_client/src/transport/grchat_connection.dart';
import 'package:grchat_client/src/voice/voice_state.dart';
import 'package:livekit_client/livekit_client.dart' as lk;
// Test the real RoomHardwareManagementMethods on a synthetic engine.
// ignore: implementation_imports
import 'package:livekit_client/src/core/engine.dart' as sdk;
// Public ParticipantPermissions uses the generated protobuf enum for sources.
// ignore: implementation_imports
import 'package:livekit_client/src/proto/livekit_models.pbenum.dart' as pb;
import 'package:riverpod/riverpod.dart';

part 'fixtures/r324_group_permissions.dart';

const _mic = lk.TrackSource.microphone;
const _camera = lk.TrackSource.camera;

class _Tones extends Fake implements CallTones {
  int ended = 0;
  @override
  void endBlip() => ended++;
}

class _Track extends Fake implements lk.LocalTrack {
  @override
  bool isActive = true;
  @override
  bool muted = false;
  int stops = 0;
  @override
  Future<bool> stop() async {
    stops++;
    isActive = false;
    return true;
  }
}

class _Publication extends Fake
    implements lk.LocalTrackPublication<lk.LocalTrack> {
  _Publication(this.source);
  @override
  final lk.TrackSource source;
  @override
  final _Track track = _Track();
  @override
  bool muted = false;
}

class _Local extends Fake implements lk.LocalParticipant {
  @override
  String get identity => 'me';
  @override
  bool get isSpeaking => false;
  @override
  double get audioLevel => 0;
  @override
  List<lk.LocalTrackPublication<lk.LocalVideoTrack>>
  get videoTrackPublications => [];
  @override
  lk.ParticipantPermissions permissions = const lk.ParticipantPermissions(
    canPublish: true,
  );
  final starts = <lk.TrackSource>[];
  final off = <lk.TrackSource>[];
  final published = <lk.TrackSource, _Publication>{};
  Completer<void>? wait;
  bool staleMute = false, detach = false;
  bool throwAfterPublish = false;
  _Publication? abandoned;
  bool refuseStart = false, refuseStop = false, empty = false;
  @override
  lk.LocalTrackPublication? getTrackPublicationBySource(
    lk.TrackSource source,
  ) => published[source];
  @override
  Future<lk.LocalTrackPublication?> setMicrophoneEnabled(
    bool enabled, {
    lk.AudioCaptureOptions? audioCaptureOptions,
  }) => set(_mic, enabled);
  @override
  Future<lk.LocalTrackPublication?> setCameraEnabled(
    bool enabled, {
    lk.CameraCaptureOptions? cameraCaptureOptions,
  }) => set(_camera, enabled);
  Future<_Publication?> set(lk.TrackSource source, bool enabled) async {
    if (enabled) {
      starts.add(source);
      await wait?.future;
      if (refuseStart) throw StateError('device rejected');
      if (empty) return null;
      if (detach) return abandoned = _Publication(source);
      final result = published[source] = (_Publication(source)
        ..muted = staleMute);
      if (throwAfterPublish) throw StateError('failed after publication');
      return result;
    }
    off.add(source);
    if (refuseStop) throw StateError('stop rejected');
    final pub = published.remove(source);
    if (pub == null) return null;
    pub.muted = !staleMute;
    pub.track.muted = true;
    await pub.track.stop();
    return pub;
  }
}

class _Room extends Fake implements lk.Room {
  @override
  final _Local localParticipant = _Local();
  @override
  final events = lk.EventsEmitter<lk.RoomEvent>();
  @override
  UnmodifiableMapView<String, lk.RemoteParticipant> get remoteParticipants =>
      UnmodifiableMapView({});
  @override
  lk.EventsListener<lk.RoomEvent> createListener({bool synchronized = false}) =>
      lk.EventsListener(events, synchronized: synchronized);
  Completer<void>? connecting;
  int connections = 0, disconnects = 0, disposals = 0;
  @override
  Future<void> connect(
    String url,
    String token, {
    lk.ConnectOptions? connectOptions,
    lk.RoomOptions? roomOptions,
    lk.FastConnectOptions? fastConnectOptions,
  }) async {
    connections++;
    await connecting?.future;
  }

  @override
  Future<void> disconnect() async {
    disconnects++;
  }

  @override
  Future<bool> dispose() async {
    disposals++;
    return events.dispose();
  }

  Future<void> grant({
    bool publish = true,
    List<pb.TrackSource> sources = const [],
  }) async {
    final before = localParticipant.permissions;
    final next = lk.ParticipantPermissions(
      canPublish: publish,
      canPublishSources: sources,
    );
    localParticipant.permissions = next;
    events.streamCtrl.add(
      lk.ParticipantPermissionsUpdatedEvent(
        participant: localParticipant,
        permissions: next,
        oldPermissions: before,
      ),
    );
    await _settle();
  }
}

// A stopped LiveKit camera publication survives mute. Restart can also return
// after a revoke or with a stale sender even if no exception escaped the SDK.
class _VideoInput extends Fake implements rtc.MediaStreamTrack {
  _VideoInput(this.deviceId, this.id);
  int reenabled = 0;
  bool _enabled = true;
  @override
  bool get enabled => _enabled;
  @override
  set enabled(bool value) {
    if (value && !_enabled) reenabled++;
    _enabled = value;
  }

  final String deviceId;
  @override
  final String id;
  @override
  Map<String, dynamic> getSettings() => {'deviceId': deviceId};
}

class _Sender extends Fake implements rtc.RTCRtpSender {
  @override
  _VideoInput? track;
}

class _Video extends _Track implements lk.LocalVideoTrack {
  _Video(this._options) {
    bind(currentOptions.deviceId ?? 'primary');
  }
  lk.VideoCaptureOptions _options;
  @override
  lk.VideoCaptureOptions get currentOptions => _options;
  @override
  set currentOptions(covariant lk.VideoCaptureOptions value) =>
      _options = value;
  final _output = _Sender();
  @override
  _Sender get sender => _output;
  @override
  late _VideoInput mediaStreamTrack;
  final restarts = <String>[];
  int disposals = 0;
  @override
  Future<bool> dispose() async {
    disposals++;
    return true;
  }

  void bind(String id) {
    isActive = true;
    mediaStreamTrack = _VideoInput(id, 'input-${restarts.length}');
    sender.track = mediaStreamTrack;
  }

  bool failAfterBind = false;
  @override
  Future<void> restartTrack([lk.LocalTrackOptions? options]) async {
    await stop();
    currentOptions = (options ?? currentOptions) as lk.VideoCaptureOptions;
    final id = currentOptions.deviceId ?? 'primary';
    restarts.add(id);
    bind(id);
    // Never access the SDK hardware singleton from its extension in this test.
    if (failAfterBind) throw StateError('synthetic camera rejected');
  }
}

class _VideoPublication extends Fake
    implements lk.LocalTrackPublication<lk.LocalVideoTrack> {
  _VideoPublication(this.track);
  @override
  final _Video track;
  @override
  String get sid => 'camera';
  @override
  bool get muted => track.muted;
  @override
  lk.TrackSource get source => _camera;
}

class _CameraLocal extends _Local {
  _VideoPublication? held;
  final opened = <String>[];
  final captured = <_Video>[];
  final publishedIds = <String>[];
  final publishedDisabled = <bool>[];
  final fail = <String>{};
  final fallback = <String>{};
  final missing = <String>{};
  final staleSender = <String>{};
  final refusal = <String>{};
  Completer<void>? holdOpen, holdPublish;

  Future<_Video> open(lk.CameraCaptureOptions options) async {
    final id = options.deviceId!;
    opened.add(id);
    await holdOpen?.future;
    if (fail.contains(id)) throw StateError('device not available');
    final video = _Video(options)..isActive = false;
    final actual = fallback.contains(id) ? 'fallback' : id;
    video.mediaStreamTrack = _VideoInput(
      missing.contains(id) ? '' : actual,
      'staged-${captured.length}',
    );
    video.sender.track = null;
    captured.add(video);
    return video;
  }

  @override
  Future<lk.LocalTrackPublication<lk.LocalVideoTrack>> publishVideoTrack(
    lk.LocalVideoTrack track, {
    lk.VideoPublishOptions? publishOptions,
  }) async {
    final video = track as _Video;
    final id = video.mediaStreamTrack.deviceId;
    publishedIds.add(id);
    publishedDisabled.add(!video.mediaStreamTrack.enabled);
    starts.add(_camera);
    if (held != null) throw StateError('existing camera publication');
    await holdPublish?.future;
    if (video.stops == 0) video.isActive = true;
    video.sender.track = staleSender.contains(id)
        ? _VideoInput('stale', 'stale')
        : video.mediaStreamTrack;
    final pub = held = _VideoPublication(video);
    if (refusal.contains(id)) throw StateError('publish failed during ack');
    return pub;
  }

  int removals = 0;
  bool retain = false;
  @override
  lk.LocalTrackPublication? getTrackPublicationBySource(
    lk.TrackSource source,
  ) => source == _camera ? held : super.getTrackPublicationBySource(source);
  @override
  List<lk.LocalTrackPublication<lk.LocalVideoTrack>>
  get videoTrackPublications => [?held];
  @override
  Future<lk.LocalTrackPublication?> setCameraEnabled(
    bool enabled, {
    lk.CameraCaptureOptions? cameraCaptureOptions,
  }) async {
    final old = held;
    if (enabled) {
      starts.add(_camera);
      if (old == null) {
        return held = _VideoPublication(
          _Video(cameraCaptureOptions ?? const lk.CameraCaptureOptions()),
        );
      }
      if (old.muted) await old.track.restartTrack();
      old.track.muted = false;
    } else if (old != null && !old.muted) {
      off.add(_camera);
      old.track.muted = true;
      await old.track.stop();
    }
    return old;
  }

  @override
  Future<void> removePublishedTrack(
    String trackSid, {
    bool notify = true,
  }) async {
    if (held?.track.isActive != false) throw StateError('remove before stop');
    expect(trackSid, held!.sid);
    removals++;
    if (!retain) held = null;
  }
}

// The SDK extension writes room.engine.roomOptions directly. Restrict its
// internal dependency to this test double, without opening a native device.
// ignore: invalid_use_of_internal_member
class _Engine extends Fake implements sdk.Engine {
  @override
  lk.RoomOptions roomOptions = const lk.RoomOptions();
}

class _CameraRoom extends _Room {
  final _cameraLocal = _CameraLocal();
  @override
  _CameraLocal get localParticipant => _cameraLocal;
  final _engine = _Engine();
  @override
  _Engine get engine => _engine;
  @override
  lk.RoomOptions get roomOptions => engine.roomOptions;
}

Future<void> _settle() async {
  await Future<void>.delayed(Duration.zero);
  await Future<void>.delayed(Duration.zero);
}

class _Wire extends GrchatConnection {
  final incoming = StreamController<Map<String, dynamic>>.broadcast();
  @override
  Stream<Map<String, dynamic>> get pushes => incoming.stream;
  @override
  Future<void> dispose() async {
    await incoming.close();
    await super.dispose();
  }

  final requests = <String>[];
  final invites = <String>[];
  final hangups = <String>[];
  Completer<void>? proposal, ending;
  bool rejectInvite = false;
  Completer<void>? hold;
  @override
  Future<Map<String, dynamic>> request(
    String type, {
    String? reqId,
    Map<String, dynamic> fields = const {},
  }) async {
    requests.add(type);
    switch (type) {
      case 'livekit_token':
        await hold?.future;
        return {
          'type': 'livekit_token',
          'url': 'wss://127.0.0.1',
          'room': 'grchat_group',
          'token': '',
        };
      case 'call_offer':
        invites.add(fields['sdp'] as String);
        final callId = invites.length == 1 ? 'fixture-call' : 'next-call';
        await proposal?.future;
        if (rejectInvite) throw StateError('invite failed');
        return {'type': 'call_offered', 'call_id': callId};
      case 'call_answer':
        if (fields['accept'] == true) invites.add(fields['sdp'] as String);
        return {'type': 'call_answered'};
      case 'call_hangup':
        hangups.add(fields['call_id'] as String);
        await ending?.future;
        return {'type': 'call_ended'};
      case 'voice_join':
        return {'type': 'voice_joined'};
      case 'voice_members':
        return {
          'type': 'voice_members',
          'members': [
            {'user_id': 'me', 'nick': 'Self', 'muted': false},
          ],
        };
      case 'voice_leave':
        return {'type': 'voice_left'};
      case 'voice_token':
        await hold?.future;
        return {
          'type': 'voice_token',
          'room': 'voice',
          'token': '',
          'url': 'wss://127.0.0.1',
        };
    }
    throw StateError('unexpected command');
  }
}

void main() {
  TestWidgetsFlutterBinding.ensureInitialized();
  late ProviderContainer app;
  late VoiceSessionState voice;
  late _Wire wire;
  late List<_Room> rooms;
  late _Room Function() makeRoom;
  late bool disposed;
  _Room createRoom() {
    final room = makeRoom();
    rooms.add(room);
    return room;
  }

  Future<lk.LocalVideoTrack> open(lk.CameraCaptureOptions options) =>
      (rooms.last as _CameraRoom).localParticipant.open(options);
  VoiceSession? state() => app.read(voiceSessionProvider);
  Future<void> join() => voice.join(channelId: 'target', title: 'Voice');
  Future<void> toggle(lk.TrackSource source) =>
      source == _mic ? voice.toggleMute() : voice.toggleCamera();
  bool closed(lk.TrackSource source) =>
      source == _mic ? state()!.muted : state()!.cameraOff;
  setUp(() {
    wire = _Wire();
    rooms = [];
    makeRoom = _Room.new;
    disposed = false;
    app = ProviderContainer(
      overrides: [
        voiceRoomFactoryProvider.overrideWithValue(createRoom),
        groupRoomFactoryProvider.overrideWithValue(createRoom),
        callTonesProvider.overrideWith((_) => _Tones()),
        connectionProvider.overrideWithValue(wire),
        voiceCameraFactoryProvider.overrideWithValue(open),
      ],
    );
    app
        .read(sessionProvider.notifier)
        .set(Session(userId: 'me', nick: 'Me', token: ''));
    voice = app.read(voiceSessionProvider.notifier);
    addTearDown(() async {
      if (!disposed) {
        await voice.leave();
        app.dispose();
      }
      await wire.dispose();
    });
  });
  _groupCases(
    () => app,
    () => wire,
    () => rooms,
    (create) => makeRoom = create,
  );

  test(
    'ordinary room factory is still newRoom with no connection or device',
    () async {
      final regular = ProviderContainer();
      addTearDown(regular.dispose);
      final factory = regular.read(voiceRoomFactoryProvider);
      expect(factory, same(newRoom));
      expect(
        regular.read(voiceCameraFactoryProvider),
        same(lk.LocalVideoTrack.createCameraTrack),
      );
      final room = factory();
      try {
        expect(room.connectionState, lk.ConnectionState.disconnected);
        expect(room.localParticipant, isNull);
        expect(room.roomOptions.adaptiveStream, isTrue);
        expect(room.roomOptions.dynacast, isTrue);
      } finally {
        await room.dispose();
      }
    },
  );
  test(
    'each source needs its own grant and a new grant does not start it',
    () async {
      await join();
      final room = rooms.single;
      final local = room.localParticipant;
      await room.grant(sources: [pb.TrackSource.MICROPHONE]);
      await voice.toggleCamera();
      await voice.toggleMute();
      expect(local.starts, [_mic]);
      expect(state()!.muted, isFalse);
      await room.grant(sources: [pb.TrackSource.CAMERA]);
      expect(state()!.muted, isTrue);
      expect(local.published, isEmpty);
      await voice.toggleMute();
      await voice.toggleCamera();
      expect(local.starts, [_mic, _camera]);
      expect(state()!.cameraOff, isFalse);
      await room.grant();
      expect(state()!.muted, isTrue);
      expect(state()!.cameraOff, isFalse);
      await room.grant(sources: [pb.TrackSource.SCREEN_SHARE_AUDIO]);
      expect(state()!.cameraOff, isTrue);
      expect(local.published, isEmpty);
      expect(local.off, [_mic, _camera]);
    },
  );

  for (final source in [_camera, _mic]) {
    test(
      'late ${source.name} enable cannot cross revoke then restore',
      () async {
        await join();
        final room = rooms.single;
        final local = room.localParticipant;
        local.wait = Completer();
        final stale = toggle(source);
        expect(local.starts, [source]);
        await room.grant(publish: false);
        await room.grant();
        local.wait!.complete();
        await stale;
        expect(closed(source), isTrue);
        expect(local.published, isEmpty);
        expect(local.starts, [source]);
        await toggle(source);
        expect(local.starts, [source, source]);
        expect(closed(source), isFalse);
      },
    );
    test(
      '${source.name} enable failure or missing publication does not claim capture',
      () async {
        await join();
        final local = rooms.single.localParticipant;
        local.refuseStart = true;
        await toggle(source);
        expect(closed(source), isTrue);
        local.refuseStart = false;
        local.empty = true;
        await toggle(source);
        expect(closed(source), isTrue);
        expect(local.published, isEmpty);
      },
    );
    test(
      'late ${source.name} SDK failure cannot leave capture after disposal',
      () async {
        await join();
        final old = rooms.single;
        final local = old.localParticipant;
        local.wait = Completer();
        local.throwAfterPublish = true;
        final pending = toggle(source);
        final leaving = voice.leave();
        await _settle();
        local.wait!.complete();
        await Future.wait([pending, leaving]);
        expect(local.published[source]!.track.isActive, isFalse);
        expect(local.published[source]!.track.stops, 1);
        expect(old.disposals, 1);
      },
    );
    test(
      'failed cancellation while enabling ${source.name} drains without a cycle',
      () async {
        await join();
        final old = rooms.single;
        final local = old.localParticipant;
        local.wait = Completer();
        local.refuseStop = true;
        final pending = toggle(source);
        await old.grant(publish: false);
        local.wait!.complete();
        await pending;
        await _settle();
        await voice.leave().timeout(const Duration(seconds: 2));
        expect(old.disposals, 1);
        expect(local.published[source]!.track.isActive, isFalse);
        expect(state(), isNull);
      },
    );
    test(
      'a second click waits for the late ${source.name} and its stop',
      () async {
        await join();
        final local = rooms.single.localParticipant;
        local.wait = Completer();
        final first = toggle(source);
        var finished = false;
        final second = toggle(source).then((_) {
          finished = true;
        });
        await _settle();
        final early = finished;
        local.wait!.complete();
        await Future.wait([first, second]);
        expect(early, isFalse);
        expect(local.published, isEmpty);
        expect(closed(source), isTrue);
      },
    );
    test(
      'logout drains pending ${source.name} before same-account reentry',
      () async {
        await join();
        final local = rooms.single.localParticipant;
        local.wait = Completer();
        final first = toggle(source);
        final session = app.read(sessionProvider.notifier);
        session.set(null);
        session.set(Session(userId: 'me', nick: 'Me', token: ''));
        final next = join();
        await _settle();
        final openedEarly = rooms.length != 1 || rooms.first.disposals != 0;
        local.wait!.complete();
        await Future.wait([first, next]);
        expect(openedEarly, isFalse);
        expect(rooms.length, 2);
        expect(rooms.first.disposals, 1);
        expect(local.published[source]!.track.isActive, isFalse);
        expect(rooms.last.localParticipant.starts, isEmpty);
      },
    );
    test(
      'old ${source.name} completion stops only its own late track',
      () async {
        await join();
        final old = rooms.single;
        old.localParticipant.wait = Completer();
        final pending = toggle(source);
        var released = false;
        final leaving = voice.leave().then((_) {
          released = true;
        });
        final rejoining = join();
        await _settle();
        final releasedEarly =
            released || rooms.length != 1 || old.disposals != 0;
        old.localParticipant.wait!.complete();
        await Future.wait([pending, leaving, rejoining]);
        expect(releasedEarly, isFalse);
        await toggle(source);
        expect(rooms.length, 2);
        expect(old.disposals, 1);
        expect(old.localParticipant.published[source]!.track.stops, 1);
        expect(rooms.last.localParticipant.published[source]!.track.stops, 0);
        expect(closed(source), isFalse);
        expect(rooms.last.disposals, 0);
      },
    );
  }
  test(
    'SDK 2.13 restarts a retained muted camera and hides a switch failure',
    () async {
      final room = _CameraRoom();
      addTearDown(room.dispose);
      room.engine.roomOptions = const lk.RoomOptions(
        defaultCameraCaptureOptions: lk.CameraCaptureOptions(
          deviceId: 'original',
        ),
      );
      final local = room.localParticipant;
      await local.setCameraEnabled(true);
      await local.setCameraEnabled(false);
      final old = local.held!.track;
      expect(old.isActive, isFalse);
      old.failAfterBind = true;
      await room.setVideoInputDevice(
        lk.MediaDevice('other', 'camera', 'videoinput', null),
      );
      expect(old.restarts, ['other']);
      expect(old.isActive, isTrue);
      expect(old.muted, isTrue);
      expect(room.roomOptions.defaultCameraCaptureOptions.deviceId, 'original');
      await old.stop();
    },
  );

  test('track mute wins over the asynchronous publication flag', () async {
    await join();
    rooms.single.localParticipant.staleMute = true;
    await voice.toggleMute();
    expect(state()!.muted, isFalse);
    await voice.toggleMute();
    expect(state()!.muted, isTrue);
  });

  test(
    'selecting while off retires a held camera without restarting it',
    () async {
      makeRoom = _CameraRoom.new;
      await join();
      final local = (rooms.single as _CameraRoom).localParticipant;
      await voice.toggleCamera();
      final old = local.held!.track;
      await voice.toggleCamera();
      expect(old.isActive, isFalse);
      expect(await voice.switchVideoDevice('selected'), isTrue);
      expect(old.restarts, isEmpty);
      expect(local.removals, 1);
      expect(local.held, isNull);
      expect(state()!.cameraOff, isTrue);
      await voice.toggleCamera();
      expect(state()!.cameraOff, isFalse);
      expect(local.held!.track.mediaStreamTrack.deviceId, 'selected');
      expect(local.starts, [_camera, _camera]);
      expect(old.isActive, isFalse);
    },
  );

  test('cannot select until the old camera publication is gone', () async {
    makeRoom = _CameraRoom.new;
    await join();
    final local = (rooms.single as _CameraRoom).localParticipant;
    await voice.toggleCamera();
    await voice.toggleCamera();
    local.retain = true;
    expect(await voice.switchVideoDevice('other'), isFalse);
    expect(local.held!.track.restarts, isEmpty);
    expect(local.held!.track.isActive, isFalse);
    expect(state()!.cameraOff, isTrue);
  });

  for (final reason in ['throw', 'fallback', 'missing', 'sender', 'publish']) {
    test('active camera restores the original device on $reason', () async {
      makeRoom = _CameraRoom.new;
      await join();
      final local = (rooms.single as _CameraRoom).localParticipant;
      await voice.toggleCamera();
      final track = local.held!.track;
      if (reason == 'throw') local.fail.add('other');
      if (reason == 'fallback') local.fallback.add('other');
      if (reason == 'missing') local.missing.add('other');
      if (reason == 'sender') local.staleSender.add('other');
      if (reason == 'publish') local.refusal.add('other');
      expect(await voice.switchVideoDevice('other'), isFalse);
      expect(local.opened, ['other', 'primary']);
      expect(local.publishedDisabled, everyElement(isTrue));
      expect(local.publishedIds, [
        if (reason == 'sender' || reason == 'publish') 'other',
        'primary',
      ]);
      expect(track.isActive, isFalse);
      expect(local.held!.track.mediaStreamTrack.deviceId, 'primary');
      expect(local.held!.track.mediaStreamTrack.enabled, isTrue);
      if (reason != 'throw') {
        final failed = local.captured.first;
        expect(failed.stops, greaterThan(0));
        expect(failed.mediaStreamTrack.enabled, isFalse);
        expect(failed.mediaStreamTrack.reenabled, 0);
      }
      expect(state()!.cameraOff, isFalse);
      expect(await voice.switchVideoDevice('third'), isTrue);
      expect(local.held!.track.mediaStreamTrack.deviceId, 'third');
      expect(local.held!.track.mediaStreamTrack.enabled, isTrue);
      expect(local.publishedDisabled, everyElement(isTrue));
    });
  }

  test(
    'an unverified manual choice cannot publish the default camera',
    () async {
      makeRoom = _CameraRoom.new;
      await join();
      final local = (rooms.single as _CameraRoom).localParticipant;
      local.fallback.add('named');
      expect(await voice.switchVideoDevice('named'), isTrue);
      expect(local.opened, isEmpty);
      await voice.toggleCamera();
      expect(state()!.cameraOff, isTrue);
      expect(local.opened, ['named']);
      expect(local.publishedIds, isEmpty);
      expect(local.captured.single.stops, 1);
      expect(local.captured.single.disposals, 1);
      expect(app.read(callNoticeProvider), contains('камеру'));
      local.fallback.clear();
      await voice.toggleCamera();
      expect(state()!.cameraOff, isFalse);
      expect(local.publishedIds, ['named']);
      expect(local.publishedDisabled, [true]);
    },
  );

  test('failed rollback leaves no live camera or publication', () async {
    makeRoom = _CameraRoom.new;
    await join();
    final local = (rooms.single as _CameraRoom).localParticipant;
    await voice.toggleCamera();
    final track = local.held!.track;
    local.fail.addAll(['other', 'primary']);
    expect(await voice.switchVideoDevice('other'), isFalse);
    expect(local.opened, ['other', 'primary']);
    expect(track.isActive, isFalse);
    expect(local.held, isNull);
    expect(state()!.cameraOff, isTrue);
  });

  test(
    'a second click cancels a disabled camera while it is being published',
    () async {
      makeRoom = _CameraRoom.new;
      await join();
      final local = (rooms.single as _CameraRoom).localParticipant;
      local.holdPublish = Completer();
      expect(await voice.switchVideoDevice('named'), isTrue);
      final first = voice.toggleCamera();
      await _settle();
      expect(local.publishedDisabled, [true]);
      expect(state()!.cameraOff, isTrue);
      expect(voice.localVideoTrack, isNull);
      var finished = false;
      final cancelled = voice.toggleCamera().then((_) {
        finished = true;
      });
      await _settle();
      final early = finished;
      final stoppedBeforeReply = local.captured.single.stops;
      local.holdPublish!.complete();
      await Future.wait([first, cancelled]);
      expect(early, isFalse);
      expect(stoppedBeforeReply, 1);
      expect(local.held, isNull);
      expect(local.captured.single.mediaStreamTrack.reenabled, 0);
      expect(state()!.cameraOff, isTrue);
      expect(app.read(callNoticeProvider), isNull);
    },
  );

  test('an unverifiable original is never used as a fallback', () async {
    makeRoom = _CameraRoom.new;
    await join();
    final local = (rooms.single as _CameraRoom).localParticipant;
    await voice.toggleCamera();
    local.held!.track.mediaStreamTrack = _VideoInput('', 'ambiguous');
    local.missing.add('named');
    expect(await voice.switchVideoDevice('named'), isFalse);
    expect(local.opened, ['named']);
    expect(local.publishedIds, isEmpty);
    expect(local.held, isNull);
    expect(local.captured.single.mediaStreamTrack.reenabled, 0);
    expect(state()!.cameraOff, isTrue);
  });

  test(
    'a selected camera reopens only on demand and keeps its capture options',
    () async {
      makeRoom = _CameraRoom.new;
      await join();
      final local = (rooms.single as _CameraRoom).localParticipant;
      await voice.toggleCamera();
      final params = local.held!.track.currentOptions.params;
      expect(await voice.switchVideoDevice('named'), isTrue);
      expect(local.held!.track.currentOptions.params, same(params));
      expect(await voice.switchVideoDevice('named'), isTrue);
      expect(local.opened, ['named']);
      await voice.toggleCamera();
      final previous = local.held!.track;
      expect(previous.isActive, isFalse);
      await voice.toggleCamera();
      expect(previous.restarts, isEmpty);
      expect(previous.isActive, isFalse);
      expect(local.opened, ['named', 'named']);
      expect(local.held!.track.currentOptions.params, same(params));
      expect(local.publishedDisabled, [true, true]);
    },
  );

  for (final holdPublish in [true, false]) {
    test(
      'revoke while ${holdPublish ? "publishing" : "opening"} cannot revive the camera',
      () async {
        makeRoom = _CameraRoom.new;
        await join();
        final room = rooms.single as _CameraRoom;
        final local = room.localParticipant;
        await voice.toggleCamera();
        final old = local.held!.track;
        final wait = Completer<void>();
        if (holdPublish) {
          local.holdPublish = wait;
        } else {
          local.holdOpen = wait;
        }
        final pending = voice.switchVideoDevice('other');
        await _settle();
        expect(local.opened, ['other']);
        expect(await voice.switchVideoDevice('third'), isFalse);
        await room.grant(publish: false);
        if (holdPublish) {
          expect(local.captured.single.stops, 1);
          expect(local.captured.single.mediaStreamTrack.enabled, isFalse);
        }
        await room.grant();
        wait.complete();
        expect(await pending, isFalse);
        expect(old.isActive, isFalse);
        expect(state()!.cameraOff, isTrue);
        expect(local.held, isNull);
        expect(local.captured.single.mediaStreamTrack.reenabled, 0);
        expect(local.captured.single.stops, greaterThan(0));
        expect(local.publishedIds, holdPublish ? ['other'] : isEmpty);
        await voice.toggleCamera();
        expect(state()!.cameraOff, isFalse);
        expect(local.held!.track.mediaStreamTrack.deviceId, 'primary');
      },
    );
    test(
      'late ${holdPublish ? "publication" : "capture"} after rejoin stops only the detached track',
      () async {
        makeRoom = _CameraRoom.new;
        await join();
        await voice.toggleCamera();
        final local = (rooms.single as _CameraRoom).localParticipant;
        final old = local.held!.track;
        final wait = Completer<void>();
        if (holdPublish) {
          local.holdPublish = wait;
        } else {
          local.holdOpen = wait;
        }
        final late = voice.switchVideoDevice('other');
        await _settle();
        final leaving = voice.leave();
        final rejoining = join();
        await _settle();
        final releasedEarly = rooms.length != 1 || rooms.first.disposals != 0;
        if (holdPublish) expect(local.captured.single.stops, 1);
        wait.complete();
        expect(await late, isFalse);
        await Future.wait([leaving, rejoining]);
        expect(releasedEarly, isFalse);
        await voice.toggleCamera();
        final current =
            (rooms.last as _CameraRoom).localParticipant.held!.track;
        expect(old.isActive, isFalse);
        expect(local.captured.single.mediaStreamTrack.reenabled, 0);
        expect(local.captured.single.stops, greaterThan(0));
        expect(current.isActive, isTrue);
        expect(current.stops, 0);
        expect(state()!.cameraOff, isFalse);
      },
    );
  }

  for (final source in [_camera, _mic]) {
    test(
      'an SDK ${source.name} mute updates the UI without enabling stale tracks',
      () async {
        await join();
        await toggle(source);
        final room = rooms.single;
        final local = room.localParticipant;
        final original = local.published[source]!;
        original.track.muted = true;
        await original.track.stop();
        final muted = lk.TrackMutedEvent(
          participant: local,
          publication: original,
        );
        room.events.streamCtrl.add(muted);
        await _settle();
        expect(closed(source), isTrue);
        expect(local.starts, [source]);
        await toggle(source);
        expect(closed(source), isFalse);
        final current = local.published[source]!;
        expect(current, isNot(same(original)));
        room.events.streamCtrl.add(muted);
        room.events.streamCtrl.add(
          lk.TrackMutedEvent(participant: local, publication: current),
        );
        await _settle();
        expect(closed(source), isFalse);
        expect(current.track.isActive, isTrue);
      },
    );
    test(
      'a stray ${source.name} unmute cannot enable an idle session',
      () async {
        await join();
        final room = rooms.single;
        final local = room.localParticipant;
        final stray = local.published[source] = _Publication(source);
        room.events.streamCtrl.add(
          lk.TrackUnmutedEvent(participant: local, publication: stray),
        );
        await _settle();
        expect(closed(source), isTrue);
        expect(stray.track.isActive, isFalse);
        expect(local.published, isEmpty);
        expect(local.starts, isEmpty);
      },
    );
  }

  test('failed shutdown on permission loss leaves the original room', () async {
    await join();
    final room = rooms.single;
    await voice.toggleMute();
    room.localParticipant.refuseStop = true;
    await room.grant(publish: false);
    expect(state(), isNull);
    expect(room.disposals, 1);
    expect(wire.requests.last, 'voice_leave');
  });
  test('a factory change never moves an owned room or its disposal', () async {
    wire.hold = Completer();
    final pending = join();
    await _settle();
    final next = _Room();
    app.updateOverrides([
      connectionProvider.overrideWithValue(wire),
      voiceCameraFactoryProvider.overrideWithValue(open),
      voiceRoomFactoryProvider.overrideWithValue(() => next),
      callTonesProvider.overrideWith((_) => _Tones()),
      groupRoomFactoryProvider.overrideWithValue(createRoom),
    ]);
    wire.hold!.complete();
    await pending;
    final original = rooms.single;
    await voice.toggleMute();
    expect(original.localParticipant.starts, [_mic]);
    expect(next.connections, 0);
    await voice.leave();
    expect(original.disposals, 1);
    expect(next.disposals, 0);
    await join();
    expect(next.connections, 1);
    await voice.leave();
    expect(original.disposals, 1);
    expect(next.disposals, 1);
  });

  test('leaving during room.connect cannot install an orphan room', () async {
    final old = _Room()..connecting = Completer();
    makeRoom = () => old;
    final pending = join();
    await _settle();
    expect(old.connections, 1);
    await voice.leave();
    expect(old.disposals, 1);
    old.connecting!.complete();
    await pending;
    expect(state(), isNull);
    expect(old.disposals, 1);
    expect(old.localParticipant.starts, isEmpty);
  });

  test(
    'an SDK result detached before completion never enables the source',
    () async {
      await join();
      final local = rooms.single.localParticipant;
      local.detach = true;
      await voice.toggleMute();
      expect(local.abandoned!.track.isActive, isFalse);
      expect(state()!.muted, isTrue);
      expect(local.published, isEmpty);
    },
  );

  test('camera selection requires its own grant even when off', () async {
    makeRoom = _CameraRoom.new;
    await join();
    final room = rooms.single as _CameraRoom;
    await room.grant(sources: [pb.TrackSource.MICROPHONE]);
    expect(await voice.switchVideoDevice('other'), isFalse);
    await room.grant(sources: [pb.TrackSource.CAMERA]);
    expect(await voice.switchMicDevice('mic'), isFalse);
    expect(await voice.switchVideoDevice('other'), isTrue);
    expect(room.localParticipant.starts, isEmpty);
    await voice.toggleCamera();
    expect(
      room.localParticipant.held!.track.mediaStreamTrack.deviceId,
      'other',
    );
  });

  test('logout retires a delayed token before room creation', () async {
    wire.hold = Completer();
    final pending = join();
    await _settle();
    expect(wire.requests.last, 'voice_token');
    app.read(sessionProvider.notifier).set(null);
    app
        .read(sessionProvider.notifier)
        .set(Session(userId: 'other', nick: 'Other', token: ''));
    wire.hold!.complete();
    await pending;
    expect(state(), isNull);
    expect(rooms, isEmpty);
    expect(app.read(voiceStateProvider), isEmpty);
  });
  test(
    'unobserved account switch and provider disposal release exactly once',
    () async {
      await join();
      final old = rooms.single;
      await voice.toggleMute();
      app.read(sessionProvider.notifier).set(null);
      await _settle();
      expect(old.disconnects, 1);
      expect(old.disposals, 1);
      expect(state(), isNull);
      app
          .read(sessionProvider.notifier)
          .set(Session(userId: 'me', nick: 'Me', token: ''));
      await join();
      expect(state()!.muted, isTrue);
      app.dispose();
      disposed = true;
      await _settle();
      expect(old.disposals, 1);
      expect(rooms.last.disconnects, 1);
      expect(rooms.last.disposals, 1);
    },
  );
}
