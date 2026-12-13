import 'package:flutter/material.dart';

import '../../app/theme.dart';
import '../models.dart';

/// A bounded still supplied with an ordinary video. Never requests the clip.
class VideoAttachmentPreview extends StatelessWidget {
  const VideoAttachmentPreview(this.file, {super.key, this.compact = false});

  final Attachment file;
  final bool compact;

  @override
  Widget build(BuildContext context) {
    final colors = GrchatColors.of(context);
    final jpeg = file.thumbnail?.jpeg;
    return ColoredBox(
      color: colors.surfaceElevated,
      child: Stack(
        fit: StackFit.expand,
        children: [
          if (jpeg != null)
            Image.memory(
              jpeg,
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
                color: jpeg == null
                    ? colors.surfaceHover
                    : Colors.black.withValues(alpha: .64),
              ),
              child: Icon(
                Icons.play_arrow_rounded,
                size: compact ? 22 : 46,
                color: jpeg == null ? colors.accent : Colors.white,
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
