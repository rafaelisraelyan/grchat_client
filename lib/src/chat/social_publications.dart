import 'package:flutter_riverpod/flutter_riverpod.dart';

import '../app/providers.dart';
import '../auth/auth_repository.dart';
import 'discovery_repository.dart';

enum PublicationMode {
  forYou('for_you'),
  subscriptions('subscriptions'),
  friends('friends');

  const PublicationMode(this.wire);
  final String wire;
}

enum PublicationReason {
  subscription('Вы подписаны на этот канал'),
  recent('Новая публикация из ваших подписок'),
  friend('Друг поделился публикацией'),
  visit('Вы часто открываете этот канал'),
  reaction('Вы отмечали публикации этого канала'),
  saved('Вы сохраняли публикации этого канала'),
  seen('Вы уже видели эту публикацию');

  const PublicationReason(this.label);
  final String label;
}

typedef RankedPublication = ({DiscoveryItem item, PublicationReason reason});

typedef PublicationPage = ({
  List<DiscoveryItem> items,
  String? cursor,
  bool modern,
  DateTime asOf,
});

final socialPublicationsRepositoryProvider =
    Provider<SocialPublicationsRepository>((ref) {
      final repo = ref.watch(discoveryRepositoryProvider);
      return SocialPublicationsRepository(
        repo,
        active: () =>
            ref.mounted &&
            identical(ref.read(sessionProvider), repo.session) &&
            identical(ref.read(connectionProvider), repo.connection),
      );
    });

bool _post(DiscoveryItem item) =>
    item.kind == 'post' &&
    item.id.isNotEmpty &&
    item.channelId?.isNotEmpty == true &&
    item.dmId == null &&
    item.status == null &&
    item.targetId == null &&
    DateTime.tryParse(item.created) != null;

/// Fetches a fresh ACL-checked page. No content or ranking signals are cached.
class SocialPublicationsRepository {
  SocialPublicationsRepository(this.discovery, {this.active});
  final DiscoveryRepository discovery;
  final bool Function()? active;

  Future<PublicationPage> page(PublicationMode mode, {String? cursor}) async {
    final connection = discovery.connection;
    final generation = connection.socketGeneration;
    void guard() {
      if (!discovery.isActive ||
          generation != connection.socketGeneration ||
          active?.call() == false) {
        throw StateError('Connection changed');
      }
    }

    guard();
    final pong = await connection.serverFeatures();
    guard();
    if (pong['type'] != 'pong') {
      throw GrchatException(pong['code'] as String? ?? 'UNKNOWN');
    }
    if (pong['social_publications_v'] != 1) {
      if (pong['social_v'] != 1) throw GrchatException('UNSUPPORTED');
      // The old 'activity' filter also allows DMs and invitations.
      final legacy = await discovery.feed(filter: 'posts', cursor: cursor);
      guard();
      return (
        items: List<DiscoveryItem>.unmodifiable(
          legacy.items.where(
            (item) =>
                _post(item) &&
                (mode != PublicationMode.friends || item.activity),
          ),
        ),
        cursor: legacy.cursor,
        modern: false,
        asOf: DateTime.now().toUtc(),
      );
    }
    final result = await connection.request(
      'social_publications',
      fields: {
        'session_token': discovery.session.token,
        'mode': mode.wire,
        'cursor': ?cursor,
      },
    );
    guard();
    if (result['type'] != 'social_publications_ok') {
      throw GrchatException(result['code'] as String? ?? 'UNKNOWN');
    }
    final rows = result['items'] as List;
    final next = result['cursor'] as String?;
    final stamp = DateTime.tryParse(result['as_of'] as String? ?? '');
    if (result['mode'] != mode.wire ||
        rows.length > 48 ||
        (rows.isNotEmpty && stamp == null) ||
        (next != null && (rows.isEmpty || next == cursor || next.isEmpty))) {
      throw const FormatException('Invalid publications page');
    }
    final items = <DiscoveryItem>[];
    for (final row in rows) {
      final item = DiscoveryItem(row as Map<String, dynamic>);
      if (!_post(item) ||
          item.timestamp.isAfter(stamp!) ||
          (mode == PublicationMode.friends && !item.activity)) {
        throw const FormatException('Invalid publication');
      }
      items.add(item);
    }
    return (
      items: List<DiscoveryItem>.unmodifiable(items),
      cursor: next,
      modern: true,
      asOf: (stamp ?? DateTime.now()).toUtc(),
    );
  }
}

class PublicationPreferences {
  const PublicationPreferences({
    this.visits = false,
    this.feedback = false,
    this.friendActivity = true,
    this.downrankSeen = true,
  });

  final bool visits, feedback, friendActivity, downrankSeen;

  PublicationPreferences copyWith({
    bool? visits,
    bool? feedback,
    bool? friendActivity,
    bool? downrankSeen,
  }) => PublicationPreferences(
    visits: visits ?? this.visits,
    feedback: feedback ?? this.feedback,
    friendActivity: friendActivity ?? this.friendActivity,
    downrankSeen: downrankSeen ?? this.downrankSeen,
  );
}

final publicationPreferencesProvider =
    NotifierProvider<PublicationRanking, PublicationPreferences>(
      PublicationRanking.new,
    );

typedef _Candidate = ({
  DiscoveryItem item,
  PublicationReason reason,
  int weight,
});

/// An in-memory, bounded profile. Only source IDs, explicitly hidden post IDs
/// and positive feedback on specific posts are retained for this session.
class PublicationRanking extends Notifier<PublicationPreferences> {
  static const _sourceLimit = 64;
  static const _postLimit = 256;
  final _visits = <String, int>{};
  // Retain identifiers and timestamps only, never authors, snippets or media.
  final _hidden = <String, ({String source, DateTime created})>{};
  List<MapEntry<String, ({String source, DateTime created})>> get hiddenPosts =>
      _hidden.entries.toList().reversed.toList(growable: false);
  final _reactions = <String, String>{};
  final _saved = <String, String>{};

  @override
  PublicationPreferences build() {
    ref.watch(sessionProvider);
    ref.watch(connectionProvider);
    ref.onDispose(_clear);
    return const PublicationPreferences();
  }

  void _clear() {
    _hidden.clear();
    _visits.clear();
    _reactions.clear();
    _saved.clear();
  }

  void reset() {
    _clear();
    state = PublicationPreferences();
  }

  void configure(PublicationPreferences next) {
    if (!next.visits) _visits.clear();
    if (!next.feedback) {
      _reactions.clear();
      _saved.clear();
    }
    state = next;
  }

  bool isHidden(DiscoveryItem item) => _hidden.containsKey(item.id);

  void hide(DiscoveryItem item) {
    if (!_post(item) || isHidden(item)) return;
    _hidden[item.id] = (source: item.channelId!, created: item.timestamp);
    if (_hidden.length > _postLimit) _hidden.remove(_hidden.keys.first);
    state = state.copyWith();
  }

  void unhide(DiscoveryItem item) => restoreHidden(item.id);

  void restoreHidden(String id) {
    if (_hidden.remove(id) != null) state = state.copyWith();
  }

  /// Call once on navigation to a currently accessible publication source.
  /// Never call from build or a visibility observer on ordinary conversations.
  void visit(String channelId) {
    if (!state.visits || channelId.isEmpty || channelId.length > 128) return;
    final previous = _visits.remove(channelId) ?? 0;
    _visits[channelId] = (previous + 1).clamp(1, 4);
    if (_visits.length > _sourceLimit) _visits.remove(_visits.keys.first);
    state = state.copyWith();
  }

  void reaction(DiscoveryItem item, {required bool active}) =>
      _feedback(_reactions, item, active);

  void saved(DiscoveryItem item, {required bool active}) =>
      _feedback(_saved, item, active);

  void _feedback(Map<String, String> target, DiscoveryItem item, bool active) {
    if (!state.feedback || !_post(item)) return;
    if (active) {
      target[item.id] = item.channelId!;
      if (target.length > _postLimit) target.remove(target.keys.first);
    } else if (target.remove(item.id) == null) {
      return;
    }
    state = state.copyWith();
  }

  _Candidate _weigh(
    DiscoveryItem item,
    DateTime asOf,
    Set<String> reactions,
    Set<String> saved,
  ) {
    final age = asOf.difference(item.timestamp).inHours;
    final fresh = switch (age) {
      < 1 => 36,
      < 6 => 30,
      < 24 => 22,
      < 72 => 14,
      < 168 => 7,
      _ => 0,
    };
    final source = item.channelId!;
    final visits = _visits[source] ?? 0;
    final friend = state.friendActivity && item.activity;
    final liked = reactions.contains(source);
    final kept = saved.contains(source);
    final seen = state.downrankSeen && item.seen;
    final score =
        fresh +
        visits * 8 +
        (friend ? 14 : 0) +
        (liked ? 10 : 0) +
        (kept ? 12 : 0) -
        (seen ? 56 : 0);
    final reason = seen
        ? PublicationReason.seen
        : visits >= 2
        ? PublicationReason.visit
        : friend
        ? PublicationReason.friend
        : kept
        ? PublicationReason.saved
        : liked
        ? PublicationReason.reaction
        : age < 24
        ? PublicationReason.recent
        : PublicationReason.subscription;
    return (item: item, reason: reason, weight: score);
  }

  static int _order(_Candidate a, _Candidate b) {
    final difference = b.weight.compareTo(a.weight);
    return difference != 0
        ? difference
        : DiscoveryItem.newestFirst(a.item, b.item);
  }

  /// Re-rank the union of loaded pages. Each active source gets one slot per
  /// round before a prolific source can take another.
  List<RankedPublication> rank(
    Iterable<DiscoveryItem> items, {
    required PublicationMode mode,
    required DateTime asOf,
  }) {
    final unique = <String, DiscoveryItem>{
      for (final item in items)
        if (_post(item) && (mode != PublicationMode.friends || item.activity))
          item.id: item,
    };
    if (mode != PublicationMode.forYou) {
      final chronological = unique.values.toList()
        ..sort(DiscoveryItem.newestFirst);
      return [
        for (final item in chronological)
          (
            item: item,
            reason: mode == PublicationMode.friends
                ? PublicationReason.friend
                : PublicationReason.subscription,
          ),
      ];
    }
    final reactions = _reactions.values.toSet();
    final saved = _saved.values.toSet();
    final sources = <String, List<_Candidate>>{};
    for (final item in unique.values) {
      if (_hidden.containsKey(item.id)) continue;
      (sources[item.channelId!] ??= []).add(
        _weigh(item, asOf, reactions, saved),
      );
    }
    final rounds = <List<_Candidate>>[];
    for (final entries in sources.values) {
      entries.sort(_order);
      for (var i = 0; i < entries.length; i++) {
        if (rounds.length <= i) rounds.add([]);
        rounds[i].add(entries[i]);
      }
    }
    final result = <RankedPublication>[];
    for (final round in rounds) {
      round.sort(_order);
      if (result.isNotEmpty &&
          round.length > 1 &&
          round.first.item.channelId == result.last.item.channelId) {
        final next = round[1];
        round[1] = round.first;
        round[0] = next;
      }
      for (final candidate in round) {
        result.add((item: candidate.item, reason: candidate.reason));
      }
    }
    return result;
  }
}
