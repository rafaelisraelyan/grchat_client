import 'dart:async';

import 'package:flutter/foundation.dart';
import 'package:flutter_riverpod/flutter_riverpod.dart';

import '../app/providers.dart';
import '../auth/auth_repository.dart';
import '../transport/grchat_connection.dart';
import 'models.dart';

enum CommunityRosterRole { owner, admin, mod, member }

@immutable
class CommunityRosterPage {
  const CommunityRosterPage({
    required this.members,
    this.nextAfterUserId,
    this.paged,
  });

  /// Seeds an already fetched, unfiltered page. An exact server cursor can be
  /// supplied through the regular constructor when available.
  factory CommunityRosterPage.initial(
    List<Member> members, {
    bool mayHaveMore = false,
  }) => CommunityRosterPage(
    members: members,
    nextAfterUserId: mayHaveMore && members.isNotEmpty
        ? members.last.userId
        : null,
  );

  factory CommunityRosterPage.fromJson(Map<String, dynamic> json) {
    final members = (json['members'] as List<Object?>)
        .cast<Map<String, dynamic>>()
        .map(
          (item) => Member(
            userId: item['user_id'] as String,
            nick: item['nick'] as String,
            role: item['role'] as String? ?? 'member',
          ),
        );
    final next = json['has_more'] == true ? json['next_after_user_id'] : null;
    if (json['has_more'] == true && (next is! String || next.isEmpty)) {
      throw const FormatException('Roster page lacks a continuation cursor');
    }
    return CommunityRosterPage(
      members: List.unmodifiable(members),
      paged: json.containsKey('has_more'),
      nextAfterUserId: next as String?,
    );
  }

  final List<Member> members;
  final String? nextAfterUserId;
  final bool? paged;

  bool get hasMore => nextAfterUserId != null;

  bool sameAs(CommunityRosterPage? other) {
    if (other == null ||
        nextAfterUserId != other.nextAfterUserId ||
        paged != other.paged ||
        members.length != other.members.length) {
      return false;
    }
    if (identical(members, other.members)) return true;
    for (var index = 0; index < members.length; index++) {
      final a = members[index];
      final b = other.members[index];
      if (a.userId != b.userId || a.nick != b.nick || a.role != b.role) {
        return false;
      }
    }
    return true;
  }
}

class CommunityRosterRepository {
  CommunityRosterRepository(this._connection, this._session);

  final GrchatConnection _connection;
  final Session _session;

  Future<CommunityRosterPage> page(
    String communityId, {
    required String query,
    CommunityRosterRole? role,
    String? after,
  }) async {
    final response = await _connection.request(
      'community_members',
      fields: {
        'session_token': _session.token,
        'community_id': communityId,
        'limit': 30,
        if (query.isNotEmpty) 'query': query,
        'role': ?role?.name,
        'after_user_id': ?after,
      },
    );
    if (response['type'] == 'error') {
      throw GrchatException(
        response['code']?.toString() ?? 'UNKNOWN',
        response,
      );
    }
    return CommunityRosterPage.fromJson(response);
  }
}

final communityRosterRepositoryProvider = Provider<CommunityRosterRepository>((
  ref,
) {
  final session = ref.watch(sessionProvider);
  if (session == null) throw StateError('no session');
  return CommunityRosterRepository(ref.watch(connectionProvider), session);
});

@immutable
class CommunityRosterState {
  const CommunityRosterState({
    this.members = const [],
    this.query = '',
    this.role,
    this.nextAfterUserId,
    this.loading = false,
    this.error,
  });

  final List<Member> members;
  final String query;
  final CommunityRosterRole? role;
  final String? nextAfterUserId;
  final bool loading;
  final Object? error;

  bool get filtered => query.isNotEmpty || role != null;
}

class CommunityRoster extends Notifier<CommunityRosterState> {
  CommunityRoster(this.communityId);

  final String communityId;
  CommunityRosterPage? _seed;
  List<Member>? _legacy;
  bool _started = false;
  bool _waitingForInitialPage = false;
  bool _refreshPending = false;
  int _epoch = 0;
  Timer? _filterWait;
  Timer? _refreshWait;

  @override
  CommunityRosterState build() {
    final sub = ref.watch(connectionProvider).pushes.listen(_onPush);
    ref.onDispose(() {
      _filterWait?.cancel();
      _refreshWait?.cancel();
      unawaited(sub.cancel());
    });
    ref.listen(sessionProvider.select((session) => session?.userId), (
      _,
      userId,
    ) {
      _epoch++;
      _filterWait?.cancel();
      _refreshWait?.cancel();
      _seed = null;
      _legacy = null;
      _refreshPending = false;
      state = const CommunityRosterState();
      if (userId != null) _scheduleRefresh();
    });
    ref.listen(connStatusProvider, (before, after) {
      final old = before?.value;
      if (old != null &&
          old != ConnStatus.connected &&
          after.value == ConnStatus.connected) {
        _scheduleRefresh();
      }
    });
    return const CommunityRosterState(loading: true);
  }

  void adoptInitialPage(CommunityRosterPage? page, {required bool wait}) {
    if (page == null) {
      if (_started && !(_waitingForInitialPage && !wait)) return;
      _started = true;
      _waitingForInitialPage = wait;
      if (!wait) unawaited(reload());
      return;
    }
    if (page.sameAs(_seed)) return;
    _started = true;
    _waitingForInitialPage = false;
    _seed = page;
    if (page.paged == false || _legacy != null) {
      _legacy = page.members;
    }
    if (!state.filtered) {
      _showPage(page);
    } else if (_legacy case final members?) {
      _showLegacy(members);
    } else {
      _scheduleRefresh();
    }
  }

  void updateFilter(String query, CommunityRosterRole? role) {
    final trimmed = query.trim();
    if (trimmed == state.query && role == state.role) return;
    _filterWait?.cancel();
    _refreshPending = false;
    _epoch++;
    state = CommunityRosterState(
      query: trimmed,
      role: role,
      loading: trimmed.length <= 100,
      error: trimmed.length > 100
          ? const FormatException('Roster query exceeds 100 code units')
          : null,
    );
    if (trimmed.length > 100) return;
    if (_legacy case final members?) {
      _showLegacy(members);
    } else if (!state.filtered && _seed != null) {
      _showPage(_seed!);
    } else {
      final epoch = _epoch;
      _filterWait = Timer(const Duration(milliseconds: 220), () {
        if (_isCurrent(epoch)) unawaited(reload());
      });
    }
  }

  Future<void> reload() async {
    if (state.query.length > 100) return;
    await _load();
  }

  Future<void> loadMore() async {
    final after = state.nextAfterUserId;
    if (after != null && !state.loading) await _load(after: after);
  }

  Future<void> _load({String? after}) async {
    _filterWait?.cancel();
    final previous = state;
    final epoch = ++_epoch;
    state = CommunityRosterState(
      members: previous.members,
      query: previous.query,
      role: previous.role,
      nextAfterUserId: previous.nextAfterUserId,
      loading: true,
    );
    try {
      final repo = ref.read(communityRosterRepositoryProvider);
      Future<CommunityRosterPage> request(String? cursor) => repo.page(
        communityId,
        query: previous.query,
        role: previous.role,
        after: cursor,
      );
      var append = after != null;
      CommunityRosterPage page;
      try {
        page = await request(after);
      } on GrchatException catch (error) {
        if (after == null || error.code != 'BAD_REQUEST') rethrow;
        if (!_isCurrent(epoch)) return;
        append = false;
        page = await request(null);
      }
      if (!_isCurrent(epoch)) return;
      if (page.paged == false) {
        _legacy = page.members;
        _showLegacy(page.members);
        return;
      }
      _legacy = null;
      if (!state.filtered && !append) _seed = page;
      _showPage(
        page,
        appendTo: append ? previous.members : const [],
        previousCursor: append ? after : null,
      );
    } catch (error) {
      if (_isCurrent(epoch)) {
        final denied =
            error is GrchatException &&
            const {
              'NOT_MEMBER',
              'NO_PERMISSION',
              'FORBIDDEN',
            }.contains(error.code);
        if (denied) {
          _legacy = null;
          _seed = null;
          _refreshPending = false;
        }
        state = CommunityRosterState(
          members: denied ? const [] : previous.members,
          query: previous.query,
          role: previous.role,
          nextAfterUserId: denied ? null : previous.nextAfterUserId,
          error: error,
        );
      }
    } finally {
      if (ref.mounted) _flushPendingRefresh();
    }
  }

  void _showPage(
    CommunityRosterPage page, {
    List<Member> appendTo = const [],
    String? previousCursor,
  }) {
    _epoch++;
    final members = {
      for (final member in appendTo) member.userId: member,
      for (final member in page.members) member.userId: member,
    };
    state = CommunityRosterState(
      members: List.unmodifiable(members.values),
      query: state.query,
      role: state.role,
      nextAfterUserId: page.nextAfterUserId != previousCursor
          ? page.nextAfterUserId
          : null,
    );
    _flushPendingRefresh();
  }

  void _showLegacy(List<Member> members) {
    final query = state.query.toLowerCase();
    final role = state.role?.name;
    _showPage(
      CommunityRosterPage(
        members: [
          for (final member in members)
            if ((role == null || member.role == role) &&
                member.nick.toLowerCase().contains(query))
              member,
        ],
      ),
    );
  }

  void _onPush(Map<String, dynamic> event) {
    if (!ref.mounted || event['community_id'] != communityId) return;
    if (const {
      'role_changed',
      'member_removed',
      'member_banned',
      'member_unbanned',
      'community_roles_changed',
    }.contains(event['type'])) {
      _scheduleRefresh();
    }
  }

  void _scheduleRefresh() {
    _refreshWait?.cancel();
    _refreshWait = Timer(const Duration(milliseconds: 120), () {
      if (!ref.mounted || !_started) return;
      if (state.loading) {
        _refreshPending = _filterWait?.isActive != true;
      } else {
        _refreshPending = false;
        unawaited(reload());
      }
    });
  }

  void _flushPendingRefresh() {
    if (_refreshPending && !state.loading) {
      _refreshPending = false;
      _scheduleRefresh();
    }
  }

  bool _isCurrent(int epoch) => ref.mounted && _epoch == epoch;
}

final communityRosterProvider = NotifierProvider.autoDispose
    .family<CommunityRoster, CommunityRosterState, String>(CommunityRoster.new);
