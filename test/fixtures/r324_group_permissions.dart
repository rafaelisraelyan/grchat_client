part of '../r324_voice_permissions_test.dart';

void _groupCases(
  ProviderContainer Function() container,
  _Wire Function() connection,
  List<_Room> Function() created,
  void Function(_Room Function()) factory,
) {
  group('ordinary group SFU', () {
    late GroupCallState groupCall;
    late _Wire wire;
    late List<_Room> rooms;
    GroupCall? state() => container().read(groupCallProvider);
    Future<void> start({bool video = true}) =>
        groupCall.join(dmId: 'group', title: 'Group', video: video);

    setUp(() {
      factory(_CameraRoom.new);
      groupCall = container().read(groupCallProvider.notifier);
      wire = connection();
      rooms = created();
      addTearDown(() async {
        if (wire.ending case final wait?) {
          if (!wait.isCompleted) wait.complete();
        }
        await groupCall.endAll();
      });
    });

    test(
      'outgoing video keeps the invite and explicit initial devices',
      () async {
        final regular = ProviderContainer();
        addTearDown(regular.dispose);
        expect(regular.read(groupRoomFactoryProvider), same(newRoom));
        await start();
        expect(state()!.callId, 'fixture-call');
        expect(state()!.phase, GroupPhase.active);
        expect(state()!.muted, isFalse);
        expect(state()!.cameraOff, isFalse);
        expect(rooms.single.localParticipant.starts, [_mic, _camera]);
        expect(wire.invites, ['livekit:grchat_group:m=video']);
        expect(container().read(voiceSessionProvider), isNull);
        await groupCall.hangup();
        expect(state(), isNull);
        expect(rooms.single.disposals, 1);
        expect(wire.requests.last, 'call_hangup');
      },
    );

    test('audio-only calls never open the camera', () async {
      await start(video: false);
      expect(wire.invites, ['livekit:grchat_group']);
      await groupCall.toggleCamera();
      expect(await groupCall.switchVideoDevice('staged'), isTrue);
      expect(rooms.single.localParticipant.starts, [_mic]);
      expect(state()!.cameraOff, isTrue);
      expect(groupCall.localVideoTrack, isNull);
    });

    test(
      'incoming ring stays idle until accept and acknowledges its marker',
      () async {
        groupCall.incoming(
          callId: 'incoming',
          dmId: 'group',
          room: 'grchat_group',
          video: true,
          fromNick: 'Peer',
        );
        expect(state()!.phase, GroupPhase.ringing);
        await groupCall.toggleMute();
        await groupCall.toggleCamera();
        expect(rooms, isEmpty);
        expect(wire.requests, isEmpty);
        await groupCall.acceptIncoming();
        expect(state()!.phase, GroupPhase.active);
        expect(state()!.outgoing, isFalse);
        expect(wire.requests, ['livekit_token', 'call_answer']);
        expect(wire.invites, ['livekit:grchat_group:m=video']);
        expect(rooms.single.localParticipant.starts, isEmpty);
        expect(state()!.muted, isTrue);
        expect(state()!.cameraOff, isTrue);
        await groupCall.toggleMute();
        await groupCall.toggleCamera();
        expect(rooms.single.localParticipant.starts, [_mic, _camera]);
      },
    );

    test(
      'invite failure keeps the room available to a late participant',
      () async {
        wire.rejectInvite = true;
        await start();
        expect(state()!.phase, GroupPhase.active);
        expect(state()!.callId, isNull);
        expect(rooms.single.disposals, 0);
      },
    );

    test(
      'camera off never restarts on selection and unknown devices stay private',
      () async {
        await start();
        final local = (rooms.single as _CameraRoom).localParticipant;
        final old = local.held!.track;
        await groupCall.toggleCamera();
        expect(state()!.cameraOff, isTrue);
        expect(await groupCall.switchVideoDevice('other'), isTrue);
        expect(local.held, isNull);
        expect(old.restarts, isEmpty);
        expect(local.opened, isEmpty);
        local.fallback.add('other');
        await groupCall.toggleCamera();
        expect(state()!.cameraOff, isTrue);
        expect(local.publishedIds, isEmpty);
        expect(local.captured.single.stops, 1);
        expect(container().read(callNoticeProvider), contains('камеру'));
        local.fallback.clear();
        await groupCall.toggleCamera();
        expect(local.publishedIds, ['other']);
        expect(local.publishedDisabled, [true]);
        expect(state()!.cameraOff, isFalse);
        local.fail.add('broken');
        expect(await groupCall.switchVideoDevice('broken'), isFalse);
        expect(local.held!.track.mediaStreamTrack.deviceId, 'other');
        expect(local.publishedIds, ['other', 'other']);
      },
    );

    test('each source needs its own grant and explicit restoration', () async {
      await start();
      final room = rooms.single;
      final local = room.localParticipant;
      await room.grant(sources: [pb.TrackSource.CAMERA]);
      expect(state()!.muted, isTrue);
      expect(state()!.cameraOff, isFalse);
      await groupCall.toggleMute();
      expect(local.starts, [_mic, _camera]);
      await room.grant(sources: [pb.TrackSource.MICROPHONE]);
      expect(state()!.muted, isTrue);
      expect(state()!.cameraOff, isTrue);
      expect(await groupCall.switchVideoDevice('other'), isFalse);
      await room.grant();
      expect(local.starts, [_mic, _camera]);
      await groupCall.toggleMute();
      await groupCall.toggleCamera();
      expect(state()!.muted, isFalse);
      expect(state()!.cameraOff, isFalse);
      await room.grant(publish: false);
      expect(state()!.muted, isTrue);
      expect(state()!.cameraOff, isTrue);
    });

    test('muted microphone stays off on failed manual startup', () async {
      await start(video: false);
      final local = rooms.single.localParticipant;
      await groupCall.toggleMute();
      local.refuseStart = true;
      await groupCall.toggleMute();
      expect(state()!.muted, isTrue);
      expect(local.published, isEmpty);
    });

    test(
      'a stop failure releases room ownership before waiting on signalling',
      () async {
        await start();
        final room = rooms.single;
        room.localParticipant.refuseStop = true;
        wire.ending = Completer();
        final finish = groupCall.toggleMute();
        await _settle();
        expect(room.disposals, 1);
        expect(state(), isNull);
        wire.ending!.complete();
        await finish;
        expect(room.disposals, 1);
      },
    );

    test(
      'an ACL restricted to camera cannot start a mic on answer or regrant',
      () async {
        final room = _CameraRoom();
        room.localParticipant.permissions = const lk.ParticipantPermissions(
          canPublish: true,
          canPublishSources: [pb.TrackSource.CAMERA],
        );
        factory(() => room);
        await start();
        expect(room.localParticipant.starts, [_camera]);
        expect(state()!.muted, isTrue);
        await room.grant();
        expect(room.localParticipant.starts, [_camera]);
        await groupCall.toggleMute();
        expect(room.localParticipant.starts, [_camera, _mic]);
      },
    );

    test('failed first microphone start aborts before inviting', () async {
      final room = _CameraRoom();
      room.localParticipant.refuseStart = true;
      factory(() => room);
      await expectLater(start(), throwsA(isA<GrchatException>()));
      expect(state(), isNull);
      expect(wire.invites, isEmpty);
      expect(room.disposals, 1);
    });

    test(
      'a cancelled incoming lease cannot create a camera on late credentials',
      () async {
        wire.hold = Completer();
        groupCall.incoming(
          callId: 'incoming',
          dmId: 'group',
          room: 'grchat_group',
          video: true,
          fromNick: 'Peer',
        );
        final pending = groupCall.acceptIncoming();
        await _settle();
        await groupCall.decline();
        wire.hold!.complete();
        await pending;
        expect(state(), isNull);
        expect(rooms, isEmpty);
        expect(wire.invites, isEmpty);
        expect(wire.requests, ['livekit_token', 'call_answer']);
      },
    );

    test(
      'logout stops live sources of the unobserved group exactly once',
      () async {
        await start();
        final room = rooms.single as _CameraRoom;
        final camera = room.localParticipant.held!.track;
        final mic = room.localParticipant.published[_mic]!.track;
        container().read(sessionProvider.notifier).set(null);
        await _settle();
        expect(camera.stops, 1);
        expect(mic.stops, 1);
        expect(room.disposals, 1);
        expect(state(), isNull);
        expect(wire.hangups, isEmpty);
      },
    );

    test(
      'hangup cannot leak a disabled candidate pending publication',
      () async {
        await start();
        final local = (rooms.single as _CameraRoom).localParticipant;
        local.holdPublish = Completer();
        final pending = groupCall.switchVideoDevice('other');
        await _settle();
        expect(local.publishedDisabled, [true]);
        wire.ending = Completer();
        final closing = groupCall.hangup();
        await _settle();
        expect(local.captured.single.stops, 1);
        expect(local.captured.single.mediaStreamTrack.reenabled, 0);
        local.holdPublish!.complete();
        expect(await pending, isFalse);
        expect(local.held, isNull);
        wire.ending!.complete();
        await closing;
        expect(state(), isNull);
      },
    );

    test('late token after logout and re-login never creates media', () async {
      wire.hold = Completer();
      final pending = start();
      await _settle();
      container().read(sessionProvider.notifier).set(null);
      container()
          .read(sessionProvider.notifier)
          .set(Session(userId: 'new', nick: 'Other', token: ''));
      wire.hold!.complete();
      await pending;
      expect(rooms, isEmpty);
      expect(state(), isNull);
      expect(wire.invites, isEmpty);
    });

    test('cancel while connecting leaves the delayed room once', () async {
      final room = _CameraRoom()..connecting = Completer();
      factory(() => room);
      final pending = start();
      await _settle();
      expect(room.connections, 1);
      await groupCall.endAll();
      room.connecting!.complete();
      await pending;
      expect(room.disposals, 1);
      expect(room.localParticipant.starts, isEmpty);
      expect(wire.invites, isEmpty);
      expect(state(), isNull);
    });

    for (final matches in [true, false]) {
      test('call ended before offer response, matching ID $matches', () async {
        wire.proposal = Completer();
        final pending = start();
        await _settle();
        expect(wire.invites, hasLength(1));
        expect(state()!.callId, isNull);
        wire.incoming.add({
          'type': 'call_ended',
          'call_id': matches ? 'fixture-call' : 'another',
        });
        await _settle();
        expect(state()!.phase, GroupPhase.active);
        wire.proposal!.complete();
        await pending;
        await _settle();
        final tones = container().read(callTonesProvider) as _Tones;
        expect(tones.ended, matches ? 1 : 0);
        if (matches) {
          expect(state(), isNull);
          expect(rooms.single.disposals, 1);
          expect(
            rooms.single.localParticipant.published[_mic]!.track.isActive,
            isFalse,
          );
          expect(wire.hangups, isEmpty);
        } else {
          expect(state()!.callId, 'fixture-call');
          expect(rooms.single.disposals, 0);
        }
      });
    }
    test(
      'late offer cannot attach a call ID to the next owned session',
      () async {
        wire.proposal = Completer();
        final pending = start();
        await _settle();
        expect(state()!.callId, isNull);
        final late = wire.proposal!;
        wire.proposal = null;
        await groupCall.hangup();
        await start();
        late.complete();
        await pending;
        expect(state()!.callId, 'next-call');
        expect(wire.hangups, ['fixture-call']);
        expect(rooms.first.disposals, 1);
        expect(rooms.last.disposals, 0);
        expect(wire.requests.last, 'call_hangup');
      },
    );
  });
}
