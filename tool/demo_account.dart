part of 'redesign_demo_data.dart';

/// Synthetic account state survives closing settings and logging in again
/// during this run. No dependency on OS credentials or installed profiles.
class _DemoAccountState {
  final profile = <String, dynamic>{
    'display_name': 'Мира',
    'avatar': '',
    'allow_social': true,
    'share_activity': false,
    'show_presence': true,
    'forward_visibility': 'nobody',
  };
  final sessions = <String, DateTime>{
    'atlas2-synthetic': DateTime.now().toUtc().subtract(
      const Duration(days: 1),
    ),
  };
  bool hasLoggedIn = false;
  String? current;
  String? token;
}

extension _DemoAccount on DemoConnection {
  _Json? _accountCommand(String type, _Json fields) {
    final account = _demoAccount;
    if (type == 'login') {
      if (!const {'demo', 'demo@atlas.invalid'}.contains(fields['login']) ||
          fields['password'] != _demoEnrollment.password) {
        return {'type': 'error', 'code': 'BAD_CREDENTIALS'};
      }
      account.sessions.remove(account.current);
      final id = _id('demo');
      account.sessions[id] = DateTime.now().toUtc();
      account.hasLoggedIn = true;
      account.current = id;
      account.token = _id('offline');
      return {
        'type': 'login_ok',
        'user_id': DemoConnection.selfId,
        'nick': DemoConnection.selfName,
        'session_token': account.token,
        'session_id': id,
        'account_v': 1,
        'account_profile_v': 2,
      };
    }
    const commands = {
      'account_get',
      'account_set',
      'account_block',
      'avatar_set',
      'avatar_remove',
      'session_list',
      'session_revoke',
    };
    if (!commands.contains(type)) return null;
    if (account.token == null || fields['session_token'] != account.token) {
      return {'type': 'error', 'code': 'NOT_AUTHENTICATED'};
    }
    final result = <String, dynamic>{'type': '${type}_ok'};
    switch (type) {
      case 'session_list':
        final cursor = fields['cursor'];
        final ids = account.sessions.keys.toList().reversed.toList();
        final start = cursor == null ? 0 : ids.indexOf(cursor as String) + 1;
        final page = ids
            .skip(start)
            .take((fields['limit'] as int? ?? 100).clamp(1, 100))
            .toList();
        return {
          ...result,
          'sessions': [
            for (final id in page)
              {
                'session_id': id,
                'current': id == account.current,
                'created_at': account.sessions[id]!.toIso8601String(),
              },
          ],
          if (start + page.length < ids.length) 'next_cursor': page.last,
        };
      case 'session_revoke':
        final id = fields['session_id'];
        if (account.sessions.remove(id) == null) return DemoConnection._missing;
        if (id == account.current) {
          account.current = null;
          account.token = null;
        } else {
          _events.add({'type': 'sessions_changed'});
        }
        return result;
      case 'account_block':
        final nick = (fields['nick'] as String).trim().toLowerCase();
        final peer = DemoConnection._people
            .where(
              (p) =>
                  p['user_id'] != DemoConnection.selfId &&
                  (p['nick'] as String).toLowerCase() == nick,
            )
            .firstOrNull;
        if (peer == null) return DemoConnection._missing;
        final id = peer['user_id'] as String;
        if (fields['blocked'] == true) {
          _demoBlocked.add(id);
          // Ending a block never reopens old invitations or friendships.
          _demoSocial.edges.removeWhere((edge) => edge['user_id'] == id);
          _demoSocial.requests.removeWhere((_, edge) => edge['user_id'] == id);
        } else {
          _demoBlocked.remove(id);
        }
        _events.add({'type': 'social_changed', 'privacy': true});
      case 'account_set':
        final name = (fields['display_name'] as String).trim();
        if (name.runes.length > 48) {
          return {'type': 'error', 'code': 'BAD_DISPLAY_NAME'};
        }
        if (!profileAvatars.containsKey(fields['avatar'])) {
          return {'type': 'error', 'code': 'BAD_AVATAR'};
        }
        final visibility = fields['forward_visibility'];
        if (visibility != null &&
            !const {'everyone', 'friends', 'nobody'}.contains(visibility)) {
          return {'type': 'error', 'code': 'BAD_REQUEST'};
        }
        if (visibility != null &&
            visibility != account.profile['forward_visibility']) {
          if (visibility != 'everyone') {
            for (final m in _messages.values.expand((items) => items)) {
              if (m['forward_origin']?['author_id'] == DemoConnection.selfId) {
                m.remove('forward_origin');
              }
            }
          }
          _events.add({'type': 'forward_privacy_changed'});
        }
        account.profile.addAll({
          'forward_visibility': ?visibility,
          'display_name': name,
          'avatar': fields['avatar'],
          for (final field in [
            'allow_social',
            'share_activity',
            'show_presence',
          ])
            field: fields[field] as bool,
        });
        _events.add({'type': 'social_changed', 'privacy': true});
      case 'avatar_set':
        try {
          if (decodeAccountPhoto(fields['avatar_data'])?.isNotEmpty != true) {
            return {'type': 'error', 'code': 'BAD_AVATAR'};
          }
        } on Exception {
          return {'type': 'error', 'code': 'BAD_AVATAR'};
        }
        account.profile['avatar_data'] = fields['avatar_data'];
      case 'avatar_remove':
        account.profile.remove('avatar_data');
    }
    if (type != 'account_get') _events.add({'type': 'account_changed'});
    return {
      ...result,
      ...account.profile,
      'blocked': [
        for (final peer in DemoConnection._people)
          if (_demoBlocked.contains(peer['user_id'])) peer['nick'] as String,
      ],
    };
  }
}
