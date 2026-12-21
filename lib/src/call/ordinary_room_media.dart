import 'dart:async';

import 'package:livekit_client/livekit_client.dart';
import 'package:riverpod/riverpod.dart';

import 'call_diagnostics.dart';

// The ordinary SDK factory opens an unpublished track. No selected camera is
// attached to a sender before the plugin confirms the actual device.
typedef OpenRoomCamera = Future<LocalVideoTrack> Function(CameraCaptureOptions);
final ordinaryCameraFactoryProvider = Provider<OpenRoomCamera>(
  (ref) => LocalVideoTrack.createCameraTrack,
);

class _StagedCamera {
  _StagedCamera(this.track);
  final LocalVideoTrack track;
  Future<void>? _closing;

  // A concurrent leave or permission change can stop capture while the SDK
  // is still waiting for a publication acknowledgement.
  Future<void> stop() => _closing ??= _stop();
  Future<void> _stop() async {
    try {
      final media = track.mediaStreamTrack;
      if (media.enabled) media.enabled = false;
    } finally {
      // A newly created LocalTrack can capture before isActive becomes true.
      await track.stop();
    }
  }
}

// A grant can disappear and come back while the device is starting. A later
// grant never validates an earlier click. Camera and microphone are independent.
class _RoomSource {
  _RoomSource(this.kind);
  final TrackSource kind;
  int revision = 0;
  Completer<void>? _opening;
  bool get starting => _opening != null;
  Future<void>? get opened => _opening?.future;

  void beginStart() {
    assert(!starting);
    _opening = Completer<void>();
  }

  void endStart() {
    final pending = _opening!;
    _opening = null;
    pending.complete();
  }

  Future<void>? stopping;
  CameraCaptureOptions? cameraOptions;
  OpenRoomCamera openCamera = LocalVideoTrack.createCameraTrack;
  _StagedCamera? pendingCamera;

  bool get mic => kind == TrackSource.microphone;
  bool off = true;

  bool allowed(ParticipantPermissions permissions) {
    final sources = permissions.canPublishSources;
    // The SDK exposes protobuf source values here, not its Dart TrackSource.
    return permissions.canPublish &&
        (sources.isEmpty ||
            sources.any(
              (source) => source.name == (mic ? 'MICROPHONE' : 'CAMERA'),
            ));
  }

  Future<LocalTrackPublication?> set(LocalParticipant participant, bool on) =>
      mic
      ? participant.setMicrophoneEnabled(on)
      : participant.setCameraEnabled(on, cameraCaptureOptions: cameraOptions);
}

/// Owns the two local publications of a single ordinary SFU room. The
/// signalling owner decides when to request a source. No grant enables it.
class OrdinaryRoomMedia {
  OrdinaryRoomMedia(
    Room room,
    EventsListener<RoomEvent> events, {
    required OpenRoomCamera openCamera,
    required this.current,
    required this.changed,
    required this.micLocked,
    required this.stopFailed,
    required this.cameraUnavailable,
  }) : _room = room {
    _camera.openCamera = openCamera;
    events
      ..on<ParticipantPermissionsUpdatedEvent>((event) {
        final local = event.participant;
        if (local is LocalParticipant) {
          _permissions(room, local, event.permissions);
        }
      })
      ..on<RoomReconnectedEvent>((_) {
        final local = room.localParticipant;
        if (local != null) _permissions(room, local, local.permissions);
      })
      ..on<LocalTrackUnpublishedEvent>((event) {
        if (!_owns(room) ||
            !identical(room.localParticipant, event.participant)) {
          return;
        }
        for (final source in [_mic, _camera]) {
          if (event.publication.source == source.kind &&
              event.participant.getTrackPublicationBySource(source.kind) ==
                  null) {
            source.revision++;
            _mark(source, off: true);
          }
        }
      })
      ..on<TrackMutedEvent>(
        (e) => _trackMute(room, e.participant, e.publication, muted: true),
      )
      ..on<TrackUnmutedEvent>(
        (e) => _trackMute(room, e.participant, e.publication, muted: false),
      );
  }

  Room? _room;
  final bool Function() current;
  final bool Function() micLocked;
  final void Function() changed;
  final void Function() cameraUnavailable;
  final Future<void> Function() stopFailed;
  final _mic = _RoomSource(TrackSource.microphone);
  final _camera = _RoomSource(TrackSource.camera);

  bool _owns(Room room) => identical(room, _room) && current();

  bool get muted => _mic.off;
  bool get cameraOff => _camera.off;
  bool get canPublishMicrophone {
    final local = _room?.localParticipant;
    return local != null && _mic.allowed(local.permissions);
  }

  Future<void> mute() => _cancel(_mic);
  Future<void> disableCamera() => _cancel(_camera);
  Future<void> toggleMute() => _toggle(_mic);
  Future<void> toggleCamera() => _toggle(_camera);

  VideoTrack? get localVideoTrack {
    if (cameraOff || !current()) return null;
    final pub = _room?.localParticipant?.getTrackPublicationBySource(
      TrackSource.camera,
    );
    final track = pub?.track;
    return track is LocalVideoTrack && !track.muted ? track : null;
  }

  void _mark(_RoomSource source, {required bool off}) {
    if (source.off == off || _room == null || !current()) return;
    source.off = off;
    changed();
  }

  // A stopped, muted LiveKit camera publication survives mute. The SDK's
  // setVideoInputDevice would restart it even if the user wanted it off.
  Future<bool> switchVideoDevice(String deviceId) async {
    final room = _room;
    final local = room?.localParticipant;
    final wasOff = cameraOff;
    final source = _camera;
    if (room == null ||
        local == null ||
        deviceId.isEmpty ||
        source.starting ||
        source.stopping != null) {
      return false;
    }
    final revision = source.revision;
    bool owns() => _owns(room) && identical(local, room.localParticipant);
    bool valid() =>
        owns() &&
        source.revision == revision &&
        source.allowed(local.permissions);
    if (!valid()) return false;
    final publication = local.getTrackPublicationBySource(source.kind);
    final track = publication?.track;
    source.beginStart();
    try {
      if (wasOff) {
        if (publication != null && !await _retireCamera(local, publication)) {
          return false;
        }
        if (!valid()) return false;
        source.cameraOptions = room.roomOptions.defaultCameraCaptureOptions
            .copyWith(deviceId: deviceId);
        return true;
      }
      if (track is! LocalVideoTrack || track.muted || !track.isActive) {
        return false;
      }
      final options = track.currentOptions;
      if (options is! CameraCaptureOptions) return false;
      final id = track.mediaStreamTrack.getSettings()['deviceId'];
      final next = options.copyWith(deviceId: deviceId);
      if (track.mediaStreamTrack.enabled && _cameraBound(track, deviceId)) {
        source.cameraOptions = next;
        return true;
      }
      // Only a positively identified old device is a valid rollback target.
      final previous = id is String && id.isNotEmpty
          ? options.copyWith(deviceId: id)
          : null;
      if (!await _retireCamera(local, publication!)) {
        throw StateError('Camera publication retained');
      }
      if (owns()) _mark(source, off: true);
      for (final attempt in [next, ?previous]) {
        if (!valid()) return false;
        if (await _publishSelected(local, source, attempt, valid)) {
          if (!valid()) return false;
          _mark(source, off: false);
          // A valid rollback leaves the old preference in place.
          return identical(attempt, next);
        }
      }
    } catch (error) {
      dlog('SFU camera selection failed: ${error.runtimeType}');
      if (owns() && !wasOff) await _disable(source);
    } finally {
      source.endStart();
    }
    return false;
  }

  static bool _cameraBound(LocalVideoTrack track, String deviceId) {
    final media = track.mediaStreamTrack;
    return track.isActive &&
        !track.muted &&
        media.id?.isNotEmpty == true &&
        track.sender?.track?.id == media.id &&
        media.getSettings()['deviceId'] == deviceId;
  }

  // LocalTrack.restartTrack attaches the replacement before returning,
  // including when the platform silently chose its default camera.
  Future<bool> _publishSelected(
    LocalParticipant local,
    _RoomSource source,
    CameraCaptureOptions options,
    bool Function() valid,
  ) async {
    final expected = options.deviceId;
    if (expected == null || expected.isEmpty || !valid()) return false;
    final held = local.getTrackPublicationBySource(TrackSource.camera);
    if (held != null && !await _retireCamera(local, held)) return false;
    if (!valid()) return false;
    _StagedCamera? pending;
    var adopted = false;
    try {
      final track = await source.openCamera(options);
      pending = source.pendingCamera = _StagedCamera(track);
      final media = track.mediaStreamTrack;
      media.enabled = false;
      if (!valid() ||
          media.enabled ||
          media.getSettings()['deviceId'] != expected ||
          local.getTrackPublicationBySource(TrackSource.camera) != null) {
        return false;
      }
      final published = await local.publishVideoTrack(track);
      if (!valid() ||
          media.enabled ||
          !identical(published.track, track) ||
          !identical(
            local.getTrackPublicationBySource(TrackSource.camera),
            published,
          ) ||
          !_cameraBound(track, expected)) {
        return false;
      }
      media.enabled = true;
      if (!media.enabled) return false;
      source.cameraOptions = options;
      adopted = true;
      return true;
    } catch (error) {
      dlog('SFU camera open failed: ${error.runtimeType}');
      return false;
    } finally {
      try {
        if (!adopted && pending != null) {
          try {
            await pending.stop();
          } catch (_) {
            // Dispose the unadopted SDK resource even after a stop failure.
            await pending.track.dispose();
            rethrow;
          }
          final publication = local.getTrackPublicationBySource(
            TrackSource.camera,
          );
          if (publication != null &&
              identical(publication.track, pending.track)) {
            if (!await _retireCamera(local, publication)) {
              throw StateError('Camera cleanup incomplete');
            }
          } else {
            await pending.track.dispose();
          }
        }
      } finally {
        if (identical(source.pendingCamera, pending)) {
          source.pendingCamera = null;
        }
      }
    }
  }

  static Future<bool> _retireCamera(
    LocalParticipant local,
    LocalTrackPublication publication,
  ) async {
    final track = publication.track;
    if (track?.isActive == true) await track!.stop();
    if (track?.isActive == true) return false;
    if (identical(
      local.getTrackPublicationBySource(TrackSource.camera),
      publication,
    )) {
      // A replacement is part of the current selection. Suppress its local
      // cancellation event. SFU-initiated unpublishes remain observable.
      await local.removePublishedTrack(publication.sid, notify: false);
    }
    return local.getTrackPublicationBySource(TrackSource.camera) == null;
  }

  Future<bool> switchMicDevice(String deviceId) async {
    final room = _room;
    final local = room?.localParticipant;
    final source = _mic;
    if (room == null ||
        local == null ||
        micLocked() ||
        !_owns(room) ||
        !source.allowed(local.permissions) ||
        deviceId.isEmpty ||
        source.starting ||
        source.stopping != null) {
      return false;
    }
    final revision = source.revision;
    source.beginStart();
    try {
      await room.setAudioInputDevice(
        MediaDevice(deviceId, deviceId, 'audioinput', null),
      );
      return _owns(room) &&
          revision == source.revision &&
          identical(local, room.localParticipant) &&
          source.allowed(local.permissions) &&
          !micLocked();
    } catch (error) {
      dlog('SFU mic device switch failed: ${error.runtimeType}');
      return false;
    } finally {
      source.endStart();
    }
  }

  // The intent is cancelled immediately. A caller requesting an explicit
  // stop must also wait for a late SDK publish and its compensating stop.
  Future<void> _cancel(_RoomSource source) async {
    final pending = source.opened;
    await _disable(source);
    if (pending != null) await pending;
  }

  Future<void> _disable(_RoomSource source) {
    source.revision++;
    return source.stopping ??= _stop(source)
        .whenComplete(() => source.stopping = null);
  }

  Future<void> _stop(_RoomSource source) async {
    final room = _room;
    final local = room?.localParticipant;
    if (room == null || local == null) {
      _mark(source, off: true);
      return;
    }
    try {
      final pending = source.pendingCamera;
      if (pending != null) {
        await pending.stop();
        if (_owns(room)) _mark(source, off: true);
        return;
      }
      final result = await source.set(local, false);
      final track = result?.track;
      if (track != null && track.isActive) {
        // Video mute must release capture even if the SDK kept the track.
        if (!source.mic) await track.stop();
        if (track.isActive && (!source.mic || !track.muted)) {
          throw StateError('Publication still active');
        }
      }
    } catch (error) {
      dlog('SFU publication stop failed: ${error.runtimeType}');
      if (_owns(room)) {
        // A failed stop detaches the room synchronously. Its teardown waits
        // for openers, which may themselves be waiting on this stop.
        final leaving = stopFailed();
        if (source.starting) {
          unawaited(leaving);
        } else {
          await leaving;
        }
      }
      return;
    }
    if (_owns(room)) _mark(source, off: true);
  }

  Future<void> _toggle(_RoomSource source) async {
    if (source.mic && muted && micLocked()) return;
    final room = _room;
    final local = room?.localParticipant;
    if (room == null || local == null || !_owns(room)) return;
    if (source.starting || !source.off) return _cancel(source);
    if (source.stopping != null || !source.allowed(local.permissions)) return;
    final revision = source.revision;
    source.beginStart();
    try {
      final selected = source.cameraOptions;
      if (selected != null) {
        bool valid() =>
            _owns(room) &&
            identical(local, room.localParticipant) &&
            source.revision == revision &&
            source.allowed(local.permissions);
        final installed = await _publishSelected(
          local,
          source,
          selected,
          valid,
        );
        if (!valid()) return;
        if (installed) {
          _mark(source, off: false);
        } else {
          cameraUnavailable();
        }
        return;
      }
      final result = await source.set(local, true);
      // A cancellation can have reached the SDK before this late publication
      // existed. Wait for that stop, then apply the newer intent once more.
      final stopping = source.stopping;
      if (stopping != null) await stopping;
      if (!_owns(room) || !identical(local, room.localParticipant)) {
        // A slow device can finish after teardown. Only stop its own track.
        await result?.track?.stop();
        return;
      }
      // Publication.muted is asynchronous. The local track already reflects
      // the SDK operation which just completed.
      final track = result?.track;
      if (result != null &&
          !identical(local.getTrackPublicationBySource(source.kind), result)) {
        // A detached result must never mark a newer publication as live.
        if (track?.isActive == true) await track!.stop();
        return;
      }
      if (revision != source.revision ||
          !source.allowed(local.permissions) ||
          (source.mic && micLocked()) ||
          track == null ||
          track.muted ||
          !track.isActive) {
        await _disable(source);
        return;
      }
      _mark(source, off: false);
    } catch (error) {
      dlog('SFU publication failed: ${error.runtimeType}');
      if (_owns(room) && identical(local, room.localParticipant)) {
        await _disable(source);
        if (!source.mic && _owns(room)) cameraUnavailable();
      }
    } finally {
      source.endStart();
    }
  }

  void _trackMute(
    Room room,
    Participant participant,
    TrackPublication publication, {
    required bool muted,
  }) {
    if (!_owns(room)) return;
    final local = room.localParticipant;
    if (local != null && identical(participant, local)) {
      for (final source in [_mic, _camera]) {
        if (source.kind != publication.source ||
            !identical(
              local.getTrackPublicationBySource(source.kind),
              publication,
            )) {
          continue;
        }
        // SDK events can lag behind a manual action. Only accept the current
        // track's state. No unsolicited event is authority to publish.
        final track = publication.track;
        if (track == null || track.muted != muted || source.stopping != null) {
          break;
        }
        if (muted && source.pendingCamera != null) {
          unawaited(_disable(source));
        } else if (muted && !source.off) {
          source.revision++;
          _mark(source, off: true);
          if (!source.mic && track.isActive) unawaited(_disable(source));
        } else if (!muted &&
            !source.starting &&
            (source.off ||
                !source.allowed(local.permissions) ||
                (source.mic && micLocked()))) {
          unawaited(_disable(source));
        }
      }
    }
  }

  void _permissions(
    Room room,
    LocalParticipant local,
    ParticipantPermissions grant,
  ) {
    if (!_owns(room) || !identical(room.localParticipant, local)) return;
    for (final source in [_mic, _camera]) {
      if (!source.allowed(grant) && (source.starting || !source.off)) {
        unawaited(_disable(source));
      }
    }
  }

  Future<void> close() async {
    final local = _room?.localParticipant;
    _room = null;
    final pending = _camera.pendingCamera;
    // Room.disconnect can wait for signalling. Stop capture first. The SDK
    // remains responsible for removing and disposing its own publications.
    Future<void> stopPublished(TrackSource kind) async {
      final track = local?.getTrackPublicationBySource(kind)?.track;
      if (track != null &&
          !identical(pending?.track, track) &&
          track.isActive) {
        await track.stop();
      }
    }

    Future<void> drain(_RoomSource source) async {
      final opening = source.opened;
      try {
        if (!source.mic && pending != null) await pending.stop();
        await stopPublished(source.kind);
      } finally {
        if (opening != null) {
          // A device can be registered even when the SDK then throws.
          // Recheck the detached participant before allowing a new room.
          await opening;
          await stopPublished(source.kind);
        }
      }
    }

    await Future.wait([drain(_mic), drain(_camera)]);
  }
}
