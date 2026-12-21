import 'dart:async';

import 'package:flutter_riverpod/flutter_riverpod.dart';

import '../app/providers.dart';
import '../auth/auth_repository.dart';
import '../transport/grchat_connection.dart';
import 'discovery_repository.dart';

/// Both views and both counters belong to one authenticated account.
class SocialNotificationState {
  const SocialNotificationState({
    this.available = false,
    this.modern = false,
    this.loading = false,
    this.historyLoaded = false,
    this.hasMorePending = false,
    this.hasMoreHistory = false,
    this.countsExact = false,
    this.pendingCount = 0,
    this.unreadCount = 0,
    this.pending = const [],
    this.history = const [],
    this.changing = const {},
    this.error,
  });

  final bool available, modern, loading, historyLoaded;
  final bool hasMorePending, hasMoreHistory, countsExact;
  final int pendingCount, unreadCount;
  final List<DiscoveryItem> pending, history;
  final Set<String> changing;
  final String? error;
}

final socialNotificationsProvider =
    NotifierProvider.autoDispose<SocialNotifications, SocialNotificationState>(
      SocialNotifications.new,
    );

class SocialNotifications extends Notifier<SocialNotificationState> {
  _Inbox? _inbox;

  @override
  SocialNotificationState build() {
    final session = ref.watch(sessionProvider);
    if (session == null) {
      _inbox = null;
      return const SocialNotificationState();
    }
    final repo = ref.watch(discoveryRepositoryProvider);
    final inbox = _Inbox(
      repo,
      () =>
          ref.mounted &&
          identical(session, ref.read(sessionProvider)) &&
          identical(repo.connection, ref.read(connectionProvider)),
      (next) => state = next,
    );
    _inbox = inbox;
    ref.onDispose(inbox.dispose);
    inbox.start();
    return const SocialNotificationState(loading: true);
  }

  Future<void> refresh() async => _inbox?.refresh();

  Future<void> loadHistory() async => _inbox?.loadHistory();

  Future<void> more({bool history = false}) async =>
      _inbox?.more(history: history);

  Future<String?> act(DiscoveryItem item, String action) async =>
      _inbox?.act(item, action);
}

enum _View { pending, history }

/// Owned by one provider build. A switch of account discards even in-flight
/// pages, subscriptions and expiry timers from the previous build.
class _Inbox {
  _Inbox(this.repo, this.isCurrent, this.publish);

  final DiscoveryRepository repo;
  final bool Function() isCurrent;
  final void Function(SocialNotificationState) publish;
  GrchatConnection get connection => repo.connection;
  late final StreamSubscription<Map<String, dynamic>> _push;
  late final StreamSubscription<ConnStatus> _status;
  Timer? _debounce, _expiry, _poll;
  bool _closed = false, _online = true, _reload = false;
  bool _available = false, _modern = false, _wantHistory = false;
  bool _historyLoaded = false, _loaded = false;
  int _revision = 0, _pendingCount = 0, _unreadCount = 0;
  int? _featuresGeneration;
  String? _pendingCursor, _historyCursor, _readError, _actionError;
  final _pending = <String, DiscoveryItem>{};
  final _history = <String, DiscoveryItem>{};
  final _changing = <String>{};
  Future<void>? _loading;
  bool get _alive => !_closed && isCurrent();
  bool get _moreLegacy => _pendingCursor != null || _historyCursor != null;

  void start() {
    _push = connection.pushes.listen(_onPush);
    _status = connection.status.listen((status) {
      if (!_alive) return;
      final online = status == ConnStatus.connected;
      if (_online == online &&
          (!online ||
              _featuresGeneration == null ||
              _featuresGeneration == connection.socketGeneration)) {
        return;
      }
      _online = online;
      _revision++;
      _featuresGeneration = null;
      if (online) {
        unawaited(refresh());
      } else {
        _readError = 'Нет соединения. Данные могут быть устаревшими.';
        _emit();
      }
    });
    // Covers a missed invalidation without a request per notification.
    _poll = Timer.periodic(const Duration(minutes: 1), (_) {
      if (_alive && _online && connection.isOpen && _loading == null) {
        unawaited(refresh());
      }
    });
    scheduleMicrotask(() {
      if (_alive) unawaited(refresh());
    });
  }

  void dispose() {
    _closed = true;
    _poll?.cancel();
    _expiry?.cancel();
    _debounce?.cancel();
    unawaited(_push.cancel());
    unawaited(_status.cancel());
  }

  void _emit() {
    if (!_alive) return;
    publish(
      SocialNotificationState(
        available: _available,
        modern: _modern,
        loading: _loading != null,
        historyLoaded: _historyLoaded,
        hasMorePending: _modern ? _pendingCursor != null : _moreLegacy,
        hasMoreHistory: _modern ? _historyCursor != null : _moreLegacy,
        countsExact:
            _loaded &&
            _online &&
            _readError == null &&
            (_modern || !_moreLegacy),
        pendingCount: _pendingCount,
        unreadCount: _unreadCount,
        pending: List.unmodifiable(_pending.values),
        history: List.unmodifiable(_history.values),
        changing: Set.unmodifiable(_changing),
        error: _actionError ?? _readError,
      ),
    );
  }

  void _clear() {
    _pending.clear();
    _history.clear();
    _pendingCount = _unreadCount = 0;
    _pendingCursor = _historyCursor = null;
    _historyLoaded = _loaded = false;
    _expiry?.cancel();
  }

  void _onPush(Map<String, dynamic> event) {
    if (!_alive) return;
    final restricted = discoveryAccessChanged(event);
    if (!restricted && event['type'] != 'social_changed') return;
    _revision++;
    if (restricted) {
      // A stale name must not survive a block, a ban or a lost role even if
      // the replacement snapshot fails.
      _clear();
      _emit();
    }
    _debounce ??= Timer(const Duration(milliseconds: 125), () {
      _debounce = null;
      if (_alive) unawaited(refresh());
    });
  }

  Future<void> loadHistory() async {
    _wantHistory = true;
    if (!_historyLoaded) await refresh();
  }

  Future<void> more({required bool history}) async {
    if (history && !_historyLoaded) return loadHistory();
    final cursor = history ? _historyCursor : _pendingCursor;
    if (_modern ? cursor == null : !_moreLegacy) return;
    await _queue(history ? _View.history : _View.pending);
  }

  Future<void> refresh() {
    _actionError = null;
    return _queue(null);
  }

  Future<void> _queue(_View? more) {
    if (!_alive || !_online) return Future.value();
    final current = _loading;
    if (current != null) {
      if (more == null) _reload = true;
      return current;
    }
    final completed = Completer<void>();
    _loading = completed.future;
    _emit();
    unawaited(_run(more, completed));
    return completed.future;
  }

  Future<void> _run(_View? more, Completer<void> completed) async {
    try {
      do {
        _reload = false;
        final revision = _revision;
        final generation = connection.socketGeneration;
        bool current() =>
            _alive &&
            _online &&
            revision == _revision &&
            connection.socketGeneration == generation;
        try {
          if (_featuresGeneration != generation) {
            final features = await connection.serverFeatures();
            if (!current()) continue;
            if (features['type'] != 'pong') {
              throw GrchatException(features['code'] as String? ?? 'UNKNOWN');
            }
            _featuresGeneration = generation;
            _available = features['social_v'] == 1;
            _modern = _available && features['social_notifications_v'] == 1;
          }
          if (!_available) {
            _clear();
          } else if (_modern) {
            await _readModern(more, current);
          } else {
            await _readLegacy(more != null, current);
          }
          if (current()) _readError = null;
        } catch (error) {
          if (current()) {
            if (error is GrchatException && error.code == 'NOT_AUTHENTICATED') {
              _clear();
            }
            _readError = discoveryError(error);
          }
        } finally {
          more = null;
        }
      } while (_alive && _online && _reload);
    } finally {
      _loading = null;
      _emit();
      completed.complete();
    }
  }

  Future<void> _readModern(_View? more, bool Function() current) async {
    final pending = more == _View.history
        ? null
        : await repo.notifications(
            cursor: more == null ? null : _pendingCursor,
          );
    if (!current()) return;
    final history = more == _View.history || (more == null && _wantHistory)
        ? await repo.notifications(
            history: true,
            cursor: more == null ? null : _historyCursor,
          )
        : null;
    if (!current()) return;
    // Do not discard the previous lists on a partial or failed refresh.
    final summary = pending ?? history!;
    if (pending != null) {
      if (more == null) _pending.clear();
      for (final item in pending.items) {
        _pending[item.id] = item;
        _history.remove(item.id);
      }
      _pendingCursor = pending.cursor;
    }
    if (history != null) {
      if (more == null) _history.clear();
      for (final item in history.items) {
        _history[item.id] = item;
        _pending.remove(item.id);
      }
      _historyCursor = history.cursor;
      _historyLoaded = true;
    }
    _loaded = true;
    _pendingCount = summary.pendingCount;
    _unreadCount = summary.unreadCount;
    _scheduleExpiry(summary.nextExpiryMs);
  }

  /// Legacy friends and invitations are independent keysets. Roles, hidden
  /// history and counts beyond the loaded pages cannot be inferred locally.
  Future<void> _readLegacy(bool more, bool Function() current) async {
    final friends = more && _pendingCursor == null
        ? null
        : await repo.feed(
            filter: 'friends',
            cursor: more ? _pendingCursor : null,
          );
    if (!current()) return;
    final invites = more && _historyCursor == null
        ? null
        : await repo.feed(
            filter: 'invitations',
            cursor: more ? _historyCursor : null,
          );
    if (!current()) return;
    final rows = <String, DiscoveryItem>{
      if (more) ..._pending,
      if (more) ..._history,
      for (final item in [...?friends?.items, ...?invites?.items])
        if (item.isSocialEdge) item.id: item,
    }.values.toList()..sort(DiscoveryItem.newestFirst);
    _clear();
    int? next;
    for (final item in rows) {
      (item.incomingPending ? _pending : _history)[item.id] = item;
      if (item.status == 'pending' && item.expires != null) {
        final ms = item.expires!.difference(DateTime.now()).inMilliseconds;
        if (ms > 0 && (next == null || ms < next)) next = ms;
      }
    }
    _pendingCursor = friends?.cursor;
    _historyCursor = invites?.cursor;
    _loaded = _historyLoaded = true;
    _pendingCount = _pending.length;
    _unreadCount = _pending.values.where((item) => !item.seen).length;
    _scheduleExpiry(next);
  }

  void _scheduleExpiry(int? ms) {
    _expiry?.cancel();
    if (ms == null) return;
    _expiry = Timer(Duration(milliseconds: ms.clamp(250, 604800000) + 100), () {
      if (_alive) unawaited(refresh());
    });
  }

  Future<String?> act(DiscoveryItem item, String action) async {
    final id = item.id;
    final current = _pending[id] ?? _history[id];
    if (!_alive ||
        !_available ||
        !_online ||
        !identical(current, item) ||
        (action == 'read' ? item.seen : !item.actions.contains(action)) ||
        !_changing.add(id)) {
      return null;
    }
    _actionError = null;
    _emit();
    try {
      String status;
      if (action == 'read') {
        await repo.read(id, stamp: _modern ? item.created : null);
        status = 'seen';
      } else {
        status = await repo.decide(id, action);
      }
      if (!_alive) return null;
      _revision++;
      _debounce?.cancel();
      _debounce = null;
      final updated = _pending[id] ?? _history[id];
      if (updated != null && updated.created == item.created) {
        _acknowledge(updated, status);
      }
      await _queue(null);
      return _alive ? status : null;
    } catch (error) {
      if (!_alive) return null;
      _actionError = discoveryError(error);
      if (error is GrchatException &&
          const {
            'NOT_FOUND',
            'NO_PERMISSION',
            'CONFLICT',
            'INVITE_EXPIRED',
            'NOT_AVAILABLE',
          }.contains(error.code)) {
        await _queue(null);
      }
      return null;
    } finally {
      _changing.remove(id);
      _emit();
    }
  }

  void _acknowledge(DiscoveryItem item, String status) {
    final incoming = item.incomingPending;
    if (incoming && !item.seen && _unreadCount > 0) _unreadCount--;
    if (status == 'seen') {
      (incoming ? _pending : _history)[item.id] = DiscoveryItem.seen(item);
    } else {
      if (incoming && _pendingCount > 0) _pendingCount--;
      _pending.remove(item.id);
      _history.remove(item.id);
    }
  }
}
