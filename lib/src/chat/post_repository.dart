import 'package:flutter/foundation.dart';
import 'package:flutter_riverpod/flutter_riverpod.dart';

import '../app/providers.dart';
import '../auth/auth_repository.dart';
import '../transport/grchat_connection.dart';
import 'models.dart';

part 'post_tools_repository.dart';

enum PostReaction {
  like('👍', 'Нравится'),
  love('❤️', 'Люблю'),
  fire('🔥', 'Огонь'),
  celebrate('🎉', 'Ура'),
  eyes('👀', 'Смотрю');

  const PostReaction(this.emoji, this.label);

  final String emoji;
  final String label;
}

@immutable
class PostStats {
  const PostStats({
    required this.id,
    required this.views,
    required this.comments,
    required this.reactions,
    this.myReaction,
  });

  factory PostStats.fromJson(Map<String, dynamic> json) {
    final counts = json['reactions'] as Map<String, dynamic>? ?? const {};
    return PostStats(
      id: json['post_id'] as String,
      views: json['views'] as int? ?? 0,
      comments: json['comments'] as int? ?? 0,
      reactions: Map.unmodifiable({
        for (final reaction in PostReaction.values)
          if (counts[reaction.name] case final int value when value > 0)
            reaction: value,
      }),
      myReaction: PostReaction.values.asNameMap()[json['my_reaction']],
    );
  }

  final String id;
  final int views;
  final int comments;
  final Map<PostReaction, int> reactions;
  final PostReaction? myReaction;

  @override
  bool operator ==(Object other) =>
      other is PostStats &&
      other.id == id &&
      other.views == views &&
      other.comments == comments &&
      other.myReaction == myReaction &&
      mapEquals(other.reactions, reactions);

  @override
  int get hashCode => Object.hash(
    id,
    views,
    comments,
    myReaction,
    Object.hashAllUnordered(
      reactions.entries.map((entry) => Object.hash(entry.key, entry.value)),
    ),
  );
}

@immutable
class PostStatsBatch {
  const PostStatsBatch({
    required this.pinnedPostId,
    required this.posts,
    this.pinIds,
  });

  factory PostStatsBatch.fromJson(Map<String, dynamic> json) => PostStatsBatch(
    pinnedPostId: json['pinned_post_id'] as String?,
    pinIds: json['post_pins_v'] == 1
        ? List<String>.unmodifiable(json['pinned_post_ids'] as List)
        : null,
    posts: _objects(
      json,
      'posts',
    ).map(PostStats.fromJson).toList(growable: false),
  );

  final String? pinnedPostId;
  final List<String>? pinIds;
  final List<PostStats> posts;
}

@immutable
class PostComment {
  const PostComment({
    required this.id,
    required this.authorId,
    required this.authorNick,
    required this.text,
    required this.createdAt,
    this.editedAt,
    this.replyTo,
  });

  factory PostComment.fromJson(Map<String, dynamic> json) => PostComment(
    id: json['comment_id'] as String,
    authorId: json['author_id'] as String,
    authorNick: json['author_nick'] as String,
    text: json['text'] as String,
    createdAt: json['created_at'] as String,
    editedAt: json['edited_at'] as String?,
    replyTo: json['reply_to'] as String?,
  );

  final String id;
  final String authorId;
  final String authorNick;
  final String text;
  final String createdAt;
  final String? editedAt;
  final String? replyTo;
}

@immutable
class PostCommentsPage {
  const PostCommentsPage({required this.comments, required this.hasMore});

  factory PostCommentsPage.fromJson(Map<String, dynamic> json) =>
      PostCommentsPage(
        comments: _objects(
          json,
          'comments',
        ).map(PostComment.fromJson).toList(growable: false),
        hasMore: json['has_more'] == true,
      );

  final List<PostComment> comments;
  final bool hasMore;
}

Iterable<Map<String, dynamic>> _objects(
  Map<String, dynamic> json,
  String key,
) => (json[key] as List<Object?>? ?? const []).cast<Map<String, dynamic>>();

class PostRepository {
  PostRepository(this._connection, this._session);

  final GrchatConnection _connection;
  final Session _session;

  Future<bool> supportsPosts() async {
    final reply = await _connection.serverFeatures();
    return reply['type'] == 'pong' && reply['channel_posts_v'] == 1;
  }

  Future<PostStatsBatch> state(String channelId, List<String> ids) async =>
      PostStatsBatch.fromJson(
        await _request('post_state', channelId, {'post_ids': ids}),
      );

  Future<PostStatsBatch> view(String channelId, List<String> ids) async =>
      PostStatsBatch.fromJson(
        await _request('post_view', channelId, {'post_ids': ids}),
      );

  Future<PostStatsBatch> react(
    String channelId,
    String id,
    PostReaction? reaction,
  ) async => PostStatsBatch.fromJson(
    await _request('post_react', channelId, {
      'post_id': id,
      'reaction': reaction?.name,
    }),
  );

  Future<PostStatsBatch> pin(String channelId, String? id) async =>
      PostStatsBatch.fromJson(
        await _request('post_pin', channelId, {'post_id': id}),
      );

  Future<PostStatsBatch> setPin(
    String channelId,
    String id, {
    required bool add,
  }) async => PostStatsBatch.fromJson(
    await _request('post_pin', channelId, {
      'post_id': id,
      'operation': add ? 'add' : 'remove',
    }),
  );

  Future<PostCommentsPage> comments(
    String channelId,
    String postId, {
    String? beforeId,
  }) async => PostCommentsPage.fromJson(
    await _request('post_comments', channelId, {
      'post_id': postId,
      'limit': 30,
      'before_id': ?beforeId,
    }),
  );

  Future<PostComment> sendComment(
    String channelId,
    String postId,
    String text, {
    String? replyTo,
  }) => _writeComment('post_comment_send', channelId, {
    'post_id': postId,
    'text': text,
    'reply_to': ?replyTo,
  });

  Future<PostComment> editComment(
    String channelId,
    String postId,
    String commentId,
    String text,
  ) => _writeComment('post_comment_edit', channelId, {
    'post_id': postId,
    'comment_id': commentId,
    'text': text,
  });

  Future<void> deleteComment(
    String channelId,
    String postId,
    String commentId,
  ) async {
    await _request('post_comment_delete', channelId, {
      'post_id': postId,
      'comment_id': commentId,
    });
  }

  Future<PostComment> _writeComment(
    String type,
    String channelId,
    Map<String, Object?> fields,
  ) async {
    final reply = await _request(type, channelId, fields);
    return PostComment.fromJson(reply['comment'] as Map<String, dynamic>);
  }

  Future<Map<String, dynamic>> _request(
    String type,
    String channelId,
    Map<String, Object?> fields,
  ) async {
    final reply = await _connection.request(
      type,
      fields: {
        'session_token': _session.token,
        'channel_id': channelId,
        ...fields,
      },
    );
    if (reply['type'] == 'error') {
      throw GrchatException(reply['code']?.toString() ?? 'UNKNOWN', reply);
    }
    return reply;
  }
}

final postRepositoryProvider = Provider<PostRepository>((ref) {
  final session = ref.watch(sessionProvider);
  if (session == null) throw StateError('no session');
  return PostRepository(ref.watch(connectionProvider), session);
});

final channelPostsSupportedProvider = FutureProvider<bool>((ref) {
  final status = ref.watch(connStatusProvider).value;
  if (ref.watch(sessionProvider) == null ||
      (status != null && status != ConnStatus.connected)) {
    return false;
  }
  return ref.watch(postRepositoryProvider).supportsPosts();
});
