import 'package:flutter/foundation.dart' show listEquals;
import 'package:flutter/material.dart';

import '../../app/theme.dart';
import '../../media/video_thumbnail.dart';
import '../models.dart';

/// A fresh history response decodes the same poster into a new byte list.
/// Flutter's default MemoryImage key uses list identity. Reuse an existing
/// decode only for an exact match of the validated, immutable 128px JPEG.
/// The existing image cache still owns eviction and all storage limits.
final class VideoThumbnailImage extends MemoryImage {
  VideoThumbnailImage(VideoNoteThumbnail thumbnail) : super(thumbnail.jpeg);

  @override
  late final int hashCode = Object.hash(scale, Object.hashAll(bytes));

  @override
  bool operator ==(Object other) =>
      identical(this, other) ||
      (other is VideoThumbnailImage &&
          other.scale == scale &&
          listEquals(other.bytes, bytes));
}

/// A bounded still supplied with an ordinary video. Never requests the clip.
class VideoAttachmentPreview extends StatelessWidget {
  const VideoAttachmentPreview(this.file, {super.key, this.compact = false});

  final Attachment file;
  final bool compact;

  @override
  Widget build(BuildContext context) {
    final colors = GrchatColors.of(context);
    final thumbnail = file.thumbnail;
    return ColoredBox(
      color: colors.surfaceElevated,
      child: Stack(
        fit: StackFit.expand,
        children: [
          if (thumbnail != null)
            Image(
              image: VideoThumbnailImage(thumbnail),
              key: ValueKey(
                '${compact ? 'index' : 'chat'}.thumbnail.${file.fileId}',
              ),
              fit: BoxFit.cover,
              excludeFromSemantics: true,
              errorBuilder: (_, _, _) => const SizedBox.shrink(),
            ),
          Center(
            child: DecoratedBox(
              decoration: BoxDecoration(
                shape: BoxShape.circle,
                color: thumbnail == null
                    ? colors.surfaceHover
                    : Colors.black.withValues(alpha: .64),
              ),
              child: Icon(
                Icons.play_arrow_rounded,
                size: compact ? 22 : 46,
                color: thumbnail == null ? colors.accent : Colors.white,
              ),
            ),
          ),
          if (!compact)
            Align(
              alignment: Alignment.bottomLeft,
              child: Container(
                margin: const EdgeInsets.all(8),
                padding: const EdgeInsets.symmetric(horizontal: 8, vertical: 3),
                decoration: BoxDecoration(
                  color: Colors.black.withValues(alpha: .68),
                  borderRadius: BorderRadius.circular(8),
                ),
                child: Text(
                  file.filename,
                  maxLines: 1,
                  overflow: TextOverflow.ellipsis,
                  style: const TextStyle(fontSize: 12, color: Colors.white),
                ),
              ),
            ),
        ],
      ),
    );
  }
}
