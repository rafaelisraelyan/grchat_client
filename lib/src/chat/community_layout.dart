import 'dart:async';

import 'package:flutter/foundation.dart';
import 'package:flutter_riverpod/flutter_riverpod.dart';

import '../app/providers.dart';
import '../auth/auth_repository.dart';
import '../transport/grchat_connection.dart';
import 'models.dart';

@immutable
class CommunityCategory {
  const CommunityCategory({
    required this.id,
    required this.name,
    required this.position,
  });

  factory CommunityCategory.fromJson(Map<String, dynamic> json) =>
      CommunityCategory(
        id: json['category_id'] as String,
        name: json['name'] as String,
        position: json['position'] as int,
      );

  final String id;
  final String name;
  final int position;
}

@immutable
class CommunityChannelPosition {
  const CommunityChannelPosition({
    required this.channelId,
    required this.categoryId,
    required this.position,
  });

  factory CommunityChannelPosition.fromJson(Map<String, dynamic> json) =>
      CommunityChannelPosition(
        channelId: json['channel_id'] as String,
        categoryId: json['category_id'] as String?,
        position: json['position'] as int,
      );

  final String channelId;
  final String? categoryId;
  final int position;
}

typedef CommunityChannelGroup = ({
  CommunityCategory? category,
  List<Channel> channels,
});

@immutable
class CommunityLayoutSnapshot {
  const CommunityLayoutSnapshot({
    required this.canManage,
    required this.categories,
    required this.channels,
  });

  factory CommunityLayoutSnapshot.fromJson(Map<String, dynamic> json) {
    final categories =
        (json['categories'] as List<Object?>)
            .cast<Map<String, dynamic>>()
            .map(CommunityCategory.fromJson)
            .toList()
          ..sort((a, b) => a.position.compareTo(b.position));
    final channels =
        (json['channels'] as List<Object?>)
            .cast<Map<String, dynamic>>()
            .map(CommunityChannelPosition.fromJson)
            .toList()
          ..sort((a, b) => a.position.compareTo(b.position));
    return CommunityLayoutSnapshot(
      canManage: json['can_manage'] == true,
      categories: List.unmodifiable(categories),
      channels: List.unmodifiable(channels),
    );
  }

  final bool canManage;
  final List<CommunityCategory> categories;
  final List<CommunityChannelPosition> channels;

  /// Metadata comes from the existing community list, while the layout
  /// controls visibility. A channel omitted from the layout may be restricted.
  List<CommunityChannelGroup> groups(List<Channel> known) {
    final remaining = {for (final channel in known) channel.id: channel};
    final grouped = <String?, List<Channel>>{
      null: [],
      for (final category in categories) category.id: [],
    };
    for (final placement in channels) {
      final channel = remaining.remove(placement.channelId);
      if (channel != null) {
        (grouped[placement.categoryId] ?? grouped[null]!).add(channel);
      }
    }
    return [
      (category: null, channels: grouped[null]!),
      for (final category in categories)
        (category: category, channels: grouped[category.id]!),
    ];
  }
}

class CommunityLayoutRepository {
  CommunityLayoutRepository(this._connection, this._session);

  final GrchatConnection _connection;
  final Session _session;

  Future<bool> supported() async {
    final reply = await _connection.serverFeatures();
    return reply['type'] == 'pong' && reply['community_layout_v'] == 1;
  }

  Future<CommunityLayoutSnapshot> load(String communityId) =>
      _request('community_layout', communityId);

  Future<CommunityLayoutSnapshot> saveCategory(
    String communityId,
    String name, {
    String? categoryId,
  }) => _request('community_category_save', communityId, {
    'category_id': ?categoryId,
    'name': name,
  });

  Future<CommunityLayoutSnapshot> deleteCategory(
    String communityId,
    String categoryId,
  ) => _request('community_category_delete', communityId, {
    'category_id': categoryId,
  });

  Future<CommunityLayoutSnapshot> moveCategory(
    String communityId,
    String categoryId, {
    required String? beforeId,
  }) => _request('community_category_move', communityId, {
    'category_id': categoryId,
    'before_id': beforeId,
  });

  Future<CommunityLayoutSnapshot> moveChannel(
    String communityId,
    String channelId, {
    required String? categoryId,
    required String? beforeId,
  }) => _request('community_channel_move', communityId, {
    'channel_id': channelId,
    'category_id': categoryId,
    'before_id': beforeId,
  });

  Future<CommunityLayoutSnapshot> _request(
    String type,
    String communityId, [
    Map<String, Object?> fields = const {},
  ]) async {
    final response = await _connection.request(
      type,
      fields: {
        'session_token': _session.token,
        'community_id': communityId,
        ...fields,
      },
    );
    if (response['type'] == 'error') {
      throw GrchatException(
        response['code']?.toString() ?? 'UNKNOWN',
        response,
      );
    }
    return CommunityLayoutSnapshot.fromJson(response);
  }
}

final communityLayoutRepositoryProvider = Provider<CommunityLayoutRepository>((
  ref,
) {
  final session = ref.watch(sessionProvider);
  if (session == null) throw StateError('no session');
  return CommunityLayoutRepository(ref.watch(connectionProvider), session);
});

final communityLayoutSupportedProvider = FutureProvider<bool>((ref) {
  final status = ref.watch(connStatusProvider).value;
  if (ref.watch(sessionProvider) == null ||
      (status != null && status != ConnStatus.connected)) {
    return false;
  }
  return ref.watch(communityLayoutRepositoryProvider).supported();
});

@immutable
class CommunityLayoutState {
  const CommunityLayoutState({
    this.snapshot,
    this.loading = false,
    this.saving = false,
    this.unavailable = false,
  });

  final CommunityLayoutSnapshot? snapshot;
  final bool loading;
  final bool saving;
  final bool unavailable;
}

class CommunityLayout extends Notifier<CommunityLayoutState> {
  CommunityLayout(this.id);

  final String id;
  bool _loading = false;
  bool _refresh = false;
  int _epoch = 0;
  Timer? _timer;

  @override
  CommunityLayoutState build() {
    final pushes = ref.read(connectionProvider).pushes.listen((event) {
      if ((event['type'] == 'community_layout_changed' ||
              event['type'] == 'community_channel_acl_changed') &&
          event['community_id'] == id) {
        _schedule();
      }
    });
    ref.onDispose(() {
      _timer?.cancel();
      unawaited(pushes.cancel());
    });
    ref.listen(sessionProvider.select((session) => session?.userId), (_, _) {
      _epoch++;
      state = const CommunityLayoutState();
    });
    ref.listen(communityLayoutSupportedProvider, (before, after) {
      if (after.value == true && before?.value != true) _schedule();
    });
    _schedule();
    return const CommunityLayoutState();
  }

  bool get _enabled =>
      ref.mounted && ref.read(communityLayoutSupportedProvider).value == true;

  void refresh() => _schedule();

  void _schedule() {
    if (!_enabled) return;
    _refresh = true;
    _timer ??= Timer(const Duration(milliseconds: 100), () {
      _timer = null;
      if (ref.mounted) unawaited(reload());
    });
  }

  Future<void> reload() async {
    if (!_enabled || _loading || state.saving) return;
    _loading = true;
    _refresh = false;
    state = CommunityLayoutState(snapshot: state.snapshot, loading: true);
    final epoch = _epoch;
    try {
      final snapshot = await ref
          .read(communityLayoutRepositoryProvider)
          .load(id);
      if (_isCurrent(epoch)) state = CommunityLayoutState(snapshot: snapshot);
    } catch (error) {
      if (_isCurrent(epoch)) {
        final lostAccess =
            error is GrchatException &&
            const {
              'NOT_MEMBER',
              'FORBIDDEN',
              'COMMUNITY_NOT_FOUND',
            }.contains(error.code);
        state = CommunityLayoutState(
          snapshot: lostAccess ? null : state.snapshot,
          unavailable: true,
        );
      }
    } finally {
      _loading = false;
      if (ref.mounted && _refresh) _schedule();
    }
  }

  Future<void> saveCategory(String name, {String? categoryId}) =>
      _mutate((repo) => repo.saveCategory(id, name, categoryId: categoryId));

  Future<void> deleteCategory(String categoryId) =>
      _mutate((repo) => repo.deleteCategory(id, categoryId));

  Future<void> moveCategory(String categoryId, {required String? beforeId}) =>
      _mutate((repo) => repo.moveCategory(id, categoryId, beforeId: beforeId));

  Future<void> moveChannel(
    String channelId, {
    required String? categoryId,
    required String? beforeId,
  }) => _mutate(
    (repo) => repo.moveChannel(
      id,
      channelId,
      categoryId: categoryId,
      beforeId: beforeId,
    ),
  );

  Future<void> _mutate(
    Future<CommunityLayoutSnapshot> Function(CommunityLayoutRepository) action,
  ) async {
    if (!_enabled ||
        _loading ||
        state.saving ||
        state.unavailable ||
        state.snapshot?.canManage != true) {
      return;
    }
    final epoch = _epoch;
    state = CommunityLayoutState(snapshot: state.snapshot, saving: true);
    try {
      final snapshot = await action(
        ref.read(communityLayoutRepositoryProvider),
      );
      if (_isCurrent(epoch)) state = CommunityLayoutState(snapshot: snapshot);
    } catch (_) {
      if (_isCurrent(epoch)) {
        state = CommunityLayoutState(snapshot: state.snapshot);
        await reload();
      }
      rethrow;
    } finally {
      if (_isCurrent(epoch)) {
        if (state.saving) {
          state = CommunityLayoutState(snapshot: state.snapshot);
        }
        if (_refresh) _schedule();
      }
    }
  }

  bool _isCurrent(int epoch) => ref.mounted && _epoch == epoch;
}

final communityLayoutProvider = NotifierProvider.autoDispose
    .family<CommunityLayout, CommunityLayoutState, String>(CommunityLayout.new);
