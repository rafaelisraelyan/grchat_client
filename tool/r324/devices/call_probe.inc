// Appended only to the throwaway copy of call_state.dart by the device probe.
// No signaling or peer connection is created. This sender never reads a sample.
class ProbeSender implements RTCRtpSender {
  int replacements = 0;
  bool sawEnabled = false;
  bool refuseNext = false;
  MediaStreamTrack? attached;
  VoidCallback? beforeCommit;
  Completer<void>? _blocked;
  Completer<void>? _resume;

  Future<void> holdNext() {
    _resume = Completer<void>();
    _blocked = Completer<void>();
    return _blocked!.future.timeout(const Duration(seconds: 20));
  }

  void resume() => _resume!.complete();

  @override
  Future<void> replaceTrack(MediaStreamTrack? track) async {
    replacements++;
    if (track?.enabled == true) sawEnabled = true;
    final hook = beforeCommit;
    beforeCommit = null;
    hook?.call();
    final block = _blocked;
    if (block != null) {
      _blocked = null;
      block.complete();
      await _resume!.future;
    }
    if (refuseNext && track != null) {
      refuseNext = false;
      throw Exception('Synthetic sender rejection');
    }
    attached = track;
  }

  @override
  dynamic noSuchMethod(Invocation invocation) => super.noSuchMethod(invocation);
}

class ProbeConnection implements RTCPeerConnection {
  @override
  Future<void> close() async {}

  @override
  Future<RTCRtpSender> addTrack(
    MediaStreamTrack track, [
    MediaStream? stream,
  ]) async {
    throw Exception('Synthetic addTrack rejection');
  }

  @override
  dynamic noSuchMethod(Invocation invocation) => super.noSuchMethod(invocation);
}

class ProbeCall extends CallState {
  final camera = ProbeSender();
  final mic = ProbeSender();
  int get videos => _cameraTracks().length;
  int get audios => mic.attached == null ? 0 : 1;
  bool get muted => state?.muted == true;
  bool get off => state?.cameraOff == true;
  bool get audioDisabled => mic.attached?.enabled == false;
  String get opened => _openedCameraId;

  Future<void> open({bool withMic = false, bool withCamera = false}) async {
    _epoch++;
    _tearingDown = false;
    _pc = ProbeConnection();
    _local = withMic || withCamera
        ? await _openLocalMedia(withCamera)
        : await createLocalMediaStream('device-test');
    if (_local!.getAudioTracks().isNotEmpty) {
      final audio = _local!.getAudioTracks().single;
      audio.enabled = false;
      mic.attached = audio;
    }
    if (_local!.getVideoTracks().isNotEmpty) {
      camera.attached = _local!.getVideoTracks().single;
    }
    _audioSender = mic;
    _videoSender = camera;
    state = ActiveCall(
      callId: 'offline-$_epoch',
      peerNick: 'Synthetic',
      video: true,
      outgoing: true,
      phase: CallPhase.active,
      cameraOff: camera.attached == null,
      muted: true,
    );
  }

  Future<void> close() async {
    _tearingDown = true;
    await _closeTransport();
    mic.attached = null;
    camera.attached = null;
    state = null;
  }

  void expire() {
    _epoch++;
  }

  Future<void> rejectLateEnable() async {
    _videoSender = null;
    await enableCamera();
  }

  Future<int> staleEnable() async {
    final replacement = ProbeSender();
    camera.beforeCommit = () {
      expire();
      _videoSender = replacement;
    };
    await toggleCamera();
    return replacement.replacements;
  }
}
