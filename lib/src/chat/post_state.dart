import 'dart:async';
import 'dart:collection';

import 'package:flutter/foundation.dart';
import 'package:flutter_riverpod/flutter_riverpod.dart';

import '../app/providers.dart';
import '../auth/auth_repository.dart';
import 'post_repository.dart';

@immutable
class PostEngagementState {
  const PostEngagementState({
    this.posts = const {},
    this.pinnedPostId,
    this.pinIds,
    this.reacting = const {},
    this.savingPin = false,
  });

  final Map<String, PostStats> posts;
  final String? pinnedPostId;
  final List<String>? pinIds;
  bool isPinned(String id) => pinIds?.contains(id) ?? (id == pinnedPostId);
  final Set<String> reacting;
  final bool savingPin;

  PostEngagementState withPending({Set<String>? reacting, bool? savingPin}) =>
      PostEngagementState(
        posts: posts,
        pinnedPostId: pinnedPostId,
        pinIds: pinIds,
        reacting: reacting ?? this.reacting,
        savingPin: savingPin ?? this.savingPin,
      );
}

class PostEngagement extends Notifier<PostEngagementState> {
  PostEngagement(this.channelId);

  static const _batchSize = 100;
  static const _cacheSize = 256;
  static const _seenSize = 512;
  static const _debounce = Duration(milliseconds: 180);
  static const _retryDelay = Duration(seconds: 2);

  final String channelId;
  final _pendingViews = <String>{};
  final _viewed = <String>{};
  final _dirty = <String>{};
  var _pinDirty = true;
  var _flushRunning = false;
  var _queue = Future<void>.value();
  Timer? _timer;

  @override
  PostEngagementState build() {
    final push = ref.read(connectionProvider).pushes.listen(_onPush);
    ref.onDispose(() {
      _timer?.cancel();
      unawaited(push.cancel());
    });
    ref.listen(sessionProvider.select((session) => session?.userId), (_, _) {
      _pendingViews.clear();
      _viewed.clear();
      _dirty.clear();
      _pinDirty = true;
      state = const PostEngagementState();
    });
    ref.listen(channelPostsSupportedProvider, (before, after) {
      if (after.value == true && before?.value != true) {
        _dirty.addAll(state.posts.keys);
        _pinDirty = true;
        _schedule();
      }
    });
    _schedule();
    return const PostEngagementState();
  }

  bool get _enabled =>
      ref.mounted && ref.read(channelPostsSupportedProvider).value == true;

  /// Called after visible paint. First paint and repeated paints are
  /// deduplicated locally, and the server deduplicates by account across
  /// sessions or when the post falls out of the bounded local cache.
  void markPainted(String postId) {
    if (_viewed.contains(postId)) {
      if (!state.posts.containsKey(postId)) _dirty.add(postId);
    } else {
      _pendingViews.add(postId);
      if (_pendingViews.length > _seenSize) {
        _pendingViews.remove(_pendingViews.first);
      }
    }
    _schedule();
  }

  void refreshPost(String postId) {
    _dirty.add(postId);
    _schedule();
  }

  Future<void> react(String postId, PostReaction selection) async {
    if (!_enabled || state.reacting.contains(postId)) return;
    final reaction = state.posts[postId]?.myReaction == selection
        ? null
        : selection;
    state = state.withPending(reacting: {...state.reacting, postId});
    final userId = ref.read(sessionProvider)?.userId;
    try {
      await _serialize(() async {
        if (!_currentUser(userId)) return;
        final batch = await ref
            .read(postRepositoryProvider)
            .react(channelId, postId, reaction);
        if (_currentUser(userId)) _apply(batch);
      });
    } finally {
      if (_currentUser(userId)) {
        state = state.withPending(
          reacting: {...state.reacting}..remove(postId),
        );
      }
    }
  }

  Future<void> togglePin(String postId) async {
    if (!_enabled || state.savingPin) return;
    state = state.withPending(savingPin: true);
    final userId = ref.read(sessionProvider)?.userId;
    try {
      await _serialize(() async {
        if (!_currentUser(userId)) return;
        final repo = ref.read(postRepositoryProvider);
        final current = await repo.state(channelId, const []);
        if (!_currentUser(userId)) return;
        final batch = current.pinIds == null
            ? await repo.pin(
                channelId,
                current.pinnedPostId == postId ? null : postId,
              )
            : await repo.setPin(
                channelId,
                postId,
                add: !state.isPinned(postId),
              );
        if (_currentUser(userId)) _apply(batch);
      });
    } finally {
      if (_currentUser(userId)) state = state.withPending(savingPin: false);
    }
  }

  bool _currentUser(String? userId) =>
      ref.mounted && ref.read(sessionProvider)?.userId == userId;

  void _onPush(Map<String, dynamic> event) {
    if (!ref.mounted) return;
    final post = event['post_id'] ?? event['message_id'];
    if (event['type'] == 'message_deleted' && post is String) {
      final posts = {...state.posts};
      if (posts.remove(post) != null || state.isPinned(post)) {
        final wasPinned = state.isPinned(post);
        final remaining = state.pinIds
            ?.where((id) => id != post)
            .toList(growable: false);
        state = PostEngagementState(
          posts: Map.unmodifiable(posts),
          pinnedPostId: wasPinned ? remaining?.firstOrNull : state.pinnedPostId,
          pinIds: remaining,
          reacting: state.reacting,
          savingPin: state.savingPin,
        );
        if (wasPinned) _pinDirty = true;
      }
      _pendingViews.remove(post);
      _dirty.remove(post);
      _schedule();
      return;
    }
    if (event['type'] != 'post_changed' || event['channel_id'] != channelId) {
      return;
    }
    if (event['change'] == 'pin') _pinDirty = true;
    if (post is String &&
        (state.posts.containsKey(post) || _pendingViews.contains(post))) {
      _dirty.add(post);
    }
    _schedule();
  }

  void _schedule([Duration delay = _debounce]) {
    if (!_enabled ||
        _flushRunning ||
        _timer != null ||
        (!_pinDirty && _pendingViews.isEmpty && _dirty.isEmpty)) {
      return;
    }
    _timer = Timer(delay, () {
      _timer = null;
      _flushRunning = true;
      unawaited(_flushQueue());
    });
  }

  Future<void> _flushQueue() async {
    var retry = false;
    try {
      await _serialize(() async {
        if (_enabled) retry = await _flush();
      });
    } finally {
      if (ref.mounted) {
        _flushRunning = false;
        _schedule(retry ? _retryDelay : _debounce);
      }
    }
  }

  Future<bool> _flush() async {
    final userId = ref.read(sessionProvider)?.userId;
    final repo = ref.read(postRepositoryProvider);
    final views = _pendingViews.take(_batchSize).toList(growable: false);
    final refresh = _dirty.take(_batchSize).toList();
    final pin = _pinDirty;
    _dirty.removeAll(refresh);
    _pinDirty = false;
    try {
      if (views.isNotEmpty) {
        final batch = await repo.view(channelId, views);
        if (!_currentUser(userId)) return false;
        _pendingViews.removeAll(views);
        _viewed.addAll(views);
        while (_viewed.length > _seenSize) {
          _viewed.remove(_viewed.first);
        }
        _apply(batch);
        // The view response already supplies the current state of these posts.
        refresh.removeWhere(views.contains);
      }
      if (refresh.isNotEmpty || (pin && views.isEmpty)) {
        final batch = await repo.state(channelId, refresh);
        if (_currentUser(userId)) _apply(batch);
      }
      return false;
    } on GrchatException {
      if (_currentUser(userId)) _pendingViews.removeAll(views);
      return false;
    } catch (_) {
      if (!_currentUser(userId)) return false;
      _dirty.addAll(refresh);
      _pinDirty = _pinDirty || pin;
      return true;
    }
  }

  void _apply(PostStatsBatch batch) {
    final posts = LinkedHashMap.of(state.posts);
    for (final entry in batch.posts) {
      posts.remove(entry.id);
      posts[entry.id] = entry;
    }
    while (posts.length > _cacheSize) {
      posts.remove(posts.keys.first);
    }
    state = PostEngagementState(
      posts: Map.unmodifiable(posts),
      pinnedPostId: batch.pinnedPostId,
      pinIds: batch.pinIds,
      reacting: state.reacting,
      savingPin: state.savingPin,
    );
  }

  Future<void> _serialize(Future<void> Function() task) {
    final next = _queue.then((_) => task());
    _queue = next.catchError((Object _) {});
    return next;
  }
}

final postEngagementProvider = NotifierProvider.autoDispose
    .family<PostEngagement, PostEngagementState, String>(PostEngagement.new);

typedef PostDiscussionId = ({String channelId, String postId});

@immutable
class PostDiscussionState {
  const PostDiscussionState({
    this.comments = const [],
    this.loading = false,
    this.writing = false,
    this.hasMore = false,
    this.unavailable = false,
    this.error,
  });

  final List<PostComment> comments;
  final bool loading;
  final bool writing;
  final bool hasMore;
  final bool unavailable;
  final String? error;

  PostDiscussionState update({
    List<PostComment>? comments,
    bool? loading,
    bool? writing,
    bool? hasMore,
    String? error,
  }) => PostDiscussionState(
    comments: comments ?? this.comments,
    loading: loading ?? this.loading,
    writing: writing ?? this.writing,
    hasMore: hasMore ?? this.hasMore,
    unavailable: unavailable,
    error: error,
  );
}

class PostDiscussion extends Notifier<PostDiscussionState> {
  PostDiscussion(this.id);

  final PostDiscussionId id;
  Timer? _timer;
  bool _refreshPending = false;
  var _generation = 0;

  @override
  PostDiscussionState build() {
    final push = ref.read(connectionProvider).pushes.listen(_onPush);
    ref.onDispose(() {
      _timer?.cancel();
      unawaited(push.cancel());
    });
    ref.listen(sessionProvider.select((session) => session?.userId), (_, _) {
      _makeUnavailable();
    });
    ref.listen(channelPostsSupportedProvider, (before, after) {
      if (after.value == true && before?.value != true) _scheduleRefresh();
    });
    scheduleMicrotask(() {
      if (ref.mounted) unawaited(reload());
    });
    return const PostDiscussionState(loading: true);
  }

  Future<void> reload() => _load();

  Future<void> loadOlder() async {
    if (state.loading ||
        state.writing ||
        !state.hasMore ||
        state.comments.isEmpty) {
      return;
    }
    await _load(before: state.comments.first.id);
  }

  Future<void> _load({String? before}) async {
    if (state.unavailable) return;
    final generation = ++_generation;
    state = state.update(loading: true);
    try {
      final page = await ref
          .read(postRepositoryProvider)
          .comments(id.channelId, id.postId, beforeId: before);
      if (!_isCurrent(generation)) return;
      final comments = before == null
          ? page.comments
          : {
              for (final entry in [...page.comments, ...state.comments])
                entry.id: entry,
            }.values.toList(growable: false);
      state = state.update(
        comments: List.unmodifiable(comments),
        hasMore: page.hasMore,
      );
    } catch (error) {
      if (_isCurrent(generation)) {
        _report(error, 'Не удалось загрузить комментарии');
      }
    } finally {
      if (_isCurrent(generation)) {
        state = state.update(loading: false, error: state.error);
        _flushPendingRefresh();
      }
    }
  }

  Future<bool> send(String text, {String? replyTo, String? editId}) =>
      _write((repo) async {
        final comment = editId == null
            ? await repo.sendComment(
                id.channelId,
                id.postId,
                text,
                replyTo: replyTo,
              )
            : await repo.editComment(id.channelId, id.postId, editId, text);
        return (List<PostComment> items) => {
          for (final entry in items) entry.id: entry,
          comment.id: comment,
        }.values.toList(growable: false);
      });

  Future<bool> delete(String commentId) => _write((repo) async {
    await repo.deleteComment(id.channelId, id.postId, commentId);
    return (List<PostComment> items) =>
        items.where((entry) => entry.id != commentId).toList(growable: false);
  });

  Future<bool> _write(
    Future<List<PostComment> Function(List<PostComment>)> Function(
      PostRepository,
    )
    operation,
  ) async {
    if (state.loading || state.writing || state.unavailable) return false;
    // The discussion can close while a write is awaiting the server.
    final operationLease = ref.keepAlive();
    final generation = _generation;
    state = state.update(writing: true);
    try {
      final update = await operation(ref.read(postRepositoryProvider));
      if (!_isCurrent(generation)) return false;
      state = state.update(comments: List.unmodifiable(update(state.comments)));
      ref
          .read(postEngagementProvider(id.channelId).notifier)
          .refreshPost(id.postId);
      return true;
    } catch (error) {
      if (_isCurrent(generation)) {
        _report(error, 'Не удалось сохранить комментарий');
      }
      return false;
    } finally {
      if (_isCurrent(generation)) {
        state = state.update(writing: false, error: state.error);
        _flushPendingRefresh();
      }
      operationLease.close();
    }
  }

  bool _isCurrent(int generation) =>
      ref.mounted && generation == _generation && !state.unavailable;

  void _report(Object error, String fallback) {
    if (error is GrchatException) {
      if (const {
        'POST_NOT_FOUND',
        'CHANNEL_NOT_FOUND',
        'NOT_MEMBER',
      }.contains(error.code)) {
        _makeUnavailable();
        return;
      }
      if (error.code == 'FORBIDDEN') {
        state = state.update(error: 'Действие недоступно для вашей роли');
        return;
      }
    }
    state = state.update(error: fallback);
  }

  void _makeUnavailable() {
    _generation++;
    _timer?.cancel();
    _refreshPending = false;
    state = const PostDiscussionState(unavailable: true);
  }

  void _onPush(Map<String, dynamic> event) {
    if (!ref.mounted || state.unavailable) return;
    if (event['type'] == 'message_deleted' &&
        event['message_id'] == id.postId) {
      _makeUnavailable();
    } else if (event['type'] == 'post_changed' &&
        event['change'] == 'comment' &&
        event['channel_id'] == id.channelId &&
        event['post_id'] == id.postId) {
      _scheduleRefresh();
    }
  }

  void _scheduleRefresh() {
    _timer ??= Timer(const Duration(milliseconds: 220), () {
      _timer = null;
      if (!ref.mounted || state.unavailable) return;
      _refreshPending = true;
      _flushPendingRefresh();
    });
  }

  void _flushPendingRefresh() {
    if (_refreshPending &&
        !state.loading &&
        !state.writing &&
        !state.unavailable) {
      _refreshPending = false;
      unawaited(reload());
    }
  }
}

final postDiscussionProvider = NotifierProvider.autoDispose
    .family<PostDiscussion, PostDiscussionState, PostDiscussionId>(
      PostDiscussion.new,
    );
