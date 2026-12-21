import 'dart:async';

import 'package:flutter/foundation.dart';
import 'package:flutter_riverpod/flutter_riverpod.dart';

import '../app/providers.dart';
import '../auth/auth_repository.dart';
import '../transport/grchat_connection.dart';

@immutable
class CommunityInvitation {
  const CommunityInvitation({
    required this.id,
    required this.uses,
    required this.createdAt,
    required this.status,
    this.code,
    this.creatorId,
    this.channelId,
    this.maxUses,
    this.expiresAt,
  });

  factory CommunityInvitation.fromJson(Map<String, dynamic> json) =>
      CommunityInvitation(
        id: json['invite_id'] as String,
        code: json['status'] == 'active' ? json['code'] as String? : null,
        creatorId: json['creator_id'] as String?,
        channelId: json['channel_id'] as String?,
        uses: json['uses'] as int? ?? 0,
        maxUses: json['max_uses'] as int?,
        expiresAt: json['expires_at'] as String?,
        createdAt: json['created_at'] as String,
        status: json['status'] as String,
      );

  final String id;
  final String? code;
  final String? creatorId;
  final String? channelId;
  final int uses;
  final int? maxUses;
  final String? expiresAt;
  final String createdAt;
  final String status;

  bool get isActive => status == 'active';

  CommunityInvitation _revoked() => CommunityInvitation(
    id: id,
    creatorId: creatorId,
    channelId: channelId,
    uses: uses,
    maxUses: maxUses,
    expiresAt: expiresAt,
    createdAt: createdAt,
    status: 'revoked',
  );
}

@immutable
class CommunityAuditEvent {
  const CommunityAuditEvent({
    required this.id,
    required this.action,
    required this.createdAt,
    this.actorId,
    this.targetId,
    this.relatedId,
  });

  factory CommunityAuditEvent.fromJson(Map<String, dynamic> json) =>
      CommunityAuditEvent(
        id: json['event_id'] as String,
        action: json['action'] as String,
        actorId: json['actor_id'] as String?,
        targetId: json['target_id'] as String?,
        relatedId: json['related_id'] as String?,
        createdAt: json['created_at'] as String,
      );

  final String id;
  final String action;
  final String? actorId;
  final String? targetId;
  final String? relatedId;
  final String createdAt;
}

@immutable
class CommunityAdminPage<T> {
  const CommunityAdminPage({required this.items, required this.hasMore});

  factory CommunityAdminPage.fromJson(
    Map<String, dynamic> json,
    String key,
    T Function(Map<String, dynamic>) read,
  ) => CommunityAdminPage(
    items: List.unmodifiable(
      (json[key] as List<Object?>).cast<Map<String, dynamic>>().map(read),
    ),
    hasMore: json['has_more'] == true,
  );

  final List<T> items;
  final bool hasMore;
}

class CommunityAdminRepository {
  CommunityAdminRepository(this._connection, this._session);

  final GrchatConnection _connection;
  final Session _session;

  Future<bool> supported() async {
    final response = await _connection.serverFeatures();
    return response['type'] == 'pong' && response['community_admin_v'] == 1;
  }

  Future<CommunityAdminPage<CommunityInvitation>> invites(
    String communityId, {
    String? beforeId,
  }) async => CommunityAdminPage.fromJson(
    await _request('community_invites', communityId, {
      'before_id': ?beforeId,
      'limit': 30,
    }),
    'invites',
    CommunityInvitation.fromJson,
  );

  Future<void> revoke(String communityId, String inviteId) async {
    final response = await _request('community_invite_revoke', communityId, {
      'invite_id': inviteId,
    });
    if (response['type'] != 'community_invite_revoked') {
      throw const FormatException('Unexpected invitation revoke response');
    }
  }

  Future<CommunityAdminPage<CommunityAuditEvent>> audit(
    String communityId, {
    String? beforeId,
  }) async => CommunityAdminPage.fromJson(
    await _request('community_audit', communityId, {
      'before_id': ?beforeId,
      'limit': 30,
    }),
    'events',
    CommunityAuditEvent.fromJson,
  );

  Future<Map<String, dynamic>> _request(
    String type,
    String communityId,
    Map<String, Object?> fields,
  ) async {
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
    return response;
  }
}

final communityAdminRepositoryProvider = Provider<CommunityAdminRepository>((
  ref,
) {
  final session = ref.watch(sessionProvider);
  if (session == null) throw StateError('no session');
  return CommunityAdminRepository(ref.watch(connectionProvider), session);
});

final communityAdminSupportedProvider = FutureProvider<bool>((ref) {
  final status = ref.watch(connStatusProvider).value;
  if (ref.watch(sessionProvider) == null ||
      (status != null && status != ConnStatus.connected)) {
    return false;
  }
  return ref.watch(communityAdminRepositoryProvider).supported();
});

@immutable
class CommunityAdminState<T> {
  const CommunityAdminState({
    this.items = const [],
    this.loading = false,
    this.hasMore = false,
    this.revoking,
    this.error,
  });

  final List<T> items;
  final bool loading;
  final bool hasMore;
  final String? revoking;
  final String? error;
}

typedef _PageLoader<T> = Future<CommunityAdminPage<T>> Function(
  CommunityAdminRepository repo,
  String communityId,
  String? before,
);

class CommunityAdminList<T> extends Notifier<CommunityAdminState<T>> {
  CommunityAdminList(this.communityId, this._read, this._idOf);

  final String communityId;
  final _PageLoader<T> _read;
  final String Function(T) _idOf;
  var _epoch = 0;

  @override
  CommunityAdminState<T> build() {
    ref.listen(sessionProvider.select((session) => session?.userId), (_, _) {
      _epoch++;
      state = CommunityAdminState<T>(
        error: 'Сеанс изменился. Откройте список снова.',
      );
    });
    final epoch = _epoch;
    scheduleMicrotask(() {
      if (_isCurrent(epoch)) unawaited(_load());
    });
    return CommunityAdminState<T>(loading: true);
  }

  Future<void> reload() async {
    if (state.loading || state.revoking != null) return;
    await _load();
  }

  Future<void> loadOlder() async {
    if (state.loading ||
        state.revoking != null ||
        !state.hasMore ||
        state.items.isEmpty) {
      return;
    }
    await _load(before: _idOf(state.items.last));
  }

  Future<void> _load({String? before}) async {
    final epoch = ++_epoch;
    final previous = state;
    state = CommunityAdminState<T>(
      items: previous.items,
      loading: true,
      hasMore: previous.hasMore,
    );
    try {
      final page = await _read(
        ref.read(communityAdminRepositoryProvider),
        communityId,
        before,
      );
      if (!_isCurrent(epoch)) return;
      final existing = before == null ? <T>[] : previous.items;
      final seen = existing.map(_idOf).toSet();
      final received = page.items
          .where((item) => seen.add(_idOf(item)))
          .toList();
      state = CommunityAdminState<T>(
        items: List.unmodifiable([...existing, ...received]),
        hasMore: page.hasMore && received.isNotEmpty,
      );
    } catch (error) {
      if (_isCurrent(epoch)) {
        state = CommunityAdminState<T>(
          items: _permissionDenied(error) ? const [] : previous.items,
          hasMore: !_permissionDenied(error) && previous.hasMore,
          error: _adminError(error, 'Не удалось загрузить список'),
        );
      }
    }
  }

  bool _isCurrent(int epoch) => ref.mounted && _epoch == epoch;
}

class CommunityInviteList extends CommunityAdminList<CommunityInvitation> {
  CommunityInviteList(String communityId)
    : super(
        communityId,
        (repo, id, before) => repo.invites(id, beforeId: before),
        (item) => item.id,
      );

  Future<void> revoke(String inviteId) async {
    if (state.loading ||
        state.revoking != null ||
        !state.items.any(
          (invite) => invite.id == inviteId && invite.isActive,
        )) {
      return;
    }
    final previous = state;
    final epoch = _epoch;
    state = CommunityAdminState(
      items: previous.items,
      hasMore: previous.hasMore,
      revoking: inviteId,
    );
    try {
      await ref
          .read(communityAdminRepositoryProvider)
          .revoke(communityId, inviteId);
      if (!_isCurrent(epoch)) return;
      state = CommunityAdminState(
        items: List.unmodifiable([
          for (final invite in previous.items)
            if (invite.id == inviteId) invite._revoked() else invite,
        ]),
        hasMore: previous.hasMore,
      );
    } catch (error) {
      if (_isCurrent(epoch)) {
        state = CommunityAdminState(
          items: _permissionDenied(error)
              ? const []
              : _recordMissing(error)
              ? List.unmodifiable(
                  previous.items.where((invite) => invite.id != inviteId),
                )
              : previous.items,
          hasMore: !_permissionDenied(error) && previous.hasMore,
          error: _adminError(error, 'Не удалось отозвать приглашение'),
        );
      }
    }
  }
}

bool _permissionDenied(Object error) =>
    error is GrchatException &&
    const {'NO_PERMISSION', 'FORBIDDEN', 'NOT_MEMBER'}.contains(error.code);

bool _recordMissing(Object error) =>
    error is GrchatException &&
    const {'NOT_FOUND', 'INVITE_NOT_FOUND'}.contains(error.code);

String _adminError(Object error, String fallback) {
  if (_permissionDenied(error)) return 'Недостаточно прав для этого действия';
  if (_recordMissing(error)) return 'Запись больше недоступна';
  return fallback;
}

final communityInvitesProvider = NotifierProvider.autoDispose
    .family<
      CommunityInviteList,
      CommunityAdminState<CommunityInvitation>,
      String
    >(CommunityInviteList.new);

final communityAuditProvider = NotifierProvider.autoDispose
    .family<
      CommunityAdminList<CommunityAuditEvent>,
      CommunityAdminState<CommunityAuditEvent>,
      String
    >(
      (id) => CommunityAdminList(
        id,
        (repo, id, before) => repo.audit(id, beforeId: before),
        (item) => item.id,
      ),
    );
