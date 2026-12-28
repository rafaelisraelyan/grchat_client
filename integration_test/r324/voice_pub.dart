part of 'voice_session_test.dart';

// The adapter implements just the publisher API used by livekit_client at the
// pinned SDK version. Unhandled operations fail rather than opening a device.
class _Channel extends RTCDataChannel {
  _Channel(this.label) {
    stateChangeStream = _changes.stream;
    messageStream = const Stream.empty();
  }
  final _changes = StreamController<RTCDataChannelState>.broadcast();
  @override
  final String label;
  @override
  int id = -1;
  @override
  int get bufferedAmount => 0;
  @override
  RTCDataChannelState state = RTCDataChannelState.RTCDataChannelConnecting;
  void ready(int number) {
    if (_changes.isClosed) return;
    id = number;
    state = RTCDataChannelState.RTCDataChannelOpen;
    _changes.add(state);
  }

  @override
  Future<void> close() async {
    if (_changes.isClosed) return;
    state = RTCDataChannelState.RTCDataChannelClosed;
    _changes.add(state);
    await _changes.close();
  }

  @override
  Future<void> send(RTCDataChannelMessage message) =>
      throw UnsupportedError('audio only');
}

class _Source implements RTCRtpSender {
  _Source(this.peer, this.track);
  final _Publisher peer;
  @override
  MediaStreamTrack? track;
  @override
  String get senderId => 'silence-${peer.number}';
  @override
  Future<void> replaceTrack(MediaStreamTrack? track) async {
    if (track != null) peer.lab.checkTrack(track);
    this.track = track;
    await enable(track?.enabled ?? false);
  }

  Future<void> enable(bool enabled) async {
    if (peer.closed) return;
    await peer.call('enabled', {'enabled': enabled});
  }

  @override
  Future<List<StatsReport>> getStats() async {
    if (peer.closed) return [];
    final data = await peer.call('sample');
    // Count only frames submitted while connected. Independent wire and
    // subscriber counters are required to prove delivery.
    return [
      StatsReport(
        senderId,
        'outbound-rtp',
        DateTime.now().millisecondsSinceEpoch.toDouble(),
        {'packetsSent': data['frames']},
      ),
    ];
  }

  @override
  Future<void> dispose() => replaceTrack(null);
  @override
  dynamic noSuchMethod(Invocation i) => super.noSuchMethod(i);
}

class _AudioSend implements RTCRtpTransceiver {
  _AudioSend(this.sender);
  @override
  final _Source sender;
  @override
  dynamic noSuchMethod(Invocation i) => super.noSuchMethod(i);
}

class _Publisher extends RTCPeerConnection {
  _Publisher(this.lab, this.number, this.route);
  final _Lab lab;
  final int number;
  final String route;
  final _channels = <String, _Channel>{};
  bool closed = false;
  bool _restart = false;
  String? _offer;
  RTCSessionDescription? _local, _remote;
  _Source? source;
  @override
  RTCSignalingState signalingState = RTCSignalingState.RTCSignalingStateStable;
  @override
  RTCPeerConnectionState connectionState =
      RTCPeerConnectionState.RTCPeerConnectionStateNew;
  @override
  RTCIceConnectionState iceConnectionState =
      RTCIceConnectionState.RTCIceConnectionStateNew;

  Future<_Data> call(String op, [_Data values = const {}]) =>
      lab.rpc(op, {'id': number, ...values});

  void event(_Data item) {
    if (closed) return;
    if (item['candidate'] case final Map cand) {
      onIceCandidate?.call(
        RTCIceCandidate(
          cand['candidate'],
          cand['sdpMid'],
          cand['sdpMLineIndex'],
        ),
      );
    } else if (item['ice'] case final String next) {
      iceConnectionState = RTCIceConnectionState.values.firstWhere(
        (v) => v.name.toLowerCase().endsWith('state$next'),
      );
      onIceConnectionState?.call(iceConnectionState);
    } else if (item['pc'] case final String next) {
      connectionState = RTCPeerConnectionState.values.firstWhere(
        (v) => v.name.toLowerCase().endsWith('state$next'),
      );
      onConnectionState?.call(connectionState);
    } else if (item['channel'] case final String label) {
      _channels[label]?.ready(item['index'] as int);
    } else {
      throw StateError('unexpected transport event');
    }
  }

  @override
  Future<void> setConfiguration(Map<String, dynamic> configuration) async {
    lab.checkConfig(route, configuration);
  }

  @override
  Future<void> restartIce() async {
    _restart = true;
  }

  @override
  Future<RTCSessionDescription> createOffer([
    Map<String, dynamic> constraints = const {},
  ]) async {
    final result = await call('offer', {
      'restart': _restart || constraints['iceRestart'] == true,
    });
    _restart = false;
    _offer = result['sdp'] as String;
    return RTCSessionDescription(_offer, 'offer');
  }

  @override
  Future<void> setLocalDescription(RTCSessionDescription description) async {
    // Pion requires the exact original generated description. LiveKit retries
    // the original offer if its optional SDP rewrite was not accepted.
    if (description.type != 'offer' || description.sdp != _offer) {
      throw StateError('original offer required');
    }
    await call('local', {'sdp': description.sdp});
    _local = description;
    signalingState = RTCSignalingState.RTCSignalingStateHaveLocalOffer;
  }

  @override
  Future<void> setRemoteDescription(RTCSessionDescription description) async {
    if (description.type != 'answer') throw StateError('answer required');
    await call('remote', {'sdp': description.sdp});
    _remote = description;
    signalingState = RTCSignalingState.RTCSignalingStateStable;
  }

  @override
  Future<RTCSessionDescription?> getLocalDescription() async => _local;
  @override
  Future<RTCSessionDescription?> getRemoteDescription() async => _remote;
  @override
  Future<void> addCandidate(RTCIceCandidate candidate) async {
    if ((candidate.candidate ?? '').isEmpty) return;
    await call('candidate', {'candidate': candidate.toMap()});
  }

  @override
  Future<RTCDataChannel> createDataChannel(
    String label,
    RTCDataChannelInit init,
  ) async {
    final channel = _channels[label] = _Channel(label);
    await call('channel', {'label': label});
    return channel;
  }

  @override
  Future<RTCRtpTransceiver> addTransceiver({
    MediaStreamTrack? track,
    RTCRtpMediaType? kind,
    RTCRtpTransceiverInit? init,
  }) async {
    if (track == null ||
        kind != RTCRtpMediaType.RTCRtpMediaTypeAudio ||
        init?.direction != TransceiverDirection.SendOnly) {
      throw StateError('only send-only synthetic Opus');
    }
    lab.checkTrack(track);
    await call('track', {'track': track.id, 'enabled': track.enabled});
    return _AudioSend(source = _Source(this, track));
  }

  @override
  Future<List<RTCRtpSender>> getSenders() async => [?source];
  @override
  Future<bool> removeTrack(RTCRtpSender sender) async {
    if (source != sender) return false;
    await source!.replaceTrack(null);
    if (!closed) await call('unpublish');
    if (identical(sender, source)) source = null;
    return true;
  }

  @override
  Future<List<StatsReport>> getStats([MediaStreamTrack? track]) async =>
      await source?.getStats() ?? [];
  @override
  Future<void> close() async {
    if (closed) return;
    closed = true;
    for (final ch in _channels.values) {
      await ch.close();
    }
    await call('destroy');
    lab.peers.remove(number);
    connectionState = RTCPeerConnectionState.RTCPeerConnectionStateClosed;
  }

  @override
  Future<void> dispose() => close();
  @override
  dynamic noSuchMethod(Invocation i) => super.noSuchMethod(i);
}
