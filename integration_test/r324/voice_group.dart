part of 'voice_session_test.dart';

/// Separate ordinary group room and credentials. Only the GRChat invite,
/// answer and hangup are in-memory. The SFU is the same disposable child.
extension _GroupChecks on _Lab {
  Future<void> checkGroup() async {
    stage = 'group-join';
    final a = clients.first, b = clients.last;
    final id = info['groupID'] as String;
    final roomName = 'grchat_$id';
    final prior = opens;
    for (final c in clients) {
      c.app.listen(groupCallProvider, (_, _) {}, fireImmediately: true);
      _check(c.state == null, 'channel still active');
    }
    await a.group.join(dmId: id, title: 'Group', video: false);
    _check(
      a.groupState?.phase == GroupPhase.active &&
          a.groupState?.room == roomName &&
          a.wire.offered &&
          opens == prior + 1,
      'outgoing group',
    );
    b.group.incoming(
      callId: 'fixture-call',
      dmId: id,
      room: roomName,
      video: false,
      fromNick: 'Peer',
    );
    _check(
      b.groupState?.phase == GroupPhase.ringing && opens == prior + 1,
      'ring acquired input',
    );
    await b.group.acceptIncoming();
    await waitFor(
      'group-active',
      () =>
          b.wire.answered &&
          b.groupState?.phase == GroupPhase.active &&
          clients.every(
            (c) =>
                c.groupState?.room == roomName &&
                c.groupState?.cameraOff == true &&
                c.groupState?.muted == false &&
                c.room?.name == roomName &&
                c.state == null,
          ),
    );
    _check(opens == prior + 2, 'extra group source');
    debugPrint(
      'VOICE phase=group-signalling outgoing=true ring_capture=0 answer=true',
    );
    await flow('group-active');

    await a.group.toggleMute();
    await waitFor(
      'group-muted',
      () => a.groupState!.muted && b.other!.audioTrackPublications.single.muted,
    );
    final sender = a.room!.factory.publisher!;
    final off = await sender.call('sample');
    await Future<void>.delayed(const Duration(milliseconds: 750));
    final still = await sender.call('sample');
    _check(
      off['active'] == false && off['frames'] == still['frames'],
      'group mute ignored',
    );
    await a.group.toggleMute();
    await waitFor(
      'group-unmuted',
      () =>
          !a.groupState!.muted && !b.other!.audioTrackPublications.single.muted,
    );
    debugPrint(
      'VOICE phase=group-mute local=true remote=true frames_while_muted=0',
    );
    await flow('group-unmuted');

    final before = clients.map((c) => c.reconnected).toList();
    final count = (await rpc('stats'))['accepted'] as int;
    await rpc('cut');
    await waitFor(
      'group-reconnect',
      () => clients.every(
        (c) =>
            c.reconnected > before[c.number] &&
            c.groupState?.phase == GroupPhase.active,
      ),
      seconds: 31,
    );
    _check(
      (await rpc('stats'))['accepted'] >= count + 2,
      'group signal recovery',
    );
    debugPrint(
      'VOICE phase=group-wss recovery_a=${a.reconnected - before[0]} recovery_b=${b.reconnected - before[1]}',
    );
    await flow('group-recovered');

    stage = 'group-acl';
    await rpc('group-deny-a');
    await waitFor(
      'group-denied',
      () =>
          a.room!.localParticipant?.permissions.canPublish == false &&
          a.groupState!.muted &&
          a.outbound == null &&
          b.inbound == null,
    );
    final earlier = opens;
    await a.group.toggleMute();
    await rpc('group-camera-a');
    await waitFor('group-camera-only', () {
      final permission = a.room!.localParticipant!.permissions;
      return permission.canPublish &&
          permission.canPublishSources.singleOrNull?.name == 'CAMERA';
    });
    await a.group.toggleMute();
    _check(opens == earlier && a.groupState!.muted, 'group mic without grant');
    await rpc('group-mic-a');
    await waitFor('group-mic-only', () {
      final permission = a.room!.localParticipant!.permissions;
      return permission.canPublish &&
          permission.canPublishSources.singleOrNull?.name == 'MICROPHONE';
    });
    _check(opens == earlier && a.groupState!.muted, 'group auto-resume');
    await a.group.toggleMute();
    _check(!a.groupState!.muted && opens == earlier + 1, 'group manual start');
    debugPrint(
      'VOICE phase=group-acl revoked=true wrong_source_opens=0 manual=true',
    );
    await flow('group-restored');

    stage = 'group-hangup';
    for (final c in clients) {
      await c.group.hangup();
      _check(
        c.groupState == null && c.wire.hungUp && c.state == null,
        'group not released',
      );
    }
    await waitFor('group-release', () => peers.isEmpty);
    await ensureNoCapture();
    debugPrint(
      'VOICE phase=group-release participants=2 publishers=0 capture=0',
    );
  }
}
