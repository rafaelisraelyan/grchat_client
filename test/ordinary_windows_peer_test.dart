import 'package:flutter/services.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:flutter_webrtc/flutter_webrtc.dart' as rtc;
import 'package:grchat_client/src/call/ordinary_room_io.dart';

void main() {
  TestWidgetsFlutterBinding.ensureInitialized();
  const api = MethodChannel('FlutterWebRTC.Method');
  final bridge =
      TestDefaultBinaryMessengerBinding.instance.defaultBinaryMessenger;
  late List<String> events;
  late List<Map<Object?, Object?>> creates;
  late Set<String> live;
  late bool failDispose;

  setUp(() {
    events = [];
    creates = [];
    live = {};
    failDispose = false;
    final initial = rtc.WebRTC.initialized;
    addTearDown(() => rtc.WebRTC.initialized = initial);
    void observe(String name, String id) {
      final stream = MethodChannel(name);
      bridge.setMockMethodCallHandler(stream, (call) async {
        if (call.method == 'cancel') events.add('cancel:$id');
        return null;
      });
    }

    bridge.setMockMethodCallHandler(api, (call) async {
      final args = call.arguments as Map<Object?, Object?>;
      switch (call.method) {
        case 'initialize':
          return null;
        case 'createPeerConnection':
          creates.add(args);
          final id = 'pc${creates.length}';
          observe('FlutterWebRTC/peerConnectionEvent$id', id);
          live.add(id);
          return {'peerConnectionId': id};
      }
      final id = args['peerConnectionId'] as String;
      switch (call.method) {
        case 'createDataChannel':
          final key = args['label'] as String;
          observe('FlutterWebRTC/dataChannelEvent$id$key', key);
          return {'id': 1, 'flutterId': key};
        case 'dataChannelClose':
          events.add('channel:${args['dataChannelId']}:${live.contains(id)}');
          return null;
        case 'peerConnectionDispose':
          events.add('dispose:$id:${live.contains(id)}');
          if (failDispose) throw PlatformException(code: 'fixture-dispose');
          return null;
        case 'peerConnectionClose':
          events.add('close:$id');
          live.remove(id);
          return null;
        default:
          throw StateError('Unexpected method ${call.method}');
      }
    });
  });

  test(
    'preserves input configuration and the locked plugin defaults',
    () async {
      final config = <String, dynamic>{
        'iceServers': <Object>[],
        'iceTransportPolicy': 'relay',
      };
      final a = await createOrdinaryWindowsPeer(config);
      final custom = <String, dynamic>{
        'mandatory': {'OfferToReceiveAudio': true},
      };
      final b = await createOrdinaryWindowsPeer(config, custom);
      expect(creates[0]['configuration'], config);
      expect(creates[0]['constraints'], {
        'mandatory': <String, dynamic>{},
        'optional': [
          {'DtlsSrtpKeyAgreement': true},
        ],
      });
      expect(creates[1]['constraints'], custom);
      await a.close();
      expect(live, {'pc2'});
      await b.dispose();
      expect(live, isEmpty);
    },
  );

  for (final disposeFirst in [false, true]) {
    test(
      'cancel events and release data channels before forgetting the peer, dispose first $disposeFirst',
      () async {
        final pc = await createOrdinaryWindowsPeer({});
        final a = await pc.createDataChannel('a', rtc.RTCDataChannelInit());
        final b = await pc.createDataChannel('b', rtc.RTCDataChannelInit());
        await a.close();
        Future<void>? reentrant;
        b.onDataChannelState = (state) {
          if (state == rtc.RTCDataChannelState.RTCDataChannelClosed) {
            reentrant = pc.dispose();
          }
        };
        final pending = disposeFirst ? pc.dispose() : pc.close();
        await Future.wait([pending, pc.close(), pc.dispose()]);
        expect(reentrant, same(pending));
        await pc.dispose();
        await pc.close();
        expect(events, [
          'cancel:a',
          'channel:a:true',
          'cancel:b',
          'channel:b:true',
          'cancel:pc1',
          'dispose:pc1:true',
          'close:pc1',
        ]);
        expect(live, isEmpty);
      },
    );
  }

  test(
    'dispose failure reaches both callers and the peer is still closed once',
    () async {
      final pc = await createOrdinaryWindowsPeer({});
      failDispose = true;
      final close = pc.close();
      final dispose = pc.dispose();
      expect(close, same(dispose));
      await expectLater(close, throwsA(isA<PlatformException>()));
      expect(live, isEmpty);
      expect(events, ['cancel:pc1', 'dispose:pc1:true', 'close:pc1']);
    },
  );
}
