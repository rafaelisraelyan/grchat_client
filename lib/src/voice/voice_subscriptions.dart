/// LiveKit can add or replace an audio publication without changing the user
/// identity. Track requests by the publication object, never by participant.
/// The next level tick retries a failed or unacknowledged request after a
/// bounded delay. No timer, participant reference or room survives teardown.
class VoiceSubscriptions {
  final _requests = Expando<({bool hear, Duration at})>();
  final Stopwatch _clock = Stopwatch()..start();

  bool needsUpdate(
    Object publication, {
    required bool hear,
    required bool subscribed,
    required bool allowed,
    Duration? elapsed,
  }) {
    if (!allowed || hear == subscribed) {
      _requests[publication] = null;
      return false;
    }
    final now = elapsed ?? _clock.elapsed;
    final previous = _requests[publication];
    if (previous != null &&
        previous.hear == hear &&
        now - previous.at < const Duration(seconds: 2)) {
      return false;
    }
    _requests[publication] = (hear: hear, at: now);
    return true;
  }
}
