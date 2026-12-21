import 'dart:async';

import 'package:flutter/foundation.dart';
import 'package:flutter_webrtc/flutter_webrtc.dart';
import 'package:riverpod/riverpod.dart';

import '../app/providers.dart';
import '../auth/auth_repository.dart';
import '../secure/secure_call.dart';
import '../transport/grchat_connection.dart';
import 'call_api.dart';
import 'call_diagnostics.dart';
import 'call_tones.dart';
import 'ice_server_plan.dart';
import 'p2p_media_recovery.dart';
import 'perfect_negotiation.dart';
import 'reconnect_watch.dart';
import 'signal_recovery.dart';
import 'sdp_tuning.dart';
import 'group_call.dart' show groupCallProvider;
import 'media_session.dart';
import 'camera_lock.dart';
import 'camera_notice.dart';
import 'quality_tier.dart';
import '../media/media_prefs.dart';
import 'sfu_marker.dart';

enum CallPhase { ringing, active }

/// One live call. Null state = idle.
class ActiveCall {
  ActiveCall({
    required this.callId,
    required this.peerNick,
    required this.video,
    required this.outgoing,
    required this.phase,
    this.muted = false,
    this.cameraOff = false,
    this.sharingScreen = false,
    this.remoteVideo = false,
    this.linkDown = false,
    this.minimized = false,
    this.ringCameraOn = true,
    this.dmId,
    this.protection,
  });

  final String callId;
  final String peerNick;
  final bool video;
  final bool outgoing;
  final CallPhase phase;
  final bool muted;
  final bool cameraOff;
  final bool sharingScreen;

  /// A remote video track arrived (avatar shown until then, §22/§41).
  final bool remoteVideo;

  /// Transport wobble: show "reconnecting", never auto-hangup (§57).
  final bool linkDown;

  /// Presentation only: mini overlay vs centered window (§46–§48).
  final bool minimized;

  /// Incoming-video camera INTENT at accept time (ringing only): what the
  /// user chose on the incoming card. Default follows the dial; the toggle
  /// never captures the device — the accept gate does. After accept the
  /// intent loses meaning ([video] + real tracks take over).
  final bool ringCameraOn;

  /// DM this call belongs to, if dialed by dm (group redial needs it:
  /// group calls have no peer nick).
  final String? dmId;
  final CallProtection? protection;

  ActiveCall copyWith({
    CallPhase? phase,
    bool? muted,
    bool? cameraOff,
    bool? sharingScreen,
    bool? remoteVideo,
    bool? linkDown,
    bool? minimized,
    bool? video,
    bool? ringCameraOn,
    CallProtection? protection,
  }) => ActiveCall(
    callId: callId,
    peerNick: peerNick,
    // Mutable: the camera can be enabled midway through a call
    // (renegotiation, voice-channel behavior).
    video: video ?? this.video,
    outgoing: outgoing,
    phase: phase ?? this.phase,
    muted: muted ?? this.muted,
    cameraOff: cameraOff ?? this.cameraOff,
    sharingScreen: sharingScreen ?? this.sharingScreen,
    remoteVideo: remoteVideo ?? this.remoteVideo,
    linkDown: linkDown ?? this.linkDown,
    minimized: minimized ?? this.minimized,
    ringCameraOn: ringCameraOn ?? this.ringCameraOn,
    dmId: dmId,
    protection: protection ?? this.protection,
  );
}

final callApiProvider = Provider<CallApi>((ref) {
  final s = ref.watch(sessionProvider);
  if (s == null) throw StateError('no session');
  return CallApi(ref.watch(connectionProvider), s);
});

/// Ringing state for the callee.
///
/// [remoteVideoArrived] must be carried in explicitly: onTrack fires while
/// `setRemoteDescription` runs, i.e. *before* this state is published, and a
/// freshly built [ActiveCall] would default `remoteVideo` back to false. The
/// result is a callee that stays on "Подключение видео…" even though the
/// remote camera track is right there in the renderer.
ActiveCall incomingRingingCall({
  required String callId,
  required String peerNick,
  required bool video,
  required bool remoteVideoArrived,
}) => ActiveCall(
  callId: callId,
  peerNick: peerNick,
  video: video,
  outgoing: false,
  remoteVideo: remoteVideoArrived,
  phase: CallPhase.ringing,
);

/// TEST-ONLY (§2C.4a): decides whether the compile-time relay flag may take
/// effect.
///
/// Kept as a PURE function on purpose: the four combinations (flag on/off ×
/// debug/release) must be assertable in a unit test, because the dangerous
/// case is "flag leaked into a release build" and that cannot be observed by
/// reading the call site alone.
///
/// Returns the ICE transport policy to force, or null for the normal policy.
@visibleForTesting
String? testRelayPolicyOverride({required bool flag, required bool debug}) {
  if (!flag) return null;
  if (!debug) return null;
  return 'relay';
}

/// §2C.4l: may a diagnostic snapshot run right now?
///
/// A snapshot taken after teardown starts (or with no transport) reads a
/// native PeerConnection that is already closed and produces noise like
/// `getSignalingState() peerConnection is null`. That is expected, not a fault.
bool diagnosticsAllowed({
  required bool hasTransport,
  required bool tearingDown,
}) => hasTransport && !tearingDown;

/// §2C.4l: one structured line per call termination.
///
/// Kept pure so the formatting and the unknown-initiator rule are testable
/// without a live CallState. Never guesses: a missing initiator stays
/// `unknown` rather than being derived from the last ICE event.
String terminationLine({
  required String? callId,
  required int epoch,
  required String? initiator,
  required String? reason,
  required bool teardown,
}) {
  final id = (callId == null || callId.isEmpty)
      ? 'unknown'
      : (callId.length <= 8 ? callId : callId.substring(0, 8));
  return 'call termination: call=$id epoch=$epoch '
      'initiator=${(initiator == null || initiator.isEmpty) ? 'unknown' : initiator} '
      'reason=${(reason == null || reason.isEmpty) ? 'unknown' : reason} '
      'teardown=$teardown';
}

/// Outcome of a diagnostics sample (§2C.4l).
enum DiagnosticsOutcome {
  /// Sample is valid: log it.
  emit,

  /// Transport is gone or going away: stay silent, this is expected.
  drop,

  /// The call is still live but the diagnostic failed: this is a REAL error
  /// and must be written to the log, never swallowed.
  reportFailure,
}

/// Classifies a diagnostics summary.
///
/// The distinction matters: `diagnosticsSummary()` returns `stats failed: …`
/// for ANY exception, so silence is only correct while a transport is gone.
/// During a live call that same string means the diagnostic itself broke and
/// hiding it would mask a real WebRTC problem.
DiagnosticsOutcome classifyDiagnostics({
  required String summary,
  required bool hasTransport,
  required bool tearingDown,
}) {
  if (!hasTransport || tearingDown) return DiagnosticsOutcome.drop;
  return summary.startsWith('stats failed')
      ? DiagnosticsOutcome.reportFailure
      : DiagnosticsOutcome.emit;
}

/// Bind a muted replacement, then consult the live session again. A mute or
/// hangup between the native request and its completion must take effect before
/// the first enabled sample. Adoption runs synchronously with that decision.
@visibleForTesting
Future<bool> bindReplacementTrack({
  required MediaStreamTrack track,
  required RTCRtpSender sender,
  required bool Function() current,
  required bool Function() shouldSend,
  required VoidCallback adopt,
}) async {
  if (!current()) return false;
  track.enabled = false;
  await sender.replaceTrack(track);
  if (!current()) return false;
  if (shouldSend()) track.enabled = true;
  adopt();
  return true;
}

/// Null means that device permissions or redaction prevent a conclusion.
/// An empty or anonymized list cannot prove that a saved device disappeared.
@visibleForTesting
bool? inputListed(
  Iterable<MediaDeviceInfo> inputs,
  String kind,
  String expected,
) {
  var complete = true;
  var any = false;
  for (final input in inputs) {
    if (input.kind != kind) continue;
    any = true;
    if (input.deviceId == expected && expected.isNotEmpty) return true;
    if (input.deviceId.isEmpty || input.label.isEmpty) complete = false;
  }
  return any && complete ? false : null;
}

Future<bool?> _listedInput(String kind, String id) async {
  try {
    return inputListed(
      await navigator.mediaDevices.enumerateDevices(),
      kind,
      id,
    );
  } catch (_) {
    return null;
  }
}

bool get _windowsInput =>
    !kIsWeb && defaultTargetPlatform == TargetPlatform.windows;

enum _MicState { ready, switching, unavailable }

class CallState extends Notifier<ActiveCall?> {
  RTCPeerConnection? _pc;
  MediaStream? _local;
  RTCVideoRenderer? _localR;
  RTCVideoRenderer? _remoteR;
  RTCRtpSender? _videoSender;

  /// The m-line HOLDER created when a video call starts without a local
  /// capture (§call-type): a sendrecv video transceiver with no track. It
  /// is negotiated recvonly, so a camera attached to it needs one
  /// renegotiation before frames really reach the peer
  /// (see [_senderCanSendVideo]).
  RTCRtpTransceiver? _videoTransceiver;
  MediaStream? _screen;
  Timer? _ringTimer;

  /// Quality sampler: while a call is active, a getStats digest lands in
  /// the desktop log every 10s (dlog only — no UI, no uploads). Gives real
  /// RTT/jitter/loss/frames for the next "плохо слышно/видно" report
  /// instead of guessing.
  Timer? _statsTimer;
  StreamSubscription<Map<String, dynamic>>? _pushSub;
  final _pendingIce = <Map<String, String?>>[];
  String? _callId;

  /// Dry-ring offer (§25): the remote SDP waits here until accept, so an
  /// incoming call holds NO microphone/camera while it rings. Media starts
  /// in [acceptIncoming], never before.
  String? _pendingOfferSdp;

  // Remote side (§15, §20): candidates before setRemoteDescription wait
  // in [_remoteIce]; remote tracks land in [_remoteStream].
  final _remoteIce = IceBuffer<Map<String, String?>>();
  MediaStream? _remoteStream;
  bool _remoteDescSet = false;

  /// A live call hidden under a ringing incoming (call waiting): its
  /// transport keeps running untouched (dry ring) until decline restores
  /// it or an atomic switch ends it. Null in the common case.
  ActiveCall? _displaced;

  /// Video-only capture from a mid-call camera enable: the call started
  /// as a voice channel and the video track joined later, in a separate
  /// getUserMedia. Disposed with the transport like [_local].
  MediaStream? _localVideo;

  /// A microphone switched mid-call owns a separate capture stream. The
  /// startup stream may still hold the camera and must remain alive.
  MediaStream? _localMic;
  _MicState _micState = _MicState.ready;

  /// Mid-call renegotiation (late camera enable) is serialized: one
  /// offer/answer round at a time, the progress signalled by [_renegoWait].
  bool _renegoLock = false;
  Completer<bool>? _renegoWait;

  /// A remote video track has arrived at least once. Tracked separately from
  /// [ActiveCall.remoteVideo] because _prepareIncoming rebuilds the ringing
  /// state from scratch *after* setRemoteDescription, and onTrack has already
  /// fired by then - a fresh object would silently drop the flag and leave
  /// the callee staring at "Подключение видео…" forever.
  bool _remoteVideoArrived = false;

  /// Stale-async guard for camera work (§epoch-guard). A capture, a
  /// replaceTrack or a renegotiation can outlive the session it started in:
  /// the call ended, or a new one began, while a 1.5–3 s probe was running.
  /// Every async boundary checks this BEFORE touching live state, and the
  /// acquired capture is released rather than attached to somebody else's
  /// PeerConnection.
  Object _cameraOwner = Object();
  int _cameraTurn = 0;

  bool _cameraWorkIsStale(int epoch, String callId) =>
      !ref.mounted ||
      _tearingDown ||
      epoch != _epoch ||
      state?.callId != callId;

  /// Inbound-counter watchdog for the remote camera (§remote-mute).
  final _remoteVideoWatch = RemoteVideoWatch();

  /// Why the last camera open failed, so every caller shows the SAME honest
  /// wording (§camera-busy).
  CameraBlock _cameraBlock = CameraBlock.none;

  /// Session generation (§epoch-guard). Bumped for every NEW transport, so
  /// any async camera work (a capture probe takes 1.5–3 s) that outlives its
  /// call is dropped instead of attaching a stale track to the next call's
  /// PeerConnection.
  int _epoch = 0;

  /// Monotonic per-transport generation. Public so tests and the reconnect
  /// machine can reason about staleness.
  int get callEpoch => _epoch;

  /// Link-loss machine + its grace timer (§reconnect).
  /// Stage 2C.3: SINGLE OWNER of media recovery for P2P. Replaces
  /// [ReconnectWatch], which treated `failed` and `closed` identically and so
  /// killed a call that an ICE restart could have repaired in place.
  ///
  /// This object only DECIDES. CallState keeps the PeerConnection, the capture
  /// tracks, callId/epoch, the timers and the teardown - exactly as before.
  final _recovery = P2PMediaRecovery();

  /// Stage 2C.3: SDP glare arbitration (R5.4 proved rollback keeps real RTP).
  /// Created per session; roles come from the already-relayed `from_id`, so no
  /// server protocol change is involved.
  PerfectNegotiation? _negotiation;
  Timer? _reconnectTimer;

  /// Stage 2B: signaling-side recovery (separate axis from the ICE machine
  /// above - a TCP blip is not a media failure).
  late final SignalRecovery _signalRecovery = SignalRecovery(
    resume: (callId) => ref.read(callApiProvider).resume(callId),
  );
  StreamSubscription<ConnStatus>? _statusSub;

  /// Pending simulated recovery of [debugSimulateLinkState] (debug builds).
  Timer? _debugLinkTimer;

  /// The call is being torn down right now: transport events are ignored.
  ///
  /// `hangup()` is async (server round-trip first), so between the moment we
  /// DECIDE to end and the moment the transport is actually closed a dying
  /// PeerConnection still emits `iceConnection=disconnected`. Without this
  /// flag that late event started a fresh grace period for a call that no
  /// longer existed (2026-10-14 19:11:48).
  bool _tearingDown = false;

  /// §2C.4l: who ended the call and why. Recorded by each real termination
  /// path and emitted exactly once by [_cleanup], so a single structured line
  /// explains the end instead of leaving ICE Disconnected as the only clue.
  String? _endInitiator;
  String? _endReason;
  bool _endLogged = false;

  /// Sanitizes a capture-side fps reading before it may become a tier ceiling
  /// (§capture-fps). A black-hole virtual camera (AMD Privacy View, measured
  /// 2026-10-14) reports ~465 fps of synthetic black — such a reading would
  /// floor the tier at a nonsense ceiling and hide every real degradation, so
  /// anything above [kMaxCameraFps] (the owner's hard 60 fps ceiling) becomes
  /// UNKNOWN (-1) and only resets the learner. A plain 0 ("no reading this
  /// tick") is passed through: the learner's own two-tick confirmation
  /// decides when the cap is released, and a single missing sample must not
  /// drop it. [maxSane] defaults to [kMaxCameraFps] (spelled as a literal
  /// because a const int can only be a const double default). Pure so the
  /// rule is testable.
  static double sanitizeObservedFps(double raw, {double maxSane = 60}) {
    if (raw < 0 || raw > maxSane) return -1;
    return raw;
  }

  /// Call tones (P2P only): RU ringback while dialling, a short blip when
  /// a call ends or an outgoing attempt fails. Delegated to [CallTones]:
  /// audioplayers touches a platform channel whose headless init cannot be
  /// try/caught, so engine code never constructs AudioPlayer directly.
  Future<void> _startRingback() => ref.read(callTonesProvider).startRingback();

  Future<void> _stopRingback() => ref.read(callTonesProvider).stopRingback();

  Future<void> _playEndTone() async {
    ref.read(callTonesProvider).endBlip();
  }

  /// User-facing end blip: the current call audibly ended or a dial failed.
  /// Read-only wrt state; safe to call from UI hangup buttons and the
  /// redial watchdog. The coordinator NEVER calls this — session switches
  /// stay silent by construction (no cancel blip on accept).
  void toneForLocalEnd() {
    final cur = state;
    if (cur == null) return;
    if (cur.phase == CallPhase.active || cur.outgoing) {
      unawaited(_playEndTone());
    }
  }

  RTCVideoRenderer? get localRenderer => _localR;
  RTCVideoRenderer? get remoteRenderer => _remoteR;

  @override
  ActiveCall? build() => null;

  void ensureListening() {
    _pushSub ??= ref.read(connectionProvider).pushes.listen(_onPush);
    _statusSub ??= ref.read(connectionProvider).status.listen(_onConnStatus);
  }

  /// Stage 2B: the signaling transport came (back) up. If a P2P call is live,
  /// ask the server for its authoritative state (PART D) and reconcile it
  /// (PART E) - without touching the PeerConnection, the tracks or the call
  /// timer: the media may well have been flowing the whole time.
  ///
  /// A refusal never ends the call: only the ICE machine knows whether audio
  /// actually stopped.
  void _onConnStatus(ConnStatus status) {
    if (_secure != null) {
      if (status != ConnStatus.connected) unawaited(_endSecure(failed: true));
      return;
    }
    final cur = state;
    final callId = cur?.callId;
    // Stage 2C.3.1: the media controller must know that signaling is down,
    // otherwise it would hand out an ICE restart whose SDP can never be sent
    // and burn an attempt on a guaranteed failure.
    if (callId != null) {
      final decision = _recovery.onSignaling(
        up: status == ConnStatus.connected,
        callId: callId,
        epoch: _epoch,
        now: DateTime.now(),
      );
      if (decision.action == RecoveryAction.awaitSignaling) {
        dlog('media recovery holds off restart: ${decision.reason}');
      }
    }
    unawaited(
      _signalRecovery
          .onStatus(
            status,
            callId: callId,
            // state == null means the call is already gone locally.
            localEnded: callId == null,
            localRecoveryEpoch: callId == null ? 0 : 1,
          )
          .then((outcome) {
            if (outcome == SignalRecoveryOutcome.resumed) {
              final live = state;
              if (live != null && live.callId == callId) {
                dlog(
                  'signaling recovered: server confirmed call ${live.callId}',
                );
                state = live.copyWith(linkDown: false);
              }
              return;
            }
            if (outcome == SignalRecoveryOutcome.refused ||
                outcome == SignalRecoveryOutcome.failed) {
              // Deliberately NOT ending: media may still be live and the ICE
              // machine owns the call lifetime.
              dlog(
                'signaling resume $outcome for call ${callId ?? '-'} '
                '(call left untouched)',
              );
            }
          }),
    );
  }

  Future<Map<String, dynamic>> _rtcConfig() async {
    // A forced relay test must never silently use public STUN or fall
    // back to a host pair, even when the caller forgot the loopback flag.
    final relay = testRelayPolicyOverride(
      flag: const bool.fromEnvironment('GRCHAT_TEST_FORCE_RELAY'),
      debug: kDebugMode,
    );
    final plan = await IceServerPlan.load(
      fetch: () => ref.read(callApiProvider).turnCredentials(),
      loopback:
          relay != null ||
          (kDebugMode && const bool.fromEnvironment('GRCHAT_R3_LOOPBACK')),
    );
    dlog(plan.diagnostic);
    if (relay != null) dlog('ice policy=relay');
    return plan.configuration(forceRelay: relay != null);
  }

  Future<RTCPeerConnection> _newPc(String callId) async {
    final secure = _secure;
    final pc = await createPeerConnection(await _rtcConfig(), {});
    // A new transport is a new session generation (§epoch-guard): everything
    // async that belonged to the previous call becomes stale right here.
    _epoch++;
    _reconnectTimer?.cancel();
    _reconnectTimer = null;
    _debugLinkTimer?.cancel();
    _debugLinkTimer = null;
    _recovery.onCallChanged(callId: callId, epoch: _epoch);
    _negotiation = null;
    _tearingDown = false;
    // §2C.4l: a new transport is a new termination record.
    _endInitiator = null;
    _endReason = null;
    _endLogged = false;
    dlog('session epoch -> $_epoch');
    _remoteDescSet = false;
    // §2C.4b: queued remote ICE is NOT cleared here. It belongs to the call
    // being served, not to the transport: a callee receives the caller's relay
    // candidates while the phone is still ringing (no PeerConnection exists
    // yet), and _closeTransport/endDisplacedForSwitch both promise to keep
    // that queue for the accept that follows. Clearing it here dropped exactly
    // those candidates, so the callee's ICE agent never learned the caller's
    // addresses and stayed in `New` forever.
    // The queue is emptied by _prepareIncoming (a superseding ring) and by
    // _cleanup (call end), which is where ownership actually changes.
    _remoteVideoArrived = false;
    var relayCandidates = 0;
    pc.onIceCandidate = (c) {
      // Secure descriptions carry their complete candidate list inside MLS.
      // Capture the route here so a callback after teardown cannot leak ICE.
      if (!identical(pc, _pc) || _tearingDown) return;
      if (c.candidate == null || c.candidate!.isEmpty) return;
      final digest = iceDigest(c.candidate);
      if (digest.contains('/relay/')) {
        dlog('ice relayCandidates=${++relayCandidates}');
      }
      if (secure != null) return;
      dlog('ice local candidate $digest');
      final payload = {
        'candidate': c.candidate!,
        'sdpMid': c.sdpMid,
        'sdpMLineIndex': c.sdpMLineIndex?.toString(),
      };
      if (_callId == null) {
        _pendingIce.add(payload);
      } else {
        ref
            .read(callApiProvider)
            .ice(
              callId: _callId!,
              candidate: payload['candidate']!,
              sdpMid: payload['sdpMid'],
              sdpMLineIndex: payload['sdpMLineIndex'],
            )
            .catchError((_) {});
      }
    };
    pc.onSignalingState = (s) => dlog('pc signaling=$s');
    pc.onIceGatheringState = (s) {
      if (!identical(pc, _pc) || _tearingDown) return;
      if (s == RTCIceGatheringState.RTCIceGatheringStateGathering) {
        relayCandidates = 0;
      }
      dlog('pc iceGathering=$s relayCandidates=$relayCandidates');
    };
    pc.onConnectionState = (s) {
      if (secure != null) {
        if (identical(pc, _pc) && identical(secure, _secure)) {
          _secureLink(s);
        }
        return;
      }
      dlog('pc connection=$s');
      _onLinkState(s, from: pc);
    };
    pc.onIceConnectionState = (s) {
      if (!identical(pc, _pc) || _tearingDown) return;
      dlog('pc iceConnection=$s');
      // §2C.4d: a native transition is the ONLY reliable moment to capture a
      // candidate-pair snapshot — the periodic 10 s tick can step over a
      // transient loss entirely (the 15:32:34/15:32:40 events lasted ~2 s).
      // Debug-only, read-only, and it never changes recovery behaviour.
      if (kDebugMode) {
        unawaited(
          _logStatsSnapshot(
            'ice-${'$s'.split('.').last}',
            forceCandidatePairs: true,
          ),
        );
      }
      if (secure != null) return;
      // ICE state is the reliable transient signal; the peer-connection
      // state alone missed the 2026-10-14 drop entirely (only iceConnection
      // fired, and nothing reacted to it).
      switch (s) {
        case RTCIceConnectionState.RTCIceConnectionStateConnected:
        case RTCIceConnectionState.RTCIceConnectionStateCompleted:
          _onLinkState(
            RTCPeerConnectionState.RTCPeerConnectionStateConnected,
            from: pc,
          );
        case RTCIceConnectionState.RTCIceConnectionStateChecking ||
            RTCIceConnectionState.RTCIceConnectionStateNew:
          // Startup phase: never a failure, never a grace period.
          break;
        case RTCIceConnectionState.RTCIceConnectionStateDisconnected:
          _onLinkState(
            RTCPeerConnectionState.RTCPeerConnectionStateDisconnected,
            from: pc,
          );
        case RTCIceConnectionState.RTCIceConnectionStateFailed:
          _onLinkState(
            RTCPeerConnectionState.RTCPeerConnectionStateFailed,
            from: pc,
          );
        case RTCIceConnectionState.RTCIceConnectionStateClosed:
          _onLinkState(
            RTCPeerConnectionState.RTCPeerConnectionStateClosed,
            from: pc,
          );
        default:
          break;
      }
    };
    pc.onTrack = (ev) {
      if (identical(pc, _pc)) unawaited(_onTrack(ev));
    };
    // Legacy fallback: Unified Plan delivers via onTrack; keep for old
    // endpoints, but never let it clobber the onTrack stream.
    pc.onAddStream = (s) {
      if (!identical(pc, _pc)) return;
      if (_remoteR?.srcObject == null) {
        dlog('onAddStream fallback streams=1');
        _remoteR?.srcObject = s;
        state = state?.copyWith();
      }
    };
    return pc;
  }

  /// The transport state → link verdict mapping (§reconnect). PURE and
  /// static: this mapping is where the 2026-10-14 outage came from -
  /// `Connecting` (the normal startup phase of every call, 14 ms before
  /// Connected) was folded into "closed" and hung up healthy calls. Every
  /// state must be classified explicitly, never by the leftover default.
  static LinkState linkStateFor(RTCPeerConnectionState s) {
    switch (s) {
      case RTCPeerConnectionState.RTCPeerConnectionStateConnected:
        return LinkState.connected;
      case RTCPeerConnectionState.RTCPeerConnectionStateConnecting:
      case RTCPeerConnectionState.RTCPeerConnectionStateNew:
        // Startup / ICE checking: NOT a failure, NOT a grace period.
        return LinkState.connecting;
      case RTCPeerConnectionState.RTCPeerConnectionStateDisconnected:
        return LinkState.disconnected;
      case RTCPeerConnectionState.RTCPeerConnectionStateFailed:
        return LinkState.failed;
      default:
        // Anything else (closed and future states) is treated as closed on
        // purpose: unknown must not keep a call alive forever.
        return LinkState.closed;
    }
  }

  /// Stage 2C.3: same classification, but for the recovery controller.
  ///
  /// Kept as a SEPARATE mapping instead of converting LinkState -> MediaLinkState
  /// so the debug hook can still drive the legacy shape, and so the two
  /// vocabularies can diverge without silently changing production behaviour.
  static MediaLinkState mediaLinkStateFor(RTCPeerConnectionState s) {
    switch (s) {
      case RTCPeerConnectionState.RTCPeerConnectionStateConnected:
        return MediaLinkState.connected;
      case RTCPeerConnectionState.RTCPeerConnectionStateConnecting:
      case RTCPeerConnectionState.RTCPeerConnectionStateNew:
        return MediaLinkState.checking;
      case RTCPeerConnectionState.RTCPeerConnectionStateDisconnected:
        return MediaLinkState.disconnected;
      case RTCPeerConnectionState.RTCPeerConnectionStateFailed:
        return MediaLinkState.failed;
      default:
        return MediaLinkState.closed;
    }
  }

  /// The link-loss state machine (§reconnect): one transport state event in,
  /// one verdict out. A transient loss NEVER ends the call by itself - the
  /// grace period does, and only for the call that lost the link (the timer
  /// is scoped to [epoch] + callId, so a callback from a finished call can
  /// never finish a different one).
  void _onLinkState(RTCPeerConnectionState s, {RTCPeerConnection? from}) {
    if (_secure != null) return;
    final cur = state;
    if (cur == null || cur.phase != CallPhase.active) return;
    if (_tearingDown) {
      dlog('link event ignored: the call is being torn down');
      return;
    }
    // Only the LIVE transport may steer the machine: an event from a replaced
    // PeerConnection belongs to a session that is already gone.
    if (from != null && !identical(from, _pc)) {
      dlog('link event ignored: it came from a replaced transport');
      return;
    }
    final decision = _recovery.onIceState(
      state: mediaLinkStateFor(s),
      callId: cur.callId,
      epoch: _epoch,
      now: DateTime.now(),
    );
    dlog(
      'media recovery: ${decision.action.name} (${decision.phase.name}) '
      '${decision.reason}',
    );
    switch (decision.action) {
      case RecoveryAction.stale:
      case RecoveryAction.keep:
        break;
      case RecoveryAction.showReconnecting:
        state = cur.copyWith(linkDown: true);
        _startRecoveryTimer();
      case RecoveryAction.recovered:
        _reconnectTimer?.cancel();
        _reconnectTimer = null;
        state = cur.copyWith(linkDown: false);
        _startQuality();
      case RecoveryAction.requestIceRestart:
        state = cur.copyWith(linkDown: true);
        unawaited(_performIceRestart(decision.restartNumber ?? 1));
      case RecoveryAction.awaitSignaling:
      case RecoveryAction.endCall:
        unawaited(_endForLinkLoss());
    }
  }

  /// Drives the grace/budget clock. The tick is only an opportunity to ask the
  /// controller what to do - it never decides anything on its own, and it
  /// carries epoch + callId so it can never touch a different call.
  void _startRecoveryTimer() {
    _reconnectTimer?.cancel();
    final epoch = _epoch;
    final callId = state?.callId;
    if (callId == null) return;
    _reconnectTimer = Timer.periodic(const Duration(seconds: 1), (_) {
      if (_tearingDown) return;
      final decision = _recovery.onTick(
        callId: callId,
        epoch: epoch,
        now: DateTime.now(),
      );
      switch (decision.action) {
        case RecoveryAction.requestIceRestart:
          _reconnectTimer?.cancel();
          _reconnectTimer = null;
          final cur = state;
          if (cur != null) state = cur.copyWith(linkDown: true);
          unawaited(_performIceRestart(decision.restartNumber ?? 1));
        case RecoveryAction.endCall:
          _reconnectTimer?.cancel();
          _reconnectTimer = null;
          unawaited(_endForLinkLoss());
        case RecoveryAction.stale:
          _reconnectTimer?.cancel();
          _reconnectTimer = null;
        case RecoveryAction.keep:
        case RecoveryAction.showReconnecting:
        case RecoveryAction.recovered:
        case RecoveryAction.awaitSignaling:
          break;
      }
    });
  }

  /// Stage 2C.3: the glare policy for the live session, created lazily.
  ///
  /// Roles come from the caller/callee asymmetry that already exists in the
  /// call state (`ActiveCall.outgoing`) - it is complementary by construction,
  /// stable for the whole call, and needs NO server protocol change. Switching
  /// to per-user keys via the already-relayed `from_id` is a follow-up once our
  /// own user id is plumbed into CallState.
  PerfectNegotiation get _negotiationPolicy {
    final existing = _negotiation;
    if (existing != null) return existing;
    final outgoing = state?.outgoing ?? false;
    final created = PerfectNegotiation(
      localEndpointKey: outgoing ? 'caller' : 'callee',
      remoteEndpointKey: outgoing ? 'callee' : 'caller',
    );
    dlog(
      'glare policy created: local=${outgoing ? 'caller' : 'callee'} '
      'polite=${created.polite}',
    );
    _negotiation = created;
    return created;
  }

  /// Stage 2C.3: signaling state DERIVED FROM THE ACTUAL DESCRIPTIONS.
  ///
  /// The plugin's `pc.signalingState` field is event-backed and proved
  /// unreliable in the R5.2 harness, so the policy is fed from the real
  /// descriptions instead of that nullable field.
  Future<PnSignalingState> _signalingFor() async {
    final pc = _pc;
    if (pc == null) return PnSignalingState.closed;
    final local = await _safeDesc(pc.getLocalDescription);
    final remote = await _safeDesc(pc.getRemoteDescription);
    if (local == null) return PnSignalingState.stable;
    switch (local.type) {
      case 'offer':
        // A remote offer that arrived after ours is glare: the transport is in
        // have-remote-offer only once it was actually applied.
        return remote?.type == 'offer'
            ? PnSignalingState.haveRemoteOffer
            : PnSignalingState.haveLocalOffer;
      case 'answer':
        return PnSignalingState.stable;
      default:
        return PnSignalingState.stable;
    }
  }

  static Future<RTCSessionDescription?> _safeDesc(
    Future<RTCSessionDescription?> Function() f,
  ) async {
    try {
      return await f();
    } catch (_) {
      // getLocalDescription/getRemoteDescription THROW when nothing is set.
      return null;
    }
  }

  /// Stage 2C.3: executes the restart ON THE EXISTING PeerConnection.
  ///
  /// Tracks are never re-created and camera/mute state is untouched: an ICE
  /// restart is an ICE operation. Every async hop re-checks epoch, callId and
  /// the transport identity, so a late continuation can never drive a new call.
  Future<void> _performIceRestart(int restartNumber) async {
    final cur = state;
    final pc = _pc;
    final epoch = _epoch;
    final callId = cur?.callId;
    if (cur == null || pc == null || callId == null) {
      _recovery.onIceRestartCompleted(
        restartNumber: restartNumber,
        callId: callId ?? '',
        epoch: epoch,
        succeeded: false,
      );
      return;
    }
    // §2C.4g: serialise with the camera/quality renegotiation. Two local
    // offers at once would break glare arbitration and the answer completer.
    if (_renegoLock) {
      dlog(
        'ICE restart #$restartNumber skipped: renegotiation already in flight',
      );
      _recovery.onIceRestartCompleted(
        restartNumber: restartNumber,
        callId: callId,
        epoch: epoch,
        succeeded: false,
      );
      return;
    }
    _renegoLock = true;
    _renegoWait = Completer<bool>();
    dlog('ICE restart #$restartNumber on the existing transport');
    var ok = false;
    try {
      // The helper applies the offer with setLocalDescription and then sends
      // the APPLIED description, so the peer receives the NEW ICE generation.
      ok = await _renegotiateVideo(callId, iceRestart: true);
    } catch (e) {
      dlog('ICE restart #$restartNumber failed: $e');
      ok = false;
    } finally {
      _renegoWait = null;
      _renegoLock = false;
    }

    // Every await above can outlive the call. A result for a transport or call
    // that has since been replaced must never be reported as recovery.
    final sameSession =
        identical(pc, _pc) && _epoch == epoch && state?.callId == callId;
    if (!sameSession) {
      dlog('ICE restart #$restartNumber result discarded: session changed');
      return;
    }
    final decision = _recovery.onIceRestartCompleted(
      restartNumber: restartNumber,
      callId: callId,
      epoch: epoch,
      succeeded: ok,
    );
    if (ok) {
      // Still optimistic: only the transport event confirms the recovery.
      _startRecoveryTimer();
    } else if (decision.action == RecoveryAction.endCall) {
      unawaited(_endForLinkLoss());
    }
  }

  /// DEBUG-ONLY (§reconnect): feed a synthetic transport state into the REAL
  /// link-loss machine.
  ///
  /// Why this exists: verifying the grace period by "turning the WiFi off"
  /// proves nothing on a single machine - signaling rides loopback
  /// (127.0.0.1:8443) and media rides a HOST candidate, which survives via
  /// the virtual adapter (172.19.0.1 / happ-xray), so the call never drops.
  /// This hook makes the scenario deterministic and repeatable.
  ///
  /// Scoped exactly like the real timer: epoch + callId are captured and
  /// re-checked, so a pending simulation can never finish a DIFFERENT call.
  void debugSimulateLinkState({
    required LinkState link,
    Duration? recoverAfter,
  }) {
    final cur = state;
    if (cur == null || cur.phase != CallPhase.active) {
      _notice('Симуляция обрыва — только в активном звонке');
      dlog('DEBUG link simulation ignored: no active call');
      return;
    }
    final epoch = _epoch;
    final callId = cur.callId;
    _debugLinkTimer?.cancel();
    dlog(
      'DEBUG link simulation: $link '
      '(recoverAfter=${recoverAfter?.inSeconds ?? '-'}s)',
    );
    // Say what the user is about to see: the buttons deliberately break the
    // call, and an unexplained hangup reads as a bug.
    if (recoverAfter != null) {
      _notice('Симуляция: обрыв ${recoverAfter.inSeconds} с — связь вернётся');
    } else if (link == LinkState.failed || link == LinkState.closed) {
      _notice('Симуляция: сброс связи — звонок завершится сразу');
    } else {
      _notice(
        'Симуляция: обрыв без восстановления — звонок завершится через '
        '${_recovery.grace.inSeconds} с',
      );
    }
    _onLinkState(switch (link) {
      LinkState.connected =>
        RTCPeerConnectionState.RTCPeerConnectionStateConnected,
      LinkState.connecting =>
        RTCPeerConnectionState.RTCPeerConnectionStateConnecting,
      LinkState.disconnected =>
        RTCPeerConnectionState.RTCPeerConnectionStateDisconnected,
      LinkState.failed => RTCPeerConnectionState.RTCPeerConnectionStateFailed,
      LinkState.closed => RTCPeerConnectionState.RTCPeerConnectionStateClosed,
    });
    if (recoverAfter == null) return;
    _debugLinkTimer = Timer(recoverAfter, () {
      if (epoch != _epoch || state?.callId != callId) {
        dlog('DEBUG simulated recovery ignored: another call is live');
        return;
      }
      dlog('DEBUG simulated recovery');
      _onLinkState(RTCPeerConnectionState.RTCPeerConnectionStateConnected);
    });
  }

  /// Ends the live call because the transport is gone: the user is told WHY
  /// and the reason is logged (every teardown is attributable from now on).
  Future<void> _endForLinkLoss() async {
    final cur = state;
    if (cur == null || cur.phase != CallPhase.active) return;
    // SINGLE OWNER: tell the controller the call is over BEFORE any teardown,
    // so a late ICE event can never restart recovery on a dead session.
    _recovery.onCallEnded(reason: 'media recovery gave up');
    _tearingDown = true;
    // §2C.4l: a link-loss end must never be reported as a plain hangup.
    _endInitiator ??= 'local';
    _endReason ??= 'link-loss';
    _reconnectTimer?.cancel();
    _reconnectTimer = null;
    _debugLinkTimer?.cancel();
    _debugLinkTimer = null;
    dlog('call ended: reason=link-loss');
    _notice('Соединение потеряно');
    await hangup();
  }

  /// Remote track arrival (§17, §20, §21): never drop, never reuse the
  /// local renderer, never recreate renderers per event.
  Future<void> _onTrack(RTCTrackEvent ev) async {
    final track = ev.track;
    dlog(
      'onTrack kind=${track.kind} id=${track.id} '
      'enabled=${track.enabled} streams=${ev.streams.length}',
    );
    try {
      var remote = _remoteStream;
      if (remote == null) {
        if (ev.streams.isNotEmpty) {
          remote = ev.streams.first;
          dlog('remote stream from event');
        } else {
          remote = await createLocalMediaStream('grchat-remote');
          dlog('remote stream created locally (no event stream)');
        }
        _remoteStream = remote;
      }
      final known = remote.getTracks().any((t) => t.id == track.id);
      if (!known) {
        try {
          await remote.addTrack(track);
        } catch (_) {
          // Already attached natively; binding below is what matters.
        }
      }
      _remoteR?.srcObject ??= remote;
      if (track.kind == 'video') {
        _remoteVideoArrived = true;
        // The video track can ride its OWN msid (late camera enable binds
        // a fresh gUM stream, the SDP then carries that id), so the renderer
        // must point at the stream that actually holds the video track —
        // the old audio stream's native video_tracks() stays empty and the
        // texture stays black even while the engine decodes frames.
        try {
          final vs = ev.streams.isNotEmpty ? ev.streams.first : remote;
          _remoteR?.srcObject = vs;
          dlog(
            'remote video rebind to stream '
            '${vs.id} (late track ${track.id})',
          );
        } catch (e) {
          dlog('remote video rebind failed: $e');
        }
        state = state?.copyWith(remoteVideo: true);
      } else {
        state = state?.copyWith();
      }
      _logStatsSnapshot('ontrack-${track.kind}');
    } catch (e) {
      dlog('onTrack failed: $e');
    }
  }

  // --- Adaptive send quality (P2P) ------------------------------------------
  // The camera is captured once at the best mode it offers (1080p/60 asked
  // for). What is SENT is steered by a tier ladder (eco 540p30 ... max
  // 1080p60): a call starts at 720p30, climbs while the link AND the CPU
  // keep up, and steps back down when they do not. See quality_tier.dart.

  /// How often the link is sampled.
  static const _qualityPeriod = Duration(seconds: 3);

  QualityController? _quality;
  Timer? _qualityTimer;
  bool _qualityBusy = false;
  RTCRtpSender? _audioSender;

  /// Logged "no outgoing video" state (once per stall episode).
  bool _qualityStallLogged = false;

  /// Real capture height, learned from the sent frames (see _qualityTick).
  /// 0 = not known yet: no downscale is applied until it is.
  int _captureHeight = 0;
  int _cameraFpsCap = 0;

  /// Guard against double camera/mic switch taps (one native open at a
  /// time; declines land as notices, not silent drops).
  Object? _switchOwner;
  bool get _switchBusy => _switchOwner != null;

  // A native replacement can still be waiting when teardown begins. Retire
  // its temporary capture immediately and leave a late callback nothing to do.
  final _pendingCaptures = Set<MediaStream>.identity();

  Future<void> _releasePending(MediaStream? stream, String reason) async {
    if (stream != null && _pendingCaptures.remove(stream)) {
      await _releaseStream(stream, reason);
    }
  }

  /// The low-fps banner shows ONCE per call (§switch-banner): reset at
  /// quality start, set when the notice fires.
  bool _capNoticeShownForCall = false;

  /// No learning before this moment (stats may lag a source switch).
  DateTime _learnHoldUntil = DateTime.fromMillisecondsSinceEpoch(0);

  /// Learning reset core for the mid-call device switch (§switch-camera):
  /// the fps ceiling (plus its UI chip), the learned capture height and
  /// the tier hold all start over for the new capture. Public for tests;
  /// [switchCamera] routes through it.
  void resetCaptureLearning() {
    _fpsCap.reset();
    if (_cameraFpsCap != 0) _cameraFpsCap = 0;
    _captureHeight = 0;
    _holdLearning();
  }

  @visibleForTesting
  int get cameraFpsCapValue => _cameraFpsCap;

  @visibleForTesting
  int get captureHeightValue => _captureHeight;

  /// Test hook: pre-teach the learning fields (the reset contract must be
  /// observable without a live camera).
  @visibleForTesting
  void debugLearnCapture({required int capFps, required int height}) {
    _cameraFpsCap = capFps;
    _captureHeight = height;
  }

  /// Camera fps ceiling (§capture-fps): learned from InputFramesPerSecond;
  /// 0 = the tier fps stands. Floors every tier's maxFramerate and surfaces
  /// in the media-area chip: a 15 fps camera keeps the resolution ladder
  /// but nothing can make motion smoother - visible, not implied.
  final FpsCapLearn _fpsCap = FpsCapLearn();

  void _holdLearning() =>
      _learnHoldUntil = DateTime.now().add(_qualityPeriod * 2);

  /// Start (or re-apply) quality control once the connection is up. Idempotent:
  /// "connected" can fire again after an ICE restart.
  void _startQuality() {
    _applyAudio();
    if (_videoSender == null) return; // audio-only call
    final now = DateTime.now();
    _quality = _quality ?? QualityController(startedAt: now);
    // Re-arm the warmup clock on a fresh connected (e.g. after ICE restart:
    // the bandwidth estimate starts over at its dummy value).
    _quality!.markConnected(now);
    _capNoticeShownForCall = false;
    _applyTier();
    _qualityTimer ??= Timer.periodic(_qualityPeriod, (_) => _qualityTick());
  }

  void _stopQuality() {
    _qualityTimer?.cancel();
    _qualityTimer = null;
    _quality = null;
    _qualityBusy = false;
    _qualityStallLogged = false;
    ref.read(cameraCapBannerProvider.notifier).hide();
    _audioSender = null;
    _captureHeight = 0;
    _fpsCap.reset();
    if (_cameraFpsCap != 0) {
      _cameraFpsCap = 0;
    }
    _learnHoldUntil = DateTime.fromMillisecondsSinceEpoch(0);
  }

  Future<void> _qualityTick() async {
    final pc = _pc;
    final q = _quality;
    if (_qualityBusy || pc == null || q == null) return;
    if (state?.phase != CallPhase.active) return;
    _qualityBusy = true;
    try {
      final m = LinkMetrics.fromReports(await pc.getStats());
      // Learn the camera's real height. getSettings() on desktop only echoes
      // the REQUESTED mode, but a SENT frame is never taller than the
      // captured one, so the largest height seen can only under-estimate
      // (harmless: it converges upward as the encoder ramps up), never
      // over-estimate. Screen frames are excluded, and just after a share
      // toggle the stats may still describe the other source.
      final fh = m.frameHeight;
      if (fh != null &&
          _screen == null &&
          !DateTime.now().isBefore(_learnHoldUntil) &&
          fh.round() > _captureHeight) {
        _captureHeight = fh.round();
        dlog('capture height learned: ${_captureHeight}p');
        await _applyTier();
      }
      // Camera fps ceiling (§capture-fps): the capture-side fps is the one
      // truth about a hardware/driver ceiling - the encoder OUTPUT fps can
      // dip under bandwidth adaptation (limitation != none), the capture
      // number cannot. Two stable ticks before a commit: a startup
      // transient never floors the tier. NOTE: qualityLimitationReason is
      // the STRING 'none' when free - 2026-10-13 00:51 live call proved the
      // null-only check silently disabled the whole learning.
      final noLimit =
          m.limitation == null ||
          m.limitation!.isEmpty ||
          m.limitation == 'none';
      final observedFps = sanitizeObservedFps(
        m.inputFps > 0
            ? m.inputFps
            : (noLimit ? (m.framesPerSecond ?? 0) : -1.0),
      );
      final capBefore = _fpsCap.cap;
      if (observedFps >= 0) {
        _fpsCap.update(observedFps, tierFps: q.tier.fps);
      } else {
        _fpsCap.reset();
      }
      if (_fpsCap.cap != capBefore) {
        // Sticky floor: flicker within ±1 fps of the committed value (the
        // 00:59 live call alternated 10<->11 every few ticks) does not
        // churn the tier apply or flap the UI chip - only a real move
        // (>1 fps) rewrites the floor.
        final raw = _fpsCap.cap;
        if ((raw - _cameraFpsCap).abs() <= 1) {
          _fpsCap.cap = _cameraFpsCap; // keep the learner on the sticky value
        } else {
          _cameraFpsCap = raw;
          dlog(
            _cameraFpsCap > 0
                ? 'camera fps cap: $_cameraFpsCap - tier fps ceiling floored at '
                      'the capture rate, resolution ladder still applies'
                : 'camera fps cap released (${q.tier.name} fps restored)',
          );
          await _applyTier();
          // Low-fps banner (§switch-banner): ONCE per call, local video
          // only, not during a share. The alternative-camera count picks
          // the text variant; pure decision, no UI coupling.
          if (_cameraFpsCap > 0 && !_capNoticeShownForCall) {
            final v = state;
            final videoOn = v?.video == true && v!.cameraOff == false;
            final alternatives = (await MediaPrefs.cameras()).length > 1;
            if (shouldShowCameraCapNotice(
              capFps: _cameraFpsCap,
              videoOn: videoOn,
              sharing: _screen != null,
              alreadyShown: _capNoticeShownForCall,
              hasOtherCameras: alternatives,
            )) {
              _capNoticeShownForCall = true;
              ref
                  .read(cameraCapBannerProvider.notifier)
                  .show(
                    CameraCapBanner(
                      capFps: _cameraFpsCap,
                      withSettingsButton: alternatives,
                    ),
                  );
            }
          }
        }
      }
      final changed = q.update(m, DateTime.now());
      if (changed != null) {
        dlog(
          'video tier -> $changed '
          '(avail=${m.availableOutKbps?.round()}kbps '
          'rtt=${m.rttMs?.round()}ms loss=${m.lossPct?.toStringAsFixed(1)}% '
          'limit=${m.limitation})',
        );
        await _applyTier();
      }
      // One diagnostics line per tick (the numbers round to integers; a
      // missing value prints as '-').
      String n(Object? v) =>
          v is double ? v.round().toString() : (v?.toString() ?? '-');
      final frameW = m.frameWidth?.round(), frameH = m.frameHeight?.round();
      dlog(
        'quality: tier=${q.tier.name} '
        'avail=${n(m.availableOutKbps)} sent=${n(q.sentKbps)} '
        'fps=${n(m.framesPerSecond)} '
        'frame=${(frameW != null && frameH != null && frameW > 0 && frameH > 0) ? '${frameW}x$frameH' : '-'} '
        'rtt=${n(m.rttMs)} '
        'loss=${m.lossPct?.toStringAsFixed(1) ?? '-'}% '
        'limit=${m.limitation ?? '-'}',
      );
      if (q.videoStalled && !_qualityStallLogged) {
        _qualityStallLogged = true;
        dlog('quality: no outgoing video (bytes frozen) — tier control paused');
      } else if (!q.videoStalled) {
        _qualityStallLogged = false;
      }
      // Remote camera off (§remote-mute): the peer's camera being off (or a
      // dead link) freezes OUR inbound counters while the renderer keeps the
      // last frame — a frozen black tile that looks like a live screen. No
      // mute event exists on this plugin build, so the counters decide: flip
      // remoteVideo off to show the avatar again, and back on when frames
      // resume.
      if (_remoteVideoWatch.update(
        inboundBytes: m.inboundVideoBytes,
        expectVideo: state?.remoteVideo == true,
      )) {
        final gone = _remoteVideoWatch.gone;
        state = state?.copyWith(remoteVideo: !gone);
        dlog(
          gone
              ? 'remote video gone: no inbound video for '
                    '${_remoteVideoWatch.staleTicks} ticks - showing the avatar'
              : 'remote video back: inbound video flowing again',
        );
      }
      final lowFps = q.consumeLowFpsWarning();
      if (lowFps != null) dlog(lowFps);
    } catch (e) {
      dlog('quality tick failed: $e');
    } finally {
      _qualityBusy = false;
    }
  }

  /// Push the current tier into the video sender. Best effort: a platform
  /// that rejects setParameters keeps WebRTC's own adaptation, the call
  /// itself is never affected.
  Future<void> _applyTier() async {
    final sender = _videoSender;
    final q = _quality;
    if (sender == null || q == null) return;
    try {
      final p = sender.parameters;
      final enc = p.encodings;
      if (enc == null || enc.isEmpty) {
        dlog('tier apply skipped: no encodings');
        return;
      }
      // A shared screen is not camera-sized: never downscale it by a
      // camera-derived factor, and keep text sharp over smooth motion.
      final sharing = _screen != null;
      final tp = tierParams(
        q.tier,
        captureHeight: sharing ? 0 : _captureHeight,
        captureFps: sharing ? 0 : _cameraFpsCap.toDouble(),
      );
      for (final e in enc) {
        e.maxBitrate = tp.maxBitrate;
        e.maxFramerate = tp.maxFramerate;
        e.scaleResolutionDownBy = tp.scaleDownBy;
      }
      p.degradationPreference = sharing
          ? RTCDegradationPreference.MAINTAIN_RESOLUTION
          : RTCDegradationPreference.BALANCED;
      final ok = await sender.setParameters(p);
      dlog(
        'video tier ${q.tier} scale=${tp.scaleDownBy.toStringAsFixed(2)} '
        'fps<=${tp.maxFramerate} camfps=${_cameraFpsCap > 0 ? _cameraFpsCap : '-'} '
        'applied=$ok',
      );
    } catch (e) {
      dlog('video tier apply failed: $e');
    }
  }

  /// Audio send ceiling matching the Opus fmtp we negotiate (sdp_tuning).
  Future<void> _applyAudio() async {
    final sender = _audioSender;
    if (sender == null) return;
    try {
      final p = sender.parameters;
      final enc = p.encodings;
      if (enc == null || enc.isEmpty) return;
      for (final e in enc) {
        e.maxBitrate = opusSenderMaxBitrate;
      }
      final ok = await sender.setParameters(p);
      dlog('audio cap ${opusSenderMaxBitrate ~/ 1000}kbps applied=$ok');
    } catch (e) {
      dlog('audio cap failed: $e');
    }
  }

  /// Camera/mic capture. flutter_webrtc on desktop has no per-device
  /// capability query and drivers open "whatever they can", so the probe
  /// asks candidate profiles one by one, reads the REAL result (frames via
  /// a temporary renderer), keeps the best capture and frees the rest. The
  /// winner is recommended to the tier logic as the device's actual mode
  /// (capture height from the driver, not guessed).
  Future<MediaStream> _openLocalMedia(bool video) async {
    // Echo cancellation, noise suppression and auto gain stay on; the
    // high-pass filter removes desk/fan rumble that costs bits and clarity.
    final audio = await _micConstraints();
    if (!video) {
      return navigator.mediaDevices.getUserMedia({
        'audio': audio,
        'video': false,
      });
    }
    // Call start: microphone and camera ride one stream. A null ladder
    // result (device busy in another instance, or nothing delivered
    // frames) does NOT downgrade the CALL to audio: the call type is the
    // one the user dialled (§call-type) and the m-line is kept by a
    // placeholder transceiver in [_addLocal] - the camera attaches later
    // through replaceTrack.
    final s = await _captureCamera(audio);
    if (s == null) {
      dlog('camera unavailable at dial, keeping the video call');
      _captureMissingAtStart = true;
      return navigator.mediaDevices.getUserMedia({
        'audio': audio,
        'video': false,
      });
    }
    if (s.getAudioTracks().isNotEmpty) return s;
    // The camera is fine but the microphone did not come along (a device
    // error on the audio side). Throwing the capture away here would
    // downgrade a WORKING camera for a broken mic - open the mic alone
    // and adopt the verified video track into that stream.
    dlog('microphone missing from the capture, opening it alone');
    try {
      final a = await navigator.mediaDevices.getUserMedia({
        'audio': audio,
        'video': false,
      });
      for (final t in s.getVideoTracks()) {
        await a.addTrack(t);
      }
      await s.dispose();
      return a;
    } catch (e) {
      dlog('microphone open failed too: $e');
      for (final t in s.getTracks()) {
        try {
          await t.stop();
        } catch (_) {}
      }
      await s.dispose();
      return navigator.mediaDevices.getUserMedia({
        'audio': true,
        'video': false,
      });
    }
  }

  /// The user-picked (or default-resolved) microphone. A stale pick (e.g.
  /// NVIDIA Broadcast was closed) falls back to the platform default
  /// silently: an exact-miss must not take the whole call down.
  ///
  /// Plugin grammar (§discoveries 2026-10-13): the AUDIO input device is
  /// matched by the legacy optional/[{sourceId}] values of
  /// SanitizeDeviceIdFromAudioBuffers; `deviceId` (plain-string) only
  /// selects the PLAYBACK (speaker) output, and a `{'exact': N}` map is
  /// ignored everywhere - before this fix the pick was cosmetic and the
  /// capture always opened RecordingDevice(0).
  Future<Map<String, dynamic>> _micConstraints({String? overrideMicId}) async {
    final audio = <String, dynamic>{
      'echoCancellation': true,
      'noiseSuppression': true,
      'autoGainControl': true,
      'highpassFilter': true,
    };
    final micId = overrideMicId ?? await MediaPrefs.resolveMicId();
    if (micId != null && micId.isNotEmpty) {
      audio['optional'] = [
        {'sourceId': micId},
      ];
    }
    return audio;
  }

  /// The device the plugin ACTUALLY opened at the last successful camera
  /// capture (getSettings().deviceId - not an echo). The camera switch
  /// skips itself when the requested device is already live.
  String _openedCameraId = '';

  /// A named choice made during this call must also be exact after camera-off.
  String? _selectedCameraId;

  /// The call was STARTED as a video call but no local capture could be
  /// opened (device busy / wedged driver). The m-line survives as a
  /// placeholder (§call-type), so the UI must show the camera-off state
  /// and invite a late enable instead of pretending the call is audio.
  bool _captureMissingAtStart = false;

  /// Stops every track, disposes the stream and logs the release. Video
  /// tracks log as `camera released: label=...`, audio-only streams as
  /// `microphone released: label=...` - so a swap shows perfect
  /// opened/released pairing in the desktop log (§camera-release). The
  Future<void> _releaseStream(MediaStream? s, String what) async {
    if (s == null) return;
    final video = s.getVideoTracks().toList();
    final audio = s.getAudioTracks().toList();
    final lab = video.isNotEmpty
        ? video.first.label
        : (audio.isNotEmpty ? audio.first.label : '-');
    final kindTag = video.isNotEmpty ? 'camera' : 'microphone';
    for (final t in s.getTracks()) {
      try {
        await t.stop();
      } catch (_) {}
    }
    try {
      await s.dispose();
    } catch (_) {}
    if (video.isNotEmpty || audio.isNotEmpty) {
      dlog('$kindTag released: label=$lab ($what)');
    }
  }

  /// Open the camera ONLY (no audio) through the probe ladder. Used by
  /// [_openLocalMedia] with the mic constraints attached, and alone for a
  /// late camera enable mid-call ([enableCamera]) / the mid-call device
  /// switch ([switchCamera]). Returns null when the camera cannot deliver:
  /// another grchat instance owns it (CameraLock), every profile is
  /// refused, the last-resort open throws, or - with a [deviceId] override
  /// (device switch) - the plugin opened a DIFFERENT device than asked
  /// (never trade a live call onto an unplanned camera), or the override
  /// had no VERIFIED profile at all (no blind fallback for switches).
  /// `keepLockOnFail` keeps the CameraLock on total failure - the switch
  /// callers already own it for the whole call; releasing it mid-call
  /// would let the second instance steal the device. Callers decide the
  /// fallback otherwise; the lock is held for the whole call on success.
  Future<MediaStream?> _captureCamera(
    Map<String, dynamic>? audio, {
    String? deviceId,
    bool keepLockOnFail = false,
    bool allowOtherDevices = false,
  }) async {
    // Target: an explicit override (device switch) wins; otherwise the
    // preference chain - stale picks quietly reset inside resolveCameraId,
    // 'auto' = the first PHYSICAL camera (virtual devices are not the
    // default any more).
    final owner = _cameraOwner;
    bool cancelled() => !identical(owner, _cameraOwner) || _tearingDown;
    final camId = deviceId ?? await MediaPrefs.resolveCameraId();
    if (cancelled()) return null;
    // [allowOtherDevices] is the «Автоматически» choice: the user named no
    // device, so landing on another working one is the POINT of the pick -
    // unlike a named device, which must never be traded for another one.
    final explicitTarget =
        deviceId != null && deviceId.isNotEmpty && !allowOtherDevices;

    // Avoid even probing the default camera when Windows has already
    // enumerated a complete list without this particular device.
    if (_windowsInput && explicitTarget) {
      final present = await _listedInput('videoinput', deviceId);
      if (cancelled()) return null;
      if (present == false) {
        _cameraBlock = CameraBlock.none;
        dlog('camera switch refused: requested input no longer listed');
        return null;
      }
    }

    // Cross-process arbitration (§camera-busy): the CameraLock means ANOTHER
    // grchat window is already streaming from a camera. Touching ANY device
    // here is what kills calls: on 2026-10-14 the second window's walk opened
    // `Camera (NVIDIA Broadcast)` - the very device the first window was
    // streaming - and 56 ms later the peer's ICE dropped and its call ended.
    // The lock has no per-device granularity, so "try another camera" here is
    // a guess that usually picks the busy one. Therefore: nothing is opened,
    // the caller keeps the video call and tells the user why (§call-type).
    // The walk below is for FOREIGN holders (NVIDIA Broadcast holding the
    // physical camera) - those only bite when we own the lock.
    if (!CameraLock.acquire(owner: owner)) {
      dlog(
        'camera busy (another grchat instance owns it) - no device is touched',
      );
      _cameraBlock = CameraBlock.anotherInstance;
      return null;
    }
    _cameraBlock = CameraBlock.none;

    final first = await _tryCameraDevice(
      camId,
      audio,
      expect: explicitTarget ? deviceId : null,
    );
    if (cancelled()) {
      await _releaseStream(first.stream, 'cancelled camera open');
      return null;
    }
    if (first.stream != null) {
      _applyCaptureHeight(first.height);
      return first.stream;
    }
    // Nothing delivered and no other window is involved: a foreign holder
    // (or a wedged driver) is the honest explanation for the failure.
    if (_cameraBlock != CameraBlock.permissions) {
      _cameraBlock = CameraBlock.deviceDead;
    }

    // A device switch MUST NOT land on another camera or on the blind
    // fallback: its job is a VERIFIED capture of the named device - all
    // candidates refused means the device is unavailable (or wedged by
    // another holder, e.g. the NVIDIA Broadcast app holds the physical
    // camera), and the old capture stays live (§switch-camera failure
    // contract).
    if (explicitTarget) {
      if (keepLockOnFail) {
        dlog(
          'camera switch: no verified profile for $deviceId - switch '
          'aborted, the lock stays with this instance',
        );
      } else {
        CameraLock.release(owner: owner);
        dlog('camera switch: no verified profile for $deviceId');
      }
      return null;
    }

    // CALL START ONLY (§dial-camera-walk): the resolved camera delivered
    // nothing - a wedged driver, a foreign holder, or a dead default. A
    // video call must not die on that: walk the other cameras and take the
    // first that REALLY delivers frames, then persist it, so the next call
    // starts on a working device instead of rediscovering the same dead
    // one.
    for (final alt in await _otherCameras(camId)) {
      if (cancelled()) return null;
      dlog('camera walk: trying ${alt.label}');
      final r = await _tryCameraDevice(alt.id, audio, quick: true);
      if (cancelled()) {
        await _releaseStream(r.stream, 'cancelled camera walk');
        return null;
      }
      if (r.stream != null) {
        dlog('camera walk: using ${alt.label}');
        // During a live switch Settings commits only after replaceTrack.
        if (deviceId == null) await MediaPrefs.setCameraDeviceId(alt.id);
        _applyCaptureHeight(r.height);
        return r.stream;
      }
    }

    // Last resort: ask with NO sourceId at all. Sometimes a device that
    // refuses a targeted `optional/[{sourceId}]` open happily as the
    // platform default, so the ask stays classic (an ask with the same
    // mandatory min that starved the ladder would starve here too). It is
    // PROBED like any other candidate - a capture without frames is a
    // black video track, worse than no track (§call-type keeps the m-line
    // anyway).
    if (cancelled()) return null;
    dlog('camera: no profile delivered frames, falling back');
    try {
      final constraints = <String, dynamic>{
        'video': _videoProfile(null, 1280, 720, 30),
      };
      if (audio != null) constraints['audio'] = audio;
      final stream = await navigator.mediaDevices.getUserMedia(constraints);
      if (stream.getVideoTracks().isEmpty || cancelled()) {
        await _releaseStream(stream, 'fallback without a video track');
        if (!keepLockOnFail) CameraLock.release(owner: owner);
        dlog('camera fallback: no video track in the default open');
        return null;
      }
      final vtrack = stream.getVideoTracks().first;
      final st = vtrack.getSettings();
      final opened = (st['deviceId'] ?? '').toString();
      final probe = await _firstFrameProbe(stream);
      if (cancelled() || !probe.frameArrived) {
        await _releaseStream(stream, 'fallback delivered no frames');
        if (!keepLockOnFail) CameraLock.release(owner: owner);
        dlog('camera fallback: open ok, no frames');
        return null;
      }
      _openedCameraId = opened;
      dlog(
        'camera opened: label=${vtrack.label}, requested=1280x720@30, '
        'source=fallback, device=$opened, '
        'real=${probe.width}x${probe.height}',
      );
      _applyCaptureHeight(probe.height);
      return stream;
    } catch (e) {
      final block = classifyCaptureError(e.toString());
      if (block == CameraBlock.permissions) _cameraBlock = block;
      if (!keepLockOnFail) {
        CameraLock.release(owner: owner);
      }
      dlog('camera fallback failed: $e');
      return null;
    }
  }

  /// The plugin's video constraint for ONE device at one profile.
  ///
  /// Grammar fact (flutter_media_stream.cc:143-158): the video device is
  /// matched ONLY through the legacy `optional: [{sourceId}]` values; a
  /// top-level `deviceId` ({ideal}/{exact}/plain) is not read for VIDEO and
  /// silently falls back to device index 0. Rate-wise every spelling ended
  /// up in the same single integer in native Create (vs 02:13
  /// mandatory-minFrame and 02:19 ideal control calls - both led to honest
  /// 1080p60 on OBS VC), so the ladder asks `ideal`.
  static Map<String, dynamic> _videoProfile(
    String? camId,
    int w,
    int h,
    int fps,
  ) {
    return <String, dynamic>{
      'width': {'ideal': w},
      'height': {'ideal': h},
      'frameRate': {'ideal': fps},
      if (camId != null && camId.isNotEmpty)
        'optional': [
          {'sourceId': camId},
        ],
    };
  }

  /// Cameras to try after the resolved one delivered nothing: the pure
  /// rescue order lives in [MediaPrefs.walkOrderFrom] (physical first,
  /// capped); this only feeds it the enumerated devices.
  Future<List<({String id, String label})>> _otherCameras(String? used) async {
    final cams = await MediaPrefs.cameras();
    return MediaPrefs.walkOrderFrom(
      cams.map((d) => (id: d.deviceId, label: d.label)).toList(),
      used,
    );
  }

  /// Ladder control after one candidate was rejected. Frames that arrived
  /// but stayed below the ask are a PROFILE problem - the next profile still
  /// gets its turn; an open with no frames at all is a DEVICE-level answer
  /// (wedged driver, a foreign holder, an unplugged camera), and repeating
  /// the sweep on it only burns dial time (each dead open costs the full
  /// probe timeout). Pure so the rule is testable.
  static bool ladderShouldStop({
    required bool frameArrived,
    required int frameless,
    required int budget,
  }) => !frameArrived && frameless >= budget;

  /// Compact device fingerprint for the probe log lines. Windows ids are
  /// 90-character USB paths (`\\?\usb#vid_...`) and several cameras can be
  /// probed in one call, so a line without the device is unreadable when
  /// diagnosing which one delivers nothing. Pure so it is testable.
  static String shortDevice(String? id) {
    final s = (id ?? '').trim();
    if (s.isEmpty) return 'default';
    if (s.length <= 44) return s;
    return '${s.substring(0, 26)}…${s.substring(s.length - 10)}';
  }

  /// Full profile ladder - the honest capture-height sweep (§quality).
  static const _ladderFull = <(int, int, int)>[
    (1920, 1080, 60),
    (1920, 1080, 30),
    (1280, 720, 60),
    (1280, 720, 30),
    (640, 480, 30),
  ];

  /// Walk ladder: top profile plus the classic 720p30. A rescue attempt
  /// needs a working capture, not a perfect profile sweep - the tier logic
  /// scales to whatever the device really delivers.
  static const _ladderQuick = <(int, int, int)>[
    (1920, 1080, 60),
    (1280, 720, 30),
  ];

  /// TRUE capture height for the tier scale: verified by actual frames.
  /// Set unconditionally - a device change may LOWER the capture and the
  /// scale-down must follow the new device, not cling to the old.
  void _applyCaptureHeight(int height) {
    if (height > 0 && height != _captureHeight) {
      _captureHeight = height;
      dlog('capture height from device: ${_captureHeight}p');
    }
  }

  /// One device through the probe ladder: profiles from high to low, each
  /// accepted only when frames really reach a renderer at close to the
  /// asked height (a half-delivered mode is skipped, the rest of the ladder
  /// still gets its turn). [expect] is the id a device switch demands: when
  /// the plugin opened another index the capture is refused and released -
  /// a live call never trades onto an unplanned camera. Returns the
  /// verified stream plus its real capture height (from frames, never from
  /// the ask).
  ///
  /// Frameless budget: an open that delivers NOTHING is a device-level
  /// answer (wedged driver, a foreign holder such as the NVIDIA Broadcast
  /// app, a cable-pulled camera), not a profile problem - hammering the
  /// remaining profiles of such a device only spends the dial time (each
  /// dead open costs the full 1.5 s probe). So the ladder gives up after a
  /// couple of frameless opens, while a device that DOES deliver keeps
  /// getting its full sweep. [quick] (walk rescue) uses the two-profile
  /// ladder and stops at the first frameless open.
  Future<({MediaStream? stream, int height})> _tryCameraDevice(
    String? camId,
    Map<String, dynamic>? audio, {
    String? expect,
    bool quick = false,
  }) async {
    final owner = _cameraOwner;
    bool cancelled() => !identical(owner, _cameraOwner) || _tearingDown;
    final candidates = quick ? _ladderQuick : _ladderFull;
    final framelessBudget = quick ? 1 : 2;
    final dev = shortDevice(camId);
    var frameless = 0;
    for (final c in candidates) {
      if (cancelled()) break;
      MediaStream s;
      try {
        final constraints = <String, dynamic>{
          'video': _videoProfile(camId, c.$1, c.$2, c.$3),
        };
        if (audio != null) constraints['audio'] = audio;
        s = await navigator.mediaDevices.getUserMedia(constraints);
      } catch (e) {
        // The ask was refused outright: the mode does not exist at all, or
        // the OS denied access. Only an explicit denial is remembered, so the
        // notice can name a proven reason (§camera-busy).
        final block = classifyCaptureError(e.toString());
        if (block == CameraBlock.permissions) _cameraBlock = block;
        dlog('camera probe [$dev] ${c.$1}x${c.$2}@${c.$3} refused ($e)');
        continue;
      }
      // getSettings() on desktop echoes the REQUESTED constraints, not the
      // real device mode, and drivers sometimes open a mode they cannot
      // deliver (e.g. ask 1080p30, receive 720p). Accept a candidate only
      // when frames really reach a renderer AND the frame height is close
      // to the ask; a half-delivered mode is skipped so the ladder can try
      // the rest (640p60/30 etc).
      if (cancelled() || s.getVideoTracks().isEmpty) {
        await _releaseStream(s, 'cancelled or empty camera probe');
        continue;
      }
      final probe = await _firstFrameProbe(s);
      if (cancelled()) {
        await _releaseStream(s, 'stale camera probe');
        break;
      }
      if (probe.frameArrived && probe.height >= c.$2 * 0.8) {
        // HONEST device log (§lessons 2026-10-13): 'pick=' used to print
        // the USER'S REQUEST while the plugin silently opened device 0 -
        // that misread cost us a week of chasing the wrong cause. The
        // getSettings().deviceId on this plugin is NOT an echo: it is the
        // ACTUALLY opened device (the matched sourceId, or the device-0
        // fallback re-assigned inside the plugin before being echoed).
        // track.label on this plugin is the random track id, still in the
        // spec line for traceability.
        final st = s.getVideoTracks().first.getSettings();
        final opened = (st['deviceId'] ?? '').toString();
        final lab = s.getVideoTracks().first.label;
        final source = expect != null
            ? 'explicit'
            : (camId != null && camId.isNotEmpty ? 'walk' : 'auto');
        dlog(
          'camera opened: label=$lab, requested=${c.$1}x${c.$2}@${c.$3}, '
          'source=$source, device=$opened, real=${probe.width}x${probe.height}',
        );
        if (expect != null && opened != expect) {
          // A switch must not trade the live call onto an unplanned
          // camera: the plugin fell back to another index.
          dlog('camera switch refused: opened $opened != wanted $expect');
          await _releaseStream(s, 'switch target mismatch');
          return (stream: null, height: 0);
        }
        if (expect != null && _windowsInput) {
          final listed = await _listedInput('videoinput', expect);
          if (cancelled() || listed == false) {
            await _releaseStream(s, 'camera input disappeared');
            return (stream: null, height: 0);
          }
        }
        _openedCameraId = opened;
        return (stream: s, height: probe.height);
      }
      if (probe.frameArrived) {
        // Frames, but below the ask: this device works, so the next
        // profile still gets its turn.
        frameless = 0;
        dlog(
          'camera probe [$dev] ${c.$1}x${c.$2}@${c.$3}: frames are '
          '${probe.width}x${probe.height}, below the ask — skipping',
        );
      } else {
        frameless++;
        dlog('camera probe [$dev] ${c.$1}x${c.$2}@${c.$3}: open ok, no frames');
      }
      // Rejected candidate: the grabber must REALLY stop (not just be
      // disposed) or the camera light stays on and other apps are locked
      // out (§camera-release).
      await _releaseStream(s, 'probe ${c.$1}x${c.$2}@${c.$3} rejected');
      if (ladderShouldStop(
        frameArrived: false,
        frameless: frameless,
        budget: framelessBudget,
      )) {
        dlog(
          'camera [$dev]: no frames from this device ($frameless opens) - '
          'device-level failure, not a profile one',
        );
        break;
      }
    }
    return (stream: null, height: 0);
  }

  /// Attaches a temporary renderer and waits for the first frame: the only
  /// trustworthy proof that the camera actually delivers this profile.
  Future<({bool frameArrived, int width, int height})> _firstFrameProbe(
    MediaStream stream,
  ) async {
    final gotOne = Completer<int>();
    RTCVideoRenderer? r;
    try {
      r = RTCVideoRenderer();
      r.onFirstFrameRendered = () {
        if (!gotOne.isCompleted) gotOne.complete(1);
      };
      await r.initialize();
      r.srcObject = stream;
      final timer = Timer(const Duration(milliseconds: 1500), () {
        if (!gotOne.isCompleted) gotOne.complete(0);
      });
      final v = await gotOne.future;
      timer.cancel();
      var h = 0;
      var w = 0;
      if (v == 1) {
        for (var i = 0; i < 25 && h == 0; i++) {
          await Future.delayed(const Duration(milliseconds: 40));
          w = r.videoWidth;
          h = r.videoHeight;
        }
      }
      return (frameArrived: v == 1, width: w, height: h);
    } catch (e) {
      dlog('camera frame probe failed: $e');
      return (frameArrived: false, width: 0, height: 0);
    } finally {
      try {
        await r?.dispose();
      } catch (_) {}
    }
  }

  Future<void> _addLocal(RTCPeerConnection pc, bool video) async {
    _local = await _openLocalMedia(video);
    final tracks = _local!.getTracks();
    dlog(
      'getUserMedia audio=${_local!.getAudioTracks().length} '
      'video=${_local!.getVideoTracks().length}',
    );
    for (final t in tracks) {
      dlog('local track kind=${t.kind} id=${t.id} enabled=${t.enabled}');
      final sender = await pc.addTrack(t, _local!);
      if (t.kind == 'video') _videoSender = sender;
      if (t.kind == 'audio') _audioSender = sender;
    }
    // §call-type (2026-10-13): the peer classifies the incoming call by the
    // offer SDP (`sdp.contains('m=video')` in _prepareIncoming). A video
    // dial whose camera could not be opened produced an audio-only offer,
    // so the callee's card said «Входящий аудиозвонок» for a call the user
    // had placed with video. A sendrecv video transceiver with NO track
    // keeps the m-line negotiated; the camera then lands on this very
    // sender through replaceTrack (no renegotiation, same path as the
    // late enable). In an ANSWER this is legal only when the peer's offer
    // really had a video m-line - an answer may not add media sections.
    if (video && _videoSender == null) {
      final peerOfferedVideo = _pendingOfferSdp?.contains('m=video') ?? true;
      if (peerOfferedVideo) {
        try {
          final t = await pc.addTransceiver(
            kind: RTCRtpMediaType.RTCRtpMediaTypeVideo,
            init: RTCRtpTransceiverInit(
              direction: TransceiverDirection.SendRecv,
            ),
          );
          _videoTransceiver = t;
          _videoSender = t.sender;
          dlog('video m-line kept without a local camera (sendrecv holder)');
        } catch (e) {
          dlog('video m-line holder failed: $e');
        }
      }
    }
    dlog('senders=${(await pc.getSenders()).length}');
    if (_captureMissingAtStart) {
      // The call keeps its video type (m-line holder above); the UI shows
      // the camera-off state and the camera button can attach a capture
      // mid-call. Say so once, in plain words.
      state = state?.copyWith(cameraOff: true);
      _notice('Камера сейчас занята — включите её во время звонка');
    }
    if (video) {
      _localR = RTCVideoRenderer();
      await _localR!.initialize();
      _localR!.srcObject = _local;
    }
    _remoteR = RTCVideoRenderer();
    await _remoteR!.initialize();
  }

  SecureCallBinding? _secure;
  Future<void>? _securePreparing;
  Future<void>? _secureClosing;
  bool _secureConnected = false;
  bool _secureStopping = false;
  Timer? _secureDeadline;

  bool ownsSecure(SecureCallBinding binding) =>
      identical(binding, _secure) && !_secureStopping;

  void _requireSecure(SecureCallBinding binding) {
    if (!ownsSecure(binding) || !binding.trusted || !ref.mounted) {
      throw StateError('Secure call binding changed');
    }
  }

  void _secureLink(RTCPeerConnectionState status) {
    if (_secureStopping || !ref.mounted) return;
    _secureConnected =
        status == RTCPeerConnectionState.RTCPeerConnectionStateConnected;
    if (_secure?.trusted != true ||
        linkStateFor(status) == LinkState.failed ||
        linkStateFor(status) == LinkState.closed) {
      unawaited(_endSecure(failed: true));
      return;
    }
    _showSecureLink();
  }

  void _showSecureLink() {
    final cur = state;
    if (cur == null || cur.phase != CallPhase.active || _secureStopping) return;
    // ICE connectivity alone never confirms the DTLS handshake.
    final ok = _secureConnected && _remoteDescSet && _secure?.trusted == true;
    state = cur.copyWith(
      protection: ok ? CallProtection.connected : CallProtection.establishing,
      linkDown: !ok,
    );
    if (ok) {
      _secureDeadline?.cancel();
      _secureDeadline = null;
      _startQuality();
    } else {
      _secureDeadline ??= Timer(const Duration(seconds: 15), () {
        unawaited(_endSecure(failed: true));
      });
    }
  }

  bool _secureSlot(SecureCallBinding binding) =>
      binding.trusted &&
      _secure == null &&
      state == null &&
      _pc == null &&
      _displaced == null &&
      ref.read(mediaCoordinatorProvider.notifier).requestSlot('secure') ==
          SessionRequest.free;

  Future<void> startSecure(
    SecureCallBinding binding, {
    required bool video,
  }) async {
    if (!_secureSlot(binding)) {
      _notice('Завершите другой разговор или проверьте устройство');
      return;
    }
    _beginSecure(binding, binding.newId(), video, true);
    unawaited(_startRingback());
    await _prepareSecure(binding);
  }

  void _beginSecure(
    SecureCallBinding binding,
    String id,
    bool video,
    bool outgoing,
  ) {
    ensureListening();
    ref.read(callRedialProvider.notifier).clear();
    _secure = binding;
    _callId = id;
    _remoteDescSet = false;
    _secureConnected = false;
    _secureStopping = false;
    state = ActiveCall(
      callId: id,
      peerNick: binding.peerLabel,
      video: video,
      outgoing: outgoing,
      phase: CallPhase.ringing,
      protection: CallProtection.establishing,
    );
    _ringTimer?.cancel();
    _ringTimer = Timer(const Duration(seconds: 50), () {
      if (ownsSecure(binding) && state?.callId == id) {
        _notice('Нет ответа в секретном чате');
        unawaited(_endSecure());
      }
    });
  }

  Future<void> receiveSecure(
    SecureCallBinding binding,
    SecureSignal signal,
  ) async {
    if (!binding.trusted) return;
    if (signal.kind == 'offer') {
      if (!_secureSlot(binding)) return;
      _pendingOfferSdp = signal.sdp;
      _beginSecure(binding, signal.id, signal.sdp!.contains('m=video'), false);
      return;
    }
    if (!ownsSecure(binding) || _callId != signal.id) return;
    if (signal.kind == 'end') {
      await _endSecure(notify: false);
    } else if (signal.kind == 'answer' &&
        state?.outgoing == true &&
        state?.phase == CallPhase.ringing &&
        !_remoteDescSet) {
      try {
        await _securePreparing;
        _requireSecure(binding);
        if (_callId != signal.id || _remoteDescSet) return;
        await _pc!.setRemoteDescription(
          RTCSessionDescription(signal.sdp, 'answer'),
        );
        _requireSecure(binding);
        _remoteDescSet = true;
        await _stopRingback();
        _requireSecure(binding);
        _activateSecure();
      } catch (_) {
        if (ownsSecure(binding)) await _endSecure(failed: true);
      }
    }
  }

  void _activateSecure() {
    _ringTimer?.cancel();
    state = state?.copyWith(
      phase: CallPhase.active,
      cameraOff:
          _captureMissingAtStart || (state!.video && !state!.ringCameraOn),
    );
    _showSecureLink();
    _armStatsTick();
  }

  Future<void> _prepareSecure(SecureCallBinding binding) async {
    if (_securePreparing != null || _secureStopping) return;
    try {
      await (_securePreparing = _negotiateSecure(binding));
    } catch (_) {
      if (ownsSecure(binding)) unawaited(_endSecure(failed: true));
    } finally {
      _securePreparing = null;
    }
  }

  Future<void> _negotiateSecure(SecureCallBinding binding) async {
    _requireSecure(binding);
    // A long ring can outlive an epoch or an account. Refresh the verified
    // pair before opening any device, even when the offer was valid earlier.
    await binding.dm.sync().timeout(const Duration(seconds: 10));
    _requireSecure(binding);
    final cur = state!;
    final pc = _pc = await _newPc(cur.callId);
    _requireSecure(binding);
    await _addLocal(pc, cur.video && cur.ringCameraOn);
    _requireSecure(binding);
    if (!cur.outgoing) {
      await pc.setRemoteDescription(
        RTCSessionDescription(_pendingOfferSdp, 'offer'),
      );
      _remoteDescSet = true;
      _requireSecure(binding);
    }
    final raw = cur.outgoing
        ? await pc.createOffer({})
        : await pc.createAnswer({});
    _requireSecure(binding);
    await pc.setLocalDescription(
      RTCSessionDescription(tuneOpusSdp(raw.sdp ?? ''), raw.type),
    );
    // Non-trickle: no candidates are ever sent via ordinary ice messages.
    final elapsed = Stopwatch()..start();
    while (elapsed.elapsed < const Duration(seconds: 6) &&
        pc.iceGatheringState !=
            RTCIceGatheringState.RTCIceGatheringStateComplete) {
      await Future<void>.delayed(const Duration(milliseconds: 100));
      _requireSecure(binding);
    }
    final sdp = (await pc.getLocalDescription())?.sdp;
    _requireSecure(binding);
    if (sdp == null || cur.video != sdp.contains('m=video')) {
      throw StateError('Secure media unavailable');
    }
    await binding.transmit(cur.callId, cur.outgoing ? 'offer' : 'answer', sdp);
    _requireSecure(binding);
    if (!cur.outgoing) _activateSecure();
  }

  Future<void> leaveSecure(
    SecureCallBinding binding, {
    bool failed = false,
  }) async {
    if (ownsSecure(binding)) await _endSecure(failed: failed);
  }

  Future<void> _endSecure({bool notify = true, bool failed = false}) {
    if (_secureClosing != null) return _secureClosing!;
    final binding = _secure;
    if (binding == null) return Future.value();
    _secureStopping = true;
    dlog(
      'secure end=${failed
          ? "failure"
          : notify
          ? "local"
          : "remote"}',
    );
    _secureDeadline?.cancel();
    _secureDeadline = null;
    _ringTimer?.cancel();
    final id = _callId;
    if (ref.mounted) {
      state = state?.copyWith(
        protection: failed
            ? CallProtection.failed
            : CallProtection.establishing,
      );
      if (failed) {
        _notice(
          binding.trusted
              ? 'Не удалось сохранить защиту. Звонок завершён.'
              : 'Проверьте устройство. Защищённый звонок завершён.',
        );
      }
    }
    // Let an explicit exit finish its MLS notification while capture shuts
    // down independently. Never delay closing the peer connection on the wire.
    final delivery = notify && id != null && binding.trusted
        ? binding
              .transmit(id, 'end')
              .timeout(const Duration(seconds: 3))
              .catchError((_) {})
        : Future<void>.value();
    return _secureClosing = _releaseSecure(delivery);
  }

  Future<void> _releaseSecure(Future<void> delivery) async {
    try {
      // Stop any connected transport immediately. Drain in-flight capture before
      // releasing the camera lock, even when the screen closes during setup.
      try {
        await _pc?.close();
      } catch (_) {}
      try {
        await _securePreparing;
      } catch (_) {}
      await _cleanup();
      await delivery;
    } finally {
      _secure = null;
      _secureClosing = null;
      _secureStopping = false;
    }
  }

  Future<void> startCall({
    String? peerNick,
    String? dmId,
    required bool video,
  }) async {
    if (state != null) return;
    // A pending redial belongs to the previous attempt.
    ref.read(callRedialProvider.notifier).clear();
    final api = ref.read(callApiProvider);
    final name = peerNick ?? 'Группа';
    state = ActiveCall(
      callId: '',
      peerNick: name,
      video: video,
      outgoing: true,
      phase: CallPhase.ringing,
    );
    // Dialling feedback starts with the ring, not with the network.
    unawaited(_startRingback());
    try {
      _pc = await _newPc('');
      await _addLocal(_pc!, video);
      final rawOffer = await _pc!.createOffer({});
      final offer = RTCSessionDescription(
        tuneOpusSdp(rawOffer.sdp ?? ''),
        rawOffer.type,
      );
      await _pc!.setLocalDescription(offer);
      final sdp = (await _pc!.getLocalDescription())?.sdp ?? '';
      dlog('offer ${SdpSummary.parse(sdp)}');
      final callId = await api.offer(peerNick: peerNick, dmId: dmId, sdp: sdp);
      _callId = callId;
      // §2C.4b: the controller was registered by _newPc('') before the server
      // assigned the id. Fill the real one in WITHOUT re-registering, so the
      // recovery session (phase, deadlines, restart budget) is preserved.
      _recovery.bindCallId(callId);
      state = state?.copyWith();
      for (final p in _pendingIce) {
        api
            .ice(
              callId: callId,
              candidate: p['candidate']!,
              sdpMid: p['sdpMid'],
              sdpMLineIndex: p['sdpMLineIndex'],
            )
            .catchError((_) {});
      }
      _pendingIce.clear();
      // refresh state object with real call id
      final cur = state;
      if (cur != null) {
        state = ActiveCall(
          callId: callId,
          peerNick: cur.peerNick,
          video: cur.video,
          outgoing: true,
          dmId: dmId,
          phase: CallPhase.ringing,
        );
        // Unanswered outgoing: stop ringing before the server sweep (60s).
        // Offer redial (§94) instead of a dead-end toast.
        _armUnansweredTimeout(
          callId: callId,
          peerNick: peerNick,
          dmId: dmId,
          video: video,
        );
      }
    } catch (e) {
      await _cleanup();
      rethrow;
    }
  }

  /// Starts the 10s quality sampler; idempotent. Stopped in [_cleanup].
  void _armStatsTick() {
    _statsTimer?.cancel();
    var n = 0;
    _statsTimer = Timer.periodic(const Duration(seconds: 10), (_) {
      final cur = state;
      if (cur == null || cur.phase != CallPhase.active || _pc == null) {
        return;
      }
      unawaited(_logStatsSnapshot('tick-${++n}'));
    });
  }

  /// Unanswered-outgoing watchdog: redial offer (§94) instead of ringing
  /// into the server sweep. Re-armed when a displaced dial-out resurfaces
  /// after a declined/waiting incoming.
  void _armUnansweredTimeout({
    required String callId,
    String? peerNick,
    String? dmId,
    required bool video,
  }) {
    _ringTimer?.cancel();
    _ringTimer = Timer(const Duration(seconds: 50), () async {
      final c = state;
      if (c == null || c.callId != callId || c.phase != CallPhase.ringing) {
        return;
      }
      ref
          .read(callRedialProvider.notifier)
          .offer(
            CallRedial(
              reason: 'Нет ответа',
              peerNick: peerNick,
              dmId: dmId,
              video: video,
            ),
          );
      // Unanswered dial: audible cancel before teardown.
      toneForLocalEnd();
      await hangup();
    });
  }

  Future<void> acceptIncoming() async {
    final cur = state;
    if (cur == null || cur.outgoing) return;
    final binding = _secure;
    if (binding != null) {
      if (cur.phase == CallPhase.ringing) await _prepareSecure(binding);
      return;
    }
    ref.read(callRedialProvider.notifier).clear();
    final api = ref.read(callApiProvider);
    try {
      if (_pc == null) {
        // Dry ring: the microphone/camera start only now, at accept time.
        // The old session (if any) was already ended by the coordinator,
        // so these fields are free — never two live transports (§1).
        // The ring card camera toggle decides whether OUR camera joins:
        // off = answer a video-capable session without local capture
        // (m=video stays negotiated, the later enable reuses it).
        _pc = await _newPc(cur.callId);
        await _addLocal(_pc!, cur.video && cur.ringCameraOn);
        dlog('offer ${SdpSummary.parse(_pendingOfferSdp ?? '')}');
        await _pc!.setRemoteDescription(
          RTCSessionDescription(_pendingOfferSdp ?? '', 'offer'),
        );
        _remoteDescSet = true;
        await _flushRemoteIce();
        if (_remoteVideoArrived) {
          state = state?.copyWith(remoteVideo: true);
        }
      }
      final rawAnswer = await _pc!.createAnswer({});
      final answer = RTCSessionDescription(
        tuneOpusSdp(rawAnswer.sdp ?? ''),
        rawAnswer.type,
      );
      await _pc!.setLocalDescription(answer);
      final sdp = (await _pc!.getLocalDescription())?.sdp ?? '';
      dlog('answer ${SdpSummary.parse(sdp)}');
      await api.answer(callId: cur.callId, accept: true, sdp: sdp);
      _ringTimer?.cancel();
      // Patch the live state instead of writing back the pre-await snapshot:
      // onTrack may have delivered a remote video track meanwhile.
      // §14/§16: an accepted-with-camera-OFF VIDEO call shows its active
      // camera control OFF from the first frame — no flash grey→red. The
      // m=video m-line stays negotiated (§17): enabling later reuses it.
      state = state?.copyWith(
        phase: CallPhase.active,
        // A start without a usable capture keeps the camera-off state
        // (§call-type) even when the ring camera toggle said «on».
        cameraOff: _captureMissingAtStart || (cur.video && !cur.ringCameraOn),
      );
      _armStatsTick();
    } catch (e) {
      await decline();
      rethrow;
    }
  }

  Future<void> decline() async {
    if (_secure != null) return _endSecure();
    final cur = state;
    if (cur == null) return;
    final disp = _displaced;
    _displaced = null;
    try {
      await ref.read(callApiProvider).answer(callId: cur.callId, accept: false);
    } catch (_) {}
    if (disp != null) {
      // A live call was waiting under this ring: resurface it. Dry ring
      // never touched its transport, so only the state comes back — plus
      // its unanswered timeout if it was still dialling out (the ring
      // overwrote the timer reference).
      _ringTimer?.cancel();
      _ringTimer = null;
      state = disp;
      if (disp.outgoing && disp.phase == CallPhase.ringing) {
        _armUnansweredTimeout(
          callId: disp.callId,
          peerNick: disp.dmId == null ? disp.peerNick : null,
          dmId: disp.dmId,
          video: disp.video,
        );
      }
      return;
    }
    await _cleanup();
  }

  Future<void> hangup() async {
    await endAll();
  }

  /// Coordinator primitive: end everything this engine holds, with the
  /// right verb per occupancy (hangup for live, decline for a bare ring).
  /// The accepted pending ([exceptPendingId]) keeps its dry offer while a
  /// displaced transport underneath is dropped. Idempotent (§38).
  Future<void> endAll({String? exceptPendingId}) async {
    if (_secure != null) {
      if (exceptPendingId != null &&
          exceptPendingId == _callId &&
          state?.phase == CallPhase.ringing &&
          state?.outgoing == false) {
        return;
      }
      return _endSecure();
    }
    // From here on this call is finished, whatever the server round-trip
    // takes: transport events must stop steering it (§reconnect).
    _tearingDown = true;
    final cur = state;
    // §2C.4l: attribute the termination before any teardown can obscure it.
    if (cur != null) {
      _endInitiator ??= 'local';
      _endReason ??= (!cur.outgoing && cur.phase == CallPhase.ringing)
          ? 'declined'
          : 'hangup';
    }
    if (cur != null &&
        !cur.outgoing &&
        cur.phase == CallPhase.ringing &&
        cur.callId == exceptPendingId) {
      await endDisplacedForSwitch();
      return;
    }
    final disp = _displaced;
    _displaced = null;
    if (disp != null) {
      try {
        await ref.read(callApiProvider).hangup(disp.callId);
      } catch (_) {}
    }
    if (cur == null) {
      await _cleanup();
      return;
    }
    if (!cur.outgoing && cur.phase == CallPhase.ringing) {
      try {
        await ref
            .read(callApiProvider)
            .answer(callId: cur.callId, accept: false);
      } catch (_) {}
      await _cleanup();
    } else {
      try {
        await ref.read(callApiProvider).hangup(cur.callId);
      } catch (_) {}
      await _cleanup();
    }
  }

  /// Drop a displaced live call for an atomic switch: signaling hangup for
  /// the old peer, local transport closed. The ringing pending (state,
  /// offer, queued ICE) is untouched — the accept that follows owns it.
  Future<void> endDisplacedForSwitch() async {
    final disp = _displaced;
    _displaced = null;
    if (disp == null) return;
    dlog('displaced call ended for switch ${disp.callId}');
    try {
      await ref.read(callApiProvider).hangup(disp.callId);
    } catch (_) {}
    await _closeTransport();
    _pendingIce.clear();
  }

  /// All camera tracks across the call-start stream ([_local]) and the
  /// late-enabled capture ([_localVideo]), deduped by track id.
  List<MediaStreamTrack> _cameraTracks() {
    final byId = <String, MediaStreamTrack>{};
    for (final s in [_local, _localVideo]) {
      for (final t in s?.getVideoTracks() ?? const []) {
        byId[t.id] = t;
      }
    }
    return byId.values.toList();
  }

  /// Incoming ring card: flip the answer-with-camera intent. Never
  /// touches hardware (no capture before accept — privacy/indicator)
  /// and never accepts the call by itself.
  void toggleRingCamera() {
    final cur = state;
    if (cur == null || cur.outgoing || cur.phase != CallPhase.ringing) {
      return;
    }
    state = cur.copyWith(ringCameraOn: !cur.ringCameraOn);
  }

  /// Start video on an audio-only call. This is the single addTrack path.
  /// Re-enabling a previously attached camera uses its existing sender.
  Future<void> enableCamera() async {
    if (_secure != null) {
      _notice('Для включения камеры начните новый защищённый видеозвонок');
      return;
    }
    final cur = state;
    final pc = _pc;
    if (cur == null ||
        pc == null ||
        _cameraTracks().isNotEmpty ||
        cur.phase != CallPhase.active ||
        _screen != null ||
        _switchBusy ||
        _tearingDown ||
        _renegoLock) {
      return;
    }
    if (_videoSender != null) {
      await _replaceCamera();
      return;
    }
    final epoch = _epoch;
    final owner = _cameraOwner;
    bool current() =>
        !_cameraWorkIsStale(epoch, cur.callId) && identical(pc, _pc);
    MediaStream? pending;
    RTCVideoRenderer? preview;
    _renegoLock = true;
    try {
      final cam = await _captureCamera(null, deviceId: _selectedCameraId);
      pending = cam;
      if (cam != null) _pendingCaptures.add(cam);
      if (!current()) return;
      if (cam == null) {
        _notice(cameraBlockNotice(_cameraBlock));
        return;
      }
      final track = cam.getVideoTracks().single;
      track.enabled = false;
      final renderer = RTCVideoRenderer();
      preview = renderer;
      await renderer.initialize();
      if (!current()) return;
      renderer.srcObject = cam;
      final sender = await pc.addTrack(track, cam);
      if (!current()) return;
      track.enabled = true;
      _videoSender = sender;
      _localVideo = cam;
      _localR = renderer;
      preview = null;
      _pendingCaptures.remove(cam);
      pending = null;
      dlog('late camera enabled: track=${track.id}');
      state = state?.copyWith(video: true, cameraOff: false);
      _renegoWait = Completer<bool>();
      await _renegotiateVideo(cur.callId);
      if (current()) _startQuality();
    } catch (e) {
      if (current()) {
        dlog('enable camera failed: ${e.runtimeType}');
        _notice('Не вышло включить камеру');
      }
    } finally {
      await _releasePending(pending, 'camera enable cancelled');
      try {
        await preview?.dispose();
      } catch (_) {}
      if (_cameraTracks().isEmpty) CameraLock.release(owner: owner);
      if (epoch == _epoch) {
        _renegoWait = null;
        _renegoLock = false;
      }
    }
  }

  /// One offer/answer round for a live call: the fresh offer rides
  /// `call_renegotiate` over the same ICE transport, the peer's answer
  /// comes back as the same push (answer:true). True when the peer
  /// confirmed the new m-line.
  Future<bool> _renegotiateVideo(
    String callId, {
    bool iceRestart = false,
  }) async {
    if (_secure != null) return false;
    final pc = _pc;
    if (pc == null) return false;
    try {
      // §2C.4g: a real ICE restart needs restartIce() BEFORE the offer, and the
      // offer itself must come from createOffer(iceRestart: true). The previous
      // implementation discarded that offer and read getLocalDescription(),
      // which still held the PREVIOUS generation - so the peer received stale
      // ICE credentials and no new candidates were ever gathered.
      if (iceRestart) {
        await pc.restartIce();
      }
      // Stage 2C.3: register the local offer with the glare policy BEFORE creating
      // it, so a peer offer that lands mid-flight is detected as a collision
      // and a late answer can be recognised as ours.
      final policy = _negotiationPolicy;
      final begin = policy.beginLocalOffer();
      if (begin.generation < 0) {
        dlog('renegotiate offer skipped: ${begin.reason}');
        return false;
      }
      final rawOffer = await pc.createOffer(
        iceRestart ? <String, dynamic>{'iceRestart': true} : {},
      );
      final offer = RTCSessionDescription(
        tuneOpusSdp(rawOffer.sdp ?? ''),
        rawOffer.type,
      );
      await pc.setLocalDescription(offer);
      policy.endLocalOffer();
      final sdp = (await pc.getLocalDescription())?.sdp ?? '';
      dlog('renegotiate offer ${SdpSummary.parse(sdp)}');
      // §2C.4k: measure the EXACT string handed to the API (not the rawOffer).
      // Length-only instrumentation: no SDP body, no ICE pwd, no tokens.
      if (kDebugMode) {
        final cands = RegExp(r'a=candidate:').allMatches(sdp).length;
        final hostN = RegExp(r' typ host').allMatches(sdp).length;
        final srflxN = RegExp(r' typ srflx').allMatches(sdp).length;
        final relayN = RegExp(r' typ relay').allMatches(sdp).length;
        final mlines = RegExp('^m=', multiLine: true).allMatches(sdp).length;
        final short = callId.length > 8 ? callId.substring(0, 8) : callId;
        dlog(
          'renego send role=${state?.outgoing == true ? 'caller' : 'callee'} '
          'call=$short len=${sdp.length} mlines=$mlines '
          'cand=$cands host=$hostN srflx=$srflxN relay=$relayN '
          'iceRestart=$iceRestart signaling=${await pc.getSignalingState()}',
        );
      }
      await ref.read(callApiProvider).renegotiate(callId: callId, sdp: sdp);
      final ok =
          await _renegoWait?.future.timeout(
            const Duration(seconds: 15),
            onTimeout: () => false,
          ) ??
          false;
      if (!ok) {
        dlog('renegotiation answer missing: peer stays video-less');
        // Keep our capture alive: the frames are just muted for the
        // peer until they answer a later renegotiation.
        // An ICE restart is a different story: the peer not answering is a
        // failed recovery, not a muted camera, so it must not claim one.
        if (!iceRestart) {
          _notice('Собеседник не подтвердил камеру');
        }
      } else {
        dlog('renegotiation complete: video m-line live');
      }
      return ok;
    } catch (e) {
      dlog('renegotiate offer failed: $e');
      _notice('Не вышло включить камеру');
      return false;
    }
  }

  /// Does the negotiated video sender actually ALLOW sending? A transceiver
  /// created without a track (the §call-type m-line holder) is negotiated
  /// recvonly: `replaceTrack` would attach the capture and send NOTHING.
  /// A sender from addTrack (the normal call-start path) always may, so the
  /// check is only about the holder.
  Future<bool> _senderCanSendVideo() async {
    final t = _videoTransceiver;
    if (t == null) return true;
    try {
      final dir = await t.getCurrentDirection();
      dlog('video transceiver direction: $dir');
      return dir == TransceiverDirection.SendRecv ||
          dir == TransceiverDirection.SendOnly;
    } catch (e) {
      dlog('video transceiver direction unknown ($e) - assuming sendable');
      return true;
    }
  }

  /// Make sure the live m-line really sends after a capture was attached to
  /// the holder transceiver (§call-type) - one offer/answer round, guarded
  /// like [enableCamera] against a parallel renegotiation.
  Future<void> _ensureVideoSends() async {
    final epoch = _epoch;
    if (await _senderCanSendVideo() || !ref.mounted || epoch != _epoch) return;
    final cur = state;
    if (cur == null || _renegoLock) return;
    _renegoLock = true;
    try {
      dlog('video m-line is recvonly, renegotiating to send');
      _renegoWait = Completer<bool>();
      await _renegotiateVideo(cur.callId);
    } finally {
      if (epoch == _epoch) {
        _renegoWait = null;
        _renegoLock = false;
      }
    }
  }

  void toggleMute() {
    final cur = state;
    if (cur == null) return;
    if (_micState == _MicState.unavailable) {
      _notice('Выберите микрофон в настройках');
      return;
    }
    final muted = !cur.muted;
    if (_micState != _MicState.switching) {
      (_localMic ?? _local)?.getAudioTracks().forEach(
        (t) => t.enabled = !muted,
      );
    }
    state = cur.copyWith(muted: muted);
  }

  /// Off releases native capture. The video sender survives, so an explicit
  /// re-enable can replace its track without creating a second m-line.
  Future<void> toggleCamera() async {
    final cur = state;
    if (cur == null || _tearingDown) return;
    if (_cameraTracks().isEmpty) {
      if (cur.phase != CallPhase.active || cur.sharingScreen) return;
      if (_videoSender == null) {
        await enableCamera();
      } else {
        await _replaceCamera();
      }
      return;
    }
    // A user asking for privacy while replaceTrack is waiting cancels the
    // pending switch. An asynchronous completion cannot turn the camera on.
    final turn = ++_cameraTurn;
    final epoch = _epoch;
    final owner = _cameraOwner;
    bool current() =>
        turn == _cameraTurn && !_cameraWorkIsStale(epoch, cur.callId);
    await _detachCamera(
      _screen == null ? _videoSender : null,
      current,
      'camera off',
    );
    if (current()) CameraLock.release(owner: owner);
  }

  /// Keep ownership of the file lock during an off → switch → on cycle.
  /// Only the startup camera shares its MediaStream with the microphone.
  Future<void> _detachCamera(
    RTCRtpSender? sender,
    bool Function() current,
    String reason,
  ) async {
    final local = _local;
    final extra = _localVideo;
    final tracks =
        local?.getVideoTracks().toList() ?? const <MediaStreamTrack>[];
    try {
      await sender?.replaceTrack(null);
    } catch (e) {
      dlog('camera detach rejected: ${e.runtimeType}, stopping the tracks');
    }
    if (!current()) return;
    for (final t in tracks) {
      // §plugin-dispose-quirk: StopCapture needs a track in a known stream.
      try {
        await t.stop();
        dlog('camera released: label=${t.label} ($reason)');
      } catch (_) {}
      try {
        await local!.removeTrack(t);
      } catch (_) {}
    }
    await _releaseStream(extra, reason);
    if (!current()) return;
    _localVideo = null;
    if (_screen == null) _localR?.srcObject = null;
    resetCaptureLearning();
    state = state?.copyWith(cameraOff: true);
  }

  /// The ID comes from the actual capture. Settings retain a working fallback
  /// when an automatic switch had to walk past the default camera.
  String? get activeCameraId =>
      _cameraTracks().isEmpty || _openedCameraId.isEmpty
      ? null
      : _openedCameraId;

  /// §switch-camera: a failed named pick restores the previous physical
  /// device. When camera-off, apply the pick on the next explicit enable.
  Future<bool> switchCamera(String deviceId, {bool auto = false}) =>
      _replaceCamera(target: deviceId, auto: auto);

  Future<bool> _replaceCamera({String? target, bool auto = false}) async {
    final cur = state;
    final sender = _videoSender;
    if (cur == null ||
        _pc == null ||
        cur.phase != CallPhase.active ||
        _screen != null ||
        _switchBusy ||
        _tearingDown) {
      return false;
    }
    if (target != null && (cur.cameraOff || target == activeCameraId)) {
      _selectedCameraId = auto ? null : target;
      return true;
    }
    if (sender == null) return false;
    final epoch = _epoch;
    final turn = ++_cameraTurn;
    final owner = _cameraOwner;
    final previous = activeCameraId;
    bool current() =>
        turn == _cameraTurn &&
        !_cameraWorkIsStale(epoch, cur.callId) &&
        identical(sender, _videoSender) &&
        _screen == null;
    final operation = _switchOwner = Object();
    try {
      if (target != null) {
        await _detachCamera(sender, current, 'device switch off');
        if (!current()) return false;
      }
      final applied = await _attachCamera(
        sender,
        current,
        target ?? _selectedCameraId,
        auto: auto,
      );
      if (!current()) return false;
      if (applied && target != null) {
        _selectedCameraId = auto ? null : target;
      }
      if (!applied) {
        final notice = cameraBlockNotice(_cameraBlock);
        if (previous != null) {
          final restored = await _attachCamera(sender, current, previous);
          if (!current()) return false;
          if (restored) dlog('camera switch failed, previous device restored');
        }
        _notice(notice);
      }
      if (_localVideo == null) return false;
      await _applyTier();
      if (!current()) return false;
      // The holder m-line can be recvonly. Raise it in a single round.
      await _ensureVideoSends();
      return current() && applied;
    } finally {
      if (turn == _cameraTurn && _cameraTracks().isEmpty) {
        CameraLock.release(owner: owner);
      }
      if (identical(_switchOwner, operation)) _switchOwner = null;
    }
  }

  /// Own the stream until the sender accepts it. In particular a rejected
  /// replacement must stop before an attempted restore on the same driver.
  Future<bool> _attachCamera(
    RTCRtpSender sender,
    bool Function() current,
    String? target, {
    bool auto = false,
  }) async {
    MediaStream? pending;
    try {
      final cam = await _captureCamera(
        null,
        deviceId: target,
        keepLockOnFail: true,
        allowOtherDevices: auto,
      );
      if (cam == null) return false;
      pending = cam;
      _pendingCaptures.add(cam);
      final track = cam.getVideoTracks().single;
      return await bindReplacementTrack(
        track: track,
        sender: sender,
        current: current,
        shouldSend: () => true,
        adopt: () {
          _localR?.srcObject = cam;
          _localVideo = cam;
          _pendingCaptures.remove(cam);
          pending = null;
          state = state?.copyWith(video: true, cameraOff: false);
          dlog('camera attached: sender now ${track.id}');
        },
      );
    } catch (e) {
      dlog('camera replacement failed: ${e.runtimeType}');
      return false;
    } finally {
      await _releasePending(pending, 'camera replacement cancelled');
    }
  }

  /// On Windows flutter_webrtc changes the process input when opening a
  /// stream, before replaceTrack. A rejected switch must also restore that
  /// input. Keep the existing sender disabled throughout this operation.
  Future<bool> _restoreMicInput(String id, bool Function() stale) async {
    MediaStream? rollback;
    try {
      if (await _listedInput('audioinput', id) != true || stale()) return false;
      final constraints = await _micConstraints(overrideMicId: id);
      if (stale()) return false;
      final stream = await navigator.mediaDevices.getUserMedia({
        'audio': constraints,
        'video': false,
      });
      rollback = stream;
      _pendingCaptures.add(stream);
      if (stale()) return false;
      final track = stream.getAudioTracks().single;
      track.enabled = false;
      return track.getSettings()['deviceId'] == id &&
          await _listedInput('audioinput', id) == true;
    } catch (_) {
      return false;
    } finally {
      await _releasePending(rollback, 'mic restore check');
    }
  }

  /// Capture replacement in isolation. During the await in replaceTrack the
  /// user may have muted or ended the call. A new track is always disabled
  /// until the sender belongs to this epoch and the current mute is known.
  Future<bool> switchMicrophone(String deviceId) async {
    final cur = state;
    final sender = _audioSender;
    final initial = _local;
    if (cur == null ||
        cur.phase != CallPhase.active ||
        sender == null ||
        initial == null ||
        _switchBusy ||
        _tearingDown) {
      return false;
    }
    final epoch = _epoch;
    bool stale() =>
        _cameraWorkIsStale(epoch, cur.callId) ||
        !identical(sender, _audioSender) ||
        !identical(initial, _local);
    final operation = _switchOwner = Object();
    final verify = _windowsInput && deviceId.isNotEmpty;
    MediaStream? pending;
    String? previousId;
    var changingInput = false;
    try {
      if (verify) {
        final present = await _listedInput('audioinput', deviceId);
        if (stale()) return false;
        if (present == false) {
          _notice('Выбранный микрофон недоступен');
          return false;
        }
      }
      final audio = await _micConstraints(overrideMicId: deviceId);
      if (stale()) return false;
      if (verify) {
        final existing = (_localMic ?? initial).getAudioTracks();
        previousId = existing.firstOrNull?.getSettings()['deviceId'] as String?;
        _micState = _MicState.switching;
        changingInput = true;
        for (final track in existing) {
          track.enabled = false;
        }
      }
      final stream = await navigator.mediaDevices.getUserMedia({
        'audio': audio,
        'video': false,
      });
      pending = stream;
      _pendingCaptures.add(stream);
      if (stale()) return false;
      final track = stream.getAudioTracks().single;
      if (verify) {
        // The Windows plugin may echo sourceId for a miss. Check the
        // refreshed list as well as getSettings before binding anything.
        track.enabled = false;
        if (track.getSettings()['deviceId'] != deviceId ||
            await _listedInput('audioinput', deviceId) != true) {
          throw StateError('unconfirmed microphone input');
        }
        if (stale()) return false;
      }
      final previous = _localMic;
      final adopted = await bindReplacementTrack(
        track: track,
        sender: sender,
        current: () => !stale(),
        shouldSend: () => !state!.muted,
        adopt: () {
          _localMic = stream;
          _micState = _MicState.ready;
          changingInput = false;
          _pendingCaptures.remove(stream);
          pending = null;
        },
      );
      if (!adopted) return false;

      if (previous != null) {
        await _releaseStream(previous, 'mic switch');
      } else {
        // Initial audio shares its stream with the camera. Stop only that
        // track. getAudioTracks() is a live list on flutter_webrtc Windows.
        for (final old in initial.getAudioTracks().toList()) {
          try {
            await old.stop();
            dlog('microphone released: label=${old.label} (mic switch)');
          } catch (_) {}
          try {
            await initial.removeTrack(old);
          } catch (_) {}
        }
      }
      if (stale()) return false;
      dlog('microphone switched: sender now ${track.id}');
      return true;
    } catch (e) {
      if (!stale()) {
        dlog('microphone switch failed: ${e.runtimeType}');
        _notice('Не вышло сменить микрофон');
      }
      return false;
    } finally {
      try {
        await _releasePending(pending, 'mic switch cancelled');
        if (changingInput && !stale()) {
          final id = previousId;
          final restored =
              id != null && id.isNotEmpty && await _restoreMicInput(id, stale);
          if (!stale()) {
            if (restored) {
              _micState = _MicState.ready;
              for (final old in (_localMic ?? initial).getAudioTracks()) {
                old.enabled = !state!.muted;
              }
            } else {
              _micState = _MicState.unavailable;
              state = state?.copyWith(muted: true);
              _notice('Не удалось вернуть микрофон. Выберите его в настройках');
            }
          }
        }
      } finally {
        if (identical(_switchOwner, operation)) _switchOwner = null;
      }
    }
  }

  /// Screen share replaces the camera track in place (no renegotiation:
  /// same video m-line, so the remote side just sees the new picture).
  /// Desktop-only button: active video calls.
  Future<void> toggleScreenShare() async {
    if (_secure != null) return;
    final cur = state;
    final pc = _pc;
    if (cur == null ||
        !cur.video ||
        cur.phase != CallPhase.active ||
        pc == null) {
      return;
    }
    try {
      if (_screen == null) {
        dlog('screenshare start');
        final stream = await navigator.mediaDevices.getDisplayMedia({
          'video': true,
        });
        final n = stream.getVideoTracks().length;
        dlog('screenshare stream videoTracks=$n');
        if (stream.getVideoTracks().isEmpty) {
          await stream.dispose();
          dlog('screenshare empty tracks (picker closed?)');
          return;
        }
        final sender = _videoSender;
        if (sender == null) {
          await stream.dispose();
          dlog('screenshare no video sender');
          _notice('Не вышло показать экран');
          return;
        }
        await sender.replaceTrack(stream.getVideoTracks().first);
        _screen = stream;
        _localR?.srcObject = stream;
        dlog('screenshare sharing');
        state = state?.copyWith(sharingScreen: true);
        _holdLearning();
        _applyTier();
      } else {
        final cam = _cameraTracks();
        final sender = _videoSender;
        if (sender != null && cam.isNotEmpty) {
          await sender.replaceTrack(cam.first);
        }
        for (final t in _screen!.getTracks()) {
          try {
            await t.stop();
          } catch (_) {}
        }
        try {
          await _screen!.dispose();
        } catch (_) {}
        _screen = null;
        _localR?.srcObject = _localVideo ?? _local;
        state = state?.copyWith(sharingScreen: false);
        _holdLearning();
        _applyTier();
      }
    } catch (e) {
      // User closed the picker or capture failed: stay on camera, but say so.
      dlog('screenshare failed: $e');
      _notice('Не вышло показать экран');
    }
  }

  /// getStats digest (§25–§26). Debug-logged; use the returned string
  /// for the debug call summary (§27).
  Future<String> diagnosticsSummary() async {
    final pc = _pc;
    final cur = state;
    if (pc == null || cur == null) return 'no call';
    try {
      final stats = StatsSummary.summarize(await pc.getStats());
      final local = _local;
      final remoteAudio = _remoteStream?.getAudioTracks().isNotEmpty ?? false;
      final remoteVideo = _remoteStream?.getVideoTracks().isNotEmpty ?? false;
      return buildDebugSummary(
        platform: platformTag(),
        callId: _secure == null ? cur.callId : 'secure',
        role: cur.outgoing ? 'caller' : 'callee',
        localAudioTracks: (_localMic ?? local)?.getAudioTracks().length ?? 0,
        localVideoTracks: _cameraTracks().length,
        signalingState: (await pc.getSignalingState()).toString(),
        iceGatheringState: (await pc.getIceGatheringState()).toString(),
        iceConnectionState: (await pc.getIceConnectionState()).toString(),
        connectionState: (await pc.getConnectionState()).toString(),
        remoteAudio: remoteAudio,
        remoteVideo: remoteVideo,
        stats: stats,
      );
    } catch (e) {
      return 'stats failed: ${e.runtimeType}';
    }
  }

  Future<void> _logStatsSnapshot(
    String why, {
    bool forceCandidatePairs = false,
  }) async {
    // §2C.4l: never sample a transport that is gone or going away. Without
    // this a late ICE event after teardown produced
    // `stats failed: ... getSignalingState() peerConnection is null`.
    if (!diagnosticsAllowed(
      hasTransport: _pc != null,
      tearingDown: _tearingDown,
    )) {
      return;
    }
    try {
      final base = await diagnosticsSummary();
      // The PC may have been closed across the await: classify AFTER it, so a
      // teardown race drops the sample while a live-call failure is reported.
      switch (classifyDiagnostics(
        summary: base,
        hasTransport: _pc != null,
        tearingDown: _tearingDown,
      )) {
        case DiagnosticsOutcome.drop:
          return;
        case DiagnosticsOutcome.reportFailure:
          // Diagnostic breakage during a live call must stay visible.
          dlog('stats [$why] failed: $base');
          return;
        case DiagnosticsOutcome.emit:
          break;
      }
      final extra = forceCandidatePairs ? await _candidatePairDump() : '';
      dlog('stats [$why]\n$base$extra');
    } catch (e) {
      // A real error during a live call must stay visible; teardown noise is
      // already filtered above.
      if (_pc != null && !_tearingDown) {
        dlog('stats [$why] failed: ${e.runtimeType}');
      }
    }
  }

  /// §2C.4d: candidate-pair snapshot captured AT a native ICE transition.
  ///
  /// Diagnostic only. Missing fields print as `absent` — never substituted with
  /// zero, because "0 requestsSent" would read as "checks were not attempted"
  /// while the truth may be "the plugin does not expose this field".
  Future<String> _candidatePairDump() async {
    final pc = _pc;
    if (pc == null || _tearingDown) return '\nPAIRS no-peer-connection';
    final all = await pc.getStats();
    final cands = <String, Map<dynamic, dynamic>>{
      for (final r in all.where((r) => r.type.contains('candidate')))
        r.id: r.values,
    };
    String g(Map<dynamic, dynamic> v, String k) {
      final val = v[k];
      return val == null ? 'absent' : '$val';
    }

    final selected = StatsSummary.selectedPairs(all);
    final out = StringBuffer('\nPAIRS selected=${selected.length}');
    for (final r in all.where((r) => r.type == 'candidate-pair')) {
      final v = r.values;
      final l = cands[v['localCandidateId']] ?? <dynamic, dynamic>{};
      final rm = cands[v['remoteCandidateId']] ?? <dynamic, dynamic>{};
      out.write(
        '\nPAIR selected=${selected.contains(r.id)}'
        ' local=${g(l, 'candidateType')} remote=${g(rm, 'candidateType')}'
        ' state=${g(v, 'state')} nominated=${g(v, 'nominated')}'
        ' reqSent=${g(v, 'requestsSent')}'
        ' respRecv=${g(v, 'responsesReceived')}'
        ' reqRecv=${g(v, 'requestsReceived')}'
        ' respSent=${g(v, 'responsesSent')}'
        ' rtt=${g(v, 'currentRoundTripTime')}'
        ' outBitrate=${g(v, 'availableOutgoingBitrate')}'
        ' bytesSent=${g(v, 'bytesSent')}'
        ' bytesRecv=${g(v, 'bytesReceived')}',
      );
    }
    return out.toString();
  }

  void setMinimized(bool minimized) {
    final cur = state;
    if (cur == null || cur.minimized == minimized) return;
    state = cur.copyWith(minimized: minimized);
  }

  void _notice(String text) {
    ref.read(callNoticeProvider.notifier).show(text);
  }

  void _onPush(Map<String, dynamic> ev) {
    if (_secure != null) return;
    switch (ev['type']?.toString()) {
      case 'call_incoming':
        final marker = parseSfuMarker((ev['sdp'] ?? '').toString());
        if (marker != null) {
          _routeGroupInvite(ev, marker);
          return;
        }
        // Single pending at a time (§16): a switch running or an unanswered
        // ring means BUSY for the next caller. Anything merely active gets
        // call waiting instead (§45) — dry ring holds no media (§25), and
        // accept is an atomic coordinator switch, never a second session.
        final coord = ref.read(mediaCoordinatorProvider.notifier);
        final id = ev['call_id']?.toString();
        if (coord.switching || coord.hasPendingIncoming()) {
          if (id != null) {
            try {
              ref
                  .read(callApiProvider)
                  .answer(callId: id, accept: false)
                  .catchError((_) {});
            } catch (_) {}
          }
          return;
        }
        _prepareIncoming(ev);
      case 'call_accepted':
        _onAccepted(ev);
      case 'ice':
        _onRemoteIce(ev);
      case 'call_renegotiate':
        _onRenegotiate(ev);
      case 'call_ended':
        _onEnded(ev);
    }
  }

  /// SFU group invite (marker sdp): route to the group stack, never P2P.
  void _routeGroupInvite(
    Map<String, dynamic> ev,
    ({String room, bool video}) marker,
  ) {
    const prefix = 'grchat_';
    if (!marker.room.startsWith(prefix)) return;
    final dmId = marker.room.substring(prefix.length);
    if (dmId.isEmpty) return;
    final callId = ev['call_id']?.toString();
    if (callId == null) return;
    ref
        .read(groupCallProvider.notifier)
        .incoming(
          callId: callId,
          dmId: dmId,
          room: marker.room,
          video: marker.video,
          fromNick: (ev['from_nick'] ?? '?').toString(),
        );
  }

  /// Peer renegotiation. Two shapes, separated by the `answer` flag:
  /// • offer (peer enabled their camera): apply, answer back;
  /// • answer (to OUR earlier offer): completes [enableCamera]'s wait.
  void _onRenegotiate(Map<String, dynamic> ev) {
    final cur = state;
    if (cur == null || ev['call_id'] != cur.callId || _pc == null) return;
    if ((ev['answer'] ?? false) == true) {
      unawaited(_applyRenegeAnswer(ev));
    } else {
      unawaited(_applyRenegeOffer(ev));
    }
  }

  Future<void> _applyRenegeAnswer(Map<String, dynamic> ev) async {
    final wait = _renegoWait;
    try {
      final sdp = (ev['sdp'] ?? '').toString();
      if (sdp.isEmpty) throw StateError('empty renegotiate answer');
      dlog('renegotiate answer ${SdpSummary.parse(sdp)}');
      // Stage 2C.3: glare arbitration. An answer for a negotiation we are no
      // longer awaiting (we rolled back, or the peer was ignored) must NOT be
      // applied - it would mutate a session it does not belong to.
      final verdict = _negotiationPolicy.onRemoteDescription(
        type: PnDescriptionType.answer,
        signalingState: await _signalingFor(),
        sdp: sdp,
      );
      if (verdict.action == PnAction.ignoreStaleAnswer) {
        dlog('renegotiate answer IGNORED as stale: ${verdict.reason}');
        // P1 FIX: a stale answer is NOT a failure of the camera renegotiation
        // that may be waiting. Completing the wait with `false` here would pop
        // «Собеседник не подтвердил камеру» for an ICE-restart answer that was
        // simply not ours. The wait keeps running and its own timeout decides.
        return;
      }
      await _pc?.setRemoteDescription(RTCSessionDescription(sdp, 'answer'));
      _remoteDescSet = true;
      await _flushRemoteIce();
      if (wait != null && !wait.isCompleted) wait.complete(true);
    } catch (e) {
      dlog('renegotiate answer failed: $e');
      if (wait != null && !wait.isCompleted) wait.complete(false);
    }
  }

  /// Peer enabled the camera mid-call: same shape as the initial answer
  /// handshake, but with roles swapped — we set their offer, answer, and
  /// send the answer back through the same verb.
  Future<void> _applyRenegeOffer(Map<String, dynamic> ev) async {
    final cur = state;
    final pc = _pc;
    if (cur == null || pc == null || cur.phase != CallPhase.active) return;
    try {
      final sdp = (ev['sdp'] ?? '').toString();
      if (sdp.isEmpty) return;
      dlog('peer renegotiate offer ${SdpSummary.parse(sdp)}');
      // §2C.4l: SDP state-machine trace for simultaneous camera offers.
      // Debug-only. Logs states and lengths - never the SDP body or ICE pwd.
      final opId =
          'rnego-${DateTime.now().microsecondsSinceEpoch.toRadixString(36)}';
      final t0 = DateTime.now();
      Future<void> snap(String tag) async {
        if (!kDebugMode) return;
        final local = await _safeDesc(pc.getLocalDescription);
        final remote = await _safeDesc(pc.getRemoteDescription);
        final short = cur.callId.length > 8
            ? cur.callId.substring(0, 8)
            : cur.callId;
        dlog(
          'renego-in[$opId] $tag +${DateTime.now().difference(t0).inMilliseconds}ms '
          'call=$short epoch=$_epoch pc=${identityHashCode(pc)} '
          'native=${await pc.getSignalingState()} '
          'computed=${(await _signalingFor()).name} '
          'local=${local?.type} remote=${remote?.type} '
          'gen=${_negotiation?.generation} '
          'makingOffer=${_negotiation?.makingOffer}',
        );
      }

      await snap('enter');
      // Stage 2C.3: a colliding offer is either IGNORED (impolite, our own
      // offer stands) or ROLLED BACK and then accepted (polite). R5.4 proved on
      // the native runtime that both paths keep real audio+video RTP flowing.
      final verdict = _negotiationPolicy.onRemoteDescription(
        type: PnDescriptionType.offer,
        signalingState: await _signalingFor(),
        sdp: sdp,
      );
      if (verdict.action == PnAction.ignoreCollidingOffer) {
        await snap('verdict=ignoreCollidingOffer');
        dlog('peer renegotiate offer IGNORED (glare): ${verdict.reason}');
        return;
      }
      await snap('verdict=${verdict.action.name}');
      if (verdict.action == PnAction.rollbackThenAcceptOffer) {
        dlog("glare: rolling back our local offer for the peer's");
        await pc.setLocalDescription(RTCSessionDescription('', 'rollback'));
        await snap('afterRollback');
      }
      // Semantic note: `video` means OUR camera is on. Receiving the peer's
      // late camera does NOT flip theirs — the receiver widens via
      // remoteVideo (onTrack) and keeps the PiP slot hidden until they
      // turn their own camera on with the now-working button.
      await snap('beforeRemoteOffer');
      await pc.setRemoteDescription(RTCSessionDescription(sdp, 'offer'));
      _remoteDescSet = true;
      await snap('afterRemoteOffer');
      await _flushRemoteIce();
      final rawAnswer = await pc.createAnswer({});
      await snap(
        'afterCreateAnswer type=${rawAnswer.type} '
        'len=${rawAnswer.sdp?.length}',
      );
      final answer = RTCSessionDescription(
        tuneOpusSdp(rawAnswer.sdp ?? ''),
        rawAnswer.type,
      );
      await snap('beforeLocalAnswer');
      await pc.setLocalDescription(answer);
      await snap('afterLocalAnswer');
      final out = (await pc.getLocalDescription())?.sdp ?? '';
      dlog('renegotiate answer ${SdpSummary.parse(out)}');
      await ref
          .read(callApiProvider)
          .renegotiate(callId: cur.callId, sdp: out, answer: true);
      dlog('peer renegotiation answered');
    } catch (e) {
      dlog('peer renegotiate failed: $e');
    }
  }

  /// Caller side: the answer SDP must become the remote description,
  /// otherwise signaling completes but no media flows.
  Future<void> _onAccepted(Map<String, dynamic> ev) async {
    final cur = state;
    if (cur == null || !cur.outgoing || ev['call_id'] != cur.callId) {
      return;
    }
    try {
      final sdp = (ev['sdp'] ?? '').toString();
      if (sdp.isNotEmpty) {
        dlog('answer ${SdpSummary.parse(sdp)}');
        await _pc?.setRemoteDescription(RTCSessionDescription(sdp, 'answer'));
        _remoteDescSet = true;
        await _flushRemoteIce();
      }
      _ringTimer?.cancel();
      // Patch the live state, not the pre-await snapshot (see acceptIncoming).
      state = state?.copyWith(phase: CallPhase.active);
      // Answered: media is live, the ringback must die right here.
      unawaited(_stopRingback());
      _armStatsTick();
    } catch (_) {
      await hangup();
    }
  }

  void _onEnded(Map<String, dynamic> ev) {
    unawaited(_onEndedAsync(ev));
  }

  Future<void> _onEndedAsync(Map<String, dynamic> ev) async {
    final cur = state;
    // Stage 2C.3: a server-side end cancels any running media recovery
    // IMMEDIATELY. Without this the controller would keep a grace period alive
    // on a call that no longer exists and could restart ICE on a dead session.
    if (cur != null && ev['call_id'] == cur.callId) {
      _recovery.onCallEnded(reason: 'server ended the call');
      _reconnectTimer?.cancel();
      _reconnectTimer = null;
    }
    if (cur == null || ev['call_id'] != cur.callId) {
      // Late end for a call hidden under a ring (§39): it is already gone
      // remotely — drop it so a later decline cannot resurrect a ghost.
      final disp = _displaced;
      if (disp != null && ev['call_id'] == disp.callId) {
        dlog('displaced call ended remotely ${disp.callId}');
        _displaced = null;
        _closeTransport();
        _pendingIce.clear();
        // It was live until the remote end: audible feedback applies.
        unawaited(_playEndTone());
      }
      return;
    }
    final reason = ev['reason']?.toString() ?? '';
    final by = (ev['by_nick'] ?? cur.peerNick).toString();
    // §2C.4l: the peer or the server ended it, never us. `timeout` is the
    // server sweep, everything else is a remote hangup/decline.
    _endInitiator ??= reason.contains('timeout') ? 'server' : 'remote';
    _endReason ??= reason.isEmpty ? 'remote ended' : reason;
    final wasPending = !cur.outgoing && cur.phase == CallPhase.ringing;
    // Audible end: a live call torn down remotely, or a dial that failed.
    // A dismissed incoming stays silent; a resurfaced displaced call never
    // ended from the user's perspective.
    if (cur.phase == CallPhase.active ||
        (cur.phase == CallPhase.ringing && cur.outgoing)) {
      unawaited(_playEndTone());
    }
    if (cur.phase == CallPhase.ringing) {
      if (cur.outgoing) {
        // Unanswered either way (decline or timeout race): redial §94.
        // Group dials redial by dm; 1-1 by nick ('Группа' is a label).
        ref
            .read(callRedialProvider.notifier)
            .offer(
              CallRedial(
                reason: reason == 'declined'
                    ? '$by отклонил звонок'
                    : 'Нет ответа',
                peerNick: cur.dmId == null ? cur.peerNick : null,
                dmId: cur.dmId,
                video: cur.video,
              ),
            );
      } else {
        _notice('Пропущенный звонок от ${cur.peerNick}');
      }
    }
    final disp = _displaced;
    _displaced = null;
    if (disp != null && wasPending) {
      // The ring ended remotely with a live call underneath: it resurfaces,
      // media untouched (dry ring never took it).
      _ringTimer?.cancel();
      _ringTimer = null;
      _pendingOfferSdp = null;
      state = disp;
      if (disp.outgoing && disp.phase == CallPhase.ringing) {
        _armUnansweredTimeout(
          callId: disp.callId,
          peerNick: disp.dmId == null ? disp.peerNick : null,
          dmId: disp.dmId,
          video: disp.video,
        );
      }
      return;
    }
    await _cleanup();
  }

  /// Test seam: drive a dry-ring incoming without WebRTC (headless-safe:
  /// no PC or media is created at ring time by design).
  @visibleForTesting
  Future<void> debugIncomingForTest({
    required String callId,
    required String peerNick,
    required bool video,
    String sdp = '',
  }) =>
      _prepareIncoming({'call_id': callId, 'from_nick': peerNick, 'sdp': sdp});

  /// Test seam: the live call hidden under a ringing incoming, if any.
  @visibleForTesting
  ActiveCall? get debugDisplacedForTest => _displaced;

  /// Test seam: remote ended a call by id. Awaits the async teardown so
  /// tests can assert the settled state (push path itself is fire-and-forget).
  @visibleForTesting
  Future<void> debugRemoteEndedForTest(String callId) =>
      _onEndedAsync({'call_id': callId});

  Future<void> _prepareIncoming(Map<String, dynamic> ev) async {
    ActiveCall? stashed;
    try {
      ref.read(callRedialProvider.notifier).clear();
      final callId = ev['call_id'] as String;
      final sdp = (ev['sdp'] ?? '') as String;
      final video = sdp.contains('m=video');
      // Call waiting: a live session keeps running under this ring (its
      // transport is untouched until decline restores it or a switch ends
      // it). Never two actives — the ring itself holds no media.
      final cur = state;
      if (cur != null && (cur.outgoing || cur.phase != CallPhase.ringing)) {
        _displaced = cur;
        stashed = cur;
      }
      _callId = callId;
      // §2C.4b: a NEW ring supersedes whatever candidates were queued for a
      // previous pending call; this is the ownership boundary for the queue
      // that _newPc deliberately no longer clears.
      _remoteIce.clear();
      // Dry ring (§25): the offer waits for accept; no PeerConnection and
      // no microphone/camera while it rings, even over a live session.
      _pendingOfferSdp = sdp;
      dlog('offer ${SdpSummary.parse(sdp)} (dry ring)');
      state = incomingRingingCall(
        callId: callId,
        peerNick: (ev['from_nick'] ?? '?') as String,
        video: video,
        // No setRemoteDescription ran yet: nothing could have arrived.
        remoteVideoArrived: false,
      );
      // Safety net if the caller never hangs up (old client / no sweep).
      _ringTimer?.cancel();
      _ringTimer = Timer(const Duration(seconds: 58), () async {
        final c = state;
        if (c == null || c.callId != callId || c.phase != CallPhase.ringing) {
          return;
        }
        _notice('Пропущенный звонок от ${c.peerNick}');
        await decline();
      });
    } catch (_) {
      if (stashed != null) {
        _displaced = null;
        state = stashed;
      } else {
        await _cleanup();
      }
    }
  }

  Future<void> _onRemoteIce(Map<String, dynamic> ev) async {
    final pc = _pc;
    if (state == null || ev['call_id'] != state!.callId) return;
    final payload = {
      'candidate': (ev['candidate'] ?? '').toString(),
      'sdpMid': ev['sdp_mid']?.toString(),
      'sdpMLineIndex': ev['sdp_mline_index']?.toString(),
    };
    if (!_remoteDescSet || pc == null) {
      // Race (§15) or dry ring: queue, never drop.
      dlog('ice remote queued (no remote description yet)');
      _remoteIce.add(payload);
      return;
    }
    await _addRemoteCandidate(pc, payload);
  }

  Future<void> _flushRemoteIce() async {
    final pc = _pc;
    final queued = _remoteIce.drain();
    if (queued.isEmpty || pc == null) return;
    dlog('ice remote flushing ${queued.length} queued');
    for (final p in queued) {
      await _addRemoteCandidate(pc, p);
    }
  }

  Future<void> _addRemoteCandidate(
    RTCPeerConnection pc,
    Map<String, String?> p,
  ) async {
    try {
      await pc.addCandidate(
        RTCIceCandidate(
          p['candidate'] ?? '',
          p['sdpMid'],
          p['sdpMLineIndex'] == null
              ? 0
              : int.tryParse(p['sdpMLineIndex'].toString()) ?? 0,
        ),
      );
      dlog('ice remote added ${iceDigest(p['candidate'])}');
    } catch (e) {
      dlog('ice remote add failed: ${e.runtimeType}');
    }
  }

  Future<void> _cleanup() async {
    // §2C.4l: exactly one structured termination line per call. Emitted before
    // the identifiers are cleared; a late event for a previous call/epoch can
    // never append a second one because _endLogged is already set.
    if (!_endLogged) {
      _endLogged = true;
      dlog(
        terminationLine(
          callId: _secure == null ? _callId : null,
          epoch: _epoch,
          initiator: _endInitiator,
          reason: _endReason,
          teardown: _tearingDown,
        ),
      );
    }
    _callId = null;
    _pendingOfferSdp = null;
    _pendingIce.clear();
    _remoteIce.clear();
    _ringTimer?.cancel();
    _ringTimer = null;
    _statsTimer?.cancel();
    _statsTimer = null;
    await _stopRingback();
    await _closeTransport();
    // Cleanup races test/dispose teardowns across an async gap: never
    // assign state on a dead provider (Riverpod throws).
    if (!ref.mounted) return;
    state = null;
  }

  /// Close the local transport only: PC, streams, renderers, senders.
  /// Keeps state, the dry-ring offer, queued remote ICE and call ids — the
  /// displaced/switch paths manage those explicitly. Idempotent (§38).
  Future<void> _closeTransport() async {
    final owner = _cameraOwner;
    _cameraOwner = Object();
    _selectedCameraId = null;
    _cameraTurn++;
    _switchOwner = null;
    _micState = _MicState.ready;
    final pending = _pendingCaptures.toList();
    _pendingCaptures.clear();
    _remoteDescSet = false;
    _remoteVideoArrived = false;
    _stopQuality();
    // §reconnect: the transport is gone. The epoch moves so any event from the
    // dying PeerConnection (its ICE state fires once more ~60 ms later, 2026-10-14
    // 19:04:32) is classified as [LinkVerdict.stale] instead of starting a
    // second grace period for a call that no longer exists. The watch KEEPS
    // its (epoch, callId) identity on purpose - resetting it here would
    // erase exactly the evidence that makes a late event stale; the identity
    // is replaced in [_newPc].
    _epoch++;
    _reconnectTimer?.cancel();
    _reconnectTimer = null;
    _debugLinkTimer?.cancel();
    _debugLinkTimer = null;
    _videoSender = null;
    _videoTransceiver = null;
    _captureMissingAtStart = false;
    // A pending late-camera wait must not outlive the call.
    _renegoWait?.complete(false);
    _renegoWait = null;
    _renegoLock = false;
    for (final capture in pending) {
      await _releaseStream(capture, 'call ended during device switch');
    }
    if (_screen != null) {
      for (final t in _screen!.getTracks()) {
        try {
          await t.stop();
        } catch (_) {}
      }
      try {
        await _screen!.dispose();
      } catch (_) {}
      _screen = null;
    }
    try {
      await _pc?.close();
    } catch (_) {}
    _pc = null;
    await _releaseStream(_localMic, 'call end');
    _localMic = null;
    await _releaseStream(_local, 'call end');
    _local = null;
    await _releaseStream(_localVideo, 'call end');
    _localVideo = null;
    // Video cameras serve one grabber on Windows; free our claim so the
    // next call (here or in another instance) can take the device.
    CameraLock.release(owner: owner);
    try {
      await _remoteStream?.dispose();
    } catch (_) {}
    _remoteStream = null;
    try {
      await _localR?.dispose();
    } catch (_) {}
    _localR = null;
    try {
      await _remoteR?.dispose();
    } catch (_) {}
    _remoteR = null;
  }
}

final callStateProvider = NotifierProvider<CallState, ActiveCall?>(
  CallState.new,
);

/// Raw server codes must never reach the UI.
String friendlyCallError(Object e) {
  if (e is GrchatException) {
    return switch (e.code) {
      'USER_OFFLINE' => 'Пользователь не в сети',
      'NOT_FOUND' => 'Пользователь не найден',
      'NOT_IN_CALL' => 'Звонок уже завершён',
      'ALREADY_IN_CALL' => 'Вы уже сейчас в звонке',
      _ => 'Не вышло позвонить',
    };
  }
  return 'Не вышло позвонить';
}

/// One-shot UI notices ("Нет ответа", "Пропущенный звонок от X").
/// Overlay shows each via SnackBar and clears it.
class CallNotice extends Notifier<String?> {
  @override
  String? build() => null;

  void show(String text) => state = text;
  void clear() => state = null;
}

final callNoticeProvider = NotifierProvider<CallNotice, String?>(
  CallNotice.new,
);

/// Redial offer after an unanswered outgoing call (§94): the ringing call
/// ended (local timeout or peer decline) and the user gets the reason plus a
/// "Позвонить снова" action instead of a dead-end toast.
class CallRedial {
  const CallRedial({
    required this.reason,
    required this.peerNick,
    required this.dmId,
    required this.video,
  });
  final String reason;
  final String? peerNick;
  final String? dmId;
  final bool video;
}

class CallRedialStack extends Notifier<CallRedial?> {
  @override
  CallRedial? build() => null;

  void offer(CallRedial r) => state = r;
  void clear() => state = null;
}

final callRedialProvider = NotifierProvider<CallRedialStack, CallRedial?>(
  CallRedialStack.new,
);
