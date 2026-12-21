import 'package:flutter_test/flutter_test.dart';
import 'package:grchat_client/src/voice/voice_subscriptions.dart';

void main() {
  late VoiceSubscriptions subscriptions;
  final track = Object();
  setUp(() => subscriptions = VoiceSubscriptions());

  bool apply(
    Object publication, {
    bool hear = false,
    bool subscribed = true,
    bool allowed = true,
    int ms = 0,
  }) => subscriptions.needsUpdate(
    publication,
    hear: hear,
    subscribed: subscribed,
    allowed: allowed,
    elapsed: Duration(milliseconds: ms),
  );

  test(
    'mute applies when a late track arrives, even after an empty roster',
    () {
      expect(apply(track, subscribed: false), isFalse);
      expect(apply(track), isTrue);
      expect(apply(track, ms: 60), isFalse);
      expect(apply(Object(), ms: 60), isTrue);
    },
  );

  test('an acknowledged mute is re-applied after SDK resubscription', () {
    expect(apply(track), isTrue);
    expect(apply(track, subscribed: false), isFalse);
    expect(apply(track), isTrue);
    expect(apply(track, hear: true, subscribed: false), isTrue);
  });

  test('denial clears pending intent, and no subscribe bypasses it', () {
    expect(apply(track, hear: true, subscribed: false), isTrue);
    expect(
      apply(track, hear: true, subscribed: false, allowed: false),
      isFalse,
    );
    expect(apply(track, hear: true, subscribed: false), isTrue);
  });

  test('no request storm at 16 Hz, unacknowledged commands retry', () {
    expect(apply(track), isTrue);
    for (var ms = 60; ms < 2000; ms += 60) {
      expect(apply(track, ms: ms), isFalse);
    }
    expect(apply(track, ms: 2000), isTrue);
    expect(apply(track, ms: 2060), isFalse);
  });
}
