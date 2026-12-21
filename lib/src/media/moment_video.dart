import 'dart:async';
import 'dart:io';

import 'package:flutter_riverpod/flutter_riverpod.dart';

import '../chat/file_api.dart' show MediaTransferCancelled;
import '../chat/social_moments.dart';
import '../transport/client_request_id.dart';
import 'media_playback.dart';

/// Watch for the lifetime of the story viewer only. Uses the same single
/// decoder as ordinary playback, never the attachment gallery or disk cache.
final momentVideoProvider = Provider.autoDispose<MomentVideoPlayback>((ref) {
  final playback = ref.watch(mediaPlaybackProvider.notifier);
  final repo = ref.watch(socialMomentsRepositoryProvider);
  final manager = MomentVideoPlayback._(
    repo,
    playback,
    () => ref.read(mediaPlaybackProvider),
  );
  ref.listen(mediaPlaybackProvider, (_, state) => manager._observe(state));
  ref.onDispose(manager._dispose);
  return manager;
});

class MomentVideoPlayback {
  MomentVideoPlayback._(this._repo, this._decoder, this._state);
  final SocialMomentsRepository _repo;
  final MediaPlayback _decoder;
  final MediaPlaybackState Function() _state;
  int _revision = 0;
  bool _disposed = false;
  MomentVideo? _current;

  Future<MomentVideo> open(SocialMoment story) async {
    if (!Platform.isWindows) {
      throw UnsupportedError('Private video unavailable');
    }
    if (story.kind != MomentKind.story || story.mime != 'video/mp4') {
      throw ArgumentError('Expected MP4 story');
    }
    final revision = ++_revision;
    bool cancelled() => _disposed || revision != _revision;
    await _current?.close();
    if (cancelled()) throw const MediaTransferCancelled();
    final lease = await _repo.media(story, cancelled: cancelled);
    if (cancelled() || !lease.valid) {
      lease.close();
      throw const MediaTransferCancelled();
    }
    final session = MomentVideo._(this, story, lease);
    _current = session;
    try {
      await _decoder.openSecureAttachment(
        session.id,
        lease.bytes,
        voice: false,
        permitted: () => session.valid,
        revoked: lease.revoked,
      );
      if (!session.valid ||
          _state().id != session.id ||
          _state().videoController == null ||
          !_state().protectedSource ||
          _state().phase != MediaPlaybackPhase.paused) {
        throw const MediaTransferCancelled();
      }
      return session;
    } catch (_) {
      await session.close();
      rethrow;
    }
  }

  void _observe(MediaPlaybackState state) {
    final current = _current;
    if (current == null) return;
    if (state.id == current.id) {
      current._claimed = true;
      if (state.phase != MediaPlaybackPhase.complete &&
          state.phase != MediaPlaybackPhase.failed) {
        return;
      }
    } else if (!current._claimed) {
      return;
    }
    unawaited(current.close());
  }

  Future<void> close() async {
    _revision++;
    await _current?.close();
  }

  void _dispose() {
    _disposed = true;
    unawaited(close());
  }
}

class MomentVideo {
  MomentVideo._(this._owner, this._story, this._lease) {
    unawaited(_lease.revoked.then((_) => close()));
    _expiry = Timer(const Duration(minutes: 14, seconds: 59), close);
  }
  final MomentVideoPlayback _owner;
  final SocialMoment _story;
  final MomentMediaLease _lease;
  final id = 'moment:${newClientRequestId()}';
  final _closed = Completer<void>();
  late final Timer _expiry;
  bool _closing = false, _claimed = false;

  bool get valid =>
      !_closing &&
      !_owner._disposed &&
      identical(_owner._current, this) &&
      _lease.valid;
  Future<void> get closed => _closed.future;

  Future<void> _verify() async {
    try {
      if (!valid || _owner._state().id != id) {
        throw const MediaTransferCancelled();
      }
      // A missed invalidation must not enable an explicit replay or seek.
      await _owner._repo.get(_story);
      if (!valid || _owner._state().id != id) {
        throw const MediaTransferCancelled();
      }
    } catch (_) {
      await close();
      rethrow;
    }
  }

  Future<void> play() async {
    await _verify();
    if (_owner._state().phase == MediaPlaybackPhase.paused) {
      await _owner._decoder.toggleAttachment(id);
    }
  }

  Future<void> pause() => _owner._decoder.pauseMessage(id);

  Future<void> seek(Duration position) async {
    await _verify();
    await _owner._decoder.seek(id, position);
  }

  Future<void> close() {
    if (_closing) return closed;
    _closing = true;
    _expiry.cancel();
    _lease.close();
    if (identical(_owner._current, this)) _owner._current = null;
    // Do not write to another provider synchronously from a disposal hook
    // or a state listener. The source and its byte buffer are already revoked.
    scheduleMicrotask(() async {
      try {
        await _owner._decoder.stopMessage(id);
      } finally {
        _closed.complete();
      }
    });
    return closed;
  }
}
