// Launch only via tool/r324/relay/run.ps1 -VoiceSessions.
// No native microphone, camera, media file or user credential in this fixture.
import 'dart:async';
import 'dart:convert';
import 'dart:io';

import 'package:flutter/foundation.dart';
import 'package:flutter/services.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:flutter_webrtc/flutter_webrtc.dart';
import 'package:grchat_client/src/app/providers.dart';
import 'package:grchat_client/src/auth/auth_repository.dart';
import 'package:grchat_client/src/call/call_tones.dart';
import 'package:grchat_client/src/call/group_call.dart';
import 'package:grchat_client/src/call/ordinary_room_io.dart'
    show createOrdinaryWindowsPeer;
import 'package:grchat_client/src/call/room_options.dart' show newRoom;
import 'package:grchat_client/src/transport/grchat_connection.dart';
import 'package:grchat_client/src/voice/voice_state.dart';
import 'package:integration_test/integration_test.dart';
import 'package:livekit_client/livekit_client.dart' as lk;
// Pinned 2.13.1 engine injection is restricted to this standalone test.
// ignore: implementation_imports
import 'package:livekit_client/src/core/engine.dart' as sdk;
import 'package:riverpod/riverpod.dart';

part 'voice_pub.dart';
part 'voice_checks.dart';
part 'voice_group.dart';

typedef _Data = Map<String, dynamic>;

class _Pipe {
  _Pipe(this.process)
    : lines = StreamIterator(
        process.stdout.transform(utf8.decoder).transform(const LineSplitter()),
      );
  final Process process;
  final StreamIterator<String> lines;
  Future<_Data> read([String? command]) async {
    if (command != null) process.stdin.writeln(command);
    if (!await lines.moveNext().timeout(const Duration(seconds: 9))) {
      throw StateError('fixture ended');
    }
    return jsonDecode(lines.current) as _Data;
  }

  Future<void> close(String command) async {
    try {
      process.stdin.writeln(command);
      await process.stdin.close();
      await process.exitCode.timeout(const Duration(seconds: 5));
    } catch (_) {
      process.kill();
    } finally {
      await lines.cancel();
    }
  }
}

void main() => _runVoiceTest();

class _LocalTrust extends HttpOverrides {
  _LocalTrust(String roots, this.port) {
    context.setTrustedCertificatesBytes(utf8.encode(roots));
  }
  final int port;
  final context = SecurityContext(withTrustedRoots: false);
  @override
  HttpClient createHttpClient(SecurityContext? _) =>
      super.createHttpClient(context)
        ..findProxy = (uri) {
          if (uri.host != '127.0.0.1' || uri.port != port) {
            throw StateError('outside local WSS fixture');
          }
          return 'DIRECT';
        };
}

class _Lab {
  _Lab(this.pipe, this.monitor, this.host, this.info);
  final _Pipe pipe, monitor;
  late final lk.RoomOptions production;
  final String host;
  final _Data info;
  final peers = <int, _Publisher>{};
  final clients = <_Client>[];
  final tracks = <String>{};
  final messenger =
      TestDefaultBinaryMessengerBinding.instance.defaultBinaryMessenger;
  static const _channel = 'FlutterWebRTC.Method';
  static const _codec = StandardMethodCodec();
  int serial = 0, opens = 0, receivers = 0, checks = 0;
  bool failed = false;
  String route = 'udp';
  String stage = 'setup';
  bool _polling = false;
  Timer? _timer;
  Future<void> _tail = Future.value();
  Future<_Data> rpc(String op, [_Data values = const {}]) {
    final call = _tail.then((_) async {
      final response = await pipe.read(jsonEncode({'op': op, ...values}));
      if (response['refused'] == true) {
        debugPrint('VOICE refusal operation=$op');
        throw StateError('local transport rejected operation');
      }
      return response;
    });
    _tail = call.then<void>((_) {}, onError: (Object _) {});
    return call;
  }

  String url(String path) => 'turn:$host:${info[path]['port']}?transport=$path';
  lk.ConnectOptions options(String path) => lk.ConnectOptions(
    // This fixture injects a synthetic publisher and a native subscriber.
    singlePeerConnection: false,
    rtcConfiguration: lk.RTCConfiguration(
      iceTransportPolicy: lk.RTCIceTransportPolicy.relay,
      iceServers: [
        lk.RTCIceServer(
          urls: [url(path)],
          username: info[path]['username'],
          credential: info[path]['credential'],
        ),
      ],
    ),
  );
  void checkConfig(String path, Map<dynamic, dynamic> config) {
    final servers = config['iceServers'] as List?;
    if (config['iceTransportPolicy'] != 'relay' ||
        servers?.length != 1 ||
        (servers!.single['urls'] as List).single != url(path)) {
      throw StateError('relay-only expected');
    }
  }

  void checkTrack(MediaStreamTrack track) {
    if (track.kind != 'audio' || !tracks.contains(track.id)) {
      throw StateError('synthetic track required');
    }
  }

  // Forward native subscriber methods only. The publisher cannot reach any
  // hardware path, even if SDK capture is requested while muted or reconnecting.
  Future<ByteData?> dispatch(ByteData? bytes) async {
    final call = _codec.decodeMethodCall(bytes);
    final args = call.arguments is Map ? call.arguments as Map : const {};
    final method = call.method;
    if (method == 'getUserMedia') {
      final constraints = args['constraints'] as Map;
      if (constraints['audio'] == null ||
          constraints['audio'] == false ||
          (constraints['video'] ?? false) != false) {
        failed = true;
        throw StateError('audio-only input required');
      }
      final id = 'qa-zero-${++opens}';
      tracks.add(id);
      return _codec.encodeSuccessEnvelope({
        'streamId': 'qa-stream-$id',
        'audioTracks': [
          {'id': id, 'kind': 'audio', 'label': 'synthetic', 'enabled': true},
        ],
        'videoTracks': [],
      });
    }
    final track = args['trackId'];
    if (track is String && tracks.contains(track)) {
      if (method == 'trackDispose' || method == 'mediaStreamTrackSetEnable') {
        final enabled = method != 'trackDispose' && args['enabled'] == true;
        for (final peer in peers.values.toList()) {
          final source = peer.source;
          if (source?.track?.id == track) await source!.enable(enabled);
        }
      }
      return _codec.encodeSuccessEnvelope(null);
    }
    if (args['streamId']?.toString().startsWith('qa-stream-') == true) {
      return _codec.encodeSuccessEnvelope(null);
    }
    if (method == 'createPeerConnection' || method == 'setConfiguration') {
      checkConfig(route, args['configuration'] as Map);
    }
    if (const {
      'getDisplayMedia',
      'addTrack',
      'addStream',
      'addTransceiver',
      'startLocalRecording',
      'setAudioInputDevice',
      'createLocalMediaStream',
    }.contains(method)) {
      failed = true;
      throw StateError('unexpected capture or native publisher');
    }
    if (!const {
      'peerConnectionClose',
      'peerConnectionDispose',
      'dataChannelClose',
    }.contains(method)) {
      return messenger.delegate.send(_channel, bytes);
    }
    final id = args['peerConnectionId'] as String;
    if (method == 'peerConnectionClose') {
      if (!disposedPeers.contains(id) || !closedPeers.add(id)) failed = true;
    } else if (method == 'peerConnectionDispose') {
      if (!disposedPeers.add(id) || closedPeers.contains(id)) failed = true;
    } else {
      channels++;
      if (closedPeers.contains(id) || disposedPeers.contains(id)) failed = true;
    }
    // Count plugin failures even if its own dispose catches them. Always
    // return the actual method envelope to the real SDK.
    final reply = await messenger.delegate.send(_channel, bytes);
    if (reply == null) {
      failed = true;
    } else {
      try {
        _codec.decodeEnvelope(reply);
      } on PlatformException {
        failed = true;
      }
    }
    return reply;
  }

  final closedPeers = <String>{}, disposedPeers = <String>{};
  int channels = 0;

  void start() {
    messenger.setMockMessageHandler(_channel, dispatch);
    _timer = Timer.periodic(const Duration(milliseconds: 35), (_) async {
      if (_polling) return;
      _polling = true;
      try {
        final changes = (await rpc('poll'))['events'] as Map;
        for (final entry in changes.entries) {
          final peer = peers[int.parse(entry.key as String)];
          for (final event in entry.value as List) {
            peer?.event(event as _Data);
          }
        }
      } catch (error) {
        if (!failed) debugPrint('VOICE event error=${error.runtimeType}');
        failed = true;
      } finally {
        _polling = false;
      }
    });
  }

  Future<void> ensureNoCapture({bool first = false}) async {
    final os = await monitor.read(first ? null : 'sample');
    if (os['captureSessions'] != 0 ||
        os['microphone'] == 'active' ||
        os['webcam'] == 'active') {
      throw StateError('unexpected Windows capture');
    }
    checks++;
  }

  Future<void> end() async {
    _timer?.cancel();
    try {
      await _tail;
      await ensureNoCapture();
    } finally {
      await pipe.close('{"op":"close"}');
      await monitor.close('close');
      messenger.setMockMessageHandler(_channel, null);
    }
  }
}

class _Factory {
  _Factory(this.lab) : path = lab.route;
  final _Lab lab;
  final String path;
  int count = 0;
  _Publisher? publisher;
  RTCPeerConnection? subscriber;
  Future<RTCPeerConnection> create(
    _Data config, [
    _Data constraints = const {},
  ]) async {
    lab.checkConfig(path, config);
    // Pinned SDK creates publisher first, then subscriber, also on full reconnect.
    if (count++ % 2 == 0) {
      final number = ++lab.serial;
      final pub = _Publisher(lab, number, path);
      await pub.call('create', {'path': path});
      publisher = lab.peers[number] = pub;
      return pub;
    }
    lab.receivers++;
    return subscriber = await createOrdinaryWindowsPeer(config, constraints);
  }
}

class _Room extends lk.Room {
  _Room(this.factory, lk.RoomOptions production)
    : super(
        engine: sdk.Engine(
          connectOptions: factory.lab.options(factory.path),
          roomOptions: production,
          peerConnectionCreate: factory.create,
        ),
      );
  final _Factory factory;
  @override
  Future<void> connect(
    String url,
    String token, {
    lk.ConnectOptions? connectOptions,
    lk.RoomOptions? roomOptions,
    lk.FastConnectOptions? fastConnectOptions,
  }) async {
    final lab = factory.lab;
    if (url != 'wss://127.0.0.1:${lab.info['port']}') {
      throw StateError('unexpected room');
    }
    final client = lab.clients.singleWhere(
      (c) => c.token == token || c.groupToken == token,
    );
    client.room = this;
    final listener = createListener();
    client.listeners.add(listener);
    listener
      ..on<lk.RoomResumingEvent>((_) => client.reconnecting++)
      ..on<lk.RoomReconnectingEvent>((_) => client.reconnecting++)
      ..on<lk.RoomReconnectedEvent>((_) => client.reconnected++);
    await super.connect(url, token, connectOptions: lab.options(factory.path));
  }
}

// Only GRChat signalling is synthetic. CallApi.voiceToken still validates WSS,
// and the actual LiveKit child enforces room grants and removal.
class _Wire extends GrchatConnection {
  _Wire(this.client);
  final _Client client;
  final events = StreamController<_Data>.broadcast(sync: true);
  final statuses = StreamController<ConnStatus>.broadcast(sync: true);
  @override
  Stream<_Data> get pushes => events.stream;
  @override
  Stream<ConnStatus> get status => statuses.stream;
  int generation = 1, joins = 0, leaves = 0;
  bool fresh = false;
  bool offered = false, answered = false, hungUp = false;
  @override
  int get socketGeneration => generation;
  @override
  Future<_Data> request(
    String type, {
    String? reqId,
    _Data fields = const {},
  }) async {
    final lab = client.lab;
    final groupId = lab.info['groupID'];
    final groupRoom = 'grchat_$groupId';
    switch (type) {
      case 'livekit_token':
        _check(fields['dm_id'] == groupId, 'unexpected group');
        return {
          'type': 'livekit_token',
          'url': 'wss://127.0.0.1:${lab.info['port']}',
          'token': client.groupToken,
          'room': groupRoom,
        };
      case 'call_offer':
        _check(
          fields['dm_id'] == groupId && fields['sdp'] == 'livekit:$groupRoom',
          'invalid offer',
        );
        offered = true;
        return {'type': 'call_offered', 'call_id': 'fixture-call'};
      case 'call_answer':
        _check(
          fields['call_id'] == 'fixture-call' &&
              fields['accept'] == true &&
              fields['sdp'] == 'livekit:$groupRoom',
          'invalid answer',
        );
        answered = true;
        return {'type': 'call_answered'};
      case 'call_hangup':
        _check(fields['call_id'] == 'fixture-call', 'invalid hangup');
        hungUp = true;
        return {'type': 'call_ended'};
    }
    if (fields['channel_id'] != 'fixture') {
      throw StateError('unexpected channel');
    }
    switch (type) {
      case 'voice_join':
        joins++;
        final resumed = !fresh;
        fresh = false;
        return {'type': 'voice_joined', 'resumed': resumed};
      case 'voice_leave':
        leaves++;
        return {'type': 'voice_left'};
      case 'voice_members':
        return {
          'type': 'voice_members',
          'members': [
            for (final c in lab.clients)
              {'user_id': c.id, 'nick': c.id, 'muted': c.locked},
          ],
        };
      case 'voice_token':
        return {
          'type': 'voice_token',
          'room': lab.info['room'],
          'token': client.token,
          'url': 'wss://127.0.0.1:${lab.info['port']}',
        };
    }
    throw StateError('unexpected signalling command');
  }

  void restore({required bool rejoin}) {
    statuses.add(ConnStatus.offline);
    fresh = rejoin;
    generation++;
    statuses.add(ConnStatus.connected);
  }
}

class _Client {
  _Client(this.lab, this.number) {
    wire = _Wire(this);
    app = ProviderContainer(
      overrides: [
        connectionProvider.overrideWithValue(wire),
        callTonesProvider.overrideWithValue(SilentCallTones()),
        groupRoomFactoryProvider.overrideWithValue(
          () => _Room(_Factory(lab), lab.production),
        ),
        voiceRoomFactoryProvider.overrideWithValue(
          () => _Room(_Factory(lab), lab.production),
        ),
      ],
    );
    app
        .read(sessionProvider.notifier)
        .set(Session(userId: id, nick: id, token: ''));
    app.listen(voiceSessionProvider, (_, _) {}, fireImmediately: true);
    controller = app.read(voiceSessionProvider.notifier);
    app.read(voiceStateProvider.notifier).ensureListening();
  }
  final _Lab lab;
  final int number;
  String get id => number == 0 ? 'fixture-a' : 'fixture-b';
  String get token => lab.info['tokens'][number];
  String get groupToken => lab.info['groupTokens'][number];
  GroupCallState get group => app.read(groupCallProvider.notifier);
  GroupCall? get groupState => app.read(groupCallProvider);
  bool locked = false;
  int reconnecting = 0, reconnected = 0;
  final listeners = <lk.EventsListener<lk.RoomEvent>>[];
  late final _Wire wire;
  late final ProviderContainer app;
  late final VoiceSessionState controller;
  _Room? room;
  VoiceSession? get state => app.read(voiceSessionProvider);
  lk.RemoteParticipant? get other =>
      room?.remoteParticipants.values.firstOrNull;
  lk.RemoteAudioTrack? get inbound =>
      other?.audioTrackPublications.firstOrNull?.track;
  lk.LocalAudioTrack? get outbound =>
      room?.localParticipant?.audioTrackPublications.firstOrNull?.track;
  Future<void> join() =>
      controller.join(channelId: 'fixture', title: 'Fixture');
  Future<void> close() async {
    try {
      await controller.leave();
      if (app.read(groupCallProvider.exists)) await group.endAll();
      for (final listener in listeners) {
        await listener.dispose();
      }
    } finally {
      app.dispose();
      await wire.events.close();
      await wire.statuses.close();
      await wire.dispose();
    }
  }
}
