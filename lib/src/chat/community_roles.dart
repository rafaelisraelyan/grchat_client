import 'dart:async';

import 'package:flutter/foundation.dart';
import 'package:flutter_riverpod/flutter_riverpod.dart';

import '../app/providers.dart';
import '../auth/auth_repository.dart';
import '../transport/grchat_connection.dart';
import 'home_state.dart';

@immutable
class CommunityRole {
  const CommunityRole({
    required this.id,
    required this.name,
    this.color,
    this.memberIds = const {},
  });

  factory CommunityRole.fromJson(Map<String, dynamic> json) => CommunityRole(
    id: json['role_id'] as String,
    name: json['name'] as String,
    color: json['color'] as String?,
    memberIds: Set.unmodifiable(
      (json['member_ids'] as List<Object?>? ?? const []).cast<String>(),
    ),
  );

  final String id;
  final String name;
  final String? color;
  final Set<String> memberIds;
}

@immutable
class CommunityRoleSnapshot {
  const CommunityRoleSnapshot({required this.canManage, required this.roles});

  factory CommunityRoleSnapshot.fromJson(Map<String, dynamic> json) =>
      CommunityRoleSnapshot(
        canManage: json['can_manage'] == true,
        roles: List.unmodifiable(
          (json['roles'] as List<Object?>).cast<Map<String, dynamic>>().map(
            CommunityRole.fromJson,
          ),
        ),
      );

  final bool canManage;
  final List<CommunityRole> roles;

  CommunityRole? byId(String id) =>
      roles.where((role) => role.id == id).firstOrNull;
}

class CommunityRoleRepository {
  CommunityRoleRepository(this._connection, this._session);

  final GrchatConnection _connection;
  final Session _session;

  Future<bool> supported() async {
    final response = await _connection.serverFeatures();
    return response['type'] == 'pong' && response['community_roles_v'] == 1;
  }

  Future<CommunityRoleSnapshot> load(String communityId) =>
      _request('community_roles', communityId);

  Future<CommunityRoleSnapshot> save(
    String communityId, {
    required String name,
    required String? color,
    String? roleId,
  }) => _request('community_role_save', communityId, {
    'role_id': ?roleId,
    'name': name,
    'color': color,
  });

  Future<CommunityRoleSnapshot> delete(String communityId, String roleId) =>
      _request('community_role_delete', communityId, {'role_id': roleId});

  Future<CommunityRoleSnapshot> assign(
    String communityId, {
    required String roleId,
    required String userId,
    required bool assigned,
  }) => _request('community_role_assign', communityId, {
    'role_id': roleId,
    'user_id': userId,
    'assigned': assigned,
  });

  Future<CommunityRoleSnapshot> _request(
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
    return CommunityRoleSnapshot.fromJson(response);
  }
}

final communityRoleRepositoryProvider = Provider<CommunityRoleRepository>((
  ref,
) {
  final session = ref.watch(sessionProvider);
  if (session == null) throw StateError('no session');
  return CommunityRoleRepository(ref.watch(connectionProvider), session);
});

final communityRolesSupportedProvider = FutureProvider<bool>((ref) {
  final status = ref.watch(connStatusProvider).value;
  if (ref.watch(sessionProvider) == null ||
      (status != null && status != ConnStatus.connected)) {
    return false;
  }
  return ref.watch(communityRoleRepositoryProvider).supported();
});

final communityRoleMembersProvider = FutureProvider.autoDispose.family((
  ref,
  String id,
) {
  return ref.watch(chatRepositoryProvider).members(id);
});

@immutable
class CommunityRolesState {
  const CommunityRolesState({
    this.snapshot,
    this.loading = false,
    this.saving = false,
    this.error,
  });

  final CommunityRoleSnapshot? snapshot;
  final bool loading;
  final bool saving;
  final Object? error;

  bool get canEdit =>
      snapshot?.canManage == true && !loading && !saving && error == null;
}

class CommunityRoles extends Notifier<CommunityRolesState> {
  CommunityRoles(this.communityId);

  final String communityId;
  var _epoch = 0;
  var _needsRefresh = false;
  Timer? _pushDebounce;

  @override
  CommunityRolesState build() {
    final events = ref.watch(connectionProvider).pushes.listen((event) {
      if (event['type'] == 'community_roles_changed' &&
          event['community_id'] == communityId &&
          ref.mounted) {
        _scheduleRefresh();
      }
    });
    ref.onDispose(() {
      _pushDebounce?.cancel();
      unawaited(events.cancel());
    });
    ref.listen(sessionProvider.select((session) => session?.userId), (_, _) {
      _epoch++;
      state = const CommunityRolesState();
      _scheduleRefresh();
    });
    ref.listen(connStatusProvider, (before, after) {
      if (after.value == ConnStatus.connected &&
          before?.value != ConnStatus.connected) {
        _scheduleRefresh();
      }
    });
    scheduleMicrotask(() {
      if (ref.mounted) unawaited(reload());
    });
    return const CommunityRolesState();
  }

  Future<void> reload() async {
    if (state.loading || state.saving) return;
    final epoch = ++_epoch;
    final previous = state.snapshot;
    _needsRefresh = false;
    state = CommunityRolesState(snapshot: previous, loading: true);
    try {
      final result = await ref
          .read(communityRoleRepositoryProvider)
          .load(communityId);
      if (_isCurrent(epoch)) state = CommunityRolesState(snapshot: result);
    } catch (error) {
      if (_isCurrent(epoch)) {
        state = CommunityRolesState(
          snapshot: _denied(error) ? null : previous,
          error: error,
        );
      }
    } finally {
      if (_isCurrent(epoch) && _needsRefresh) _scheduleRefresh();
    }
  }

  Future<bool> save({
    required String name,
    required String? color,
    String? roleId,
  }) => _mutate(
    (repo) => repo.save(communityId, name: name, color: color, roleId: roleId),
  );

  Future<bool> delete(String roleId) =>
      _mutate((repo) => repo.delete(communityId, roleId));

  Future<bool> assign({
    required String roleId,
    required String userId,
    required bool assigned,
  }) => _mutate(
    (repo) => repo.assign(
      communityId,
      roleId: roleId,
      userId: userId,
      assigned: assigned,
    ),
  );

  Future<bool> _mutate(
    Future<CommunityRoleSnapshot> Function(CommunityRoleRepository) action,
  ) async {
    if (!state.canEdit) return false;
    final epoch = _epoch;
    final previous = state.snapshot;
    state = CommunityRolesState(snapshot: previous, saving: true);
    try {
      final result = await action(ref.read(communityRoleRepositoryProvider));
      if (!_isCurrent(epoch)) return false;
      state = CommunityRolesState(snapshot: result);
      return true;
    } catch (_) {
      if (_isCurrent(epoch)) {
        state = CommunityRolesState(snapshot: previous);
        await reload();
      }
      rethrow;
    } finally {
      if (_isCurrent(epoch) && _needsRefresh) _scheduleRefresh();
    }
  }

  bool _isCurrent(int epoch) => ref.mounted && _epoch == epoch;

  void _scheduleRefresh() {
    _needsRefresh = true;
    _pushDebounce ??= Timer(const Duration(milliseconds: 100), () {
      _pushDebounce = null;
      if (ref.mounted) unawaited(reload());
    });
  }

  bool _denied(Object error) =>
      error is GrchatException &&
      const {'NO_PERMISSION', 'NOT_MEMBER'}.contains(error.code);
}

final communityRolesProvider = NotifierProvider.autoDispose
    .family<CommunityRoles, CommunityRolesState, String>(CommunityRoles.new);
