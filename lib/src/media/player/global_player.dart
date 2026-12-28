import 'dart:async';
import 'dart:convert';
import 'dart:io';
import 'dart:math';

import 'package:crypto/crypto.dart';
import 'package:riverpod/misc.dart' show ProviderListenable;
import 'package:riverpod/riverpod.dart';

import '../../app/providers.dart';
import '../../auth/auth_repository.dart';
import '../../call/call_state.dart';
import '../../call/group_call.dart';
import '../../chat/chat_repository.dart';
import '../../chat/file_api.dart';
import '../../chat/home_state.dart';
import '../../chat/models.dart';
import '../../transport/grchat_connection.dart';
import '../../voice/voice_state.dart';
import '../media_cache_provider.dart';
import '../media_capture.dart';
import '../media_disk_cache.dart';
import '../media_playback.dart';

export '../media_playback.dart' show MediaPlaybackPhase;

part 'player_source.dart';
part 'player_track.dart';

final globalPlayerProvider = NotifierProvider<GlobalPlayer, GlobalPlayerState>(
  GlobalPlayer.new,
);

class GlobalPlayer extends Notifier<GlobalPlayerState> {
  List<PlayerTrack> _queue = const [];
  List<PlayerTrack>? _original;
  int _index = -1;
  int _request = 0;
  int _interruptions = 0;
  int _catalog = 0;
  int _navigation = 0;
  bool _closed = false;
  bool _revoked = false;
  bool _protected = false;
  late (String?, int) _bound;
  bool _offline = false;
  int _restoreEpoch = 0;
  _SuspendedQueue? _suspended;
  Future<void> _cleanup = Future.value();
  String? _resumeItem;
  bool _inCall = false;
  bool _recording = false;
  bool _rechecking = false;
  bool _owns = false;
  String? _verified;
  String? _error;
  double _volume = 1;
  double _audibleVolume = 1;
  double _rate = 1;
  PlayerRepeat _repeat = PlayerRepeat.off;
  MediaPlaybackPhase _phase = MediaPlaybackPhase.idle;
  Duration _position = Duration.zero;
  Duration _duration = Duration.zero;
  _PlayerSources? _repository;
  Timer? _timer;
  StreamSubscription<Map<String, dynamic>>? _events;

  PlayerTrack? get _current => _index < 0 ? null : _queue[_index];
  bool get _blocked => _inCall || _recording || _protected;
  bool get _signedIn =>
      !_closed && !_revoked && ref.read(sessionProvider) != null;
  MediaPlayback get _decoder => ref.read(mediaPlaybackProvider.notifier);
  GrchatConnection get _transport => ref.read(connectionProvider);
  _PlayerSources get _sources => _repository ??= _PlayerSources(
    mediaCacheAccount(ref.read(sessionProvider)!.userId, _transport),
    ref.read(mediaDiskCacheProvider),
    ref.read(fileApiProvider),
    ref.read(chatRepositoryProvider),
  );

  // Riverpod 3 pauses dependencies of notifiers without visible listeners.
  // Calls, permission changes and decoder events must still interrupt audio
  // while every player widget is hidden (e.g. behind a modal route).
  void _listen<T>(ProviderListenable<T> source, void Function(T?, T) onChange) {
    final subscription = ref.container.listen(source, onChange);
    ref.onDispose(subscription.close);
  }

  @override
  GlobalPlayerState build() {
    // Subscribe to the engines directly: even a one-tick incoming ring is
    // an interruption. A derived provider can coalesce a rapid start/end.
    bool busy() =>
        ref.read(callStateProvider) != null ||
        ref.read(groupCallProvider) != null ||
        ref.read(voiceSessionProvider) != null;
    void changed(bool? previous, bool next) {
      _inCall = busy();
      _interrupted();
    }

    _inCall = busy();
    _listen(callStateProvider.select((s) => s != null), changed);
    _listen(groupCallProvider.select((s) => s != null), changed);
    _listen(voiceSessionProvider.select((s) => s != null), changed);
    final recording = mediaCaptureProvider.select(
      (s) => switch (s.phase) {
        MediaCapturePhase.preparing ||
        MediaCapturePhase.recording ||
        MediaCapturePhase.paused ||
        MediaCapturePhase.finishing => true,
        _ => false,
      },
    );
    _recording = ref.read(recording);
    _listen(recording, (_, next) {
      _recording = next;
      _interrupted();
    });
    _listen(sessionProvider, (_, _) {
      _revoked = false;
      _endAccount();
    });
    _listen(connectionProvider, (_, next) {
      _endAccount();
      _bind(next);
    });
    _bind(_transport);
    _listen(connStatusProvider, (_, update) {
      if (update.hasValue) {
        _syncTransport(offline: update.value != ConnStatus.connected);
      }
    });
    _listen(homeStateProvider, _homeChanged);
    _protected = ref.read(mediaPlaybackProvider).protectedSource;
    _listen(mediaPlaybackProvider, _progress);
    ref.onDispose(() {
      _closed = true;
      _request++;
      _catalog++;
      _navigation++;
      _timer?.cancel();
      unawaited(_events?.cancel());
    });
    return _snapshot();
  }

  void _bind(GrchatConnection connection) {
    unawaited(_events?.cancel());
    _bound = (connection.cacheEndpoint, connection.socketGeneration);
    _offline = !connection.isOpen;
    _events = connection.pushes.listen((event) {
      if (_signedIn && identical(_transport, connection)) _push(event);
    });
  }

  // The endpoint may change on the existing connection object before the
  // status stream fires. Never reuse receipts or grants across that boundary,
  // even when a replacement transport happens to use the same generation.
  bool _syncTransport({bool? offline}) {
    if (_closed) return false;
    final connection = _transport;
    final current = (connection.cacheEndpoint, connection.socketGeneration);
    final down =
        !connection.isOpen || (offline ?? (_offline && current == _bound));
    if (current == _bound && _offline == down) return !down;
    final moved = current.$1 != _bound.$1;
    final epoch = ++_restoreEpoch;
    if (moved) {
      _suspended = null;
    } else if (_queue.any((item) => !item.isLocal)) {
      _suspended = _SuspendedQueue(_snapshot(), _original);
    }
    _bound = current;
    _offline = down;
    _navigation++;
    _catalog++;
    final old = _repository;
    _repository = null;
    _retire(_remove((t) => !t.isLocal));
    if (old != null) _retire(_purge(old));
    if (!down && _suspended != null) {
      unawaited(_restore(_suspended!, epoch));
    }
    return false;
  }

  /// Restore a hidden remote list only from current, authenticated responses.
  /// Index requests are grouped by conversation. No decoder or transfer is
  /// started by reconnect, and active local playback keeps its exact cursor.
  Future<void> _restore(_SuspendedQueue saved, int epoch) async {
    bool alive() =>
        _signedIn &&
        epoch == _restoreEpoch &&
        !_offline &&
        _suspended == saved &&
        _bound == (_transport.cacheEndpoint, _transport.socketGeneration);
    await _cleanup;
    if (!alive()) return;
    final restored = <String, PlayerTrack>{};
    final groups = <String, List<_Handle>>{};
    for (final item in saved.pending.values) {
      (groups[item.scopeKey] ??= []).add(item);
    }
    for (final entries in groups.values) {
      if (!alive()) return;
      final first = entries.first;
      try {
        Scope? scope = _resolve(first.scopeKey);
        final sources = _sources;
        if (scope == null && first.saved) {
          final thread = await sources.chat.openSaved();
          if (!alive()) return;
          if (!thread.isSaved || thread.id != first.dmId) continue;
          scope = DmScope(thread, ref.read(sessionProvider)!.userId);
        }
        if (scope == null) continue;
        final approved = <String, PlayerTrack>{};
        if (first.voice) {
          for (final entry in entries) {
            if (!alive()) return;
            final rows = await sources.chat.messageContext(
              entry.messageId,
              channelId: entry.channelId,
              dmId: entry.dmId,
            );
            if (!alive()) return;
            final row = rows
                .where(
                  (m) =>
                      m.id == entry.messageId &&
                      m.dmId == entry.dmId &&
                      m.channelId == entry.channelId,
                )
                .firstOrNull;
            final file = row?.mediaAttachment;
            if (row == null || file == null || file.fileId != entry.fileId) {
              continue;
            }
            final track = PlayerTrack._fromMessage(scope, row, file);
            if (track != null && track.isVoice && track.id == entry.id) {
              approved[entry.id] = track;
            }
          }
        } else {
          final wanted = entries.map((e) => e.id).toSet();
          await for (final page in sources.index(first, alive)) {
            if (!alive()) return;
            for (final entry in page) {
              if (entry.messageKind == null) continue;
              final track = PlayerTrack._fromIndex(scope, entry);
              if (track != null && wanted.remove(track.id)) {
                approved[track.id] = track;
              }
            }
            if (wanted.isEmpty) break;
          }
          if (approved[saved.selected] case final selected?) {
            try {
              await sources.authorize(selected, alive);
            } on GrchatException catch (error) {
              if (error.code != 'NOT_FOUND') rethrow;
              approved.remove(selected.id);
            }
          }
        }
        restored.addAll(approved);
      } catch (_) {
        // Never reveal old labels if this scope cannot be revalidated.
      }
    }
    if (!alive()) return;
    _suspended = null;
    restored.removeWhere((key, _) => !saved.pending.containsKey(key));
    if (restored.isEmpty ||
        (_queue.isNotEmpty && restored.values.first.isVoice)) {
      return;
    }
    final current = _current;
    final entries = {...restored, for (final track in _queue) track.id: track};
    List<PlayerTrack> ordered(List<String> ids) {
      final all = {...ids, ...entries.keys};
      return List.unmodifiable([for (final id in all) ?entries[id]]);
    }

    _queue = ordered(saved.order);
    if (saved.normal case final normal?) {
      _original = ordered(normal);
    }
    if (current != null && (_owns || current.id == saved.selected)) {
      _index = _queue.indexOf(current);
    } else {
      final selected = entries[saved.selected];
      _mark(selected == null ? 0 : _queue.indexOf(selected));
      if (selected != null && !selected.isLocal) {
        _verified = selected.id;
        _duration = saved.duration;
        _position = saved.position;
        _resumeItem = selected.id;
        _refreshTimer();
      }
    }
    _repeat = saved.repeat;
    _publish();
  }

  GlobalPlayerState _snapshot() {
    final current = _current;
    return GlobalPlayerState(
      queue: _queue,
      index: _index,
      phase: _phase,
      position: _position,
      duration: _duration,
      rate: current?.isVoice == true ? _rate : 1,
      volume: _volume,
      repeat: _repeat,
      shuffled: _original != null,
      inCall: _inCall,
      error: _error,
      canOpenSource:
          current != null &&
          !current.isLocal &&
          !_protected &&
          _verified == current.id &&
          _transport.isOpen,
    );
  }

  void _publish() {
    if (!_closed) state = _snapshot();
  }

  void _progress(MediaPlaybackState? before, MediaPlaybackState next) {
    final active = _current;
    if (_closed) return;
    if (_protected != next.protectedSource) {
      _protected = next.protectedSource;
      _navigation++;
      _publish();
    }
    if (_closed || !_owns || active == null) return;
    if (!active.isLocal && !_syncTransport()) return;
    if (next.id != active.id) {
      if (before?.id != active.id) return;
      // A video, private viewer or draft has taken the common decoder.
      // Keep the ordered list, but never stop the new owner's source.
      _request++;
      _owns = false;
      _phase = MediaPlaybackPhase.paused;
      _position = Duration.zero;
      _publish();
      return;
    }
    _position = next.position;
    _duration = next.duration;
    _phase = next.phase;
    if (active.isVoice && next.phase != MediaPlaybackPhase.loading) {
      _rate = next.rate;
    }
    if (next.phase == MediaPlaybackPhase.failed) {
      _error = 'Не удалось воспроизвести запись.';
    }
    _publish();
    if (next.phase == MediaPlaybackPhase.complete &&
        before?.phase != MediaPlaybackPhase.complete &&
        !active.isVoice &&
        _repeat != PlayerRepeat.off) {
      final request = _request;
      final interruptions = _interruptions;
      scheduleMicrotask(() {
        if (_closed ||
            request != _request ||
            interruptions != _interruptions ||
            _blocked ||
            _phase != MediaPlaybackPhase.complete) {
          return;
        }
        if (_repeat == PlayerRepeat.one ||
            (_repeat == PlayerRepeat.all && _queue.length == 1)) {
          unawaited(toggle());
        } else if (_repeat == PlayerRepeat.all) {
          unawaited(this.next());
        }
      });
    }
  }

  void _interrupted() {
    // A ring can begin and end between completion and the repeat callback.
    if (_blocked) _interruptions++;
    if (_blocked &&
        _current != null &&
        (_phase == MediaPlaybackPhase.playing ||
            _phase == MediaPlaybackPhase.loading)) {
      unawaited(_pause());
    }
    // Never auto-resume after a call or recording, even if it ended while
    // opening the file. A fresh explicit interaction is required.
    _publish();
  }

  Scope? _resolve(String key) {
    final data = ref.read(homeStateProvider);
    final current = data.scope;
    if (current != null && current.key == key) return current;
    final userId = ref.read(sessionProvider)?.userId;
    if (key.startsWith('d:') && userId != null) {
      for (final thread in data.dms) {
        if ('d:${thread.id}' == key) return DmScope(thread, userId);
      }
    } else if (key.startsWith('c:')) {
      for (final community in data.communities) {
        for (final room in community.channels) {
          if ('c:${room.id}' == key) return ChannelScope(community, room);
        }
      }
      for (final room in data.myChannels) {
        if ('c:${room.id}' == key) return ChannelScope(null, room);
      }
    }
    return null;
  }

  PlayerTrack? _messageTrack(Message message, Attachment file) {
    if (!_signedIn || (message.dmId == null) == (message.channelId == null)) {
      return null;
    }
    final scope = _resolve(
      message.dmId != null ? 'd:${message.dmId}' : 'c:${message.channelId}',
    );
    return scope == null
        ? null
        : PlayerTrack._fromMessage(scope, message, file);
  }

  PlayerTrack? _indexTrack(Scope scope, AttachmentIndexEntry entry) {
    if (!_signedIn) return null;
    final current = _resolve(scope.key);
    return current == null ? null : PlayerTrack._fromIndex(current, entry);
  }

  Future<void> play(Message message, Attachment attachment) =>
      _select(_messageTrack(message, attachment));

  Future<void> playIndex(Scope scope, AttachmentIndexEntry entry) =>
      _select(_indexTrack(scope, entry));

  Future<void> playLocal(File file) => _select(PlayerTrack._fromLocal(file));

  bool enqueue(Message message, Attachment attachment) =>
      _append(_messageTrack(message, attachment));

  bool enqueueIndex(Scope scope, AttachmentIndexEntry entry) =>
      _append(_indexTrack(scope, entry));

  bool enqueueLocal(File file) => _append(PlayerTrack._fromLocal(file));

  bool _append(PlayerTrack? track) {
    _syncTransport();
    if (!_signedIn ||
        track == null ||
        (!track.isLocal && _offline) ||
        (_current != null &&
            (_current!.isVoice != track.isVoice ||
                _queue.any((t) => t.id == track.id)))) {
      return false;
    }
    _catalog++;
    _queue = List.unmodifiable([..._queue, track]);
    if (_original != null) _original = [..._original!, track];
    if (_index < 0) _mark(0);
    _publish();
    return true;
  }

  void _mark(int index) {
    _resumeItem = null;
    _index = index;
    _navigation++;
    _verified = null;
    _owns = false;
    _position = Duration.zero;
    _duration = _current?._duration ?? Duration.zero;
    _phase = index < 0 ? MediaPlaybackPhase.idle : MediaPlaybackPhase.paused;
    _error = null;
  }

  Future<void> _select(PlayerTrack? track) async {
    if (!_signedIn || _blocked || track == null) return;
    _syncTransport();
    if (!track.isLocal) {
      if (!_transport.isOpen || _offline) return;
      _suspended = null;
      _restoreEpoch++;
    }
    if (_current?.id == track.id) return toggle();
    final index = _queue.indexWhere((t) => t.id == track.id);
    if (index >= 0) return playAt(index);
    final catalog = ++_catalog;
    _original = null;
    _repeat = PlayerRepeat.off;
    final data = ref.read(homeStateProvider);
    final scope = _resolve(track.scopeKey);
    final tracks = <String, PlayerTrack>{};
    if (!track.isVoice && scope != null && scope.key == data.scope?.key) {
      for (final message in data.messages) {
        if (message.dmId != track.dmId ||
            message.channelId != track.channelId ||
            message.media != null) {
          continue;
        }
        for (final file in message.attachments) {
          final other = PlayerTrack._fromMessage(scope, message, file);
          if (other != null) tracks[other.id] = other;
        }
      }
    }
    tracks[track.id] = track;
    _queue = List.unmodifiable(tracks.values);
    await playAt(_queue.indexOf(track));
    if (!_closed &&
        _catalog == catalog &&
        !track.isVoice &&
        scope != null &&
        _verified != null) {
      unawaited(_discover(track, scope, catalog));
    }
  }

  Future<void> _discover(PlayerTrack seed, Scope scope, int version) async {
    bool alive() => !_closed && version == _catalog && _syncTransport();
    final ids = _queue.map((t) => t.id).toSet();
    try {
      await for (final page in _sources.index(_handle(seed), alive)) {
        if (!alive()) return;
        final older = <PlayerTrack>[];
        for (final entry in page) {
          final item = PlayerTrack._fromIndex(scope, entry);
          if (item != null && ids.add(item.id)) older.add(item);
        }
        if (older.isEmpty) continue;
        _queue = List.unmodifiable([...older.reversed, ..._queue]);
        _index += older.length;
        _publish();
      }
    } on GrchatException catch (error) {
      if (alive() && _denied(error.code)) {
        _revoke((t) => t.scopeKey == seed.scopeKey);
      }
    } catch (_) {
      // An unavailable older page never makes the already selected track fail.
    }
  }

  static bool _denied(String code) => const {
    'NOT_FOUND',
    'NOT_MEMBER',
    'FORBIDDEN',
    'BANNED',
    'ACCESS_DENIED',
    'BLOCKED',
    'NOT_AUTHORIZED',
    'UNAUTHORIZED',
    'INVALID_SESSION',
    'NOT_AUTHENTICATED',
  }.contains(code);

  bool _active(int ticket, PlayerTrack track) =>
      !_closed &&
      ticket == _request &&
      _current == track &&
      (track.isLocal || _syncTransport());

  void _failure(PlayerTrack track, Object error) {
    if (error is GrchatException && _denied(error.code)) {
      if (error.code == 'NOT_FOUND') {
        _revoke((t) => t.messageId == track.messageId);
      } else {
        _revoke((t) => t.scopeKey == track.scopeKey);
      }
    } else {
      _phase = MediaPlaybackPhase.failed;
      _error = 'Не удалось воспроизвести запись.';
      _publish();
    }
  }

  Future<void> playAt(int index) async {
    if (!_signedIn || _blocked || index < 0 || index >= _queue.length) return;
    if (!_queue[index].isLocal && !_syncTransport()) return;
    final request = ++_request;
    final cursor = _resumeItem == _queue[index].id && _position < _duration
        ? _position
        : Duration.zero;
    _mark(index);
    final track = _current!;
    _owns = true;
    bool alive() => _active(request, track) && !_blocked;
    _phase = MediaPlaybackPhase.loading;
    _publish();
    if (!alive()) return;
    final file = track._file;
    var verifiedSize = file.sizeBytes;
    await _decoder.openQueueAudio(
      id: track.id,
      channelId: track.channelId,
      mime: file.mime,
      extension: _format(file.mime)!.extension,
      sizeBytes: () => verifiedSize,
      durationMs: track._duration.inMilliseconds,
      cursor: cursor,
      volume: () => _volume,
      rate: () => track.isVoice ? _rate : 1,
      load: (token) async {
        bool valid() => !token.isCancelled && alive();
        try {
          if (track._local case final local?) {
            if (await FileSystemEntity.type(local.path, followLinks: false) !=
                FileSystemEntityType.file) {
              throw const FileSystemException('Local audio unavailable');
            }
            verifiedSize = await local.length();
            if (verifiedSize <= 0) {
              throw const FileSystemException('Local audio unavailable');
            }
            if (!valid()) throw const MediaTransferCancelled();
            return (path: local.path, release: null);
          }
          final features = await ref.read(messageFeaturesProvider.future);
          if (!valid()) throw const MediaTransferCancelled();
          if (!features.contains('file_transfer_v') && !track.isVoice) {
            throw const FormatException('Addressed transfer required');
          }
          final sources = _sources;
          final contextAvailable = await sources.authorize(track, valid);
          if (!valid()) throw const MediaTransferCancelled();
          _verified = contextAvailable ? track.id : null;
          _refreshTimer();
          return await sources.open(track, token, valid);
        } catch (error) {
          if (valid()) _failure(track, error);
          rethrow;
        }
      },
    );
  }

  Future<void> _pause() async {
    final track = _current;
    if (track == null) return;
    ++_request;
    final loading = _phase == MediaPlaybackPhase.loading;
    _phase = MediaPlaybackPhase.paused;
    _publish();
    if (!_owns) return;
    if (loading) {
      _owns = false;
      await _decoder.stopMessage(track.id);
    } else {
      await _decoder.pauseMessage(track.id);
    }
  }

  Future<void> toggle() async {
    final track = _current;
    if (!_signedIn || track == null) return;
    if (!track.isLocal && !_syncTransport()) return;
    if (_phase == MediaPlaybackPhase.playing ||
        _phase == MediaPlaybackPhase.loading) {
      return _pause();
    }
    if (_blocked) return;
    final existing = ref.read(mediaPlaybackProvider);
    if (!_owns ||
        existing.id != track.id ||
        (existing.phase != MediaPlaybackPhase.paused &&
            existing.phase != MediaPlaybackPhase.complete)) {
      return playAt(_index);
    }
    final request = ++_request;
    bool alive() => _active(request, track) && !_blocked && _owns;
    _phase = MediaPlaybackPhase.loading;
    _error = null;
    _publish();
    try {
      final access = !track.isLocal && await _sources.authorize(track, alive);
      if (!alive()) return;
      _verified = access ? track.id : null;
      await _decoder.resumeQueueAudio(track.id, alive);
    } catch (error) {
      if (alive()) _failure(track, error);
    }
  }

  Future<void> next() async {
    if (!_closed && state.canNext) await playAt((_index + 1) % _queue.length);
  }

  Future<void> previous() async {
    if (!_closed && state.canPrevious) {
      await playAt((_index - 1) % _queue.length);
    }
  }

  Future<void> seek(Duration position) async {
    if (_closed || !_owns || _phase == MediaPlaybackPhase.loading) return;
    if (!_current!.isLocal && !_syncTransport()) return;
    await _decoder.seek(_current!.id, position);
  }

  Future<void> toggleMute() => setVolume(_volume > 0 ? 0 : _audibleVolume);

  Future<void> setVolume(double volume) async {
    if (_closed || !volume.isFinite) return;
    _volume = volume.clamp(0, 1);
    if (_volume > 0) _audibleVolume = _volume;
    _publish();
    if (_owns && _phase != MediaPlaybackPhase.loading) {
      await _decoder.setAttachmentVolume(_current!.id, _volume);
    }
  }

  Future<void> setRate(double rate) async {
    final track = _current;
    if (_closed ||
        track == null ||
        !track.isVoice ||
        !MediaPlayback.rates.contains(rate)) {
      return;
    }
    _rate = rate;
    _publish();
    if (_owns && _phase != MediaPlaybackPhase.loading) {
      await _decoder.speed(track.id, rate);
    }
  }

  void cycleRepeat() {
    if (_closed || _current?.isVoice != false) return;
    _repeat =
        PlayerRepeat.values[(_repeat.index + 1) % PlayerRepeat.values.length];
    _publish();
  }

  void toggleShuffle() {
    final track = _current;
    if (_closed || track == null || track.isVoice || _queue.length < 2) return;
    _catalog++;
    if (_original case final original?) {
      _queue = List.unmodifiable(original);
      _original = null;
    } else {
      _original = _queue;
      final order = _queue.toList()..shuffle(Random());
      if (order.indexed.every((entry) => entry.$2 == _queue[entry.$1])) {
        order.add(order.removeAt(0));
      }
      _queue = List.unmodifiable(order);
    }
    _index = _queue.indexOf(track);
    _publish();
  }

  void move(int from, int to) {
    if (_closed ||
        from < 0 ||
        to < 0 ||
        from >= _queue.length ||
        to >= _queue.length ||
        from == to) {
      return;
    }
    _catalog++;
    final track = _current!;
    final order = _queue.toList();
    order.insert(to, order.removeAt(from));
    _original = null;
    _queue = List.unmodifiable(order);
    _index = _queue.indexOf(track);
    _publish();
  }

  Future<void> removeAt(int index) async {
    if (_closed || index < 0 || index >= _queue.length) return;
    final removed = _queue[index];
    await _remove((t) => t == removed);
  }

  Future<void> _remove(bool Function(PlayerTrack) drop) async {
    final current = _current;
    if (current == null || !_queue.any(drop)) return;
    _catalog++;
    _queue = List.unmodifiable(_queue.where((t) => !drop(t)));
    if (_queue.length <= 1) {
      _original = null;
    } else if (_original case final original?) {
      _original = original.where((t) => !drop(t)).toList();
    }
    if (!_queue.contains(current)) {
      final wasOwner = _owns;
      _request++;
      _mark(min(_index, _queue.length - 1));
      _refreshTimer();
      if (_queue.isEmpty) _repeat = PlayerRepeat.off;
      _publish();
      if (wasOwner) await _decoder.stopMessage(current.id);
    } else {
      _index = _queue.indexOf(current);
      _publish();
    }
  }

  Future<void> stop() async {
    if (_closed) return;
    _suspended = null;
    _restoreEpoch++;
    await _remove((_) => true);
    await _cleanup;
  }

  void _retire(Future<void> task) {
    _cleanup = Future.wait([_cleanup, task]).then((_) {});
  }

  void _endAccount() {
    _rate = _volume = _audibleVolume = 1;
    _verified = null;
    _catalog++;
    _navigation++;
    final old = _repository;
    _repository = null;
    _suspended = null;
    _restoreEpoch++;
    _retire(_remove((_) => true));
    if (old != null) _retire(_purge(old));
    _publish();
  }

  Future<void> _purge(_PlayerSources old) async {
    try {
      await old.purge();
    } on FileSystemException {
      // Access checks still apply to every cache hit. Do not log paths.
      if (!_closed && _repository == old) {
        _error = 'Не удалось очистить кэш медиа.';
        _publish();
      }
    }
  }

  void _revoke(bool Function(_Handle) revoked) {
    _suspended?.pending.removeWhere((_, key) => revoked(key));
    bool affected(PlayerTrack t) => !t.isLocal && revoked(_handle(t));
    final store = _repository;
    final current = _current;
    if (store != null &&
        ((current != null && affected(current)) || store.holds(affected))) {
      _retire(_purge(store));
    }
    _retire(_remove(affected));
  }

  void _homeChanged(HomeData? before, HomeData after) {
    if (before == null || _closed || !_signedIn) return;
    if (_queue.isEmpty && _repository == null && _suspended == null) return;
    if (!identical(before.dms, after.dms) ||
        !identical(before.myChannels, after.myChannels) ||
        !identical(before.communities, after.communities)) {
      Set<String> keys(HomeData data) => {
        for (final dm in data.dms) 'd:${dm.id}',
        for (final room in data.myChannels) 'c:${room.id}',
        for (final server in data.communities)
          for (final room in server.channels) 'c:${room.id}',
      };
      final lost = keys(before).difference(keys(after));
      if (lost.isNotEmpty) _revoke((t) => lost.contains(t.scopeKey));
    }
    final key = before.scope?.key;
    if (key == null ||
        after.loading ||
        after.scope?.key != key ||
        identical(before.messages, after.messages) ||
        before.messages.length < after.messages.length) {
      return;
    }
    final removed = before.messages.map((m) => m.id).toSet()
      ..removeAll(after.messages.map((m) => m.id));
    if (removed.isNotEmpty) {
      _revoke((t) => t.scopeKey == key && removed.contains(t.messageId));
    }
  }

  void _push(Map<String, dynamic> event) {
    final community = event['community_id'];
    final channel = event['channel_id'];
    switch (event['type']) {
      case 'session_revoked':
        _revoked = true;
        _endAccount();
      case 'dm_removed':
        final id = event['dm_id'];
        if (id is String) _revoke((t) => t.dmId == id);
      case 'message_deleted':
        final id = event['message_id'];
        if (id is! String || id.isEmpty) return;
        // Never allow an index response started before the deletion to
        // insert a record that was not yet present in the visible list.
        _catalog++;
        _revoke((t) => t.messageId == id);
      case 'subscription_removed':
      case 'channel_deleted':
        if (channel is String) _revoke((t) => t.channelId == channel);
      case 'member_banned':
      case 'member_removed':
        if (community is String &&
            event['user_id'] == ref.read(sessionProvider)?.userId) {
          _revoke((t) => t.communityId == community);
        }
      case 'community_channel_acl_changed':
      case 'channel_role_changed':
      case 'role_changed':
        if (event['user_id'] != null &&
            event['user_id'] != ref.read(sessionProvider)?.userId) {
          return;
        }
        if (channel is String || community is String) {
          _revoke(
            (t) => channel is String
                ? t.channelId == channel
                : t.communityId == community,
          );
        }
      case 'social_changed':
        if (event['privacy'] == true) {
          final dm = event['dm_id'];
          _revoke(
            (t) => t.dmId != null && !t.saved && (dm == null || t.dmId == dm),
          );
        }
      case 'account_changed':
      case 'dms_changed':
        if (_current?.dmId != null) unawaited(_recheck());
    }
  }

  void _refreshTimer() {
    _timer?.cancel();
    _timer = null;
    if (_current != null && !_current!.isLocal) {
      _timer = Timer.periodic(
        const Duration(seconds: 41),
        (_) => unawaited(_recheck()),
      );
    }
  }

  Future<void> _recheck() async {
    final track = _current;
    if (_rechecking || !_signedIn || track == null || track.isLocal) return;
    final request = _request;
    bool alive() => _active(request, track);
    _rechecking = true;
    try {
      final contextAvailable = await _sources.authorize(track, alive);
      if (alive() && contextAvailable != (_verified == track.id)) {
        _verified = contextAvailable ? track.id : null;
        _publish();
      }
    } catch (error) {
      if (alive()) {
        if (error is GrchatException && _denied(error.code)) {
          _failure(track, error);
        } else {
          _verified = null;
          await _pause();
        }
      }
    } finally {
      _rechecking = false;
    }
  }

  /// The widget passes the existing message-context action in [reveal].
  /// A delayed authorization cannot navigate after a new selection, login,
  /// socket, removal, or queue replacement.
  Future<bool> openSource({void Function(PlayerTrack track)? reveal}) async {
    final track = _current;
    if (!_signedIn || track == null || !state.canOpenSource) return false;
    final navigation = ++_navigation;
    if (!_syncTransport()) return false;
    final home = ref.read(homeStateProvider.notifier);
    final revision = home.selectionRevision;
    bool valid() =>
        !_closed &&
        navigation == _navigation &&
        _current == track &&
        !_protected &&
        _syncTransport();
    bool unchanged() => valid() && home.selectionRevision == revision;
    try {
      await _sources.authorize(track, unchanged, navigating: true);
      if (!unchanged()) return false;
      if (ref.read(homeStateProvider).scope?.key != track.scopeKey) {
        if (track._saved) {
          final thread = await ref.read(chatRepositoryProvider).openSaved();
          if (!unchanged() || !thread.isSaved || thread.id != track.dmId) {
            return false;
          }
          await home.selectDm(thread);
        } else {
          if (_resolve(track.scopeKey) == null) return false;
          await home.openByKey(track.scopeKey);
        }
        if (!valid() || home.selectionRevision != revision + 1) return false;
        final selected = ref.read(homeStateProvider);
        if (selected.scope?.key != track.scopeKey || selected.error != null) {
          return false;
        }
        await _sources.authorize(track, valid, navigating: true);
        if (!valid() || home.selectionRevision != revision + 1) return false;
      }
    } catch (error) {
      if (valid() && error is GrchatException && _denied(error.code)) {
        _failure(track, error);
      }
      return false;
    }
    if (!valid()) return false;
    reveal?.call(track);
    return true;
  }
}
