part of 'redesign_demo_data.dart';

/// Kept on the connection so a new demo starts with a fresh inbox.
class _DemoSocialState {
  final seen = <String>{'friend-lena'};
  final requests = <String, _Json>{};
  final edges = <_Json>[
    _edge('friend-lena', 'lena', 'friend', 0, accepted: true),
    _edge('friend-anton', 'anton', 'friend', 3),
    _edge('invite-base', 'sasha', 'community', 2, title: 'Базовый лагерь'),
    _edge('invite-route', 'lena', 'group', 1, title: 'Лена, Антон'),
  ];

  static _Json _edge(
    String id,
    String user,
    String kind,
    int minute, {
    String? title,
    bool accepted = false,
  }) => {
    'id': id,
    'user_id': user,
    'nick': _author(user)['nick'],
    'kind': kind,
    'title': ?title,
    'status': accepted ? 'accepted' : 'pending',
    'created_at': DateTime.utc(2026, 12, 8, 11, minute).toIso8601String(),
    if (kind != 'friend') 'expires_at': _expiry(),
  };

  static String _expiry() =>
      DateTime.now().toUtc().add(const Duration(days: 7)).toIso8601String();

  void expireInvitations() {
    final now = DateTime.now().toUtc();
    for (final edge in edges) {
      if (edge['status'] != 'pending') continue;
      final expires = edge['expires_at'] as String?;
      if (expires != null && !DateTime.parse(expires).isAfter(now)) {
        edge['status'] = 'expired';
        edge['created_at'] = expires;
        seen.remove(edge['id']);
      }
    }
  }
}

extension _DemoSocial on DemoConnection {
  _Json? _socialCommand(String type, _Json fields) {
    switch (type) {
      case 'social_publications':
        final mode = fields['mode'];
        if (!const {'for_you', 'subscriptions', 'friends'}.contains(mode)) {
          return const {'type': 'error', 'code': 'BAD_REQUEST'};
        }
        final rows = _feedRows('posts')
            .where(
              (p) =>
                  p['kind'] == 'post' &&
                  (mode != 'friends' || p['activity'] == true),
            )
            .toList();
        final stamp = rows.fold(DateTime.now().toUtc(), (time, row) {
          final created = DateTime.parse(row['created_at']);
          return created.isAfter(time) ? created : time;
        });
        return {
          ..._discoveryPage(type, fields, rows),
          'mode': mode,
          'as_of': stamp.toUtc().toIso8601String(),
        };
      case 'social_notifications':
        return _notificationPage(fields);
      case 'social_feed':
        _demoSocial.expireInvitations();
        return _discoveryPage(type, fields, _feedRows(fields['filter']));
      case 'content_search':
        final query = (fields['query'] as String? ?? '').trim().toLowerCase();
        if (query.isEmpty || query.length > 120) {
          return const {'type': 'error', 'code': 'BAD_REQUEST'};
        }
        final scopes = (fields['scopes'] as List?)?.cast<String>().toSet();
        final hits = _contentRows(scopes).where(
          (row) => (row['snippet'] as String).toLowerCase().contains(query),
        );
        final result = _discoveryPage(type, fields, hits);
        // Same delimiters as PostgreSQL ts_headline. Only annotate the
        // returned page, keeping the underlying message and feed unchanged.
        final term = RegExp(RegExp.escape(query), caseSensitive: false);
        for (final item in (result['items'] as List).cast<_Json>()) {
          final text = item['snippet'] as String;
          item['snippet'] = text.replaceAllMapped(term, (m) => '‹${m[0]}›');
        }
        return result;
      case 'social_read':
        final id = fields['event_id'] as String;
        _demoSocial.expireInvitations();
        final row = _feedRows(null).where((row) => row['id'] == id).firstOrNull;
        if (row == null) return DemoConnection._missing;
        if (fields.containsKey('event_stamp') &&
            (row['status'] == null ||
                row['created_at'] != fields['event_stamp'])) {
          return const {'type': 'error', 'code': 'CONFLICT'};
        }
        if (_demoSocial.seen.add(id)) _notifySocial();
        return const {'type': 'social_read_ok'};
      case 'social_send':
        _demoSocial.expireInvitations();
        return _sendSocial(fields);
      case 'social_decide':
        _demoSocial.expireInvitations();
        return _decideSocial(fields);
      default:
        return null;
    }
  }

  _Json _notificationPage(_Json fields) {
    final view = fields['view'] ?? 'pending';
    final limit = fields['limit'] ?? 20;
    if ((view != 'pending' && view != 'history') ||
        limit is! int ||
        limit < 1 ||
        limit > 50) {
      return const {'type': 'error', 'code': 'BAD_REQUEST'};
    }
    _demoSocial.expireInvitations();
    final pending = <_Json>[], history = <_Json>[];
    int? nextExpiry;
    for (final edge in _demoSocial.edges) {
      if (_demoBlocked.contains(edge['user_id'])) continue;
      final open = edge['status'] == 'pending';
      final inbox = open && edge['outgoing'] != true;
      final target = edge['target_id'];
      final member = edge['kind'] == 'group'
          ? _direct.any((dm) => dm['dm_id'] == target && dm['is_group'] == true)
          : [
              ...DemoConnection._communities,
              ..._demoCommunities,
            ].any((server) => server['community_id'] == target);
      final row = <String, dynamic>{
        ...edge,
        'seen': _demoSocial.seen.contains(edge['id']),
      };
      if (!member) row.remove('target_id');
      if (!open) row.remove('title');
      (inbox ? pending : history).add(row);
      if (open && edge['expires_at'] is String) {
        final ms = DateTime.parse(edge['expires_at'])
            .difference(DateTime.now())
            .inMilliseconds;
        if (ms > 0 && (nextExpiry == null || ms < nextExpiry)) nextExpiry = ms;
      }
    }
    final page = _discoveryPage(
      'social_notifications',
      fields,
      view == 'history' ? history : pending,
    );
    if (page['type'] == 'error') return page;
    return {
      ...page,
      'pending_count': pending.length,
      'unread_count': pending.where((e) => e['seen'] != true).length,
      'next_expiry_ms': ?nextExpiry,
    };
  }

  void _notifySocial() {
    _events.add({'type': 'social_changed', 'privacy': false});
  }

  /// Scope keys match SearchScope, including a folder containing a server
  /// and one of its rooms. Walk each available conversation only once.
  Iterable<_Json> _contentRows(Set<String>? scopes) sync* {
    final titles = <String, String>{};
    for (final server in [
      ...DemoConnection._communities,
      ..._demoCommunities,
    ]) {
      for (final room in server['channels'] as List) {
        final id = room['channel_id'] as String;
        if (room['type'] != 'voice' &&
            (scopes == null ||
                scopes.contains('server:${server['community_id']}') ||
                scopes.contains('c:$id'))) {
          titles[id] = '${server['name']} · ${room['name']}';
        }
      }
    }
    for (final channel in DemoConnection._standalone) {
      final id = channel['channel_id'] as String;
      if (scopes == null || scopes.contains('c:$id')) {
        titles[id] = channel['name'] as String;
      }
    }
    for (final dm in _direct) {
      final id = dm['dm_id'] as String;
      if (scopes == null || scopes.contains('d:$id')) {
        titles[id] = [
          for (final member in dm['members'] as List)
            if (member['user_id'] != DemoConnection.selfId) member['nick'],
        ].join(', ');
      }
    }
    for (final entry in titles.entries) {
      for (final message in _messages[entry.key] ?? const <_Json>[]) {
        if (_demoBlocked.contains(message['author_id'])) continue;
        yield {
          'id': message['message_id'],
          'kind': message['kind'],
          'nick': message['author_nick'],
          'user_id': message['author_id'],
          'snippet': message['text'] ?? '',
          'title': entry.value,
          'channel_id': ?message['channel_id'],
          'dm_id': ?message['dm_id'],
          'created_at': message['created_at'],
        };
      }
    }
  }

  Iterable<_Json> _feedRows(String? filter) sync* {
    final friends = <String>{};
    for (final edge in _demoSocial.edges) {
      if (_demoBlocked.contains(edge['user_id'])) continue;
      final friend = edge['kind'] == 'friend';
      if (friend && edge['status'] == 'accepted') {
        friends.add(edge['user_id'] as String);
      }
      if (filter == null || filter == (friend ? 'friends' : 'invitations')) {
        yield {...edge, 'seen': _demoSocial.seen.contains(edge['id'])};
      }
    }
    if (filter != null &&
        filter != 'posts' &&
        filter != 'activity' &&
        filter != 'timeline') {
      return;
    }
    final mention = RegExp(
      r'(?:^|[^\p{L}\p{N}_@])@' +
          RegExp.escape(DemoConnection.selfName) +
          r'(?![\p{L}\p{N}_])',
      unicode: true,
      caseSensitive: false,
    );
    for (final row in _contentRows(null)) {
      final post = row['kind'] == 'post';
      final activity = post
          ? friends.contains(row['user_id'])
          : row['user_id'] != DemoConnection.selfId &&
                mention.hasMatch(row['snippet'] as String);
      if (post
          ? filter == 'activity' && !activity
          : filter == 'posts' || !activity) {
        continue;
      }
      yield {
        ...row,
        if (!post) 'kind': 'mention',
        'activity': activity,
        'seen': _demoSocial.seen.contains(row['id']),
      };
    }
  }

  /// Same (timestamp, id) keyset used by DiscoveryRepository when combining
  /// large folders. Deleting the boundary message must not skip the next hit.
  _Json _discoveryPage(String type, _Json fields, Iterable<_Json> source) {
    final limit = (fields['limit'] as int? ?? 20).clamp(1, 50);
    final rows = source.toList();
    int compare(_Json a, _Json b) {
      final order = DateTime.parse(b['created_at'])
          .compareTo(DateTime.parse(a['created_at']));
      return order == 0 ? (b['id'] as String).compareTo(a['id']) : order;
    }

    if (fields['cursor'] case final String cursor) {
      try {
        final key = ascii.decode(base64Url.decode(base64Url.normalize(cursor)));
        final parts = key.split('|');
        if (parts.length != 2 || parts.last.isEmpty) {
          throw const FormatException();
        }
        final boundary = <String, dynamic>{
          'created_at': parts.first,
          'id': parts.last,
        };
        DateTime.parse(parts.first);
        rows.removeWhere((row) => compare(row, boundary) <= 0);
      } on FormatException {
        return const {'type': 'error', 'code': 'BAD_REQUEST'};
      }
    }
    rows.sort(compare);
    final page = rows.take(limit).toList();
    return {
      'type': '${type}_ok',
      'items': page,
      if (rows.length > limit)
        'cursor': base64Url
            .encode(
              ascii.encode('${page.last['created_at']}|${page.last['id']}'),
            )
            .replaceAll('=', ''),
    };
  }

  _Json _sendSocial(_Json fields) {
    final nick = (fields['nick'] as String).trim().toLowerCase();
    final person = DemoConnection._people
        .where((p) => (p['nick'] as String).toLowerCase() == nick)
        .firstOrNull;
    if (person == null ||
        person['user_id'] == DemoConnection.selfId ||
        _demoBlocked.contains(person['user_id'])) {
      return DemoConnection._missing;
    }
    final kind = fields['kind'] as String;
    final target = fields['target_id'] as String?;
    final request = fields['request_id'] as String;
    final previous = _demoSocial.requests[request];
    if (previous != null) {
      if (previous['user_id'] != person['user_id'] ||
          previous['kind'] != kind ||
          previous['target_id'] != target) {
        return const {'type': 'error', 'code': 'CONFLICT'};
      }
      return {'type': 'social_send_ok', 'event_id': previous['id']};
    }
    String? title;
    switch (kind) {
      case 'friend' when target == null:
        break;
      case 'community':
        final server = [
          ...DemoConnection._communities,
          ..._demoCommunities,
        ].where((s) => s['community_id'] == target).firstOrNull;
        if (server == null ||
            !const {'owner', 'admin', 'mod'}.contains(server['role'])) {
          return const {'type': 'error', 'code': 'NO_PERMISSION'};
        }
        if (_membersOf(target).any((m) => m['user_id'] == person['user_id'])) {
          return const {'type': 'error', 'code': 'ALREADY_EXISTS'};
        }
        title = server['name'] as String;
      case 'group':
        final group = _direct
            .where((dm) => dm['dm_id'] == target && dm['is_group'] == true)
            .firstOrNull;
        if (group == null) return DemoConnection._missing;
        final members = group['members'] as List;
        if (members.any((m) => m['user_id'] == person['user_id'])) {
          return const {'type': 'error', 'code': 'ALREADY_EXISTS'};
        }
        title = [
          for (final m in members)
            if (m['user_id'] != DemoConnection.selfId) m['nick'],
        ].join(', ');
      default:
        return const {'type': 'error', 'code': 'BAD_REQUEST'};
    }
    if (_demoSocial.edges.any(
      (edge) =>
          edge['user_id'] == person['user_id'] &&
          edge['kind'] == kind &&
          edge['target_id'] == target &&
          (edge['status'] == 'pending' || edge['status'] == 'accepted'),
    )) {
      return const {'type': 'error', 'code': 'ALREADY_EXISTS'};
    }
    final id = _id('social');
    final edge = <String, dynamic>{
      'id': id,
      'kind': kind,
      'nick': person['nick'],
      'user_id': person['user_id'],
      'target_id': ?target,
      'title': ?title,
      'outgoing': true,
      'status': 'pending',
      'created_at': DateTime.now().toUtc().toIso8601String(),
      if (kind != 'friend') 'expires_at': _DemoSocialState._expiry(),
    };
    _demoSocial.edges.add(edge);
    _demoSocial.requests[request] = edge;
    _demoSocial.seen.add(id);
    _notifySocial();
    return {'type': 'social_send_ok', 'event_id': id};
  }

  _Json _decideSocial(_Json fields) {
    final id = fields['event_id'] as String;
    final edge = _demoSocial.edges.where((e) => e['id'] == id).firstOrNull;
    if (edge == null || _demoBlocked.contains(edge['user_id'])) {
      return DemoConnection._missing;
    }
    if (edge['status'] == 'expired') {
      return const {'type': 'social_decide_ok', 'state': 'expired'};
    }
    // Match SocialService.decide. An exact authorized replay acknowledges
    // the existing edge without materializing another membership or push.
    final replay = switch ((
      edge['status'],
      edge['outgoing'] == true,
      fields['action'],
    )) {
      ('accepted', false, 'accept') ||
      ('declined', false, 'decline') ||
      ('revoked', true, 'revoke') => true,
      ('removed', _, 'remove') when edge['kind'] == 'friend' => true,
      _ => false,
    };
    if (replay) {
      return {'type': 'social_decide_ok', 'state': edge['status']};
    }
    final next = switch ((
      edge['status'],
      edge['outgoing'] == true,
      fields['action'],
    )) {
      ('pending', true, 'revoke') => 'revoked',
      ('pending', false, 'accept') => 'accepted',
      ('pending', false, 'decline') => 'declined',
      ('accepted', _, 'remove') when edge['kind'] == 'friend' => 'removed',
      _ => null,
    };
    if (next == null) return const {'type': 'error', 'code': 'CONFLICT'};
    if (next == 'accepted') _joinInvitation(edge);
    edge['status'] = next;
    edge['created_at'] = DateTime.now().toUtc().toIso8601String();
    _demoSocial.seen.remove(id);
    _notifySocial();
    if (next == 'accepted' && edge['kind'] != 'friend') {
      _events.add({'type': 'social_membership_changed'});
    }
    return {'type': 'social_decide_ok', 'state': next};
  }

  // Materialize the two incoming demo invitations only on acceptance. Home
  // will rediscover their actual membership and content via its usual refresh.
  void _joinInvitation(_Json edge) {
    if (edge['kind'] == 'group') {
      edge['target_id'] = 'route-party';
      _direct.add(
        _dm('route-party', [
          _author(DemoConnection.selfId),
          _author('lena'),
          _author('anton'),
        ], group: true),
      );
      _messages['route-party'] = [
        _message(
          'meet1',
          'lena',
          'Встречаемся у пристани.',
          'route-party',
          11,
          5,
          direct: true,
        ),
      ];
    } else if (edge['kind'] == 'community') {
      edge['target_id'] = 'base';
      _demoCommunities.add({
        'community_id': 'base',
        'alias': _demoAddressFree('base') ? 'base' : _id('demo-base'),
        'name': edge['title'],
        'role': 'member',
        'channels': [
          {'channel_id': 'base-chat', 'name': 'На привале', 'type': 'text'},
        ],
      });
      _demoLayouts['base'] = {
        'can_manage': false,
        'categories': <_Json>[],
        'channels': [
          {'channel_id': 'base-chat', 'position': 0},
        ],
      };
      _messages['base-chat'] = [
        _message(
          'base1',
          'sasha',
          'Стоянка на северном берегу.',
          'base-chat',
          11,
          7,
        ),
      ];
    }
  }
}
