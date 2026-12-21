import 'dart:convert';
import 'dart:typed_data';

import '../auth/auth_repository.dart';
import '../native_core/native_connection.dart';
import '../search/search_results.dart';
import '../transport/grchat_connection.dart';
import 'models.dart';

import 'pending_operations.dart';

part 'message_operations.dart';

/// Server API: communities, DMs, messages, members. Token from [Session].
class ChatRepository {
  ChatRepository(
    this._conn,
    this._session, {
    this._pending = const PendingOperations.preferences(),
  });
  final GrchatConnection _conn;
  final Session _session;
  final PendingOperations _pending;

  Map<String, String> get _auth => {'session_token': _session.token};

  Future<List<Community>> myCommunities() async {
    final r = await _conn.request('list_my_communities', fields: _auth);
    _throwIfError(r);
    return ((r['communities'] as List?) ?? const [])
        .map((c) => Community.fromJson(c as Map<String, dynamic>))
        .toList();
  }

  Future<List<DmThread>> dmList() async {
    final generation = _conn.socketGeneration;
    final r = await _conn.request('dm_list', fields: _auth);
    if (_conn.socketGeneration != generation) {
      throw StateError('connection changed during dialog refresh');
    }
    _throwIfError(r);
    final threads = ((r['dms'] as List?) ?? const []).map((d) {
      final j = d as Map<String, dynamic>;
      final last = j['last_message'] as Map?;
      return DmThread(
        id: j['dm_id'] as String,
        isGroup: (j['is_group'] ?? false) as bool,
        members: ((j['members'] as List?) ?? const [])
            .map(
              (m) => DmMember(
                userId: _str(m, 'user_id'),
                nick: _str(m, 'nick'),
                displayName: m['display_name'] as String?,
                hasAvatar: m['has_avatar'] == true,
                avatar: m['avatar'] as String?,
              ),
            )
            .toList(),
        lastText: last?['text'] as String?,
        lastMessageId: last?['id'] as String?,
        lastAt: DateTime.tryParse(last?['created_at']?.toString() ?? ''),
        lastAuthorId: last?['author_id'] as String?,
        lastAuthorNick: last?['author_nick'] as String?,
        lastKind: last?['kind'] as String?,
        hasAttachments: last?['has_attachments'] == true,
        pinned: j['pinned'] == true,
        muted: j['muted'] as bool?,
      );
    }).toList();
    // Legacy lists already arrive in recency order, with no timestamps.
    if (threads.any((t) => t.pinned || t.lastAt != null)) {
      threads.sort(DmThread.compare);
    }
    return threads;
  }

  Future<void> pinDm(String dmId, bool pinned) async {
    final result = await _conn.request(
      'dm_pin',
      fields: {..._auth, 'dm_id': dmId, 'pinned': pinned},
    );
    _throwIfError(result);
    if (result['type'] != 'dm_pinned' ||
        result['dm_id'] != dmId ||
        result['pinned'] != pinned) {
      throw StateError('Unexpected dm_pin acknowledgement');
    }
  }

  Future<List<Message>> historyChannel(
    String channelId, {
    int limit = 50,
    String? beforeId,
  }) => _history({'channel_id': channelId}, limit, beforeId);

  Future<List<Message>> historyDm(
    String dmId, {
    int limit = 50,
    String? beforeId,
  }) => _history({'dm_id': dmId}, limit, beforeId);

  Future<List<Message>> _history(
    Map<String, String> scope,
    int limit,
    String? beforeId,
  ) {
    List<Message> decode(Map<String, dynamic> r) {
      _throwIfError(r);
      return ((r['messages'] as List?) ?? const [])
          .map((m) => Message.fromJson(m as Map<String, dynamic>))
          .toList();
    }

    if (_conn case final NativeGrchatConnection native) {
      return native.readHistory<Message>(
        fields: {..._auth, ...scope},
        limit: limit.clamp(1, 100),
        beforeId: beforeId,
        decode: decode,
        messageId: (message) => message.id,
      );
    }
    final generation = _conn.socketGeneration;
    Future<List<Message>> read(int size, String? cursor, int depth) async {
      if (_conn.socketGeneration != generation) {
        throw StateError('connection changed during history pagination');
      }
      final r = await _conn.request(
        'history',
        fields: {..._auth, ...scope, 'limit': size, 'before_id': ?cursor},
      );
      if (_conn.socketGeneration != generation) {
        throw StateError('connection changed during history pagination');
      }
      if (r['type'] == 'error' &&
          r['code'] == 'FRAME_TOO_LARGE' &&
          size > 1 &&
          depth < 2) {
        // A short page normally means the beginning of history. Reconstruct
        // the complete requested page before returning it, newest half first.
        final half = size ~/ 2;
        final newer = await read(half, cursor, depth + 1);
        if (newer.length < half) return newer;
        final older = await read(size - half, newer.first.id, depth + 1);
        return [...older, ...newer];
      }
      return decode(r);
    }

    return read(limit.clamp(1, 100), beforeId, 0);
  }

  Future<List<MissedCall>> missedCalls() async {
    final r = await _conn.request('missed_calls', fields: _auth);
    _throwIfError(r);
    return ((r['missed'] as List?) ?? const [])
        .map((m) => MissedCall.fromJson(m as Map<String, dynamic>))
        .toList();
  }

  Future<void> sendChannel(String channelId, String text) async {
    _throwIfError(
      await _conn.request(
        'message_send',
        fields: {..._auth, 'channel_id': channelId, 'text': text},
      ),
    );
  }

  Future<void> sendDm(String dmId, String text) async {
    _throwIfError(
      await _conn.request(
        'message_send',
        fields: {..._auth, 'dm_id': dmId, 'text': text},
      ),
    );
  }

  Future<void> editMessage(
    String messageId,
    String text, {
    CaptionSide? captionSide,
  }) async {
    final r = await _conn.request(
      'message_edit',
      fields: {
        ..._auth,
        'message_id': messageId,
        'text': text,
        'caption_side': ?captionSide?.name,
      },
    );
    _throwIfError(r);
  }

  Future<void> deleteMessage(String messageId) async {
    final r = await _conn.request(
      'message_delete',
      fields: {..._auth, 'message_id': messageId},
    );
    _throwIfError(r);
  }

  Future<void> kick(String communityId, String userId) async {
    final r = await _conn.request(
      'kick',
      fields: {..._auth, 'community_id': communityId, 'user_id': userId},
    );
    _throwIfError(r);
  }

  Future<void> ban(String communityId, String userId, {int? untilMin}) async {
    final r = await _conn.request(
      'ban',
      fields: {
        ..._auth,
        'community_id': communityId,
        'user_id': userId,
        if (untilMin case final m) 'until_min': m,
      },
    );
    _throwIfError(r);
  }

  Future<void> unban(String communityId, String userId) async {
    final r = await _conn.request(
      'unban',
      fields: {..._auth, 'community_id': communityId, 'user_id': userId},
    );
    _throwIfError(r);
  }

  Future<void> mute(String communityId, String userId, int untilMin) async {
    final r = await _conn.request(
      'mute',
      fields: {
        ..._auth,
        'community_id': communityId,
        'user_id': userId,
        'until_min': untilMin,
      },
    );
    _throwIfError(r);
  }

  Future<void> unmute(String communityId, String userId) async {
    final r = await _conn.request(
      'unmute',
      fields: {..._auth, 'community_id': communityId, 'user_id': userId},
    );
    _throwIfError(r);
  }

  Future<void> grantRole(String communityId, String userId, String role) async {
    final r = await _conn.request(
      'role_grant',
      fields: {
        ..._auth,
        'community_id': communityId,
        'user_id': userId,
        'role': role,
      },
    );
    _throwIfError(r);
  }

  Future<void> sendTypingChannel(String channelId, bool typing) async {
    try {
      await _conn.request(
        'typing',
        fields: {..._auth, 'channel_id': channelId, 'is_typing': typing},
      );
    } catch (_) {}
  }

  Future<void> sendTypingDm(String dmId, bool typing) async {
    try {
      await _conn.request(
        'typing',
        fields: {..._auth, 'dm_id': dmId, 'is_typing': typing},
      );
    } catch (_) {}
  }

  Future<List<Member>> members(String communityId) async {
    final r = await _conn.request(
      'community_members',
      fields: {..._auth, 'community_id': communityId},
    );
    _throwIfError(r);
    return ((r['members'] as List?) ?? const [])
        .map(
          (m) => Member(
            userId: _str(m, 'user_id'),
            nick: _str(m, 'nick'),
            role: _str(m, 'role'),
          ),
        )
        .toList();
  }

  Future<String> openDm(String nick) async {
    final r = await _conn.request('dm_open', fields: {..._auth, 'nick': nick});
    _throwIfError(r);
    return r['dm_id'] as String;
  }

  /// Creates a group DM with [nicks] (server adds me automatically) and
  /// resolves the fresh thread for its id/title. Used by call escalation:
  /// ending a P2P to continue as a group. Unknown nicks throw NOT_FOUND.
  Future<DmThread> openGroupDm(List<String> nicks) async {
    final r = await _conn.request(
      'dm_open_group',
      fields: {..._auth, 'nicks': nicks},
    );
    _throwIfError(r);
    final id = r['dm_id'] as String;
    final all = await dmList();
    return all.firstWhere((d) => d.id == id);
  }

  Future<({String userId, String nick})> findUser(String nick) async {
    final r = await _conn.request(
      'find_user',
      fields: {..._auth, 'nick': nick},
    );
    _throwIfError(r);
    return (userId: r['user_id'] as String, nick: r['nick'] as String);
  }

  /// Online/last-seen snapshot for [nicks], keyed by user id. Unknown
  /// nicks are skipped server-side; transport errors throw as usual.
  Future<Map<String, PeerPresence>> presence(List<String> nicks) async {
    final r = await _conn.request(
      'presence',
      fields: {..._auth, 'nicks': nicks},
    );
    _throwIfError(r);
    final out = <String, PeerPresence>{};
    for (final u in ((r['users'] as List?) ?? const [])) {
      final p = PeerPresence.fromJson(u as Map<String, dynamic>);
      if (p.userId.isNotEmpty) out[p.userId] = p;
    }
    return out;
  }

  Future<({String communityId, String alias})> createCommunity(
    String name, {
    String? alias,
    bool isPrivate = false,
  }) async {
    final r = await _conn.request(
      'create_community',
      fields: {
        ..._auth,
        'name': name,
        if (alias case final a) 'alias': a,
        'is_private': isPrivate,
      },
    );
    _throwIfError(r);
    return (
      communityId: r['community_id'] as String,
      alias: (r['alias'] ?? '') as String,
    );
  }

  Future<({String alias, bool available})> checkCommunityAddress(
    String alias,
  ) async {
    final response = await _conn.request(
      'community_address_available',
      fields: {..._auth, 'alias': alias},
    );
    _throwIfError(response);
    return (
      alias: response['alias'] as String,
      available: response['available'] == true,
    );
  }

  Future<bool> communitySetupSupported() async {
    final response = await _conn.serverFeatures();
    return response['type'] == 'pong' && response['community_setup_v'] == 1;
  }

  Future<String> createCommunitySetup({
    required String requestId,
    required String name,
    required String description,
    required String alias,
    required bool isPrivate,
    required List<String> categories,
    required List<({String name, String type, int category})> rooms,
    Uint8List? avatar,
  }) async {
    final response = await _conn.request(
      'create_community_setup',
      fields: {
        ..._auth,
        'setup_request_id': requestId,
        'name': name,
        'description': description,
        'alias': alias,
        'is_private': isPrivate,
        'categories': categories,
        'rooms': [
          for (final room in rooms)
            {'name': room.name, 'type': room.type, 'category': room.category},
        ],
        if (avatar != null) 'avatar_png': base64Encode(avatar),
      },
    );
    _throwIfError(response);
    return response['community_id'] as String;
  }

  Future<Uint8List> communityAvatar(String id) async {
    final response = await _conn.request(
      'community_avatar',
      fields: {..._auth, 'community_id': id},
    );
    _throwIfError(response);
    final data = response['avatar_png'] as String;
    if (data.length > 87400) {
      throw const FormatException('Community avatar exceeds the size limit');
    }
    return base64Decode(data);
  }

  /// Creates a channel. Without [communityId] it is a standalone
  /// broadcast feed (server forces type `broadcast`).
  Future<({String channelId, String alias})> createChannel({
    String? communityId,
    required String name,
    required String type,
    String? alias,
    bool isPrivate = false,
    String? description,
  }) async {
    final r = await _conn.request(
      'create_channel',
      fields: {
        ..._auth,
        if (communityId case final c) 'community_id': c,
        'name': name,
        'channel_type': type,
        if (alias case final a) 'alias': a,
        'is_private': isPrivate,
        if (description case final d) 'description': d,
      },
    );
    _throwIfError(r);
    return (
      channelId: r['channel_id'] as String,
      alias: (r['alias'] ?? '') as String,
    );
  }

  Future<List<Channel>> myChannels() async {
    final r = await _conn.request('list_my_channels', fields: _auth);
    _throwIfError(r);
    return ((r['channels'] as List?) ?? const [])
        .map((c) => Channel.fromJson(c as Map<String, dynamic>))
        .toList();
  }

  Future<ServerHit> findServer(String alias) async {
    final r = await _conn.request(
      'find_server',
      fields: {..._auth, 'alias': alias},
    );
    _throwIfError(r);
    return ServerHit.fromJson(r);
  }

  Future<ChannelHit> findChannel(String alias) async {
    final r = await _conn.request(
      'find_channel',
      fields: {..._auth, 'alias': alias},
    );
    _throwIfError(r);
    return ChannelHit.fromJson(r);
  }

  Future<String> joinServer(String alias) async {
    final r = await _conn.request(
      'join_server',
      fields: {..._auth, 'alias': alias},
    );
    _throwIfError(r);
    return r['community_id'] as String;
  }

  Future<String> subscribeChannel(String alias) async {
    final r = await _conn.request(
      'subscribe_channel',
      fields: {..._auth, 'alias': alias},
    );
    _throwIfError(r);
    return r['channel_id'] as String;
  }

  Future<void> unsubscribeChannel(String alias) async {
    _throwIfError(
      await _conn.request(
        'unsubscribe_channel',
        fields: {..._auth, 'alias': alias},
      ),
    );
  }

  Future<void> transferOwnership({
    required String userId,
    String? communityId,
    String? channelId,
  }) async {
    if ((communityId == null) == (channelId == null) ||
        userId.isEmpty ||
        userId == _session.userId) {
      throw ArgumentError('Invalid ownership transfer');
    }
    final reply = await _conn.request(
      'ownership_transfer',
      fields: {
        ..._auth,
        'community_id': ?communityId,
        'channel_id': ?channelId,
        'user_id': userId,
        'confirm': true,
      },
    );
    _throwIfError(reply);
    if (reply['type'] != 'ownership_transferred' ||
        reply['user_id'] != userId ||
        reply['community_id'] != communityId ||
        reply['channel_id'] != channelId) {
      throw StateError('Unexpected ownership transfer receipt');
    }
  }

  Future<void> channelGrant(
    String channelId,
    String nick, {
    String role = 'member',
  }) async {
    _throwIfError(
      await _conn.request(
        'channel_grant',
        fields: {..._auth, 'channel_id': channelId, 'nick': nick, 'role': role},
      ),
    );
  }

  Future<String> createInvite(String communityId) async {
    final r = await _conn.request(
      'create_invite',
      fields: {..._auth, 'community_id': communityId},
    );
    _throwIfError(r);
    return r['code'] as String;
  }

  Future<String> joinByInvite(String code) async {
    final response = await _conn.request(
      'join_by_invite',
      fields: {..._auth, 'code': code.trim()},
    );
    _throwIfError(response);
    return response['community_id'] as String;
  }

  void _throwIfError(Map<String, dynamic> r) {
    if (r['type'] == 'error') {
      throw GrchatException(r['code']?.toString() ?? 'UNKNOWN', r);
    }
  }

  static String _str(dynamic m, String key) =>
      ((m as Map?)?[key] ?? '').toString();
}
