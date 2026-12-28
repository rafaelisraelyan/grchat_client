import 'dart:async';

import 'package:flutter/foundation.dart';
import 'package:flutter_riverpod/flutter_riverpod.dart';

import '../app/providers.dart';
import '../auth/auth_repository.dart';
import '../transport/grchat_connection.dart';

enum CommunityChannelReadLevel { inherit, mod, admin, roles }

enum CommunityChannelWriteLevel {
  inherit('inherit'),
  readOnly('readonly');

  const CommunityChannelWriteLevel(this.wireName);

  final String wireName;
}

typedef CommunityChannelAccessKey = ({String communityId, String channelId});

@immutable
class CommunityChannelAccess {
  const CommunityChannelAccess({
    required this.readLevel,
    required this.writeLevel,
    required this.canManage,
    required this.canWrite,
    this.readRoleIds = const {},
  });

  factory CommunityChannelAccess.fromJson(Map<String, dynamic> json) =>
      CommunityChannelAccess(
        readLevel: CommunityChannelReadLevel.values.byName(
          json['read_level'] as String,
        ),
        writeLevel: CommunityChannelWriteLevel.values.firstWhere(
          (level) => level.wireName == json['write_level'],
        ),
        canManage: json['can_manage'] == true,
        canWrite: json['can_write'] == true,
        readRoleIds: Set.unmodifiable(
          (json['read_role_ids'] as List<Object?>? ?? const []).cast<String>(),
        ),
      );

  final CommunityChannelReadLevel readLevel;
  final CommunityChannelWriteLevel writeLevel;
  final bool canManage;
  final bool canWrite;
  final Set<String> readRoleIds;
}

class CommunityChannelAccessRepository {
  CommunityChannelAccessRepository(this._connection, this._session);

  final GrchatConnection _connection;
  final Session _session;

  Future<bool> supported() async {
    final response = await _connection.serverFeatures();
    return response['type'] == 'pong' &&
        response['community_channel_acl_v'] == 1;
  }

  Future<CommunityChannelAccess> load(CommunityChannelAccessKey key) =>
      _request('community_channel_acl', key);

  Future<CommunityChannelAccess> set(
    CommunityChannelAccessKey key, {
    required CommunityChannelReadLevel read,
    required CommunityChannelWriteLevel write,
    Set<String> readRoleIds = const {},
  }) => _request('community_channel_acl_set', key, {
    'read_level': read.name,
    'write_level': write.wireName,
    if (read == CommunityChannelReadLevel.roles)
      'read_role_ids': readRoleIds.toList()..sort(),
  });

  Future<CommunityChannelAccess> _request(
    String type,
    CommunityChannelAccessKey key, [
    Map<String, Object?> fields = const {},
  ]) async {
    final reply = await _connection.request(
      type,
      fields: {
        'session_token': _session.token,
        'community_id': key.communityId,
        'channel_id': key.channelId,
        ...fields,
      },
    );
    if (reply['type'] == 'error') {
      throw GrchatException(reply['code']?.toString() ?? 'UNKNOWN', reply);
    }
    return CommunityChannelAccess.fromJson(reply);
  }
}

final communityChannelAccessRepositoryProvider =
    Provider<CommunityChannelAccessRepository>((ref) {
      final session = ref.watch(sessionProvider);
      if (session == null) throw StateError('no session');
      return CommunityChannelAccessRepository(
        ref.watch(connectionProvider),
        session,
      );
    });

final communityChannelAclSupportedProvider = FutureProvider<bool>((ref) {
  final status = ref.watch(connStatusProvider).value;
  if (ref.watch(sessionProvider) == null ||
      (status != null && status != ConnStatus.connected)) {
    return false;
  }
  return ref.watch(communityChannelAccessRepositoryProvider).supported();
});

final communityChannelAccessProvider = FutureProvider.autoDispose
    .family<CommunityChannelAccess, CommunityChannelAccessKey>((ref, key) {
      final events = ref.watch(connectionProvider).pushes.listen((event) {
        if (event['type'] == 'community_channel_acl_changed' &&
            event['community_id'] == key.communityId &&
            ref.mounted) {
          ref.invalidateSelf();
        }
      });
      ref.onDispose(() => unawaited(events.cancel()));
      ref.listen(connStatusProvider, (before, after) {
        if (after.value == ConnStatus.connected &&
            before?.value != ConnStatus.connected) {
          ref.invalidateSelf();
        }
      });
      return ref.watch(communityChannelAccessRepositoryProvider).load(key);
    });
