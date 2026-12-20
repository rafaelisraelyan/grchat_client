part of 'post_repository.dart';

class ScheduledPost {
  const ScheduledPost({
    required this.id,
    required this.authorId,
    required this.text,
    required this.publishAt,
    required this.status,
    this.postId,
    this.silent = false,
    this.captionSide,
    this.attachmentCount = 0,
  });

  factory ScheduledPost.fromJson(Map<String, dynamic> json) => ScheduledPost(
    id: json['schedule_id'] as String,
    authorId: json['author_id'] as String,
    text: json['text'] as String,
    publishAt: DateTime.parse(json['publish_at'] as String),
    status: json['status'] as String,
    silent: json['silent'] == true,
    captionSide: CaptionSide.parse(json['caption_side']),
    attachmentCount: json['attachment_count'] as int? ?? 0,
    postId: json['post_id'] as String?,
  );

  final String id;
  final String authorId;
  final String text;
  final DateTime publishAt;
  final String status;
  final bool silent;
  final CaptionSide? captionSide;
  final int attachmentCount;
  final String? postId;
  bool get pending => status == 'pending';
}

extension PostPublicationTools on PostRepository {
  Future<bool> supportsPublicationTools() async {
    final reply = await _connection.serverFeatures();
    return reply['type'] == 'pong' && reply['channel_post_tools_v'] == 1;
  }

  Future<Message> getPost(String channelId, String postId) async {
    final reply = await _request('post_get', channelId, {'post_id': postId});
    return Message.fromJson(reply['post'] as Map<String, dynamic>);
  }

  Future<({List<Message> posts, bool hasMore})> searchPosts(
    String channelId,
    String query, {
    String? before,
  }) async {
    final reply = await _request('post_search', channelId, {
      'query': query,
      'before_id': ?before,
    });
    final posts = reply['posts'] as List<Object?>? ?? const [];
    return (
      posts: [
        for (final post in posts)
          Message.fromJson(post as Map<String, dynamic>),
      ],
      hasMore: reply['has_more'] == true,
    );
  }

  Future<List<ScheduledPost>> listScheduledPosts(String channelId) async {
    final reply = await _request('post_schedule_list', channelId, {});
    final items = reply['scheduled'] as List<Object?>? ?? const [];
    return [
      for (final item in items)
        ScheduledPost.fromJson(item as Map<String, dynamic>),
    ];
  }

  Future<void> schedulePost(
    String channelId,
    String text,
    DateTime publishAt, {
    String? scheduleId,
    bool edit = false,
    bool? silent,
    CaptionSide? captionSide,
  }) async {
    await _request(
      edit ? 'post_schedule_edit' : 'post_schedule_create',
      channelId,
      {
        'text': text,
        'silent': ?silent,
        'caption_side': ?captionSide?.name,
        'publish_at': publishAt.toUtc().toIso8601String(),
        'schedule_id': ?scheduleId,
      },
    );
  }

  Future<void> cancelScheduledPost(String channelId, String scheduleId) async {
    await _request('post_schedule_cancel', channelId, {
      'schedule_id': scheduleId,
    });
  }
}

final channelPostToolsSupportedProvider = FutureProvider<bool>((ref) {
  final status = ref.watch(connStatusProvider).value;
  if (ref.watch(sessionProvider) == null ||
      (status != null && status != ConnStatus.connected)) {
    return false;
  }
  return ref.watch(postRepositoryProvider).supportsPublicationTools();
});
