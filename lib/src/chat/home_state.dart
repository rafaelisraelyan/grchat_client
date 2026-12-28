import 'message_arrivals.dart';

import 'dart:async';
import 'dart:typed_data';

import '../auth/auth_repository.dart' show GrchatException;

import 'package:riverpod/riverpod.dart';

import '../app/providers.dart';
import '../media/media_playback.dart';
import 'broadcast_notifications.dart';
import '../call/call_session.dart';
import '../desktop/window.dart';
import '../notify/notify.dart';
import '../voice/voice_state.dart';
import 'chat_repository.dart';
import 'community_roster.dart';
import 'file_api.dart';
import 'forward_access.dart';
import 'models.dart';
import 'pending_operations.dart';
import '../transport/client_request_id.dart';

List<Message> mergeHistoryPage(List<Message> page, List<Message> arrived) {
  if (arrived.isEmpty) return page;
  final seen = page.map((m) => m.id).toSet();
  return [
    ...page,
    for (final row in arrived)
      if (seen.add(row.id)) row,
  ];
}

/// Revalidate loaded history one extra page at a time. The page cursor is
/// scoped to the current selection and is never a new message read receipt.
class HistorySweep {
  String? _next;
  int? _epoch;

  int anchor(int epoch, List<Message> rows, int recentStart) {
    final prior = _epoch == epoch && _next != null
        ? rows.indexWhere((m) => m.id == _next)
        : -1;
    return prior > 0 && prior < recentStart ? prior : recentStart;
  }

  Future<({List<Message> rows, bool hasMore})?> advance({
    required int epoch,
    required List<Message> previous,
    required int cut,
    required List<Message> fresh,
    required Future<List<Message>> Function(String before) read,
    required bool Function() current,
  }) async {
    var index = anchor(epoch, previous, cut);
    late List<Message> page;
    try {
      page = await read(previous[index].id);
    } on GrchatException catch (error) {
      // A missed deletion can invalidate the saved anchor. Restart once from
      // the boundary verified this tick. Propagate access or transport errors.
      if (error.code != 'NOT_FOUND' || index == cut) rethrow;
      if (!current()) return null;
      _next = null;
      index = cut;
      page = await read(previous[index].id);
    }
    if (!current()) return null;
    return replace(
      epoch: epoch,
      previous: previous,
      before: index,
      page: page,
      tail: [...previous.getRange(index, cut), ...fresh],
    );
  }

  ({List<Message> rows, bool hasMore}) replace({
    required int epoch,
    required List<Message> previous,
    required int before,
    required List<Message> page,
    required List<Message> tail,
  }) {
    _epoch = epoch;
    final start = page.length < 50
        ? 0
        : previous.indexWhere((m) => m.id == page.first.id);
    // No reliable overlap must never result in a gap bridged by stale data.
    _next = start > 0 ? page.first.id : null;
    if (start >= before && page.isNotEmpty) {
      throw StateError('Invalid history boundary');
    }
    final seen = <String>{};
    final rows = <Message>[
      if (start > 0) ...previous.take(start),
      ...page,
      ...tail,
    ];
    return (
      rows: rows.where((m) => seen.add(m.id)).toList(),
      hasMore: page.length == 50,
    );
  }
}

/// Selected conversation: channel or DM thread.
abstract class Scope {
  String get key;
  String get title;
}

class ChannelScope implements Scope {
  ChannelScope(this.community, this.channel);

  /// Null = standalone channel (not bound to any community).
  final Community? community;
  final Channel channel;

  @override
  String get key => 'c:${channel.id}';
  @override
  String get title => '# ${channel.name}';
}

class DmScope implements Scope {
  DmScope(this.thread, this.myId);
  final DmThread thread;
  final String myId;

  @override
  String get key => 'd:${thread.id}';
  @override
  String get title => thread.title(myId);
}

class HomeData {
  const HomeData({
    this.communities = const [],
    this.myChannels = const [],
    this.dms = const [],
    this.activeCommunityId,
    this.scope,
    this.messages = const [],
    this.members = const [],
    this.memberPage,
    this.typing = const {},
    this.unread = const {},
    this.missed = const [],
    this.presence = const {},
    this.loading = true,
    this.loadingOlder = false,
    this.hasMore = true,
    this.error,
  });

  final List<Community> communities;

  /// Standalone channels I subscribed to (community channels ride along
  /// their community).
  final List<Channel> myChannels;
  final List<DmThread> dms;

  /// null means the DM stand (Discord-like home), otherwise a community id.
  final String? activeCommunityId;
  final Scope? scope;
  final List<Message> messages;
  final List<Member> members;
  final CommunityRosterPage? memberPage;
  final Set<String> typing;
  final Map<String, int> unread;

  /// Missed calls accumulated while offline (server clears flags on read).
  final List<MissedCall> missed;

  /// Online/last-seen by user id (server `presence` snapshots + pushes).
  /// Absent = unknown: the UI shows nothing, never a fake status.
  final Map<String, PeerPresence> presence;
  final bool loading;
  final bool loadingOlder;
  final bool hasMore;
  final String? error;

  HomeData copyWith({
    List<Community>? communities,
    List<Channel>? myChannels,
    List<DmThread>? dms,
    String? Function()? activeCommunityId,
    Scope? scope,
    bool clearScope = false,
    List<Message>? messages,
    List<Member>? members,
    CommunityRosterPage? memberPage,
    Set<String>? typing,
    Map<String, int>? unread,
    List<MissedCall>? missed,
    Map<String, PeerPresence>? presence,
    bool? loading,
    bool? loadingOlder,
    bool? hasMore,
    String? error,
  }) => HomeData(
    communities: communities ?? this.communities,
    myChannels: myChannels ?? this.myChannels,
    dms: dms ?? this.dms,
    activeCommunityId: activeCommunityId == null
        ? this.activeCommunityId
        : activeCommunityId(),
    scope: clearScope ? null : scope ?? this.scope,
    messages: messages ?? this.messages,
    members: members ?? this.members,
    memberPage: memberPage ?? (members == null ? this.memberPage : null),
    typing: typing ?? this.typing,
    unread: unread ?? this.unread,
    missed: missed ?? this.missed,
    presence: presence ?? this.presence,
    loading: loading ?? this.loading,
    loadingOlder: loadingOlder ?? this.loadingOlder,
    hasMore: hasMore ?? this.hasMore,
    error: error,
  );
}

final pendingOperationsProvider = Provider<PendingOperations>(
  (ref) => const PendingOperations.profile(),
);

final chatRepositoryProvider = Provider<ChatRepository>((ref) {
  final s = ref.watch(sessionProvider);
  if (s == null) throw StateError('no session');
  return ChatRepository(
    ref.watch(connectionProvider),
    s,
    pending: ref.watch(pendingOperationsProvider),
  );
});

final pendingMessagesProvider = FutureProvider.autoDispose
    .family<List<PendingOperation>, (String?, String?)>((ref, target) {
      if (ref.watch(sessionProvider) == null) return const [];
      ref.watch(connStatusProvider);
      final (channel, dm) = target;
      return ref
          .watch(chatRepositoryProvider)
          .pendingMessages(channelId: channel, dmId: dm);
    });

final fileApiProvider = Provider<FileApi>((ref) {
  final s = ref.watch(sessionProvider);
  if (s == null) throw StateError('no session');
  return FileApi(
    ref.watch(connectionProvider),
    s,
    recovery: () =>
        ref.mounted &&
        ref.read(messageFeaturesProvider).value?.contains('file_recovery_v') ==
            true,
    transfers: () =>
        ref.mounted &&
        ref.read(messageFeaturesProvider).value?.contains('file_transfer_v') ==
            true,
  );
});

class FileCache extends Notifier<Map<String, Uint8List>> {
  @override
  Map<String, Uint8List> build() {
    ref.watch(sessionProvider.select((session) => session?.userId));
    return {};
  }

  Future<Uint8List> fetch(
    String fileId, {
    MediaTransferCancellation? cancellation,
    void Function(double)? onProgress,
  }) async {
    final hit = state[fileId];
    if (hit != null) return hit;
    final account = ref.read(sessionProvider)?.userId;
    final api = ref.read(fileApiProvider);
    final bytes = cancellation == null
        ? await api.download(fileId)
        : await api.receiveAddressed(
            fileId,
            cancellation,
            onProgress: onProgress,
          );
    if (!ref.mounted || ref.read(sessionProvider)?.userId != account) {
      throw StateError('The attachment belongs to the previous account');
    }
    // Bound the legacy in-memory attachment cache per account.
    const budget = 48 * 1024 * 1024;
    if (bytes.length <= budget) {
      final next = {...state};
      var size =
          bytes.length + next.values.fold<int>(0, (n, b) => n + b.length);
      while (size > budget && next.isNotEmpty) {
        size -= next.remove(next.keys.first)!.length;
      }
      state = {...next, fileId: bytes};
    }
    return bytes;
  }
}

final fileCacheProvider = NotifierProvider<FileCache, Map<String, Uint8List>>(
  FileCache.new,
);

final messageFeaturesProvider = FutureProvider<Set<String>>((ref) async {
  final session = ref.watch(sessionProvider);
  final connection = ref.watch(connectionProvider);
  try {
    ref.watch(connStatusProvider);
    if (session == null || !connection.isOpen) return const {};
    final result = await connection.serverFeatures();
    if (result['type'] != 'pong') throw StateError('Expected pong');
    return {
      for (final key in result.keys)
        if (result[key] == 1) key,
    };
  } catch (_) {
    if (ref.mounted) {
      final retry = Timer(const Duration(seconds: 15), () {
        if (ref.mounted) ref.invalidateSelf();
      });
      ref.onDispose(retry.cancel);
    }
    return const {};
  }
});

class ReplyDraft {
  const ReplyDraft(this.message, this.quote);
  final Message message;
  final String? quote;
  String get id => message.id;
}

final replyingMessageProvider = NotifierProvider<ReplyingMessage, ReplyDraft?>(
  ReplyingMessage.new,
);

class ReplyingMessage extends Notifier<ReplyDraft?> {
  @override
  ReplyDraft? build() {
    ref.watch(sessionProvider);
    ref.watch(homeStateProvider.select((s) => s.scope?.key));
    ref.watch(editingMessageProvider);
    // Keep ownership one-way. HomeState must never read a provider that
    // watches HomeState, including on an asynchronous edit or delete push.
    ref.listen(homeStateProvider.select((s) => s.messages), (before, after) {
      final draft = state;
      if (draft == null) return;
      final current = after.where((m) => m.id == draft.id).firstOrNull;
      if (current == null) {
        if (before?.any((m) => m.id == draft.id) == true) clear();
        return;
      }
      if (current.text == draft.message.text) return;
      final quote = draft.quote;
      if (quote != null && !current.text.contains(quote)) {
        clear();
      } else {
        begin(current, quote: quote);
      }
    });
    return null;
  }

  void begin(Message message, {String? quote}) =>
      state = ReplyDraft(message, quote);
  void clear() => state = null;
}

class HomeState extends Notifier<HomeData> {
  StreamSubscription<Map<String, dynamic>>? _pushSub;
  int _scopeEpoch = 0;
  // Metadata refresh can replace a scope instance without navigating anywhere.
  int get selectionRevision => _scopeEpoch;
  int _membersRequest = 0;
  final _dirtyReads = <String, int>{};
  final _readEpoch = <String, int>{};
  int _readOrder = 0;
  int _readSession = 0;
  bool Function()? _pendingReads;
  Timer? _readTimer;
  final firstUnread = <String, String>{};
  int _resyncEpoch = 0;
  Timer? _snapshotTimer;
  bool _checkingSnapshot = false;
  final _sweep = HistorySweep();
  int? _preferencesGeneration;
  bool _settingsUnconfirmed = true;

  (int, int) get _forwardRevision => (
    ref.read(forwardAccessProvider),
    ref.read(connectionProvider).socketGeneration,
  );

  // Domain pushes are hints. A lost push on a healthy socket must converge too.
  // Never reselect the chat here: that resets history anchors, drafts and edit mode.
  Future<void> checkSnapshots() async {
    if (_checkingSnapshot || !ref.mounted || state.loading) return;
    final conn = ref.read(connectionProvider);
    final account = ref.read(sessionProvider)?.userId;
    if (account == null ||
        !conn.isOpen ||
        ref.read(messageFeaturesProvider).value?.contains('snapshot_sync_v') !=
            true) {
      return;
    }
    final attribution = _forwardRevision;
    final gen = conn.socketGeneration,
        revision = _resyncEpoch,
        epoch = _scopeEpoch;
    bool valid() =>
        _isCurrentAccount(account) &&
        conn.socketGeneration == gen &&
        revision == _resyncEpoch &&
        attribution == _forwardRevision;
    _checkingSnapshot = true;
    try {
      final scope = state.scope;
      final reads = _readLifetime();
      await refresh();
      if (!valid()) return;
      await _loadPreferences();
      if (!valid()) return;
      await _restoreReads(reads);
      if (!valid() ||
          epoch != _scopeEpoch ||
          scope == null ||
          state.loading ||
          state.loadingOlder) {
        return;
      }
      if (scope is ChannelScope) {
        if (scope.channel.type != 'text' && scope.channel.type != 'broadcast') {
          return;
        }
        final community = scope.community;
        final current = state.communities
            .where((g) => g.id == community?.id)
            .firstOrNull;
        final channel =
            (community == null ? state.myChannels : current?.channels)
                ?.where((ch) => ch.id == scope.channel.id)
                .firstOrNull;
        if (channel == null) {
          _clearUnavailableChannel(scope);
          return;
        }
        state = state.copyWith(scope: ChannelScope(current, channel));
      } else if (scope is DmScope) {
        final thread = scope.thread.isSaved
            ? scope.thread
            : state.dms.where((d) => d.id == scope.thread.id).firstOrNull;
        if (thread == null) {
          _clearUnavailableScope(scope);
          return;
        }
        state = state.copyWith(scope: DmScope(thread, account));
      } else {
        return;
      }
      final repo = ref.read(chatRepositoryProvider);
      final previous = state.messages;
      final fresh = <Message>[];
      // Bound the background read to three pages. Discard if a delta wins the race.
      for (var i = 0; i < 3; i++) {
        final before = fresh.firstOrNull?.id;
        final page = scope is DmScope
            ? await repo.historyDm(scope.thread.id, beforeId: before)
            : await repo.historyChannel(
                (scope as ChannelScope).channel.id,
                beforeId: before,
              );
        if (!valid() ||
            epoch != _scopeEpoch ||
            !identical(previous, state.messages) ||
            state.loadingOlder) {
          return;
        }
        fresh.insertAll(0, page);
        if (page.length < 50 ||
            previous.isEmpty ||
            fresh.any((m) => m.id == previous.first.id)) {
          state = state.copyWith(messages: fresh, hasMore: page.length == 50);
          return;
        }
      }
      final cut = previous.indexWhere((m) => m.id == fresh.first.id);
      if (cut <= 0) {
        state = state.copyWith(messages: fresh, hasMore: true);
        return;
      }
      final repaired = await _sweep.advance(
        epoch: epoch,
        previous: previous,
        cut: cut,
        fresh: fresh,
        read: (before) => scope is DmScope
            ? repo.historyDm(scope.thread.id, beforeId: before)
            : repo.historyChannel(
                (scope as ChannelScope).channel.id,
                beforeId: before,
              ),
        current: () =>
            valid() &&
            epoch == _scopeEpoch &&
            identical(previous, state.messages) &&
            !state.loadingOlder,
      );
      if (repaired == null ||
          !valid() ||
          epoch != _scopeEpoch ||
          !identical(previous, state.messages) ||
          state.loadingOlder) {
        return;
      }
      state = state.copyWith(
        messages: repaired.rows,
        hasMore: repaired.hasMore,
      );
    } on GrchatException catch (error) {
      if (valid() &&
          epoch == _scopeEpoch &&
          const {
            'NOT_MEMBER',
            'BANNED',
            'NO_PERMISSION',
          }.contains(error.code)) {
        final current = state.scope;
        if (current is ChannelScope) _clearUnavailableChannel(current);
        if (current is DmScope) _clearUnavailableScope(current);
      }
    } catch (_) {
      // No speculative delivery or edits. The next interval retries.
    } finally {
      _checkingSnapshot = false;
    }
  }

  // A socket may deliver a delta between a history response and the roster
  // reply. Keep the affected rows until the initial page is installed.
  final _duringLoad = <Map<String, dynamic>>[];
  bool _overflow = false;
  final arrivals = MessageArrivals();
  void _startPage() {
    arrivals.reset();
    _duringLoad.clear();
    _overflow = false;
  }

  Future<void> _installPage(
    int epoch,
    Future<List<Message>> Function() fetch,
  ) async {
    while (_isCurrentScope(epoch)) {
      final revision = _forwardRevision;
      final page = await fetch();
      if (!_isCurrentScope(epoch)) return;
      if (_overflow) {
        _startPage();
        continue;
      }
      final merged = mergeHistoryPage(
        revision == _forwardRevision ? page : redactForwards(page),
        state.messages,
      );
      final changes = _duringLoad.toList();
      _startPage();
      state = state.copyWith(messages: merged, loading: false);
      for (final change in changes) {
        if (!_isCurrentScope(epoch)) return;
        _onPush(change);
      }
      return;
    }
  }

  int _accessEpoch = 0;
  int _dmEpoch = 0;
  Timer? _dmPreviewTimer;
  int _settingsEpoch = 0;
  Timer? _settingsTimer;
  final _preferences = <String, bool>{};

  bool muted(String key) => _preferences[key] ?? false;

  Future<void> setDmPinned(String id, bool pinned) async {
    final session = ref.read(sessionProvider);
    final flags = await ref.read(messageFeaturesProvider.future);
    if (!ref.mounted ||
        session == null ||
        ref.read(sessionProvider) != session) {
      return;
    }
    if (!flags.contains('dm_metadata_v')) throw StateError('Unsupported');
    await ref.read(chatRepositoryProvider).pinDm(id, pinned);
    if (ref.mounted && ref.read(sessionProvider) == session) {
      await refreshDms();
    }
  }

  Future<void> setMuted(String key, bool mute) async {
    final session = ref.read(sessionProvider);
    final repo = ref.read(chatRepositoryProvider);
    final flags = await ref.read(messageFeaturesProvider.future);
    if (!ref.mounted ||
        ref.read(sessionProvider) != session ||
        session == null) {
      return;
    }
    if (flags.contains('notifications_v')) {
      await repo.notifications([key], muted: mute);
      if (!ref.mounted || ref.read(sessionProvider) != session) return;
    } else if (!key.startsWith('c:')) {
      throw StateError('Unsupported');
    }
    _settingsEpoch++;
    _preferences[key] = mute;
    if (_settingsUnconfirmed) _resyncPreferences();
    state = state.copyWith();
    if (key.startsWith('d:') && flags.contains('dm_metadata_v')) {
      await refreshDms();
    }
    if (key.startsWith('c:')) {
      final local = (account: session.userId, channel: key.substring(2));
      await setBroadcastNotificationsMuted(local, mute);
      if (ref.mounted) {
        ref.invalidate(broadcastNotificationsMutedProvider(local));
      }
    }
  }

  void _resyncPreferences() {
    _settingsEpoch++;
    _settingsUnconfirmed = true;
    _settingsTimer?.cancel();
    _settingsTimer = Timer(const Duration(milliseconds: 300), _loadPreferences);
  }

  Future<void> _loadPreferences() async {
    final epoch = ++_settingsEpoch;
    final session = ref.read(sessionProvider);
    if (session == null) return;
    final generation = ref.read(connectionProvider).socketGeneration;
    bool valid() =>
        ref.mounted &&
        epoch == _settingsEpoch &&
        ref.read(sessionProvider) == session &&
        ref.read(connectionProvider).socketGeneration == generation;
    try {
      final flags = await ref.read(messageFeaturesProvider.future);
      if (!valid() || !flags.contains('notifications_v')) return;
      final repo = ref.read(chatRepositoryProvider);
      final keys = <String>{
        for (final t in state.dms) 'd:${t.id}',
        for (final t in state.myChannels) 'c:${t.id}',
        for (final g in state.communities) ...[
          'g:${g.id}',
          for (final t in g.channels) 'c:${t.id}',
        ],
      }.toList();
      final next = <String, bool>{};
      for (var i = 0; i < keys.length; i += 256) {
        next.addAll(await repo.notifications(keys.skip(i).take(256).toList()));
        if (!valid()) return;
      }
      for (final ch in state.myChannels) {
        final key = 'c:${ch.id}';
        final local = (account: session.userId, channel: ch.id);
        final old = await broadcastNotificationsMuted(local);
        if (!valid()) return;
        if (old && !next.containsKey(key)) {
          next.addAll(
            await repo.notifications([key], muted: true, importing: true),
          );
          if (!valid()) return;
        }
        if (next.containsKey(key) && next[key] != old) {
          await setBroadcastNotificationsMuted(local, next[key]!);
          if (!valid()) return;
          ref.invalidate(broadcastNotificationsMutedProvider(local));
        }
      }
      if (!valid()) return;
      _preferences
        ..clear()
        ..addAll(next);
      _preferencesGeneration = ref.read(connectionProvider).socketGeneration;
      _settingsUnconfirmed = false;
      state = state.copyWith();
    } catch (_) {
      /* Keep the last confirmed state until refresh. */
    }
  }

  bool get _syncedReads =>
      ref.read(messageFeaturesProvider).value?.contains('read_state_v') == true;

  void _cancelReadPages() {
    _readSession++;
    _readTimer?.cancel();
    _pendingReads = null;
    _dirtyReads.clear();
    _readEpoch.clear();
  }

  bool Function() _readLifetime() {
    final session = _readSession;
    final reconnect = _resyncEpoch;
    final conn = ref.read(connectionProvider);
    final generation = conn.socketGeneration;
    return () =>
        ref.mounted &&
        session == _readSession &&
        reconnect == _resyncEpoch &&
        identical(ref.read(connectionProvider), conn) &&
        conn.socketGeneration == generation;
  }

  // Compare the order taken at the beginning of a restore, but publish it
  // only with a successful response. Reserving every scope up front would
  // drop a queued push if an earlier page failed before reaching that scope.
  Future<void> _readPage(
    List<String> page,
    Map<String, int> epoch,
    bool Function() current, {
    String? mark,
    bool restoring = false,
  }) async {
    if (!current()) return;
    bool relevant(String key) => restoring
        ? (_readEpoch[key] ?? 0) < epoch[key]!
        : _readEpoch[key] == epoch[key];
    final keys = page.where(relevant).toList(growable: false);
    if (keys.isEmpty) return;
    final first = <String, String>{};
    final counts = await ref
        .read(chatRepositoryProvider)
        .readCounts(keys, mark: mark, first: first);
    if (!current()) return;
    Map<String, int>? next;
    for (final k in keys) {
      if (!relevant(k)) continue;
      if (restoring) _readEpoch[k] = epoch[k]!;
      next ??= {...state.unread};
      firstUnread.remove(k);
      if (first[k] case final id?) firstUnread[k] = id;
      final count = counts[k] ?? 0;
      if (count > 0) {
        next[k] = count;
      } else {
        next.remove(k);
      }
    }
    if (next != null) state = state.copyWith(unread: next);
  }

  Future<void> _restoreReads(bool Function() current) async {
    if (!current()) return;
    final order = ++_readOrder;
    try {
      final flags = await ref.read(messageFeaturesProvider.future);
      if (!current() || !flags.contains('read_state_v')) return;
      final keys = <String>{
        for (final dm in state.dms) 'd:${dm.id}',
        for (final community in state.communities)
          for (final channel in community.channels)
            if (channel.type == 'text') 'c:${channel.id}',
      };
      final epoch = <String, int>{};
      for (final key in keys) {
        if ((_readEpoch[key] ?? 0) < order) {
          epoch[key] = order;
        }
      }
      await ref
          .read(chatRepositoryProvider)
          .visitReadPages(
            epoch.keys,
            current: current,
            visit: (page) => _readPage(page, epoch, current, restoring: true),
          );
    } catch (_) {
      // A missed read snapshot is retried at the next reconnect.
    }
  }

  void _syncAfterPush(Map<String, dynamic> event) {
    if (!_syncedReads || event['kind'] == 'post') return;
    final dm = event['dm_id'];
    final channel = event['channel_id'];
    if (dm == null &&
        !state.communities.any(
          (community) => community.channels.any(
            (c) => c.id == channel && c.type == 'text',
          ),
        )) {
      return;
    }
    final key = dm != null ? 'd:$dm' : 'c:$channel';
    if (_pendingReads?.call() == false) {
      _readTimer?.cancel();
      _dirtyReads.clear();
    }
    _dirtyReads[key] = _readEpoch[key] = ++_readOrder;
    if (_readTimer?.isActive == true) return;
    final active = _readLifetime();
    bool current() => active() && _syncedReads;
    _pendingReads = current;
    _readTimer = Timer(const Duration(milliseconds: 450), () async {
      _pendingReads = null;
      final epoch = Map.of(_dirtyReads);
      _dirtyReads.clear();
      if (!current() || epoch.isEmpty) return;
      try {
        await ref
            .read(chatRepositoryProvider)
            .visitReadPages(
              epoch.keys,
              current: current,
              visit: (page) async {
                try {
                  await _readPage(page, epoch, current);
                } catch (_) {
                  // Keep the last confirmed state for just this page.
                }
              },
            );
      } catch (_) {
        // A retired connection can invalidate the native cursor itself.
      }
    });
  }

  Future<void> markRead(Message message) async {
    final scope = state.scope;
    if (!_syncedReads ||
        scope == null ||
        !state.messages.any((m) => m.id == message.id)) {
      throw StateError('unavailable');
    }
    final key = scope.key;
    _dirtyReads.remove(key);
    final order = _readEpoch[key] = ++_readOrder;
    await _readPage([key], {key: order}, _readLifetime(), mark: message.id);
  }

  /// Last text/dm scope the user actually read. Voice leave returns here
  /// (§24); voice scope itself is never recorded.
  Scope? lastTextScope;

  @override
  HomeData build() {
    ref.watch(sessionProvider.select((session) => session?.userId));
    // Two logins for the same account can share a socket. Retire the older
    // read snapshot even when the visible selection survives that transition.
    ref.listen(sessionProvider, (_, _) => _cancelReadPages());
    ref.listen(forwardAccessProvider, (_, _) {
      if (!ref.mounted) return;
      final rows = redactForwards(state.messages);
      if (!identical(rows, state.messages)) {
        state = state.copyWith(messages: rows);
      }
    });
    _scopeEpoch++;
    lastTextScope = null;
    ref.onDispose(() {
      _cancelReadPages();
      _startPage();
      firstUnread.clear();
      _settingsTimer?.cancel();
      _dmPreviewTimer?.cancel();
      _dmPreviewTimer = null;
      _snapshotTimer?.cancel();
      _settingsUnconfirmed = true;
      _preferencesGeneration = null;
      _preferences.clear();
      _dmEpoch++;
      _settingsEpoch++;
      _accessEpoch++;
      _resyncEpoch++;
      final sub = _pushSub;
      _pushSub = null;
      if (sub != null) unawaited(sub.cancel());
    });
    return const HomeData();
  }

  bool _isCurrentScope(int epoch) => ref.mounted && _scopeEpoch == epoch;

  bool _isCurrentAccount(String? account) =>
      ref.mounted && ref.read(sessionProvider)?.userId == account;

  Future<void> init() async {
    final account = ref.read(sessionProvider)?.userId;
    final reads = _readLifetime();
    final repo = ref.read(chatRepositoryProvider);
    try {
      final comms = await repo.myCommunities();
      if (!_isCurrentAccount(account)) return;
      // Tolerated: old servers have no list_my_channels yet.
      List<Channel> chans = const [];
      try {
        chans = await repo.myChannels();
      } catch (_) {}
      if (!_isCurrentAccount(account)) return;
      final dms = await _readDms(repo);
      if (!_isCurrentAccount(account)) return;
      state = state.copyWith(
        communities: comms,
        myChannels: chans,
        dms: dms,
        loading: false,
      );
      _pushSub ??= ref.read(connectionProvider).pushes.listen((event) {
        if (_isCurrentAccount(account)) _onPush(event);
      });
      _snapshotTimer?.cancel();
      _snapshotTimer = Timer.periodic(
        const Duration(seconds: 45),
        (_) => unawaited(checkSnapshots()),
      );
      _resyncPreferences();
      unawaited(_restoreReads(reads));
      if (comms.isNotEmpty && comms.first.channels.isNotEmpty) {
        await selectChannel(comms.first, comms.first.channels.first);
      } else if (state.dms.isNotEmpty) {
        await selectDm(state.dms.first);
      }
      if (!_isCurrentAccount(account)) return;
      await checkMissed();
    } catch (e) {
      if (_isCurrentAccount(account)) {
        state = state.copyWith(loading: false, error: e.toString());
      }
    }
  }

  /// Calls missed while offline. Server flags are one-shot: each record
  /// is reported once, so repeats are safe.
  Future<void> checkMissed() async {
    final account = ref.read(sessionProvider)?.userId;
    try {
      final missed = await ref.read(chatRepositoryProvider).missedCalls();
      if (_isCurrentAccount(account) && missed.isNotEmpty) {
        state = state.copyWith(missed: [...state.missed, ...missed]);
      }
    } catch (_) {}
  }

  void clearMissed() {
    if (state.missed.isNotEmpty) state = state.copyWith(missed: []);
  }

  /// Open the DM of the first missed call (banner action).
  Future<void> openMissed() async {
    final missed = state.missed;
    if (missed.isEmpty) return;
    final dmId = missed.first.dmId;
    final threads = state.dms.where((d) => d.id == dmId);
    state = state.copyWith(missed: []);
    if (threads.isNotEmpty) await selectDm(threads.first);
  }

  /// System notification unless the user is already looking at it.
  /// Call records never toast: they arrive after the fact (the ringing
  /// toast, banner and chat card already cover the call), so notifying
  /// them looks like stale spam. Same for belated pushes.
  void _maybeNotify(Message msg, String key) {
    if (msg.isCall) return;
    var body = msg.text.trim();
    if (body.isEmpty) {
      body = msg.attachments.isEmpty ? 'Новое сообщение' : 'Вложение';
    }
    if (body.length > 120) body = '${body.substring(0, 120)}…';
    unawaited(
      _notifyChat(
        key: key,
        channelId: msg.channelId,
        authorNick: msg.authorNick,
        createdAt: msg.createdAt,
        body: body,
        useBroadcastMute: msg.isPost,
        tagPrefix: 'chat',
      ),
    );
  }

  Future<void> _notifyChat({
    required String key,
    required String? channelId,
    required String authorNick,
    required String? createdAt,
    required String body,
    required bool useBroadcastMute,
    required String tagPrefix,
    bool suppressInOpenChat = true,
  }) async {
    final account = ref.read(sessionProvider)?.userId;
    if (account == null) return;
    final created = DateTime.tryParse(createdAt ?? '') ?? DateTime.now();
    if (DateTime.now().difference(created) > const Duration(minutes: 3)) {
      return;
    }
    bool sameAccount() =>
        ref.mounted && ref.read(sessionProvider)?.userId == account;
    try {
      final flags = await ref.read(messageFeaturesProvider.future);
      if (!sameAccount()) return;
      final connection = ref.read(connectionProvider);
      bool confirmed() =>
          !flags.contains('notifications_v') ||
          (!_settingsUnconfirmed &&
              _preferencesGeneration == connection.socketGeneration);
      if (!confirmed() || flags.isEmpty && connection.cacheEndpoint != null) {
        return;
      }
      if (muted(key) ||
          channelId != null &&
              state.communities.any(
                (g) =>
                    muted('g:${g.id}') &&
                    g.channels.any((ch) => ch.id == channelId),
              )) {
        return;
      }
      if (useBroadcastMute && channelId != null) {
        final muted = await broadcastNotificationsMuted((
          account: account,
          channel: channelId,
        ));
        if (muted || !sameAccount()) return;
      }
      if (suppressInOpenChat &&
          await windowEngaged() &&
          sameAccount() &&
          state.scope?.key == key) {
        return;
      }
      if (!sameAccount()) return;
      if (!confirmed() || muted(key)) return;
      final backend = ref.read(notifyBackendProvider);
      if (!backend.supported) return;
      backend.showMessage(
        tag: '$tagPrefix:$key',
        title: channelId == null
            ? authorNick
            : '${_channelName(channelId)} · $authorNick',
        body: body,
        onTap: () async {
          if (!sameAccount()) return;
          await focusWindow();
          if (sameAccount()) await openByKey(key);
        },
      );
    } catch (_) {}
  }

  String _channelName(String? channelId) {
    if (channelId == null) return 'Чат';
    String? name;
    var broadcast = false;
    for (final comm in state.communities) {
      for (final ch in comm.channels) {
        if (ch.id == channelId) {
          name = ch.name;
          broadcast = ch.isBroadcast;
        }
      }
    }
    for (final ch in state.myChannels) {
      if (ch.id == channelId) {
        name = ch.name;
        broadcast = true;
      }
    }
    if (name == null) return 'Чат';
    return broadcast ? name : '#$name';
  }

  /// Jump to a conversation by scope key (notification tap).
  Future<void> openByKey(String key) async {
    if (key.startsWith('d:')) {
      final id = key.substring(2);
      final threads = state.dms.where((d) => d.id == id);
      if (threads.isNotEmpty) await selectDm(threads.first);
    } else if (key.startsWith('c:')) {
      final id = key.substring(2);
      for (final comm in state.communities) {
        final chs = comm.channels.where((c) => c.id == id);
        if (chs.isNotEmpty) {
          await selectChannel(comm, chs.first);
          return;
        }
      }
      final mine = state.myChannels.where((c) => c.id == id);
      if (mine.isNotEmpty) await selectStandaloneChannel(mine.first);
    }
  }

  Future<void> refresh() async {
    final account = ref.read(sessionProvider)?.userId;
    final repo = ref.read(chatRepositoryProvider);
    final comms = await repo.myCommunities();
    if (!_isCurrentAccount(account)) return;
    // Tolerated: old servers have no list_my_channels yet.
    List<Channel> chans = state.myChannels;
    try {
      chans = await repo.myChannels();
    } catch (_) {}
    final dms = await _readDms(repo);
    if (_isCurrentAccount(account)) {
      _stopRevokedPlayback(comms);
      state = state.copyWith(communities: comms, myChannels: chans, dms: dms);
    }
  }

  /// Called after the transport reconnects: re-auth if needed, then
  /// reload lists and the current conversation. Returns false when
  /// the session is dead with no saved credentials (caller logs out).
  Future<bool> resync() async {
    _settingsUnconfirmed = true;
    final epoch = ++_resyncEpoch;
    final account = ref.read(sessionProvider)?.userId;
    final generation = ref.read(connectionProvider).socketGeneration;
    bool active() =>
        _isCurrentAccount(account) &&
        _resyncEpoch == epoch &&
        ref.read(connectionProvider).socketGeneration == generation;
    final auth = ref.read(authRepositoryProvider);
    final restored = await auth.ensureSession();
    if (!active()) return true;
    if (!restored) {
      final s = auth.session;
      if (s == null) return false;
    }
    final s = ref.read(authRepositoryProvider).session;
    if (s != null) ref.read(sessionProvider.notifier).set(s);
    try {
      final reads = _readLifetime();
      state = state.copyWith(typing: {}, presence: {});
      await refresh();
      if (!active()) return true;
      _resyncPreferences();
      unawaited(_restoreReads(reads));
    } catch (_) {
      if (!active()) {
        return true; // Retry the open scope even if one of the lists failed.
      }
    }
    final scope = state.scope;
    try {
      if (scope is ChannelScope) {
        if (scope.community == null) {
          final mine = state.myChannels.where((c) => c.id == scope.channel.id);
          if (mine.isEmpty) {
            _clearUnavailableChannel(scope);
            return true;
          }
          await selectStandaloneChannel(mine.first);
        } else {
          final comms = state.communities.where(
            (c) => c.id == scope.community!.id,
          );
          if (comms.isEmpty) {
            _clearUnavailableChannel(scope);
            return true;
          }
          final chs = comms.first.channels.where(
            (c) => c.id == scope.channel.id,
          );
          if (chs.isEmpty) {
            _clearUnavailableChannel(scope);
            return true;
          }
          await selectChannel(comms.first, chs.first);
        }
      } else if (scope is DmScope) {
        final threads = scope.thread.isSaved
            ? [scope.thread]
            : state.dms.where((d) => d.id == scope.thread.id);
        if (threads.isEmpty) {
          _scopeEpoch++;
          state = state.copyWith(
            clearScope: true,
            messages: [],
            members: [],
            typing: {},
          );
          return true;
        }
        await selectDm(threads.first);
      }
    } catch (_) {}
    await checkMissed();
    return true;
  }

  Future<void> selectChannel(Community? community, Channel channel) async {
    if (channel.type != 'text' && channel.type != 'broadcast') return;
    final epoch = ++_scopeEpoch;
    _startPage();
    lastTextScope = ChannelScope(community, channel);
    // Reading text while in a call folds the window, never stops media (§33).
    minimizeLiveCall(ref);
    ref.read(editingMessageProvider.notifier).clear();
    state = state.copyWith(
      activeCommunityId: () => community?.id,
      scope: ChannelScope(community, channel),
      messages: const [],
      members: const [],
      typing: {},
      loading: true,
      loadingOlder: false,
      hasMore: true,
      unread: community != null && channel.type == 'text' && _syncedReads
          ? state.unread
          : ({...state.unread}..remove('c:${channel.id}')),
    );
    final repo = ref.read(chatRepositoryProvider);
    try {
      await _installPage(epoch, () => repo.historyChannel(channel.id));
      // Standalone channels have no community roster.
      if (!_isCurrentScope(epoch)) return;
      final page = community == null
          ? null
          : await ref
                .read(communityRosterRepositoryProvider)
                .page(community.id, query: '');
      if (!_isCurrentScope(epoch)) return;
      state = state.copyWith(
        members: page?.members ?? const [],
        memberPage: page,
        loading: false,
      );
      if (community != null) {
        final voice = ref.read(voiceStateProvider.notifier);
        final session = ref.read(voiceSessionProvider.notifier);
        for (final ch in community.channels) {
          if (ch.type != 'text') voice.refresh(ch.id).catchError((_) {});
          // Voice caps for the roster header (nicks/mutes/limit, no join).
          if (ch.type == 'voice') {
            session.refreshChannel(ch.id).catchError((_) {});
          }
        }
      }
    } catch (e) {
      if (_isCurrentScope(epoch)) {
        state = state.copyWith(loading: false, error: _historyError(e));
      }
    }
  }

  void browseCommunity(String? id) {
    if (id != null &&
        !state.communities.any((community) => community.id == id)) {
      return;
    }
    state = state.copyWith(activeCommunityId: () => id);
  }

  /// Opens a standalone channel found via search (no community context).
  Future<void> selectStandaloneChannel(Channel channel) =>
      selectChannel(null, channel);

  /// Focus a voice channel scope: no history load, no composer. If our live
  /// voice session is in this channel, expand the window (§17, no rejoin);
  /// otherwise the scope just selects and the tile offers joining.
  void selectVoiceScope(Community? community, Channel channel) {
    if (channel.type != 'voice') return;
    _scopeEpoch++;
    state = state.copyWith(
      activeCommunityId: () => community?.id,
      scope: ChannelScope(community, channel),
      messages: const [],
      members: const [],
      typing: {},
      loading: false,
      loadingOlder: false,
      unread: {...state.unread}..remove('c:${channel.id}'),
    );
    final session = ref.read(voiceSessionProvider);
    if (session != null && session.channelId == channel.id) {
      ref.read(voiceSessionProvider.notifier).setMinimized(false);
    }
  }

  /// After leaving a voice channel, go back to the last viewed text/dm
  /// scope when it still exists (§24). Stays put otherwise.
  Future<void> reselectLastText() async {
    final last = lastTextScope;
    if (last is DmScope) {
      final threads = last.thread.isSaved
          ? [last.thread]
          : state.dms.where((d) => d.id == last.thread.id);
      if (threads.isNotEmpty) {
        await selectDm(threads.first);
      }
    } else if (last is ChannelScope) {
      final lc = last.channel;
      if (lc.type != 'text' && lc.type != 'broadcast') return;
      if (last.community == null) {
        final mine = state.myChannels.where((c) => c.id == lc.id);
        if (mine.isNotEmpty) await selectStandaloneChannel(mine.first);
      } else {
        final comms = state.communities.where(
          (c) => c.id == last.community!.id,
        );
        if (comms.isEmpty) return;
        final chs = comms.first.channels.where((c) => c.id == lc.id);
        if (chs.isNotEmpty) await selectChannel(comms.first, chs.first);
      }
    }
  }

  Future<void> selectDm(DmThread thread) async {
    final epoch = ++_scopeEpoch;
    _startPage();
    lastTextScope = DmScope(thread, ref.read(sessionProvider)?.userId ?? '');
    minimizeLiveCall(ref);
    ref.read(editingMessageProvider.notifier).clear();
    final myId = ref.read(sessionProvider)?.userId ?? '';
    state = state.copyWith(
      activeCommunityId: () => null,
      scope: DmScope(thread, myId),
      messages: const [],
      members: thread.members
          .map((m) => Member(userId: m.userId, nick: m.nick, role: ''))
          .toList(),
      typing: {},
      loading: true,
      loadingOlder: false,
      hasMore: true,
      unread: _syncedReads
          ? state.unread
          : ({...state.unread}..remove('d:${thread.id}')),
    );
    try {
      await _installPage(
        epoch,
        () => ref.read(chatRepositoryProvider).historyDm(thread.id),
      );
    } catch (e) {
      if (_isCurrentScope(epoch)) {
        state = state.copyWith(loading: false, error: _historyError(e));
      }
    }
    // 1-1 peer presence, best effort: a missing snapshot leaves the
    // status unknown (no fake "offline"), pushes keep it fresh after.
    if (_isCurrentScope(epoch) && !thread.isGroup) {
      final others = thread.members.where((m) => m.userId != myId).toList();
      if (others.isNotEmpty) refreshPresence([others.first.nick]);
    }
  }

  /// Refreshes online/last-seen for [nicks] into [HomeData.presence].
  /// Silent on failure (old servers lack the endpoint): unknown stays
  /// unknown instead of flashing a wrong status.
  Future<void> refreshPresence(List<String> nicks) async {
    if (nicks.isEmpty) return;
    final account = ref.read(sessionProvider)?.userId;
    try {
      final fresh = await ref.read(chatRepositoryProvider).presence(nicks);
      if (!_isCurrentAccount(account) || fresh.isEmpty) return;
      state = state.copyWith(presence: {...state.presence, ...fresh});
    } catch (_) {}
  }

  /// The DM stand: DMs only, no channels. Keeps the selected DM if any.
  void goHome() {
    _scopeEpoch++;
    minimizeLiveCall(ref);
    ref.read(editingMessageProvider.notifier).clear();
    final dm = state.scope is DmScope ? state.scope : null;
    state = HomeData(
      communities: state.communities,
      myChannels: state.myChannels,
      dms: state.dms,
      activeCommunityId: null,
      scope: dm,
      messages: dm == null ? const [] : state.messages,
      members: dm == null ? const [] : state.members,
      typing: {},
      unread: state.unread,
      loading: false,
    );
  }

  // Move the id index only across immutable prepends. A push, edit, snapshot
  // or account change supplies a different list and cannot reuse stale ids.
  // An Expando does not keep a retired history alive.
  final _pageIds = Expando<Set<String>>();

  static const historyFrameError =
      'Сервер не смог передать даже уменьшенную страницу истории. '
      'Объём данных превышает допустимый размер.';

  static String _historyError(Object error) =>
      error is GrchatException && error.code == 'FRAME_TOO_LARGE'
      ? historyFrameError
      : error.toString();

  int _olderLimit(bool textChat) {
    final messages = state.messages;
    if (!textChat || messages.length < 100) return 50;
    final features = ref.read(messageFeaturesProvider).asData?.value;
    if (features?.contains('history_page_v') != true) return 50;
    final plain = messages
        .take(100)
        .every(
          (m) => m.kind == 'text' && m.attachments.isEmpty && m.media == null,
        );
    return plain ? 100 : 50;
  }

  /// Loads an older page above the current first message.
  /// Returns how many messages were prepended.
  Future<int> loadOlder() async {
    final scope = state.scope;
    if (scope == null ||
        state.loadingOlder ||
        !state.hasMore ||
        state.messages.isEmpty) {
      return 0;
    }
    final epoch = _scopeEpoch;
    state = state.copyWith(loadingOlder: true);
    try {
      final repo = ref.read(chatRepositoryProvider);
      final revision = _forwardRevision;
      final beforeId = state.messages.first.id;
      final limit = _olderLimit(
        scope is DmScope ||
            scope is ChannelScope && scope.channel.type == 'text',
      );
      late final List<Message> older;
      if (scope is ChannelScope) {
        older = await repo.historyChannel(
          scope.channel.id,
          beforeId: beforeId,
          limit: limit,
        );
      } else if (scope is DmScope) {
        older = await repo.historyDm(
          scope.thread.id,
          beforeId: beforeId,
          limit: limit,
        );
      } else {
        state = state.copyWith(loadingOlder: false);
        return 0;
      }
      if (!_isCurrentScope(epoch)) return 0;
      final current = state.messages;
      final known = _pageIds[current] ?? current.map((m) => m.id).toSet();
      final page = revision == _forwardRevision ? older : redactForwards(older);
      final fresh = page.where((m) => known.add(m.id)).toList();
      final merged = fresh.isEmpty ? current : [...fresh, ...current];
      _pageIds[current] = null;
      _pageIds[merged] = known;
      state = state.copyWith(
        messages: merged,
        loadingOlder: false,
        hasMore: fresh.isNotEmpty && older.length >= limit,
      );
      return fresh.length;
    } catch (error) {
      if (_isCurrentScope(epoch)) {
        state = state.copyWith(
          loadingOlder: false,
          error: error is GrchatException && error.code == 'FRAME_TOO_LARGE'
              ? historyFrameError
              : null,
        );
      }
      return 0;
    }
  }

  Future<void> send(String text) async {
    final scope = state.scope;
    final t = text.trim();
    if (scope == null || t.isEmpty) return;
    final repo = ref.read(chatRepositoryProvider);
    if (scope is ChannelScope && scope.channel.type == 'broadcast') {
      await repo.sendChannel(scope.channel.id, t);
      return;
    }
    final session = ref.read(sessionProvider);
    final epoch = _scopeEpoch;
    final conn = ref.read(connectionProvider);
    final generation = conn.socketGeneration;
    var supported = (await ref.read(messageFeaturesProvider.future))
        .contains('message_reply_v');
    if (!supported && conn.cacheEndpoint != null) {
      final pong = await conn.request('ping');
      if (pong['type'] != 'pong') throw GrchatException('OPERATION_PENDING');
      supported = pong['message_reply_v'] == 1;
    }
    if (!_isCurrentScope(epoch) ||
        ref.read(sessionProvider) != session ||
        generation != conn.socketGeneration) {
      throw GrchatException('OPERATION_PENDING');
    }
    if ((supported || conn.cacheEndpoint != null) &&
        (scope is ChannelScope || scope is DmScope)) {
      final revision = arrivals.revision;
      final ack = await repo.messageAction(
        'message_send',
        text: t,
        requestId: newClientRequestId(),
        legacyPlainText: !supported,
        channelId: scope is ChannelScope ? scope.channel.id : null,
        dmId: scope is DmScope ? scope.thread.id : null,
      );
      if (_isCurrentScope(epoch) &&
          generation == conn.socketGeneration &&
          ack['type'] == 'message_sent') {
        arrivals.confirmed(revision, ack['message_id']);
      }
    } else if (scope is ChannelScope) {
      await repo.sendChannel(scope.channel.id, t);
    } else if (scope is DmScope) {
      await repo.sendDm(scope.thread.id, t);
    }
  }

  Future<void> reactTo(Message message, String? reaction) async {
    final scope = state.scope;
    final epoch = _scopeEpoch;
    final repo = ref.read(chatRepositoryProvider);
    if (scope == null || !state.messages.any((m) => m.id == message.id)) return;
    final response = await repo.messageAction(
      'message_react',
      requestId: newClientRequestId(),
      origin: message.id,
      reaction: reaction,
      dmId: scope is DmScope ? scope.thread.id : null,
      channelId: scope is ChannelScope ? scope.channel.id : null,
    );
    if (_isCurrentScope(epoch)) _applyReaction(response);
  }

  void _applyReaction(Map<String, dynamic> event) {
    final id = event['message_id'];
    if (!state.messages.any((m) => m.id == id)) return;
    state = state.copyWith(
      messages: [
        for (final m in state.messages)
          m.id == id ? m.withAction(m.action.reactionChanged(event)) : m,
      ],
    );
  }

  Future<void> editMessage(
    String messageId,
    String text, {
    CaptionSide? captionSide,
  }) async {
    await ref
        .read(chatRepositoryProvider)
        .editMessage(messageId, text, captionSide: captionSide);
  }

  Future<void> deleteMessage(String messageId) async {
    await ref.read(chatRepositoryProvider).deleteMessage(messageId);
  }

  void sendTyping(bool typing) {
    final scope = state.scope;
    final repo = ref.read(chatRepositoryProvider);
    if (scope is ChannelScope) {
      repo.sendTypingChannel(scope.channel.id, typing);
    } else if (scope is DmScope) {
      repo.sendTypingDm(scope.thread.id, typing);
    }
  }

  void _onPush(Map<String, dynamic> ev) {
    final type = ev['type']?.toString();
    final scope = state.scope;
    if (state.loading &&
        scope != null &&
        (ev['channel_id'] == null && ev['dm_id'] == null ||
            scope.key == 'c:${ev['channel_id']}' ||
            scope.key == 'd:${ev['dm_id']}') &&
        const {
          'message_deleted',
          'message_edited',
          'message_reaction_changed',
        }.contains(type)) {
      if (_duringLoad.length >= 256) {
        _overflow = true;
      } else {
        _duringLoad.add(ev);
      }
      return;
    }
    switch (type) {
      case 'subscription_removed':
        if (scope is ChannelScope && scope.channel.id == ev['channel_id']) {
          _clearUnavailableChannel(scope);
        }
        unawaited(refresh().catchError((Object _) {}));
      case 'notifications_changed':
        _resyncPreferences();
        if (ref
                .read(messageFeaturesProvider)
                .value
                ?.contains('dm_metadata_v') ==
            true) {
          unawaited(refreshDms());
        }
      case 'dms_changed':
      case 'account_changed':
        unawaited(refreshDms());
      case 'social_membership_changed':
        unawaited(refresh().catchError((Object _) {}));
      case 'social_changed':
        if (ev['privacy'] == true) unawaited(refreshDms());
      case 'read_changed':
        _syncAfterPush(ev);
      case 'message_reaction_changed':
        _applyReaction(ev);
      case 'message_new':
        final msg = Message.fromJson(ev);
        final key = msg.channelId != null
            ? 'c:${msg.channelId}'
            : 'd:${msg.dmId}';
        final tracked = _syncedReads && !msg.isPost && !msg.isCall;
        if (scope?.key == key) {
          if (state.messages.any((m) => m.id == msg.id)) return;
          if (!msg.isCall && !msg.isPost && !state.loading) {
            arrivals.inserted(msg.id);
          }
          state = state.copyWith(messages: [...state.messages, msg]);
        }
        if (ev['is_saved'] == true) return;
        if (tracked) {
          _syncAfterPush(ev);
        } else if (scope?.key != key) {
          state = state.copyWith(
            unread: {...state.unread}
              ..update(key, (v) => v + 1, ifAbsent: () => 1),
          );
        }
        if (msg.dmId != null) _scheduleDmPreviews();
        if (ev['silent'] != true || ev['kind'] != 'post') {
          _maybeNotify(msg, key);
        }
      case 'post_comment_reply':
        final channelId = ev['channel_id'];
        final authorNick = ev['author_nick'];
        if (channelId is String && authorNick is String) {
          unawaited(
            _notifyChat(
              key: 'c:$channelId',
              channelId: channelId,
              authorNick: authorNick,
              createdAt: ev['created_at']?.toString(),
              body: 'Ответ на комментарий к публикации',
              useBroadcastMute: true,
              tagPrefix: 'post-reply',
              suppressInOpenChat: false,
            ),
          );
        }
      case 'message_edited':
        _refreshDmPreview(ev);
        state = state.copyWith(
          messages: state.messages
              .map(
                (m) => m.id == ev['message_id']
                    ? Message(
                        id: m.id,
                        channelId: m.channelId,
                        dmId: m.dmId,
                        authorId: m.authorId,
                        authorNick: m.authorNick,
                        text: (ev['text'] ?? m.text) as String,
                        createdAt: m.createdAt,
                        editedAt: ev['edited_at']?.toString(),
                        captionSide:
                            CaptionSide.parse(ev['caption_side']) ??
                            m.captionSide,
                        attachments: m.attachments,
                        kind: m.kind,
                        call: m.call,
                        action: m.action,
                        media: m.media,
                      )
                    : m.action.replyTo == ev['message_id'] &&
                          ev['message_id'] != null
                    ? m.withAction(
                        m.action.originalChanged(ev['text'] as String?),
                      )
                    : m,
              )
              .toList(),
        );
      case 'message_deleted':
        _refreshDmPreview(ev);
        _syncAfterPush(ev);
        final deletedId = ev['message_id']?.toString();
        if (deletedId != null) {
          if (!state.loading && state.messages.any((m) => m.id == deletedId)) {
            arrivals.removed(deletedId);
          }
          ref.read(mediaPlaybackProvider.notifier).stopMessage(deletedId);
        }
        state = state.copyWith(
          messages: [
            for (final m in state.messages)
              if (m.id != deletedId)
                deletedId != null && m.action.replyTo == deletedId
                    ? m.withAction(m.action.originalChanged(null))
                    : m,
          ],
        );
      case 'presence':
        // Online transition or offline stamp for one user. Keyed by
        // user id, so the 1-1 header/panel pick it up without a refetch.
        final p = PeerPresence.fromJson(ev);
        if (p.userId.isEmpty) return;
        state = state.copyWith(presence: {...state.presence, p.userId: p});
      case 'typing':
        final scopeKey = ev['channel_id'] != null
            ? 'c:${ev['channel_id']}'
            : 'd:${ev['dm_id']}';
        final nick = (ev['nick'] ?? '?').toString();
        if (scope?.key == scopeKey && (ev['is_typing'] as bool? ?? false)) {
          state = state.copyWith(typing: {...state.typing, nick});
          final epoch = _scopeEpoch;
          Future.delayed(const Duration(seconds: 4), () {
            if (!_isCurrentScope(epoch)) return;
            state = state.copyWith(
              typing: state.typing.where((n) => n != nick).toSet(),
            );
          });
        } else if (!(ev['is_typing'] as bool? ?? false)) {
          state = state.copyWith(
            typing: state.typing.where((n) => n != nick).toSet(),
          );
        }
      case 'channel_role_changed':
        final channelId = ev['channel_id']?.toString();
        if (channelId != null) _refreshStandaloneRoles();
      case 'community_channel_acl_changed':
        final communityId = ev['community_id']?.toString();
        if (communityId != null) _refreshChannelAccess(communityId);
      case 'role_changed':
      case 'member_removed':
      case 'member_banned':
      case 'member_unbanned':
        final communityId = ev['community_id']?.toString();
        if (communityId != null &&
            ev['user_id'] == ref.read(sessionProvider)?.userId) {
          _refreshChannelAccess(communityId);
        }
        _refreshMembers();
      case 'member_muted':
      case 'member_unmuted':
      case 'voice_joined':
      case 'voice_left':
        _refreshMembers();
    }
  }

  void _refreshDmPreview(Map<String, dynamic> event) {
    final id = event['message_id'];
    if (id != null &&
        state.dms.any(
          (dm) =>
              dm.lastMessageId == id ||
              dm.lastMessageId == null && dm.id == event['dm_id'],
        )) {
      _scheduleDmPreviews();
    }
  }

  // Forwarded batches and rapid edits change the same inbox snapshots. Use
  // a fixed window so a continuous conversation cannot starve the preview.
  // Access, mute and pin notifications still trigger an immediate refresh.
  void _scheduleDmPreviews() {
    if (_dmPreviewTimer != null) return;
    final generation = ref.read(connectionProvider).socketGeneration;
    final session = ref.read(sessionProvider);
    _dmPreviewTimer = Timer(const Duration(milliseconds: 300), () {
      _dmPreviewTimer = null;
      if (!ref.mounted ||
          ref.read(sessionProvider) != session ||
          ref.read(connectionProvider).socketGeneration != generation) {
        return;
      }
      unawaited(refreshDms());
    });
  }

  // A full refresh and a push can overlap on the same connection. Never let
  // an older response undo a newer pin or resurrect a previous account's mute.
  Future<List<DmThread>?> _readDms(ChatRepository repo) async {
    _dmPreviewTimer?.cancel();
    _dmPreviewTimer = null;
    final request = ++_dmEpoch;
    final settings = _settingsEpoch;
    final generation = ref.read(connectionProvider).socketGeneration;
    final threads = await repo.dmList();
    if (!ref.mounted ||
        request != _dmEpoch ||
        generation != ref.read(connectionProvider).socketGeneration) {
      return null;
    }
    if (settings == _settingsEpoch) {
      for (final thread in threads) {
        if (thread.muted case final bool value) {
          _preferences['d:${thread.id}'] = value;
        }
      }
    }
    return threads;
  }

  /// Reloads the DM list (new/changed threads). Public for call
  /// escalation, which creates a group DM mid-call.
  Future<void> refreshDms() async {
    final account = ref.read(sessionProvider)?.userId;
    try {
      final dms = await _readDms(ref.read(chatRepositoryProvider));
      if (dms != null && _isCurrentAccount(account)) {
        state = state.copyWith(dms: dms);
      }
    } catch (_) {}
  }

  void _clearUnavailableChannel(ChannelScope scope) =>
      _clearUnavailableScope(scope);

  void _clearUnavailableScope(Scope scope) {
    if (!identical(state.scope, scope)) return;
    _scopeEpoch++;
    if (lastTextScope?.key == scope.key) lastTextScope = null;
    ref.read(editingMessageProvider.notifier).clear();
    final player = ref.read(mediaPlaybackProvider.notifier);
    final activeId = ref.read(mediaPlaybackProvider).id;
    if (activeId != null &&
        state.messages.any((message) => message.id == activeId)) {
      player.stopMessage(activeId);
    }
    state = state.copyWith(
      clearScope: true,
      messages: const [],
      members: const [],
      typing: const {},
      loading: false,
      loadingOlder: false,
      hasMore: false,
    );
  }

  Future<void> refreshOwnership({String? channelId, String? communityId}) =>
      channelId != null
      ? _refreshStandaloneRoles()
      : _refreshChannelAccess(communityId!);

  int _standaloneEpoch = 0;
  Future<void> _refreshStandaloneRoles() async {
    final epoch = ++_standaloneEpoch;
    final account = ref.read(sessionProvider)?.userId;
    if (account == null) return;
    try {
      final channels = await ref.read(chatRepositoryProvider).myChannels();
      if (epoch != _standaloneEpoch ||
          !ref.mounted ||
          ref.read(sessionProvider)?.userId != account) {
        return;
      }
      final scope = state.scope;
      state = state.copyWith(myChannels: channels);
      if (scope is ChannelScope && scope.community == null) {
        final updated = channels
            .where((channel) => channel.id == scope.channel.id)
            .firstOrNull;
        if (updated != null) {
          final next = ChannelScope(null, updated);
          state = state.copyWith(scope: next);
          if (lastTextScope?.key == next.key) lastTextScope = next;
        } else if (scope.channel.role.isNotEmpty) {
          _clearUnavailableChannel(scope);
        }
      }
    } catch (_) {
      // Reconnect reloads the same authoritative channel roles.
    }
  }

  void _stopRevokedPlayback(List<Community> communities) {
    final player = ref.read(mediaPlaybackProvider);
    final channelId = player.channelId;
    if (channelId == null || player.id == null) return;
    bool containsChannel(List<Community> source) => source.any(
      (community) =>
          community.channels.any((channel) => channel.id == channelId),
    );
    if (containsChannel(state.communities) && !containsChannel(communities)) {
      unawaited(
        ref.read(mediaPlaybackProvider.notifier).stopMessage(player.id!),
      );
    }
  }

  Future<void> _refreshChannelAccess(String communityId) async {
    final epoch = ++_accessEpoch;
    final account = ref.read(sessionProvider)?.userId;
    if (account == null) return;
    try {
      final communities = await ref
          .read(chatRepositoryProvider)
          .myCommunities();
      if (!ref.mounted || ref.read(sessionProvider)?.userId != account) return;
      if (epoch != _accessEpoch) return;
      final scope = state.scope;
      final openId = scope is ChannelScope ? scope.community?.id : null;
      final community = communities
          .where((entry) => entry.id == openId)
          .firstOrNull;
      _stopRevokedPlayback(communities);
      state = state.copyWith(communities: communities);
      if (scope is ChannelScope && openId != null) {
        final channel = community?.channels
            .where((entry) => entry.id == scope.channel.id)
            .firstOrNull;
        if (channel == null) {
          _clearUnavailableChannel(scope);
        } else {
          final updated = ChannelScope(community, channel);
          state = state.copyWith(scope: updated);
          if (lastTextScope?.key == updated.key) lastTextScope = updated;
        }
      }
    } catch (_) {
      // A reconnect repeats the authoritative list refresh.
    }
  }

  Future<void> _refreshMembers() async {
    final scope = state.scope;
    if (scope is ChannelScope && scope.community != null) {
      final epoch = _scopeEpoch;
      final request = ++_membersRequest;
      try {
        final page = await ref
            .read(communityRosterRepositoryProvider)
            .page(scope.community!.id, query: '');
        if (_isCurrentScope(epoch) && request == _membersRequest) {
          state = state.copyWith(members: page.members, memberPage: page);
        }
      } catch (_) {}
    }
  }
}

final homeStateProvider = NotifierProvider<HomeState, HomeData>(HomeState.new);

/// Message being edited inline in the composer (Telegram-style banner).
/// Null = plain compose mode. Cleared on scope switch.
class EditingMessage extends Notifier<Message?> {
  @override
  Message? build() => null;

  void begin(Message m) => state = m;
  void clear() => state = null;
}

final editingMessageProvider = NotifierProvider<EditingMessage, Message?>(
  EditingMessage.new,
);
