import 'dart:async';

import 'package:livekit_client/livekit_client.dart' hide Session;
import 'package:riverpod/riverpod.dart';

import '../app/providers.dart';
import '../auth/auth_repository.dart';
import '../chat/home_state.dart';
import 'call_api.dart';
import 'call_diagnostics.dart';
import 'call_state.dart' show callNoticeProvider, callStateProvider;
import 'call_tones.dart';
import 'ordinary_room_media.dart';
import 'room_options.dart';
import 'media_session.dart';
import 'sfu_marker.dart';
import 'speaker_focus.dart';

enum GroupPhase { ringing, active }

/// One remote member of the SFU room. [videoTrack] is null until a
/// subscribed, unmuted video track exists — the UI shows an avatar then.
/// [speaking]/[audioLevel] feed the stabilized pill preview (§38).
class GroupPeer {
  GroupPeer({
    required this.identity,
    required this.name,
    required this.videoTrack,
    required this.audioMuted,
    this.speaking = false,
    this.audioLevel = 0.0,
  });
  final String identity;
  final String name;
  final VideoTrack? videoTrack;
  final bool audioMuted;
  final bool speaking;
  final double audioLevel;
}

/// A group call lives in a LiveKit room; our server only mints tokens
/// and fans out the invite. 1-1 calls stay on direct P2P (CallState).
class GroupCall {
  GroupCall({
    required this.dmId,
    required this.title,
    required this.room,
    required this.video,
    required this.outgoing,
    required this.phase,
    this.callId,
    this.peers = const [],
    this.muted = false,
    this.cameraOff = false,
    this.minimized = false,
    this.displayedSpeakerId,
  });

  final String dmId;
  final String title;
  final String room;
  final bool video;
  final bool outgoing;
  final GroupPhase phase;

  /// Signaling call id for hangup/decline correlation. Null until the
  /// outgoing offer returns, or until an incoming invite arrives.
  final String? callId;
  final List<GroupPeer> peers;
  final bool muted;
  final bool cameraOff;

  /// Presentation only: mini pill vs centered window, same as 1-1 (§46–§48).
  final bool minimized;

  /// Stabilized pill preview (§38): remote identity, or null for the
  /// first-remote fallback. Never self.
  final String? displayedSpeakerId;

  GroupCall copyWith({
    GroupPhase? phase,
    String? callId,
    List<GroupPeer>? peers,
    bool? muted,
    bool? cameraOff,
    bool? minimized,
    String? Function()? displayedSpeakerId,
  }) => GroupCall(
    dmId: dmId,
    title: title,
    room: room,
    video: video,
    outgoing: outgoing,
    phase: phase ?? this.phase,
    callId: callId ?? this.callId,
    peers: peers ?? this.peers,
    muted: muted ?? this.muted,
    cameraOff: cameraOff ?? this.cameraOff,
    minimized: minimized ?? this.minimized,
    displayedSpeakerId: displayedSpeakerId != null
        ? displayedSpeakerId()
        : this.displayedSpeakerId,
  );
}

final groupCallApiProvider = Provider<CallApi>((ref) {
  final s = ref.watch(sessionProvider);
  if (s == null) throw StateError('no session');
  return CallApi(ref.watch(connectionProvider), s);
});

// Ordinary group calls retain their own factory and signalling owner.
final groupRoomFactoryProvider = Provider<Room Function()>((ref) => newRoom);

class GroupCallState extends Notifier<GroupCall?> {
  Room? _room;
  Session? _owner;
  OrdinaryRoomMedia? _media;
  EventsListener<RoomEvent>? _roomEvents;
  StreamSubscription<Map<String, dynamic>>? _pushSub;
  int _revision = 0;
  bool _connecting = false;
  Future<void>? _closing;
  // A recipient can end the call after server fan-out but before the
  // caller's offer reply. Track only the IDs seen during that request.
  Set<String>? _endedDuringOffer;

  bool _owns(Room room) =>
      ref.mounted &&
      identical(_room, room) &&
      identical(_owner, ref.read(sessionProvider));

  bool _current(int revision, Session owner) =>
      ref.mounted &&
      revision == _revision &&
      identical(owner, ref.read(sessionProvider));

  Future<bool> switchVideoDevice(String deviceId) async {
    if (state?.phase != GroupPhase.active) return false;
    return await _media?.switchVideoDevice(deviceId) ?? false;
  }

  Future<bool> switchMicDevice(String deviceId) async {
    if (state?.phase != GroupPhase.active) return false;
    return await _media?.switchMicDevice(deviceId) ?? false;
  }

  /// Level sampler for the stabilized pill preview (§38): 8 Hz, guarded
  /// publishes only. Reset per session so a new room starts unbiased.
  Timer? _levelTimer;
  final SpeakerStabilizer _speakerFocus = SpeakerStabilizer();

  @override
  GroupCall? build() {
    final account = ref.container.listen(sessionProvider, (_, _) {
      unawaited(_leaveRoom());
      state = null;
    });
    ref.onDispose(account.close);
    ref.onDispose(() {
      unawaited(_leaveRoom());
      unawaited(_pushSub?.cancel());
    });
    return null;
  }

  void ensureListening() {
    _pushSub ??= ref.read(connectionProvider).pushes.listen(_onPush);
  }

  VideoTrack? get localVideoTrack => _media?.localVideoTrack;

  // Group calls are explicitly started or accepted with audio. Joining a
  // voice channel remains listen-only. A later grant never restarts either.
  Future<void> _startMedia(Room room, bool video) async {
    final media = _media;
    if (media == null || !_owns(room)) return;
    if (media.canPublishMicrophone && state?.muted != true) {
      await media.toggleMute();
      if (!_owns(room)) return;
      if (media.muted && media.canPublishMicrophone && state?.muted != true) {
        throw GrchatException('MIC_UNAVAILABLE');
      }
    }
    if (video && _owns(room) && state?.cameraOff != true) {
      await media.toggleCamera();
    }
  }

  /// Outgoing group call: join the SFU room first, then ring the members
  /// through the stock invite fan-out.
  Future<void> join({
    required String dmId,
    required String title,
    required bool video,
  }) async {
    if (state != null || _connecting) return;
    if (ref.read(callStateProvider) != null) {
      ref.read(callNoticeProvider.notifier).show('Занято');
      return;
    }
    final owner = ref.read(sessionProvider);
    if (owner == null) throw GrchatException('NOT_AUTHENTICATED');
    final api = ref.read(groupCallApiProvider);
    final createRoom = ref.read(groupRoomFactoryProvider);
    final openCamera = ref.read(ordinaryCameraFactoryProvider);
    final revision = ++_revision;
    _connecting = true;
    bool current() => _current(revision, owner);
    try {
      final closing = _closing;
      if (closing != null) await closing;
      if (!current()) return;
      final creds = await api.livekitToken(dmId);
      if (!current()) return;
      final room = createRoom();
      _attach(room, owner, openCamera);
      await room.connect(creds.url, creds.token);
      if (!current() || !_owns(room)) return;
      await _startMedia(room, video);
      if (!current() || !_owns(room)) return;
      state = GroupCall(
        dmId: dmId,
        title: title,
        room: creds.room,
        video: video,
        outgoing: true,
        phase: GroupPhase.active,
        muted: _media!.muted,
        cameraOff: _media!.cameraOff,
      );
      _startLevels();
      _syncPeers();
      final ended = _endedDuringOffer = <String>{};
      try {
        ensureListening();
        final callId = await api.offer(
          dmId: dmId,
          sdp: buildSfuMarker(creds.room, video),
        );
        if (!current()) {
          // A local hangup can beat the offer's assigned signalling ID.
          if (ref.mounted &&
              identical(owner, ref.read(sessionProvider)) &&
              state?.callId != callId) {
            await api.hangup(callId);
          }
          return;
        }
        final active = state;
        if (active == null) return;
        if (ended.contains(callId)) {
          await _serverEnded(active);
          return;
        }
        state = active.copyWith(callId: callId);
      } catch (error) {
        if (!current()) return;
        // A failed invite still allows a late participant to join this room.
        dlog('group invite failed: ${error.runtimeType}');
        ref.read(callNoticeProvider.notifier).show(friendlyGroupError(error));
      } finally {
        if (identical(_endedDuringOffer, ended)) _endedDuringOffer = null;
      }
    } catch (_) {
      if (!current()) return;
      await _leaveRoom();
      rethrow;
    } finally {
      if (current()) _connecting = false;
    }
  }

  /// Incoming SFU invite from the signaling fan-out.
  void incoming({
    required String callId,
    required String dmId,
    required String room,
    required bool video,
    required String fromNick,
  }) {
    // One pending at a time (§15, §16): switching or ringing elsewhere
    // means BUSY. A live session of any kind gets call waiting instead:
    // group ringing holds no media, accept is a coordinator switch.
    final coord = ref.read(mediaCoordinatorProvider.notifier);
    if (coord.switching || coord.hasPendingIncoming()) {
      try {
        ref
            .read(groupCallApiProvider)
            .answer(callId: callId, accept: false)
            .catchError((_) {});
      } catch (_) {}
      return;
    }
    if (state != null || _connecting) {
      // Busy in another group call: decline quietly.
      try {
        ref
            .read(groupCallApiProvider)
            .answer(callId: callId, accept: false)
            .catchError((_) {});
      } catch (_) {}
      return;
    }
    dlog('group incoming');
    state = GroupCall(
      dmId: dmId,
      title: _dmTitle(dmId),
      room: room,
      video: video,
      outgoing: false,
      phase: GroupPhase.ringing,
      callId: callId,
    );
  }

  String _dmTitle(String dmId) {
    try {
      final data = ref.read(homeStateProvider);
      final myId = ref.read(sessionProvider)?.userId ?? '';
      final match = data.dms.where((d) => d.id == dmId);
      if (match.isNotEmpty) return match.first.title(myId);
    } catch (_) {}
    return 'Группа';
  }

  Future<void> acceptIncoming() async {
    final cur = state;
    if (cur == null ||
        cur.outgoing ||
        cur.phase != GroupPhase.ringing ||
        _connecting) {
      return;
    }
    final owner = ref.read(sessionProvider);
    if (owner == null) return;
    final api = ref.read(groupCallApiProvider);
    final createRoom = ref.read(groupRoomFactoryProvider);
    final openCamera = ref.read(ordinaryCameraFactoryProvider);
    final revision = ++_revision;
    _connecting = true;
    bool current() => _current(revision, owner);
    try {
      final closing = _closing;
      if (closing != null) await closing;
      if (!current()) return;
      final creds = await api.livekitToken(cur.dmId);
      if (!current()) return;
      final room = createRoom();
      _attach(room, owner, openCamera);
      await room.connect(creds.url, creds.token);
      if (!current() || !_owns(room)) return;
      await _startMedia(room, cur.video);
      if (!current() || !_owns(room)) return;
      state = state?.copyWith(
        phase: GroupPhase.active,
        muted: _media!.muted,
        cameraOff: _media!.cameraOff,
      );
      _startLevels();
      _syncPeers();
      await api.answer(
        callId: cur.callId!,
        accept: true,
        sdp: buildSfuMarker(cur.room, cur.video),
      );
    } catch (_) {
      if (!current()) return;
      await decline();
      rethrow;
    } finally {
      if (current()) _connecting = false;
    }
  }

  Future<void> decline() => _end(decline: true);
  Future<void> hangup() => _end(decline: false);

  Future<void> _end({required bool decline}) async {
    final callId = state?.callId;
    final owner = ref.read(sessionProvider);
    final closing = _leaveRoom();
    state = null;
    // Local capture shutdown must not wait on a signalling round trip.
    if (callId != null &&
        ref.mounted &&
        identical(owner, ref.read(sessionProvider))) {
      try {
        final api = ref.read(groupCallApiProvider);
        if (decline) {
          await api.answer(callId: callId, accept: false);
        } else {
          await api.hangup(callId);
        }
      } catch (_) {}
    }
    await closing;
  }

  /// User-facing end blip: a live room audibly ended. Read-only wrt state;
  /// safe to call from the UI hangup button. The coordinator NEVER calls
  /// this — session switches stay silent by construction. A dismissed bare
  /// ring stays silent; there is no dial ringback for group by design (an
  /// outgoing dial lands in the room immediately, no callee-answer moment).
  void toneForLocalEnd() {
    final cur = state;
    if (cur != null && cur.phase == GroupPhase.active) {
      ref.read(callTonesProvider).endBlip();
    }
  }

  /// Coordinator primitive: end everything this engine holds. A bare ring
  /// is declined, a live session hung up; the accepted pending
  /// ([exceptPendingId]) is left alone. Idempotent (§38).
  Future<void> endAll({String? exceptPendingId}) async {
    final cur = state;
    if (cur == null) {
      if (_connecting) await _leaveRoom();
      await _closing;
      return;
    }
    if (!cur.outgoing &&
        cur.phase == GroupPhase.ringing &&
        cur.callId == exceptPendingId) {
      return;
    }
    if (!cur.outgoing && cur.phase == GroupPhase.ringing) {
      await decline();
    } else {
      await hangup();
    }
  }

  Future<void> toggleMute() async {
    final live = state;
    if (live == null) return;
    if (live.phase == GroupPhase.ringing) {
      // Pre-answer toggles express intent only. Never open a ringing device.
      state = live.copyWith(muted: !live.muted);
      if (!live.muted) await _media?.mute();
      return;
    }
    await _media?.toggleMute();
  }

  Future<void> toggleCamera() async {
    final live = state;
    if (live == null || !live.video) return;
    if (live.phase == GroupPhase.ringing) {
      state = live.copyWith(cameraOff: !live.cameraOff);
      if (!live.cameraOff) await _media?.disableCamera();
      return;
    }
    await _media?.toggleCamera();
  }

  void setMinimized(bool minimized) {
    final cur = state;
    if (cur == null || cur.minimized == minimized) return;
    state = cur.copyWith(minimized: minimized);
  }

  /// Patch the live state, never a snapshot captured before an await:
  /// room events (_syncPeers) and UI toggles interleave, and writing back a
  /// stale object wipes whatever the other side changed (same clobber class
  /// as the 1-1 remoteVideo bug). The dmId+room check keeps a patch from
  /// leaking onto a different call that started meanwhile.
  void _patchIfSame(GroupCall cur, GroupCall Function(GroupCall live) patch) {
    final live = state;
    if (live == null) return;
    if (live.dmId != cur.dmId || live.room != cur.room) return;
    state = patch(live);
  }

  void _attach(Room room, Session owner, OpenRoomCamera openCamera) {
    _room = room;
    _owner = owner;
    final events = _roomEvents = room.createListener();
    _media = OrdinaryRoomMedia(
      room,
      events,
      openCamera: openCamera,
      current: () => _owns(room),
      micLocked: () => false,
      changed: () {
        final media = _media;
        final live = state;
        if (live == null || media == null || live.phase != GroupPhase.active) {
          return;
        }
        _patchIfSame(
          live,
          (cur) => cur.copyWith(muted: media.muted, cameraOff: media.cameraOff),
        );
      },
      stopFailed: () async {
        if (!_owns(room)) return;
        ref
            .read(callNoticeProvider.notifier)
            .show('Не удалось остановить устройство. Звонок завершён.');
        await hangup();
      },
      cameraUnavailable: () => ref
          .read(callNoticeProvider.notifier)
          .show('Не удалось включить камеру. Проверьте выбранное устройство.'),
    );
    events
      ..on<ParticipantConnectedEvent>((_) => _syncPeers())
      ..on<ParticipantDisconnectedEvent>((_) => _syncPeers())
      ..on<TrackSubscribedEvent>((_) => _syncPeers())
      ..on<TrackUnsubscribedEvent>((_) => _syncPeers())
      ..on<TrackMutedEvent>((_) => _syncPeers())
      ..on<TrackUnmutedEvent>((_) => _syncPeers())
      ..on<RoomDisconnectedEvent>((_) {
        if (_owns(room)) _onRoomLost();
      });
  }

  void _syncPeers() {
    final cur = state;
    final room = _room;
    if (cur == null || room == null) return;
    final peers = <GroupPeer>[];
    final levels = <String, double>{};
    final speaking = <String>{};
    for (final p in room.remoteParticipants.values) {
      VideoTrack? video;
      var audioMuted = true;
      for (final pub in p.audioTrackPublications) {
        if (pub.subscribed && !pub.muted) audioMuted = false;
      }
      for (final pub in p.videoTrackPublications) {
        if (pub.kind == TrackType.VIDEO &&
            !pub.isScreenShare &&
            pub.subscribed &&
            !pub.muted) {
          final t = pub.track;
          if (t is VideoTrack) video = t;
        }
      }
      levels[p.identity] = p.audioLevel;
      if (p.isSpeaking && !audioMuted) speaking.add(p.identity);
      // Quantized like voice: raw SFU floats jitter every frame, and the
      // 8 Hz guard below must only fire on visible change.
      final level = (p.audioLevel.clamp(0.0, 1.0) * 10).roundToDouble() / 10;
      levels[p.identity] = level;
      peers.add(
        GroupPeer(
          identity: p.identity,
          name: p.name.isNotEmpty ? p.name : p.identity,
          videoTrack: video,
          audioMuted: audioMuted,
          speaking: p.isSpeaking && !audioMuted,
          audioLevel: level,
        ),
      );
    }
    // Stabilized pill preview (§38): remotes only, silence holds last.
    final displayed = _speakerFocus.update(
      levels: levels,
      speaking: speaking,
      knownIds: levels.keys.toSet(),
      now: DateTime.now(),
    );
    if (_samePeers(cur.peers, peers) && cur.displayedSpeakerId == displayed) {
      return;
    }
    dlog('group peers=${peers.length} focus=${displayed ?? '-'}');
    _patchIfSame(
      cur,
      (live) =>
          live.copyWith(peers: peers, displayedSpeakerId: () => displayed),
    );
  }

  /// Guard the 8 Hz sampler: publish only on visible change (§52).
  bool _samePeers(List<GroupPeer> a, List<GroupPeer> b) {
    if (a.length != b.length) return false;
    for (var i = 0; i < a.length; i++) {
      final x = a[i];
      final y = b[i];
      if (x.identity != y.identity ||
          x.name != y.name ||
          x.audioMuted != y.audioMuted ||
          x.speaking != y.speaking ||
          x.audioLevel != y.audioLevel ||
          !identical(x.videoTrack, y.videoTrack)) {
        return false;
      }
    }
    return true;
  }

  void _startLevels() {
    _speakerFocus.reset();
    _levelTimer?.cancel();
    _levelTimer = Timer.periodic(const Duration(milliseconds: 120), (_) {
      if (state == null || _room == null) return;
      _syncPeers();
    });
  }

  void _onRoomLost() {
    dlog('group room lost');
    // Never vanish silently: the window is gone, so the toast is the only
    // trace of why. The user redials by hand from the DM.
    ref
        .read(callNoticeProvider.notifier)
        .show('Соединение с комнатой потеряно');
    if (state?.phase == GroupPhase.active) {
      ref.read(callTonesProvider).endBlip();
    }
    _leaveRoom();
    state = null;
  }

  Future<void> _leaveRoom() {
    _endedDuringOffer = null;
    _revision++;
    _connecting = false;
    if (_closing case final pending?) return pending;
    final leaving = _releaseRoom();
    return _closing = leaving.whenComplete(() => _closing = null);
  }

  Future<void> _releaseRoom() async {
    final room = _room;
    final events = _roomEvents;
    final media = _media;
    _room = null;
    _owner = null;
    _roomEvents = null;
    _media = null;
    _levelTimer?.cancel();
    _levelTimer = null;
    _speakerFocus.reset();
    try {
      await media?.close();
    } catch (_) {}
    try {
      await events?.dispose();
    } catch (_) {}
    try {
      await room?.disconnect();
    } catch (_) {}
    try {
      await room?.dispose();
    } catch (_) {}
  }

  Future<void> _serverEnded(GroupCall call) {
    dlog('group ended by signaling');
    final closing = _leaveRoom();
    state = null;
    // A torn-down live room is audible. A dismissed bare ring is silent.
    if (call.phase == GroupPhase.active) {
      ref.read(callTonesProvider).endBlip();
    }
    return closing;
  }

  void _onPush(Map<String, dynamic> ev) {
    if (ev['type'] != 'call_ended') return;
    final cur = state;
    final id = ev['call_id'];
    if (cur == null || id is! String || id.isEmpty) return;
    if (cur.callId == null) {
      if (cur.outgoing) _endedDuringOffer?.add(id);
      return;
    }
    if (cur.callId == id) unawaited(_serverEnded(cur));
  }
}

final groupCallProvider = NotifierProvider<GroupCallState, GroupCall?>(
  GroupCallState.new,
);

/// Raw server codes must never reach the UI.
String friendlyGroupError(Object e) {
  if (e is GrchatException) {
    return switch (e.code) {
      'NOT_MEMBER' => 'Нет доступа к звонку',
      'NOT_FOUND' => 'Чат не найден',
      'BAD_NICK' => 'Проверьте ник',
      'ALREADY_IN_CALL' => 'Вы уже сейчас в звонке',
      'MIC_UNAVAILABLE' => 'Не удалось включить микрофон',
      _ => 'Не вышло позвонить',
    };
  }
  return 'Не вышло позвонить';
}
