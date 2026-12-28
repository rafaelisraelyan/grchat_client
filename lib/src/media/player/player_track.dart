part of 'global_player.dart';

enum PlayerRepeat { off, all, one }

MediaCacheFormat? _format(String mime) => switch (mime.toLowerCase()) {
  'audio/mpeg' || 'audio/mp3' => MediaCacheFormat.musicMp3,
  'audio/mp4' || 'audio/x-m4a' => MediaCacheFormat.voiceM4a,
  'audio/wav' || 'audio/x-wav' => MediaCacheFormat.musicWav,
  'audio/flac' || 'audio/x-flac' => MediaCacheFormat.musicFlac,
  'audio/ogg' => MediaCacheFormat.musicOgg,
  _ => null,
};

/// Voice notes must additionally be excluded by their message metadata.
bool isMusicAttachment(Attachment file) =>
    file.fileId.isNotEmpty && file.sizeBytes > 0 && _format(file.mime) != null;

String _title(String name) {
  final basename = name.replaceAll('\\', '/').split('/').last;
  final cleaned = basename.replaceAll(RegExp(r'[\x00-\x1f\x7f]'), '').trim();
  return cleaned.isEmpty ? 'Аудиозапись' : cleaned;
}

class PlayerTrack {
  PlayerTrack._({
    required this.id,
    required this.messageId,
    required this.scopeKey,
    required this.title,
    required this.sourceTitle,
    required this._file,
    this.dmId,
    this.channelId,
    this._communityId,
    this._saved = false,
    this._voice,
    this._local,
  });

  final String id;
  final String messageId;
  final String scopeKey;
  final String title;
  final String sourceTitle;
  final String? dmId;
  final String? channelId;

  final Attachment _file;
  final String? _communityId;
  final bool _saved;
  final MediaMessageMetadata? _voice;
  final File? _local;

  String get fileId => _file.fileId;
  bool get isVoice => _voice != null;
  bool get isLocal => _local != null;
  Duration get _duration => Duration(milliseconds: _voice?.durationMs ?? 0);

  static PlayerTrack? _fromMessage(
    Scope scope,
    Message message,
    Attachment file,
  ) {
    final actual = message.attachments
        .where((a) => a.fileId == file.fileId)
        .firstOrNull;
    if (actual == null || message.isCall) return null;
    if (message.media != null) {
      final voice = message.media;
      if (voice?.kind != MediaMessageKind.voice ||
          voice?.sha256 == null ||
          message.mediaAttachment == null) {
        return null;
      }
      return _remote(scope, message.id, actual, voice: voice);
    }
    if (!_ordinary(message.kind)) return null;
    return _remote(scope, message.id, actual);
  }

  static bool _ordinary(String? kind) =>
      kind == null || const {'text', 'post', 'file'}.contains(kind);

  static PlayerTrack? _fromIndex(Scope scope, AttachmentIndexEntry entry) {
    if (entry.mediaKind != null || !_ordinary(entry.messageKind)) return null;
    return _remote(scope, entry.messageId, entry.attachment);
  }

  static PlayerTrack? _remote(
    Scope scope,
    String id,
    Attachment file, {
    MediaMessageMetadata? voice,
  }) {
    if (id.isEmpty || !isMusicAttachment(file)) return null;
    final dm = scope is DmScope ? scope.thread : null;
    final channel = scope is ChannelScope ? scope.channel : null;
    if (dm == null && (channel == null || channel.type == 'voice')) return null;
    return PlayerTrack._(
      id: voice != null ? id : 'audio:$id:${file.fileId}',
      messageId: id,
      scopeKey: scope.key,
      sourceTitle: scope.title,
      title: voice != null ? 'Голосовое сообщение' : _title(file.filename),
      file: file,
      dmId: dm?.id,
      channelId: channel?.id,
      communityId: scope is ChannelScope ? scope.community?.id : null,
      saved: dm?.isSaved ?? false,
      voice: voice,
    );
  }

  // Never publish the path as an ID, a label, a URL or a log field. The
  // handle exists in this queue only and is never deleted on cancellation.
  static PlayerTrack? _fromLocal(File file) {
    final path = file.absolute.path;
    if (Platform.isWindows && path.replaceAll('\\', '/').startsWith('//')) {
      return null;
    }
    final name = _title(path);
    final mime = attachmentMime(name);
    if (_format(mime) == null) return null;
    final opaque = sha256.convert(
      utf8.encode(Platform.isWindows ? path.toLowerCase() : path),
    );
    return PlayerTrack._(
      id: 'local:$opaque',
      scopeKey: 'local',
      sourceTitle: 'На этом устройстве',
      messageId: '',
      title: name,
      file: Attachment(fileId: '', filename: name, mime: mime, sizeBytes: 0),
      local: file.absolute,
    );
  }

  bool _matches(Message row) {
    if (row.id != messageId ||
        row.channelId != channelId ||
        row.dmId != dmId ||
        row.isCall ||
        (isVoice
            ? row.mediaAttachment == null ||
                  row.media?.kind != MediaMessageKind.voice ||
                  row.media?.sha256 != _voice!.sha256
            : row.media != null || !_ordinary(row.kind))) {
      return false;
    }
    return row.attachments.any(
      (item) =>
          item.fileId == fileId &&
          item.mime == _file.mime &&
          item.sizeBytes == _file.sizeBytes &&
          item.filename == _file.filename,
    );
  }
}

/// Queue lists are immutable and shared across progress ticks.
class GlobalPlayerState {
  const GlobalPlayerState({
    this.queue = const [],
    this.index = -1,
    this.phase = MediaPlaybackPhase.idle,
    this.position = Duration.zero,
    this.duration = Duration.zero,
    this.inCall = false,
    this.shuffled = false,
    this.repeat = PlayerRepeat.off,
    this.volume = 1,
    this.rate = 1,
    this.canOpenSource = false,
    this.error,
  });

  final List<PlayerTrack> queue;
  final int index;
  final MediaPlaybackPhase phase;
  final Duration position;
  final Duration duration;
  final bool inCall;
  final bool shuffled;
  final PlayerRepeat repeat;
  final double volume;
  final double rate;
  final bool canOpenSource;
  final String? error;

  PlayerTrack? get current =>
      index < 0 || index >= queue.length ? null : queue[index];
  bool get canNext =>
      !inCall &&
      index >= 0 &&
      queue.length > 1 &&
      (index + 1 < queue.length || repeat == PlayerRepeat.all);
  bool get canPrevious =>
      !inCall &&
      index >= 0 &&
      queue.length > 1 &&
      (index > 0 || repeat == PlayerRepeat.all);
}

// In-memory identities only. During disconnection the visible state, and
// these references, contain no remote title, filename, waveform or raw bytes.
typedef _Handle = ({
  String id,
  String scopeKey,
  String messageId,
  String fileId,
  String? dmId,
  String? channelId,
  String? communityId,
  bool saved,
  bool voice,
});

_Handle _handle(PlayerTrack t) => (
  id: t.id,
  scopeKey: t.scopeKey,
  messageId: t.messageId,
  fileId: t.fileId,
  dmId: t.dmId,
  channelId: t.channelId,
  communityId: t._communityId,
  saved: t._saved,
  voice: t.isVoice,
);

class _SuspendedQueue {
  _SuspendedQueue(GlobalPlayerState before, List<PlayerTrack>? original)
    : selected = before.current!.id,
      position = before.position,
      duration = before.duration,
      repeat = before.repeat,
      order = before.queue.map((track) => track.id).toList(),
      normal = original?.map((track) => track.id).toList(),
      pending = {
        for (final track in before.queue)
          if (!track.isLocal) track.id: _handle(track),
      };

  final String selected;
  final Duration position;
  final Duration duration;
  final PlayerRepeat repeat;
  final List<String> order;
  final List<String>? normal;
  final Map<String, _Handle> pending;
}
