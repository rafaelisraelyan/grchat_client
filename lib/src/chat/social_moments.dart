import 'dart:async';
import 'dart:convert';
import 'dart:typed_data';
import 'dart:ui' as ui;

import 'package:crypto/crypto.dart';
import 'package:flutter/foundation.dart' show compute;
import 'package:flutter_riverpod/flutter_riverpod.dart';

import '../app/providers.dart';
import '../auth/auth_repository.dart';
import '../transport/grchat_connection.dart';
import 'file_api.dart' show MediaTransferCancelled;

part 'moment_metadata.dart';

enum MomentKind { status, story }

enum MomentAudience { self, friends }

const momentHours = {1, 6, 12, 24};
const momentReactions = {'like', 'love', 'fire', 'celebrate', 'eyes'};
const _partBytes = 24576;
const _mib = 1024 * 1024;
typedef _Json = Map<String, dynamic>;

bool _validMedia(MomentKind kind, String? mime, int size) => size == 0
    ? kind == MomentKind.status && mime == null
    : size > 0 &&
          switch (mime) {
            'image/png' => size <= 2 * _mib,
            'video/mp4' => kind == MomentKind.story && size <= 8 * _mib,
            _ => false,
          };

String _hash(Uint8List bytes) => sha256.convert(bytes).toString();
Future<String> _digest(Uint8List bytes) async =>
    bytes.length < 256 * 1024 ? _hash(bytes) : await compute(_hash, bytes);

/// The server supplies a relative lifetime. Subtract the entire request time
/// so a client clock behind the server or a delayed response cannot extend it.
class _Age {
  final stopwatch = Stopwatch()..start();
  final start = DateTime.now();
  int get ms {
    final wall = DateTime.now().difference(start).inMilliseconds;
    final monotonic = stopwatch.elapsedMilliseconds;
    return wall > monotonic ? wall : monotonic;
  }
}

class SocialMoment {
  SocialMoment._(_Json row, this._age, String viewer, this._scope)
    : id = row['id'] as String,
      version = row['version'] as int,
      authorId = row['author_id'] as String,
      nick = row['nick'] as String,
      mine = row['mine'] == true,
      kind = MomentKind.values.byName(row['kind'] as String),
      text = row['text'] as String,
      audience = MomentAudience.values.byName(row['audience'] as String),
      hours = row['hours'] as int,
      createdAt = DateTime.parse(row['created_at'] as String).toUtc(),
      expiresAt = DateTime.parse(row['expires_at'] as String).toUtc(),
      _ms = row['expires_in_ms'] as int,
      mime = row['mime'] as String?,
      sizeBytes = row['size_bytes'] as int,
      _sha = row['sha256'] as String?,
      myReaction = row['my_reaction'] as String?,
      reactions = Map<String, int>.unmodifiable(
        row['reactions'] as Map? ?? const {},
      ) {
    if (id.isEmpty ||
        version < 1 ||
        nick.isEmpty ||
        authorId.isEmpty ||
        mine != (authorId == viewer) ||
        (!mine && audience == MomentAudience.self) ||
        text.runes.length > 280 ||
        (text.trim().isEmpty && sizeBytes == 0) ||
        !momentHours.contains(hours) ||
        expiresAt.difference(createdAt) != Duration(hours: hours) ||
        _ms <= 0 ||
        _ms > Duration(hours: hours).inMilliseconds ||
        !_validMedia(kind, mime, sizeBytes) ||
        (sizeBytes == 0
            ? _sha != null
            : !RegExp(r'^[0-9a-f]{64}$').hasMatch(_sha ?? '')) ||
        (myReaction != null &&
            (mine || !momentReactions.contains(myReaction))) ||
        (reactions.isNotEmpty && !mine) ||
        reactions.entries.any(
          (e) => !momentReactions.contains(e.key) || e.value <= 0,
        )) {
      throw const FormatException('Invalid moment');
    }
  }

  final String id, authorId, nick, text;
  final int version, sizeBytes, hours, _ms;
  final bool mine;
  final MomentKind kind;
  final MomentAudience audience;
  final DateTime createdAt, expiresAt;
  final String? mime, _sha, myReaction;
  final Map<String, int> reactions;
  final _Age _age;
  final Object _scope;

  Duration get remaining => Duration(milliseconds: _ms - _age.ms);
  bool get expired => remaining <= Duration.zero;
  _Json get _key => {'id': id, 'version': version};
}

typedef SocialMomentPage = ({List<SocialMoment> items, String? cursor});

/// Client memory only. Close when the view goes away. On revocation the UI
/// also has to release any decoded image or video frames it owns.
class MomentMediaLease {
  MomentMediaLease._(this._data, this._valid, this._remove, Duration lifetime) {
    _timer = Timer(lifetime, close);
  }
  final Uint8List _data;
  final bool Function() _valid;
  final void Function() _remove;
  final _closed = Completer<void>();
  late final Timer _timer;
  Timer? _poll;
  Future<void> get revoked => _closed.future;
  bool get valid => !_closed.isCompleted && _valid();
  Uint8List get bytes {
    if (!valid) {
      close();
      throw StateError('Moment media expired');
    }
    return _data;
  }

  void close() {
    if (_closed.isCompleted) return;
    _timer.cancel();
    _poll?.cancel();
    _data.fillRange(0, _data.length, 0);
    _closed.complete();
    _remove();
  }
}

final socialMomentsRepositoryProvider = Provider<SocialMomentsRepository>((
  ref,
) {
  final wire = ref.watch(connectionProvider);
  final session = ref.watch(sessionProvider);
  // Riverpod can refresh dependencies of a mounted viewer before the widget
  // itself has observed logout. Never invent credentials or retain the old user.
  if (session == null) return SocialMomentsRepository._signedOut(wire);
  final repo = SocialMomentsRepository(
    wire,
    session,
    active: () =>
        ref.mounted &&
        identical(ref.read(sessionProvider), session) &&
        identical(ref.read(connectionProvider), wire),
  );
  ref.onDispose(repo.dispose);
  return repo;
});

class SocialMomentsRepository {
  SocialMomentsRepository._signedOut(this._wire)
    : _owner = null,
      _active = null {
    _disposed = true;
    unawaited(_changes.close());
  }

  SocialMomentsRepository(this._wire, Session session, {this._active})
    : _owner = session {
    _events = _wire.pushes.listen((event) {
      final type = event['type'];
      if (type == 'moments_changed' || type == 'social_changed') {
        _invalidate(
          clear: type == 'social_changed' || event['privacy'] != false,
        );
      }
    });
    _status = _wire.status.listen((value) {
      if (value != ConnStatus.connected ||
          _generation != _wire.socketGeneration) {
        _generation = null;
        _invalidate(clear: true);
      }
    });
  }

  final Object _scope = Object();
  final GrchatConnection _wire;
  final Session? _owner;
  Session get _session =>
      _owner ?? (throw StateError('Moment session changed'));
  final bool Function()? _active;
  final _changes = StreamController<bool>.broadcast(sync: true);
  late final StreamSubscription<_Json> _events;
  late final StreamSubscription<ConnStatus> _status;
  final _leases = <MomentMediaLease>{};
  bool _disposed = false, _busy = false;
  int _revision = 0;
  int? _generation;

  /// true means immediately clear currently visible personal data.
  Stream<bool> get changes => _changes.stream;

  void _invalidate({required bool clear}) {
    if (_disposed) return;
    if (clear) {
      _revision++;
      for (final lease in _leases.toList()) {
        lease.close();
      }
    }
    _changes.add(clear);
  }

  void dispose() {
    if (_disposed) return;
    _disposed = true;
    for (final lease in _leases.toList()) {
      lease.close();
    }
    unawaited(_events.cancel());
    unawaited(_status.cancel());
    unawaited(_changes.close());
  }

  bool _valid(int generation, int? revision) =>
      !_disposed &&
      _active?.call() != false &&
      generation == _wire.socketGeneration &&
      (revision == null || revision == _revision);

  void _guard(int generation, {int? revision, bool Function()? cancelled}) {
    if (cancelled?.call() == true) throw const MediaTransferCancelled();
    if (!_valid(generation, revision)) {
      throw StateError('Moment session changed');
    }
  }

  Future<bool> supported() async {
    if (_owner == null) return false;
    final generation = _wire.socketGeneration;
    _guard(generation);
    if (_generation == generation && generation != 0) return true;
    final pong = await _wire.serverFeatures();
    _guard(generation);
    if (pong['type'] != 'pong') {
      throw GrchatException(pong['code'] as String? ?? 'UNKNOWN');
    }
    if (pong['social_moments_v'] != 1) return false;
    _generation = generation;
    return true;
  }

  Future<_Json> _call(
    String verb,
    _Json fields, {
    int? generation,
    int? revision,
    bool Function()? cancelled,
  }) async {
    final socket = generation ?? _wire.socketGeneration;
    void guard() => _guard(socket, revision: revision, cancelled: cancelled);
    guard();
    if (!await supported()) throw GrchatException('UNSUPPORTED');
    guard();
    for (var attempt = 0; ; attempt++) {
      final result = await _wire.request(
        verb,
        fields: {'session_token': _session.token, ...fields},
      );
      guard();
      if (result['type'] == '${verb}_ok') return result;
      final delay = result['retry_after_ms'];
      // Only a signed pre-dispatch rejection is safe to retry. No transport
      // error, time-out or application failure retries an ambiguous mutation.
      if (attempt == 0 &&
          (verb == 'moment_read' || verb == 'moment_put') &&
          result['type'] == 'error' &&
          result['code'] == 'RATE_LIMITED' &&
          result['rate_scope'] == 'moment_parts' &&
          delay is int &&
          delay > 0 &&
          delay <= 1000) {
        await Future<void>.delayed(Duration(milliseconds: delay + 1));
        guard();
        continue;
      }
      throw GrchatException(result['code'] as String? ?? 'UNKNOWN');
    }
  }

  SocialMoment _one(_Json response, _Age age) {
    final item = SocialMoment._(
      response['item'] as _Json,
      age,
      _session.userId,
      _scope,
    );
    _live(item);
    return item;
  }

  void _live(SocialMoment item) {
    if (!identical(item._scope, _scope) || item.expired) {
      throw GrchatException('NOT_FOUND');
    }
  }

  Future<SocialMomentPage> page({
    String? cursor,
    String? profileId,
    MomentKind? kind,
  }) async {
    final age = _Age();
    final reply = await _call('moment_page', {
      'cursor': ?cursor,
      'profile_id': ?profileId,
      'kind': ?kind?.name,
    }, revision: _revision);
    final rows = reply['items'] as List;
    final next = reply['cursor'] as String?;
    if (rows.length > 32 ||
        (next != null && (next.isEmpty || next == cursor || rows.isEmpty))) {
      throw const FormatException('Invalid moment page');
    }
    final items = <SocialMoment>[];
    for (final raw in rows) {
      final item = SocialMoment._(raw as _Json, age, _session.userId, _scope);
      if ((profileId != null && profileId != item.authorId) ||
          (kind != null && kind != item.kind)) {
        throw const FormatException('Unexpected profile status');
      }
      if (!item.expired) items.add(item);
    }
    return (items: List<SocialMoment>.unmodifiable(items), cursor: next);
  }

  Future<SocialMoment?> statusFor(String userId) async {
    final result = await page(profileId: userId, kind: MomentKind.status);
    return result.items.singleOrNull;
  }

  Future<SocialMoment> get(SocialMoment item) async {
    _live(item);
    final age = _Age();
    final got = _one(
      await _call('moment_get', item._key, revision: _revision),
      age,
    );
    if (got.id != item.id ||
        got.version != item.version ||
        got.authorId != item.authorId ||
        got._sha != item._sha ||
        got.kind != item.kind) {
      throw const FormatException('Moment changed');
    }
    return got;
  }

  Future<T> _transfer<T>(Future<T> Function() task) async {
    if (_busy) throw GrchatException('TRANSFER_ACTIVE');
    _busy = true;
    try {
      return await task();
    } finally {
      _busy = false;
    }
  }

  /// Declared size is reserved by the server before any upload. A failed
  /// draft is abandoned, never retried as another publication.
  Future<SocialMoment> publish({
    required MomentKind kind,
    String text = '',
    MomentAudience audience = MomentAudience.self,
    int hours = 24,
    Uint8List? media,
    String? mime,
    MomentVideoConfirmation? confirmVideoMetadata,
    SocialMoment? replacing,
    bool Function()? cancelled,
  }) async {
    final photo = mime == 'image/png' || mime == 'image/jpeg';
    if (photo && media != null && media.length > 24 * _mib) {
      throw const MomentMediaException(
        'Выберите исходное фото не больше 24 МиБ.',
      );
    }
    if (!momentHours.contains(hours) ||
        text.runes.length > 280 ||
        text.contains('\u0000') ||
        (text.trim().isEmpty && media == null) ||
        (media != null && media.isEmpty) ||
        (photo
            ? media == null
            : !_validMedia(kind, mime, media?.length ?? 0)) ||
        (replacing != null &&
            (kind != MomentKind.status ||
                replacing.kind != kind ||
                !replacing.mine))) {
      throw ArgumentError('Invalid moment');
    }
    if (replacing != null) _live(replacing);
    return _transfer(() async {
      final generation = _wire.socketGeneration;
      _guard(generation, cancelled: cancelled);
      final source = media == null
          ? null
          : await _prepareMomentMedia(media, mime!, confirmVideoMetadata);
      final uploadMime = mime == null || mime == 'video/mp4'
          ? mime
          : 'image/png';
      String? draft;
      try {
        _guard(generation, cancelled: cancelled);
        final hash = source == null ? null : await _digest(source);
        _guard(generation, cancelled: cancelled);
        final begin = await _call('moment_begin', {
          'kind': kind.name,
          'text': text,
          'audience': audience.name,
          'hours': hours,
          'size_bytes': source?.length ?? 0,
          'mime': ?uploadMime,
          if (uploadMime == 'video/mp4') 'original_video_confirmed': true,
          'sha256': ?hash,
        }, generation: generation);
        final id = begin['id'] as String;
        draft = id;
        _guard(generation, cancelled: cancelled);
        if (id.isEmpty || begin['part_bytes'] != _partBytes) {
          throw const FormatException('Unexpected moment size');
        }
        if (source != null) {
          for (var offset = 0; offset < source.length; offset += _partBytes) {
            final end = (offset + _partBytes).clamp(0, source.length);
            final sent = await _call(
              'moment_put',
              {
                'id': id,
                'index': offset ~/ _partBytes,
                'data': base64Encode(
                  Uint8List.sublistView(source, offset, end),
                ),
              },
              generation: generation,
              cancelled: cancelled,
            );
            if (sent['received'] != end) {
              throw const FormatException('Invalid moment offset');
            }
          }
        }
        _guard(generation, cancelled: cancelled);
        final age = _Age();
        final result = await _call('moment_publish', {
          'id': id,
          'replaces': ?replacing?.id,
          'replaces_version': ?replacing?.version,
        }, generation: generation);
        draft = null;
        final item = _one(result, age);
        if (item.id != id ||
            item._sha != hash ||
            item.mime != uploadMime ||
            item.sizeBytes != (source?.length ?? 0) ||
            !item.mine ||
            item.kind != kind ||
            item.audience != audience ||
            item.hours != hours) {
          throw const FormatException('Invalid publication receipt');
        }
        _invalidate(clear: true);
        return item;
      } finally {
        source?.fillRange(0, source.length, 0);
        if (draft != null && _valid(generation, null)) {
          try {
            // The server deletes drafts only. This cannot remove an already
            // committed publication if its acknowledgement was lost.
            await _call('moment_abort', {'id': draft}, generation: generation);
          } catch (_) {
            // A 15 minute server-side deadline also covers a lost connection.
          }
        }
      }
    });
  }

  Future<SocialMoment> edit(
    SocialMoment item, {
    required String text,
    required MomentAudience audience,
  }) async {
    _live(item);
    if (!item.mine ||
        item.kind != MomentKind.status ||
        text.runes.length > 280 ||
        text.contains('\u0000') ||
        (text.trim().isEmpty && item.sizeBytes == 0)) {
      throw ArgumentError('Invalid status edit');
    }
    final age = _Age();
    final reply = await _call('moment_edit', {
      ...item._key,
      'text': text,
      'audience': audience.name,
    });
    final updated = _one(reply, age);
    if (updated.id != item.id ||
        updated.version != item.version + 1 ||
        updated.expiresAt != item.expiresAt ||
        !updated.mine ||
        updated.audience != audience) {
      throw const FormatException('Invalid edited status');
    }
    _invalidate(clear: true);
    return updated;
  }

  Future<void> remove(SocialMoment item) async {
    _live(item);
    if (!item.mine) throw GrchatException('NOT_FOUND');
    await _call('moment_delete', item._key);
    _invalidate(clear: true);
  }

  void _story(SocialMoment item) {
    _live(item);
    if (item.mine || item.kind != MomentKind.story) {
      throw GrchatException('NOT_FOUND');
    }
  }

  Future<void> react(SocialMoment item, String? reaction) async {
    _story(item);
    if (reaction != null && !momentReactions.contains(reaction)) {
      throw ArgumentError('Unknown reaction');
    }
    await _call('moment_react', {...item._key, 'reaction': reaction});
    _invalidate(clear: false);
  }

  /// A deliberate ordinary DM, with its own lifetime, to the story's author.
  /// Neither the source media nor the story identifier is copied into chat.
  Future<String> reply(SocialMoment item, String text) async {
    _story(item);
    if (text.trim().isEmpty ||
        text.trim().length > 2000 ||
        text.contains('\u0000')) {
      throw ArgumentError('Invalid reply');
    }
    final receipt = await _call('moment_reply', {...item._key, 'text': text});
    return receipt['dm_id'] as String;
  }

  Future<MomentMediaLease> media(
    SocialMoment item, {
    bool Function()? cancelled,
  }) async {
    _live(item);
    if (item.sizeBytes == 0) throw ArgumentError('No media');
    final revision = _revision;
    final generation = _wire.socketGeneration;
    void guard() {
      _guard(generation, revision: revision, cancelled: cancelled);
      _live(item);
    }

    guard();
    return _transfer(() async {
      final bytes = Uint8List(item.sizeBytes);
      try {
        for (var offset = 0; offset < bytes.length; offset += _partBytes) {
          guard();
          final index = offset ~/ _partBytes;
          final age = _Age();
          final response = await _call(
            'moment_read',
            {...item._key, 'index': index},
            generation: generation,
            revision: revision,
            cancelled: cancelled,
          );
          guard();
          final part = base64Decode(response['data'] as String);
          try {
            if (response['index'] != index ||
                part.length != (bytes.length - offset).clamp(0, _partBytes)) {
              throw const FormatException('Invalid moment payload');
            }
            if ((response['expires_in_ms'] as int) <= age.ms) {
              throw GrchatException('NOT_FOUND');
            }
            bytes.setRange(offset, offset + part.length, part);
          } finally {
            part.fillRange(0, part.length, 0);
          }
        }
        if (await _digest(bytes) != item._sha) {
          throw const FormatException('Moment checksum failed');
        }
        guard();
        // Confirm the same version once more after assembling the last part.
        final current = await get(item);
        guard();
        final ttl = current.remaining < item.remaining
            ? current.remaining
            : item.remaining;
        if (ttl <= Duration.zero) throw GrchatException('NOT_FOUND');
        while (_leases.length >= 3 ||
            _leases.fold<int>(
                  bytes.length,
                  (sum, lease) => sum + lease._data.length,
                ) >
                12 * _mib) {
          _leases.first.close();
        }
        late final MomentMediaLease lease;
        lease = MomentMediaLease._(
          bytes,
          () =>
              _valid(generation, revision) && !item.expired && !current.expired,
          () => _leases.remove(lease),
          ttl,
        );
        _leases.add(lease);
        // Best-effort push can be missed. Fail closed if access cannot be
        // renewed while the media is on screen.
        Future<void> renew() async {
          if (!lease.valid) {
            lease.close();
            return;
          }
          try {
            await get(item);
            if (lease.valid) {
              lease._poll = Timer(const Duration(seconds: 20), renew);
            }
          } catch (_) {
            lease.close();
          }
        }

        lease._poll = Timer(const Duration(seconds: 20), renew);
        return lease;
      } catch (_) {
        bytes.fillRange(0, bytes.length, 0);
        rethrow;
      }
    });
  }
}

class SocialMomentState {
  const SocialMomentState({
    this.items = const [],
    this.available = false,
    this.loading = false,
    this.hasMore = false,
    this.error,
  });
  final List<SocialMoment> items;
  final bool available, loading, hasMore;
  final String? error;
}

final socialMomentsProvider =
    NotifierProvider.autoDispose<SocialMoments, SocialMomentState>(
      SocialMoments.new,
    );

class SocialMoments extends Notifier<SocialMomentState> {
  _Shelf? _shelf;
  @override
  SocialMomentState build() {
    final session = ref.watch(sessionProvider);
    if (session == null) {
      _shelf = null;
      return const SocialMomentState();
    }
    final repo = ref.watch(socialMomentsRepositoryProvider);
    final shelf = _Shelf(
      repo,
      () =>
          ref.mounted &&
          identical(repo, ref.read(socialMomentsRepositoryProvider)),
      (value) => state = value,
    );
    _shelf = shelf;
    ref.onDispose(shelf.dispose);
    shelf.start();
    return const SocialMomentState(loading: true);
  }

  Future<void> refresh() async => _shelf?.load();
  Future<void> more() async => _shelf?.load(more: true);
}

class _Shelf {
  _Shelf(this.repo, this.current, this.publish);
  final SocialMomentsRepository repo;
  final bool Function() current;
  final void Function(SocialMomentState state) publish;
  final _items = <String, SocialMoment>{};
  late final StreamSubscription<bool> _events;
  Timer? _timer, _expiry, _poll;
  Future<void>? _loading;
  bool _available = false, _disposed = false;
  int _revision = 0;
  String? _cursor, _error;
  bool get _alive => !_disposed && current();

  void start() {
    _events = repo.changes.listen((clear) {
      if (!_alive) return;
      if (clear) {
        _revision++;
        _items.clear();
        _cursor = null;
        _expiry?.cancel();
        _emit();
      }
      _timer?.cancel();
      _timer = Timer(const Duration(milliseconds: 125), () {
        if (_alive) unawaited(load());
      });
    });
    _poll = Timer.periodic(const Duration(minutes: 1), (_) {
      if (_alive && _available && repo._wire.isOpen && _loading == null) {
        unawaited(load());
      }
    });
    scheduleMicrotask(() {
      if (_alive) unawaited(load());
    });
  }

  void _emit() {
    if (!_alive) return;
    _expiry?.cancel();
    _items.removeWhere((_, item) => item.expired);
    Duration? next;
    for (final item in _items.values) {
      final left = item.remaining;
      if (next == null || left < next) next = left;
    }
    if (next != null) _expiry = Timer(next, _emit);
    publish(
      SocialMomentState(
        items: List<SocialMoment>.unmodifiable(_items.values),
        available: _available,
        hasMore: _cursor != null,
        loading: _loading != null,
        error: _error,
      ),
    );
  }

  Future<void> load({bool more = false}) async {
    if (!_alive || (more && _cursor == null)) return;
    final active = _loading;
    if (active != null) {
      await active;
      if (more || !_alive) return;
      if (_loading != null) return _loading;
    }
    _timer?.cancel();
    final revision = _revision;
    Future<void> fetch() async {
      try {
        final available = await repo.supported();
        if (!_alive || revision != _revision) return;
        _available = available;
        if (!available) {
          _items.clear();
          _cursor = null;
          _error = null;
          return;
        }
        final page = await repo.page(cursor: more ? _cursor : null);
        if (!_alive || revision != _revision) return;
        if (!more) _items.clear();
        for (final item in page.items) {
          if (!item.expired) _items[item.id] = item;
        }
        _cursor = page.cursor;
        _error = null;
      } catch (_) {
        if (!_alive || revision != _revision) return;
        _items.clear();
        _cursor = null;
        _error = 'Не удалось проверить доступ. Попробуйте обновить.';
      }
    }

    _loading = fetch().whenComplete(() {
      _loading = null;
      _emit();
    });
    _emit();
    return _loading;
  }

  void dispose() {
    _disposed = true;
    _timer?.cancel();
    _expiry?.cancel();
    _poll?.cancel();
    _items.clear();
    unawaited(_events.cancel());
  }
}
