import 'dart:typed_data';

import 'package:flutter_test/flutter_test.dart';
import 'package:grchat_client/src/call/room_options.dart';
import 'package:grchat_client/src/call/secure_room_policy.dart';
import 'package:livekit_client/livekit_client.dart';

import 'synthetic_provider.dart';

class _Peer extends Fake implements RemoteParticipant {}

class _Track extends Fake implements RemoteTrackPublication {}

class _Local extends Fake implements LocalParticipant {}

class _Publication extends Fake implements LocalTrackPublication {}

void main() {
  TestWidgetsFlutterBinding.ensureInitialized();

  test('Reject unsupported codec or mode before subscription', () {
    bool accepts(
      TrackType kind,
      String mime, [
      EncryptionType mode = EncryptionType.kGcm,
    ]) => secureAnnouncement(kind, mime, mode);
    expect(accepts(TrackType.AUDIO, 'audio/opus'), isTrue);
    expect(accepts(TrackType.VIDEO, 'video/VP8'), isTrue);
    expect(accepts(TrackType.VIDEO, 'video/H264'), isTrue);
    expect(accepts(TrackType.VIDEO, 'video/AV1'), isFalse);
    expect(accepts(TrackType.VIDEO, 'audio/opus'), isFalse);
    expect(accepts(TrackType.DATA, 'audio/opus'), isFalse);
    for (final mode in [EncryptionType.kNone, EncryptionType.kCustom]) {
      expect(accepts(TrackType.AUDIO, 'audio/opus', mode), isFalse);
    }
  });

  test(
    'Signaling-only lease stops on media, resume, reconnect or recording',
    () {
      for (final event in <RoomEvent>[
        const RoomReconnectingEvent(),
        const RoomResumingEvent(),
        const RoomReconnectedEvent(),
        const RoomRecordingStatusChanged(activeRecording: true),
        LocalTrackPublishedEvent(
          participant: _Local(),
          publication: _Publication(),
        ),
        for (final state in E2EEState.values)
          TrackE2EEStateEvent(
            participant: _Peer(),
            publication: _Track(),
            state: state,
          ),
      ]) {
        expect(stopSecureInspection(event), isTrue);
      }
    },
  );

  group('Provisioning boundary', () {
    late SyntheticProvider provider;
    late Uint8List raw;
    bool approved = true;
    setUp(() {
      provider = SyntheticProvider()..attach();
      raw = Uint8List(32)..fillRange(0, 32, 77);
      approved = true;
    });
    Future<SecureRoomLease> open([String id = 'call']) =>
        SecureRoomLease.prepare(
          export: (id) async => raw,
          callId: id,
          trusted: () => approved,
        );
    test('Invalid context never reaches provider', () async {
      await expectLater(open(' '), throwsStateError);
      await expectLater(open('x' * 129), throwsStateError);
      approved = false;
      await expectLater(open(), throwsStateError);
      expect(provider.created, 0);
    });
    test(
      'Only raw 32-byte keys, clear input and dispose exactly once',
      () async {
        final lease = await open();
        expect(lease.configured, isTrue);
        expect(provider.installed, everyElement(77));
        expect(raw, everyElement(0));
        expect(provider.options?['discardFrameWhenCryptorNotReady'], isTrue);
        expect(provider.options?['keyRingSize'], 1);
        expect(provider.options?['failureTolerance'], 0);
        expect(provider.options?['ratchetWindowSize'], 0);
        await Future.wait([lease.close(), lease.close(), lease.done]);
        expect(provider.disposed, 1);
        expect(lease.configured, isFalse);
      },
    );
    test('Custom key source cannot enter a room', () async {
      final lease = await open();
      await expectLater(
        lease.inspectSignaling(
          endpoint: Uri.parse('wss://test.invalid'),
          token: 'synthetic',
          expectedRoom: 'call',
        ),
        throwsStateError,
      );
      expect(lease.closed, isTrue);
      expect(provider.disposed, 1);
    });
    test('Wrong key size fails before native installation', () async {
      raw = Uint8List.fromList([7, 9]);
      await expectLater(open(), throwsStateError);
      expect(provider.installed, isNull);
      expect(raw, everyElement(0));
      expect(provider.disposed, 1);
    });
    test('Trust lost during native installation', () async {
      provider.onInstall = () {
        approved = false;
      };
      await expectLater(open(), throwsStateError);
      expect(raw, everyElement(0));
      expect(provider.disposed, 1);
    });
    test('Native error sanitized and exporter buffer cleared', () async {
      provider.failInstall = true;
      await expectLater(
        open(),
        throwsA(
          isA<StateError>().having(
            (e) => e.toString(),
            'message',
            isNot(contains('private-marker')),
          ),
        ),
      );
      expect(raw, everyElement(0));
      expect(provider.disposed, 1);
    });
  });
}
