import '../auth/auth_repository.dart';
import '../media/video_thumbnail.dart';

class Attachment {
  Attachment({
    required this.fileId,
    required this.filename,
    required this.sizeBytes,
    required this.mime,
    this.thumbnail,
  });
  final String fileId;
  final String filename;
  final int sizeBytes;
  final String mime;
  final VideoNoteThumbnail? thumbnail;

  factory Attachment.fromJson(Map<String, dynamic> j) => Attachment(
    fileId: j['file_id'] as String,
    filename: (j['filename'] ?? 'file') as String,
    sizeBytes: (j['size_bytes'] as num?)?.toInt() ?? 0,
    mime: (j['mime'] ?? '') as String,
    thumbnail: _ordinaryVideoThumbnail(j),
  );
}

VideoNoteThumbnail? _ordinaryVideoThumbnail(Map<String, dynamic> j) {
  final mime = j['mime'];
  return mime is String && mime.startsWith('video/')
      ? VideoNoteThumbnail.fromWire(j['thumbnail_jpeg'])
      : null;
}

enum MediaMessageKind {
  voice('voice_message', 'audio/mp4', 'm4a', 300000, 12 * 1024 * 1024),
  video('video_note', 'video/mp4', 'mp4', 60000, 24 * 1024 * 1024);

  const MediaMessageKind(
    this.wireName,
    this.mime,
    this.extension,
    this.maxDurationMs,
    this.maxBytes,
  );
  final String wireName;
  final String mime;
  final String extension;
  final int maxDurationMs;
  final int maxBytes;
}

class MediaMessageMetadata {
  MediaMessageMetadata.voice({
    required this.durationMs,
    required List<int> waveform,
  }) : kind = MediaMessageKind.voice,
       waveform = List.unmodifiable(waveform),
       width = null,
       height = null,
       thumbnail = null,
       sha256 = null;

  const MediaMessageMetadata.video({
    required this.durationMs,
    required this.width,
    required this.height,
    this.thumbnail,
  }) : kind = MediaMessageKind.video,
       waveform = const [],
       sha256 = null;

  MediaMessageMetadata._received({
    required this.kind,
    required this.durationMs,
    required this.waveform,
    required this.width,
    required this.height,
    required this.thumbnail,
    required this.sha256,
  });

  final MediaMessageKind kind;
  final int durationMs;
  final List<int> waveform;
  final int? width;
  final int? height;
  final VideoNoteThumbnail? thumbnail;
  final String? sha256;

  bool get valid =>
      durationMs > 0 &&
      durationMs <= kind.maxDurationMs &&
      switch (kind) {
        MediaMessageKind.voice =>
          waveform.isNotEmpty &&
              waveform.length <= 96 &&
              waveform.every((value) => value >= 0 && value <= 255),
        MediaMessageKind.video =>
          width != null && width! > 0 && height != null && height! > 0,
      };

  Map<String, Object> toOfferJson(String digest) => {
    'v': 1,
    'kind': kind.wireName,
    'duration_ms': durationMs,
    if (kind == MediaMessageKind.voice) 'waveform': waveform,
    'width': ?width,
    'height': ?height,
    'thumbnail_jpeg': ?thumbnail?.toWire(),
    'sha256': digest,
  };

  /// Older or unknown versions continue to render as ordinary attachments.
  static MediaMessageMetadata? fromJson(Object? value) {
    if (value is! Map<String, dynamic> || value['v'] != 1) return null;
    final kind = switch (value['kind']) {
      'voice_message' => MediaMessageKind.voice,
      'video_note' => MediaMessageKind.video,
      _ => null,
    };
    final duration = value['duration_ms'];
    final digest = value['sha256'];
    if (kind == null ||
        duration is! int ||
        digest is! String ||
        !RegExp(r'^[a-f0-9]{64}$').hasMatch(digest)) {
      return null;
    }

    final samples = value['waveform'];
    final width = value['width'];
    final height = value['height'];
    if (kind == MediaMessageKind.voice &&
        (samples is! List ||
            samples.length > 96 ||
            samples.any((sample) => sample is! int))) {
      return null;
    }
    final media = MediaMessageMetadata._received(
      kind: kind,
      durationMs: duration,
      waveform: kind == MediaMessageKind.voice
          ? List<int>.unmodifiable((samples as List).cast<int>())
          : const [],
      width: width is int ? width : null,
      height: height is int ? height : null,
      thumbnail: kind == MediaMessageKind.video
          ? VideoNoteThumbnail.fromWire(value['thumbnail_jpeg'])
          : null,
      sha256: digest,
    );
    return media.valid ? media : null;
  }
}

class CallInfo {
  CallInfo({
    required this.status,
    this.durationSec = 0,
    this.video = false,
    this.endedBy,
  });
  final String status; // completed|declined|missed|cancelled|offline
  final int durationSec;
  final bool video;
  final String? endedBy;

  factory CallInfo.fromJson(Map<String, dynamic> j) => CallInfo(
    status: (j['status'] ?? 'missed') as String,
    durationSec: (j['duration_sec'] as num?)?.toInt() ?? 0,
    video: (j['video'] ?? false) as bool,
    endedBy: j['ended_by'] as String?,
  );
}

class MissedCall {
  MissedCall({
    required this.messageId,
    required this.dmId,
    required this.fromNick,
    required this.status,
    required this.video,
    required this.createdAt,
  });
  final String messageId;
  final String dmId;
  final String fromNick;
  final String status;
  final bool video;
  final String createdAt;

  factory MissedCall.fromJson(Map<String, dynamic> j) => MissedCall(
    messageId: j['message_id'] as String,
    dmId: j['dm_id'] as String,
    fromNick: (j['from_nick'] ?? '?') as String,
    status: (j['status'] ?? 'missed') as String,
    video: (j['video'] ?? false) as bool,
    createdAt: (j['created_at'] ?? '') as String,
  );
}

/// Present only when this viewer can read the original. Never reconstruct
/// attribution from the destination author or a locally cached conversation.
class ForwardOrigin {
  const ForwardOrigin._(
    this.id,
    this.author,
    this.type,
    this.dmId,
    this.channelId,
  );
  final String id, author, type;
  final String? dmId, channelId;

  static ForwardOrigin? parse(Object? value) {
    if (value is! Map) return null;
    final id = value['message_id'];
    final author = value['author_nick'];
    final type = value['source_type'];
    final dm = value['dm_id'];
    final channel = value['channel_id'];
    if (id is! String ||
        id.isEmpty ||
        author is! String ||
        author.trim().isEmpty ||
        type is! String) {
      return null;
    }
    if ((type == 'dm' || type == 'group') &&
        dm is String &&
        dm.isNotEmpty &&
        channel == null) {
      return ForwardOrigin._(id, author, type, dm, null);
    }
    if (type == 'room' &&
        channel is String &&
        channel.isNotEmpty &&
        dm == null) {
      return ForwardOrigin._(id, author, type, null, channel);
    }
    return null;
  }
}

class MessageActionState {
  const MessageActionState({
    this.replyTo,
    this.quoteAuthor,
    this.quoteText,
    this.selectedQuote = false,
    this.unavailable = false,
    this.forwarded = false,
    this.origin,
    this.version = 0,
    this.counts = const {},
    this.mine,
  });

  final String? replyTo, quoteAuthor, quoteText, mine;
  final bool unavailable, forwarded, selectedQuote;
  final ForwardOrigin? origin;
  final int version;
  final Map<String, int> counts;

  factory MessageActionState.fromJson(Map<String, dynamic> j) {
    final quote = j['quote'] as Map?;
    return MessageActionState(
      replyTo: j['reply_to_id'] as String?,
      quoteAuthor: quote?['author_nick'] as String?,
      quoteText: quote?['text'] as String?,
      selectedQuote: quote?['selected'] == true,
      unavailable: j['reply_unavailable'] == true,
      forwarded: j['forwarded'] == true,
      origin: j['forwarded'] == true
          ? ForwardOrigin.parse(j['forward_origin'])
          : null,
      version: j['reaction_version'] as int? ?? 0,
      mine: j['my_reaction'] as String?,
      counts: Map.unmodifiable(
        (j['counts'] as Map? ?? const {}).cast<String, int>(),
      ),
    );
  }

  MessageActionState hideOrigin() => MessageActionState(
    replyTo: replyTo,
    quoteAuthor: quoteAuthor,
    quoteText: quoteText,
    selectedQuote: selectedQuote,
    unavailable: unavailable,
    forwarded: forwarded,
    version: version,
    counts: counts,
    mine: mine,
  );

  MessageActionState originalChanged(String? body) => MessageActionState(
    replyTo: body == null ? null : replyTo,
    quoteAuthor: body == null ? null : quoteAuthor,
    quoteText: body == null ? null : String.fromCharCodes(body.runes.take(140)),
    unavailable: body == null,
    forwarded: forwarded,
    origin: origin,
    version: version,
    counts: counts,
    mine: mine,
  );

  MessageActionState reactionChanged(Map<String, dynamic> event) {
    final update = MessageActionState.fromJson(event);
    if (update.version < version) return this;
    return MessageActionState(
      replyTo: replyTo,
      quoteAuthor: quoteAuthor,
      quoteText: quoteText,
      selectedQuote: selectedQuote,
      unavailable: unavailable,
      forwarded: forwarded,
      origin: origin,
      version: update.version,
      counts: update.counts,
      mine: event.containsKey('my_reaction') ? update.mine : mine,
    );
  }
}

enum CaptionSide {
  above,
  below;

  static CaptionSide? parse(Object? value) => switch (value) {
    'above' => above,
    'below' => below,
    _ => null,
  };
}

class Message {
  Message({
    required this.id,
    this.channelId,
    this.dmId,
    required this.authorId,
    required this.authorNick,
    required this.text,
    required this.createdAt,
    this.editedAt,
    this.attachments = const [],
    this.captionSide,
    this.action = const MessageActionState(),
    this.kind = 'text',
    this.call,
    this.media,
  });
  final String id;
  final String? channelId;
  final String? dmId;
  final String authorId;
  final String authorNick;
  final String text;
  final String createdAt;
  final String? editedAt;
  final List<Attachment> attachments;
  final String kind;
  final CallInfo? call;
  final MediaMessageMetadata? media;

  final CaptionSide? captionSide;
  final MessageActionState action;

  Message withAction(MessageActionState value) => Message(
    id: id,
    channelId: channelId,
    dmId: dmId,
    authorId: authorId,
    authorNick: authorNick,
    text: text,
    createdAt: createdAt,
    editedAt: editedAt,
    attachments: attachments,
    kind: kind,
    call: call,
    media: media,
    captionSide: captionSide,
    action: value,
  );

  bool get isCall => kind == 'call' && call != null;

  /// Broadcast feed entry (standalone channel post), not a chat message.
  bool get isPost => kind == 'post';

  Attachment? get mediaAttachment {
    final metadata = media;
    if (metadata == null || !metadata.valid || attachments.length != 1) {
      return null;
    }
    final attachment = attachments.single;
    if (attachment.mime != metadata.kind.mime ||
        attachment.sizeBytes <= 0 ||
        attachment.sizeBytes > metadata.kind.maxBytes) {
      return null;
    }
    return attachment;
  }

  factory Message.fromJson(Map<String, dynamic> j) {
    final callJson = j['call'];
    return Message(
      id: j['message_id'] as String,
      channelId: j['channel_id'] as String?,
      dmId: j['dm_id'] as String?,
      authorId: (j['author_id'] ?? '') as String,
      authorNick: (j['author_nick'] ?? '?') as String,
      text: (j['text'] ?? '') as String,
      createdAt: (j['created_at'] ?? '') as String,
      editedAt: j['edited_at'] as String?,
      attachments: ((j['attachments'] as List?) ?? const [])
          .map((a) => Attachment.fromJson(a as Map<String, dynamic>))
          .toList(),
      captionSide: CaptionSide.parse(j['caption_side']),
      action: MessageActionState.fromJson(j),
      kind: (j['kind'] ?? 'text') as String,
      call: callJson is Map<String, dynamic>
          ? CallInfo.fromJson(callJson)
          : null,
      media: MediaMessageMetadata.fromJson(j['media']),
    );
  }
}

class Channel {
  Channel({
    required this.id,
    required this.name,
    required this.type,
    this.alias = '',
    this.isPrivate = false,
    this.description = '',
    this.communityId,
    this.role = '',
    this.subscribersCount = -1,
  });
  final String id;
  final String name;
  final String type; // text | voice | broadcast
  /// Public address part: `channel/<alias>`. Empty when the server is old.
  final String alias;
  final bool isPrivate;
  final String description;

  /// Null = standalone channel (owns its access, not bound to a community).
  final String? communityId;

  /// My standalone channel role. Empty means it is unknown.
  final String role;

  /// Known subscriber count (from my_channels), -1 if unknown.
  final int subscribersCount;

  /// Standalone channels are broadcast feeds (posts), not chatrooms.
  bool get isBroadcast => communityId == null;

  bool get canManageRoles =>
      isBroadcast && (role == 'owner' || role == 'admin');

  bool get canPublish => canManageRoles || (isBroadcast && role == 'editor');

  /// Pinning and moderation of other people's publications and comments.
  bool get canModerate =>
      canManageRoles || (isBroadcast && role == 'moderator');

  bool canEditPost({required bool isOwn}) =>
      canManageRoles || (isOwn && canPublish);

  bool canDeletePost({required bool isOwn}) =>
      canModerate || (isOwn && canPublish);

  bool get canManageSchedules => canPublish;

  bool canManageSchedule({required bool isOwn}) =>
      canManageRoles || (isOwn && canPublish);

  List<String> grantableRoles({required bool extended}) {
    if (!canManageRoles) return const [];
    if (role == 'owner') {
      return extended
          ? const ['member', 'editor', 'moderator', 'admin']
          : const ['member', 'admin'];
    }
    return extended
        ? const ['member', 'editor', 'moderator']
        : const ['member'];
  }

  factory Channel.fromJson(Map<String, dynamic> j) => Channel(
    id: j['channel_id'] as String,
    name: (j['name'] ?? '') as String,
    type: (j['channel_type'] ?? j['type'] ?? 'text') as String,
    alias: (j['alias'] ?? '') as String,
    isPrivate: (j['is_private'] ?? false) as bool,
    description: (j['description'] ?? '') as String,
    communityId: j['community_id'] as String?,
    role: (j['role'] ?? '') as String,
    subscribersCount: (j['subscribers_count'] as num?)?.toInt() ?? -1,
  );
}

class Community {
  Community({
    required this.id,
    required this.name,
    required this.role,
    required this.channels,
    this.alias = '',
    this.isPrivate = false,
    this.description = '',
    this.hasAvatar = false,
    this.canManageAccess,
    this.canModerateAccess,
  });
  final String id;
  final String name;
  final String role;
  final List<Channel> channels;

  /// Public address part: `server/<alias>`. Empty when the server is old.
  final String alias;
  final bool isPrivate;
  final String description;
  final bool hasAvatar;
  final bool? canManageAccess;
  final bool? canModerateAccess;

  bool get canManage => canManageAccess ?? (role == 'owner' || role == 'admin');
  bool get canModerate => canModerateAccess ?? (canManage || role == 'mod');

  factory Community.fromJson(Map<String, dynamic> j) {
    final id = j['community_id'] as String;
    return Community(
      id: id,
      name: (j['name'] ?? '') as String,
      role: (j['role'] ?? 'member') as String,
      channels: ((j['channels'] as List?) ?? const []).map((c) {
        final ch = Channel.fromJson(c as Map<String, dynamic>);
        // Channels arriving inside a community inherit its id, so the
        // client can tell bound from standalone ones.
        return ch.communityId == null
            ? Channel(
                id: ch.id,
                name: ch.name,
                type: ch.type,
                alias: ch.alias,
                isPrivate: ch.isPrivate,
                description: ch.description,
                communityId: id,
                role: ch.role,
                subscribersCount: ch.subscribersCount,
              )
            : ch;
      }).toList(),
      alias: (j['alias'] ?? '') as String,
      isPrivate: (j['is_private'] ?? false) as bool,
      description: (j['description'] ?? '') as String,
      hasAvatar: j['has_avatar'] == true,
      canManageAccess: j['can_manage'] as bool?,
      canModerateAccess: j['can_moderate'] as bool?,
    );
  }
}

class DmMember {
  DmMember({
    required this.userId,
    required this.nick,
    this.displayName,
    this.avatar,
    this.hasAvatar = false,
  });
  final bool hasAvatar;
  final String? displayName;
  final String? avatar;
  final String userId;
  final String nick;
}

/// Online/last-seen snapshot for one user (server `presence`).
/// [lastSeen] is null when the user was never seen offline (fresh or
/// currently online): the UI shows "в сети", never a fake timestamp.
class PeerPresence {
  PeerPresence({required this.userId, required this.online, this.lastSeen});
  final String userId;
  final bool online;
  final DateTime? lastSeen;

  static PeerPresence fromJson(Map<String, dynamic> j) {
    DateTime? seen;
    final raw = j['last_seen']?.toString();
    if (raw != null && raw.isNotEmpty) {
      seen = DateTime.tryParse(raw);
    }
    return PeerPresence(
      userId: (j['user_id'] ?? '').toString(),
      online: (j['online'] ?? false) as bool,
      lastSeen: seen,
    );
  }
}

class DmThread {
  DmThread({
    required this.id,
    required this.isGroup,
    required this.members,
    this.lastText,
    this.lastMessageId,
    this.lastAt,
    this.lastAuthorId,
    this.lastAuthorNick,
    this.lastKind,
    this.hasAttachments = false,
    this.pinned = false,
    this.muted,
  });
  final String id;
  final bool isGroup;
  final List<DmMember> members;
  final String? lastText;
  final String? lastMessageId;
  final DateTime? lastAt;
  final String? lastAuthorId;
  final String? lastAuthorNick;
  final String? lastKind;
  final bool hasAttachments;
  final bool pinned;
  // Null on older servers where only notification_list carries this state.
  final bool? muted;

  String? preview(String myId) {
    final text = lastText?.trim().replaceAll(RegExp(r'[\r\n]+'), ' ');
    final body = text != null && text.isNotEmpty
        ? text
        : switch (lastKind) {
            'voice_message' => 'Голосовое сообщение',
            'video_note' => 'Видеокружок',
            'call' => 'Звонок',
            _ => hasAttachments ? 'Вложение' : null,
          };
    if (body == null) return null;
    if (lastAuthorId == myId) return 'Вы: $body';
    if (isGroup && lastAuthorNick?.isNotEmpty == true) {
      return '$lastAuthorNick: $body';
    }
    return body;
  }

  static int compare(DmThread a, DmThread b) {
    if (a.pinned != b.pinned) return a.pinned ? -1 : 1;
    final left = a.lastAt, right = b.lastAt;
    if (left != null && right != null) {
      final byTime = right.compareTo(left);
      if (byTime != 0) return byTime;
    } else if (left != right) {
      return left == null ? 1 : -1;
    }
    return a.id.compareTo(b.id);
  }

  String title(String myId) {
    final others = members.where((m) => m.userId != myId).toList();
    if (others.isEmpty) return 'Заметки';
    if (!isGroup && others.length == 1) return others.first.nick;
    return others.map((m) => m.nick).join(', ');
  }
}

class Member {
  Member({required this.userId, required this.nick, required this.role});
  final String userId;
  final String nick;
  final String role;
}

/// One entry of the side-panel attachments index (newest first).
class AttachmentIndexEntry {
  AttachmentIndexEntry({
    required this.attachmentId,
    required this.fileId,
    required this.filename,
    required this.mime,
    required this.sizeBytes,
    required this.messageId,
    required this.createdAt,
    this.thumbnail,
    this.authorNick,
    this.messageKind,
    this.mediaKind,
  });
  final String attachmentId;
  final String fileId;
  final String filename;
  final String mime;
  final int sizeBytes;
  final String messageId;
  final String createdAt;
  final VideoNoteThumbnail? thumbnail;
  final String? authorNick;
  final String? messageKind;
  final String? mediaKind;

  Attachment get attachment => Attachment(
    fileId: fileId,
    filename: filename,
    sizeBytes: sizeBytes,
    mime: mime,
    thumbnail: thumbnail,
  );

  bool get isImage => mime.startsWith('image/');
  bool get isVideo => mime.startsWith('video/');

  factory AttachmentIndexEntry.fromJson(Map<String, dynamic> j) =>
      AttachmentIndexEntry(
        attachmentId: j['attachment_id'] as String,
        fileId: (j['file_id'] ?? '') as String,
        filename: (j['filename'] ?? 'file') as String,
        mime: (j['mime'] ?? '') as String,
        sizeBytes: (j['size_bytes'] as num?)?.toInt() ?? 0,
        messageId: (j['message_id'] ?? '') as String,
        createdAt: (j['created_at'] ?? '') as String,
        thumbnail: _ordinaryVideoThumbnail(j),
        authorNick: j['author_nick'] as String?,
        messageKind: j['message_kind'] as String?,
        mediaKind: j['media_kind'] as String?,
      );
}

class AttachmentsIndex {
  AttachmentsIndex({required this.items, required this.hasMore});
  final List<AttachmentIndexEntry> items;
  final bool hasMore;
}

/// Russian copy for upload failures. Never surfaces raw backend codes.
String friendlyUploadError(Object e) {
  if (e is GrchatException) {
    return switch (e.code) {
      'UPLOAD_LOST' =>
        'Загрузка прервалась до отправки. Выберите файлы заново.',
      'UPLOAD_EXPIRED' =>
        'Срок проверки истёк. Проверьте историю перед повторной отправкой.',
      'OPERATION_LIMIT' => 'Слишком много неподтверждённых операций. Проверьте предыдущие отправки.',
      'BATCH_PENDING' => 'Подтверждение не получено. Выберите те же файлы в том же порядке и повторите с прежней подписью.',
      'BAD_FILENAME' => 'Некорректное имя файла.',
      'FILE_TOO_BIG' => 'Файл слишком большой.',
      'BAD_MIME' => 'Этот тип файлов запрещён.',
      'QUOTA_EXCEEDED' => 'Квота исчерпана.',
      'TOO_MANY_UPLOADS' => 'Слишком много загрузок, подожди.',
      'NOT_MEMBER' => 'Нет доступа.',
      'BANNED' => 'Доступ запрещён.',
      'MUTED' => 'Нельзя писать в этот чат.',
      _ => 'Не удалось отправить сообщение. Проверьте соединение.',
    };
  }
  return 'Не удалось отправить сообщение. Проверьте соединение.';
}
