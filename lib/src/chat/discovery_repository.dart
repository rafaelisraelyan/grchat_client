import 'dart:convert';

import 'package:flutter_riverpod/flutter_riverpod.dart';

import '../app/providers.dart';
import '../auth/auth_repository.dart';
import '../transport/grchat_connection.dart';

const discoveryAccessEvents = {
  'social_changed',
  'channel_role_changed',
  'subscription_removed',
  'community_channel_acl_changed',
  'role_changed',
  'member_removed',
  'member_banned',
  'member_unbanned',
};

bool discoveryAccessChanged(Map<String, dynamic> event) =>
    discoveryAccessEvents.contains(event['type']) &&
    (event['type'] != 'social_changed' || event['privacy'] != false);

typedef DiscoveryPage = ({List<DiscoveryItem> items, String? cursor});

typedef SocialNotificationPage = ({
  List<DiscoveryItem> items,
  String? cursor,
  int pendingCount,
  int unreadCount,
  int? nextExpiryMs,
});

class DiscoveryItem {
  DiscoveryItem(Map<String, dynamic> row)
    : id = row['id'] as String,
      kind = row['kind'] as String,
      nick = row['nick'] as String,
      title = row['title'] as String?,
      status = row['status'] as String?,
      channelId = row['channel_id'] as String?,
      dmId = row['dm_id'] as String?,
      targetId = row['target_id'] as String?,
      snippet = row['snippet'] as String? ?? '',
      created = row['created_at'] as String,
      expires = DateTime.tryParse(row['expires_at'] as String? ?? '')
          ?.toLocal(),
      outgoing = row['outgoing'] == true,
      activity = row['activity'] == true,
      seen = row['seen'] == true;

  final String id, kind, nick, snippet, created;
  final String? title, status, channelId, dmId, targetId;
  final bool outgoing, activity, seen;
  final DateTime? expires;
  late final DateTime timestamp = DateTime.parse(created);

  bool get incomingPending => status == 'pending' && !outgoing;

  bool get isSocialEdge =>
      const {'friend', 'group', 'community'}.contains(kind) &&
      const {
        'pending',
        'accepted',
        'declined',
        'revoked',
        'expired',
        'removed',
        'joined',
      }.contains(status);

  /// Keep the exact server version when a read succeeds before the next page.
  DiscoveryItem.seen(DiscoveryItem item)
    : id = item.id,
      kind = item.kind,
      nick = item.nick,
      title = item.title,
      status = item.status,
      channelId = item.channelId,
      dmId = item.dmId,
      targetId = item.targetId,
      snippet = item.snippet,
      created = item.created,
      expires = item.expires,
      outgoing = item.outgoing,
      activity = item.activity,
      seen = true;

  // The keyset order is shared with the server, including equal timestamps.
  static int newestFirst(DiscoveryItem a, DiscoveryItem b) {
    final order = b.timestamp.compareTo(a.timestamp);
    return order == 0 ? b.id.compareTo(a.id) : order;
  }

  List<String> get actions => switch (status) {
    'pending' when outgoing => const ['revoke'],
    'pending' => const ['accept', 'decline'],
    'accepted' when kind == 'friend' => const ['remove'],
    _ => const [],
  };
}

class DiscoveryRepository {
  DiscoveryRepository(GrchatConnection connection, Session session)
    : this._scoped(connection, session, null);
  DiscoveryRepository._scoped(this.connection, this._session, this._active);
  final GrchatConnection connection;
  final Session? _session;
  final bool Function()? _active;

  bool get isActive => _session != null && (_active?.call() ?? true);

  Session get session {
    if (!isActive) throw StateError('Discovery session changed');
    return _session!;
  }

  Future<Map<String, dynamic>> _call(
    String command,
    Map<String, Object> fields,
  ) async {
    final token = session.token;
    final generation = connection.socketGeneration;
    final result = await connection.request(
      command,
      fields: {...fields, 'session_token': token},
    );
    if (!isActive || generation != connection.socketGeneration) {
      throw StateError('Connection changed');
    }
    if (result['type'] != '${command}_ok') {
      throw GrchatException(result['code'] as String? ?? 'UNKNOWN');
    }
    return result;
  }

  Future<DiscoveryPage> _page(
    String command,
    Map<String, Object> fields,
  ) async {
    final reply = await _call(command, fields);
    return (
      items: [
        for (final row in reply['items'] as List)
          DiscoveryItem(row as Map<String, dynamic>),
      ],
      cursor: reply['cursor'] as String?,
    );
  }

  Future<DiscoveryPage> feed({String? cursor, String? filter}) =>
      _page('social_feed', {'cursor': ?cursor, 'filter': ?filter});

  Future<DiscoveryPage> search(
    String query, {
    String? cursor,
    List<String>? scopes,
    bool Function()? active,
  }) async {
    const chunk = 128;
    const limit = 20;
    Future<DiscoveryPage> batch(List<String>? keys) => _page('content_search', {
      'query': query,
      'scopes': ?keys,
      'cursor': ?cursor,
      'limit': limit,
    });
    if (scopes == null || scopes.length <= chunk) return batch(scopes);

    // Merge top-K results at a common boundary. No prefetched hits survive a
    // page request, so every continuation must pass the server's ACL again.
    final generation = connection.socketGeneration;
    final keys = scopes.toSet().toList();
    final merged = <String, DiscoveryItem>{};
    var pending = false;
    for (var start = 0; start < keys.length; start += chunk) {
      if (connection.socketGeneration != generation ||
          active?.call() == false) {
        throw StateError('Search superseded');
      }
      final page = await batch(keys.skip(start).take(chunk).toList());
      pending |= page.cursor != null;
      for (final hit in page.items) {
        merged[hit.id] = hit;
      }
    }
    final hits = merged.values.toList()..sort(DiscoveryItem.newestFirst);
    final page = hits.take(limit).toList();
    // v1 cursors are Base64URL of UTC timestamp | UUID. A batch's own last
    // cursor would skip hits older than the global page but inside that batch.
    String? next;
    if (page.isNotEmpty && (pending || hits.length > limit)) {
      final last = page.last;
      next = base64Url
          .encode(ascii.encode('${last.created}|${last.id}'))
          .replaceAll('=', '');
    }
    return (items: page, cursor: next);
  }

  Future<SocialNotificationPage> notifications({
    bool history = false,
    String? cursor,
  }) async {
    final reply = await _call('social_notifications', {
      'view': history ? 'history' : 'pending',
      'cursor': ?cursor,
    });
    final pending = reply['pending_count'] as int;
    final unread = reply['unread_count'] as int;
    final expiry = reply['next_expiry_ms'] as int?;
    final items = [
      for (final row in reply['items'] as List)
        DiscoveryItem(row as Map<String, dynamic>),
    ];
    if (pending < 0 ||
        unread < 0 ||
        unread > pending ||
        (expiry != null && expiry < 0) ||
        items.length > 50 ||
        items.any((i) => !i.isSocialEdge || i.incomingPending == history)) {
      throw const FormatException('Invalid social notification page');
    }
    return (
      items: items,
      cursor: reply['cursor'] as String?,
      pendingCount: pending,
      unreadCount: unread,
      nextExpiryMs: expiry,
    );
  }

  Future<void> read(String id, {String? stamp}) async {
    await _call('social_read', {'event_id': id, 'event_stamp': ?stamp});
  }

  Future<void> send(
    String nick,
    String kind,
    String? target,
    String requestId,
  ) async {
    await _call('social_send', {
      'nick': nick,
      'kind': kind,
      'target_id': ?target,
      'request_id': requestId,
    });
  }

  Future<String> decide(String id, String action) async {
    final result = await _call('social_decide', {
      'event_id': id,
      'action': action,
    });
    return result['state'] as String;
  }
}

final discoveryRepositoryProvider = Provider<DiscoveryRepository>((ref) {
  final connection = ref.watch(connectionProvider);
  final session = ref.watch(sessionProvider);
  // During logout the provider can be recomputed before the active feed
  // and inbox widgets unmount. An inactive instance cannot issue a request.
  if (session == null) {
    return DiscoveryRepository._scoped(connection, null, null);
  }
  return DiscoveryRepository._scoped(
    connection,
    session,
    () =>
        ref.mounted &&
        identical(ref.read(sessionProvider), session) &&
        identical(ref.read(connectionProvider), connection),
  );
});

final discoveryCapabilitiesProvider =
    FutureProvider<({bool social, bool search})>((ref) async {
      final status = ref.watch(connStatusProvider).value;
      if (ref.watch(sessionProvider) == null ||
          status != null && status != ConnStatus.connected) {
        return (social: false, search: false);
      }
      final pong = await ref.watch(connectionProvider).serverFeatures();
      return (
        social: pong['type'] == 'pong' && pong['social_v'] == 1,
        search: pong['type'] == 'pong' && pong['content_search_v'] == 1,
      );
    });

String discoveryError(Object error) => switch (error) {
  GrchatException(code: 'RATE_LIMITED') =>
    'Слишком много запросов. Повторите позже.',
  GrchatException(code: 'ALREADY_EXISTS') =>
    'Такая связь или заявка уже существует.',
  GrchatException(code: 'NOT_FOUND' || 'NOT_AVAILABLE' || 'NO_PERMISSION') =>
    'Действие недоступно. Проверьте ник и права.',
  GrchatException(code: 'CONFLICT' || 'INVITE_EXPIRED') =>
    'Состояние изменилось. Обновите список.',
  _ => 'Не удалось получить ответ сервера. Повторите попытку.',
};
