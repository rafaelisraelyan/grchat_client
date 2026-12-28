import 'atlas_motion.dart';

import 'dart:async';
import 'dart:typed_data';

import 'package:flutter/material.dart';
import 'package:flutter_riverpod/flutter_riverpod.dart';

import '../app/providers.dart';
import '../app/theme.dart';
import '../auth/auth_repository.dart';
import '../chat/file_api.dart';
import '../chat/home_state.dart';
import '../chat/models.dart';
import '../chat/widgets/attachment_save.dart';
import '../chat/widgets/music_actions.dart';
import '../media/player/global_player.dart' show isMusicAttachment;
import '../chat/widgets/media_thumbnail.dart';
import '../chat/widgets/media_viewer.dart';
import '../chat/widgets/message_context.dart';
import '../transport/grchat_connection.dart';

/// The profile and broadcast panel own their scroll positions. Neither needs
/// to load, focus or scroll a message in order to view an indexed attachment.
class AttachmentIndexView extends ConsumerStatefulWidget {
  const AttachmentIndexView({
    required this.scope,
    required this.header,
    required super.key,
  });

  final Scope scope;
  final Widget header;

  @override
  ConsumerState<AttachmentIndexView> createState() => _AttachmentIndexState();
}

class _AttachmentIndexState extends ConsumerState<AttachmentIndexView> {
  late final StreamSubscription<Map<String, dynamic>> _events;
  List<AttachmentIndexEntry> _items = const [];
  bool _hasMore = false, _loading = false, _failed = false;
  int _revision = 0;

  @override
  void initState() {
    super.initState();
    _events = ref.read(connectionProvider).pushes.listen((event) {
      if (!mounted) return;
      if (mediaAccessChanged(event, widget.scope.key)) {
        _reset();
      } else if (event['type'] == 'message_deleted') {
        final id = event['message_id'];
        // A request sent before the delete may still include the deleted file.
        if (_loading) {
          _reset();
        } else if (_items.any((entry) => entry.messageId == id)) {
          setState(() {
            _items = _items.where((entry) => entry.messageId != id).toList();
          });
        }
      }
    });
    scheduleMicrotask(_load);
  }

  @override
  void dispose() {
    _events.cancel();
    super.dispose();
  }

  void _reset({bool reload = true}) {
    _revision++;
    setState(() {
      _items = const [];
      _hasMore = _loading = _failed = false;
    });
    if (reload) unawaited(_load());
  }

  Future<void> _load() async {
    if (!mounted || _loading) return;
    final scope = widget.scope;
    final revision = ++_revision;
    setState(() {
      _loading = true;
      _failed = false;
    });
    try {
      final result = await ref
          .read(fileApiProvider)
          .attachmentsIndex(
            dmId: scope is DmScope ? scope.thread.id : null,
            channelId: scope is ChannelScope ? scope.channel.id : null,
            limit: 60,
            beforeId: _items.lastOrNull?.attachmentId,
          );
      if (!mounted || _revision != revision) return;
      final seen = _items.map((e) => e.attachmentId).toSet();
      final page = result.items.where((e) => seen.add(e.attachmentId)).toList();
      setState(() {
        _items = [..._items, ...page];
        _hasMore = result.hasMore && page.isNotEmpty;
        _loading = false;
      });
    } catch (error) {
      if (!mounted || _revision != revision) return;
      setState(() {
        _loading = false;
        // Offline is already shown by the connection banner. Reconnect will
        // refresh the index. Legacy servers have no index to retry.
        _failed =
            error is! NotConnectedException &&
            !(error is GrchatException && error.code == 'UNKNOWN_COMMAND');
        if (error is GrchatException) _items = const [];
      });
    }
  }

  @override
  Widget build(BuildContext context) {
    ref.listen(connStatusProvider, (_, next) {
      if (next.hasValue) {
        _reset(reload: next.value == ConnStatus.connected);
      }
    });
    final images = <AttachmentIndexEntry>[];
    final videos = <AttachmentIndexEntry>[];
    final files = <AttachmentIndexEntry>[];
    for (final item in _items) {
      if (item.mediaKind == null && item.isImage) {
        images.add(item);
      } else if (item.mediaKind == null && item.isVideo) {
        videos.add(item);
      } else {
        files.add(item);
      }
    }
    void open(AttachmentIndexEntry item) => showMediaViewer(
      context,
      null,
      item.attachment,
      // Navigate in the order actually displayed by this panel. Database IDs
      // break timestamp ties arbitrarily between two different media types.
      index: [...images, ...videos],
      scopeKey: widget.scope.key,
    );
    final colors = GrchatColors.of(context);
    Widget title(String text) => SliverToBoxAdapter(
      child: Padding(
        padding: const EdgeInsets.only(top: 12, bottom: 6),
        child: Text(
          text,
          style: TextStyle(
            fontSize: 11,
            color: colors.textMuted,
            fontWeight: FontWeight.w600,
          ),
        ),
      ),
    );
    return Padding(
      padding: const EdgeInsets.symmetric(horizontal: 12),
      child: AtlasEnter(
        onMount: false,
        ms: 160,
        offset: const Offset(0, 5),
        trigger: widget.scope.key,
        child: CustomScrollView(
          slivers: [
            SliverToBoxAdapter(
              child: Padding(
                padding: const EdgeInsets.only(top: 16),
                child: widget.header,
              ),
            ),
            if (images.isNotEmpty) ...[
              title(widget.scope is DmScope ? 'Фото' : 'Медиа'),
              SliverGrid.builder(
                gridDelegate: const SliverGridDelegateWithFixedCrossAxisCount(
                  crossAxisCount: 3,
                  crossAxisSpacing: 4,
                  mainAxisSpacing: 4,
                ),
                itemCount: images.length,
                itemBuilder: (_, i) => _ImageTile(
                  key: ValueKey(images[i].attachmentId),
                  entry: images[i],
                  open: () => open(images[i]),
                ),
              ),
            ],
            if (videos.isNotEmpty) ...[
              title('Видео'),
              SliverList.builder(
                itemCount: videos.length,
                itemBuilder: (_, i) => AttachmentFileRow(
                  entry: videos[i],
                  onTap: () => open(videos[i]),
                ),
              ),
            ],
            if (files.isNotEmpty) ...[
              title('Файлы'),
              SliverList.builder(
                itemCount: files.length,
                itemBuilder: (_, i) {
                  final a = files[i];
                  final scope = widget.scope;
                  return AttachmentFileRow(
                    entry: a,
                    scope: scope,
                    onTap: a.mediaKind == null
                        ? null
                        : () => showMessageContext(
                            context,
                            ref,
                            messageId: a.messageId,
                            dmId: scope is DmScope ? scope.thread.id : null,
                            channelId: scope is ChannelScope
                                ? scope.channel.id
                                : null,
                          ),
                  );
                },
              ),
            ],
            if (_hasMore || _failed)
              SliverToBoxAdapter(
                child: Center(
                  child: TextButton(
                    onPressed: _loading ? null : _load,
                    child: Text(
                      _loading
                          ? 'Загрузка…'
                          : _failed
                          ? 'Повторить загрузку'
                          : 'Показать ещё',
                    ),
                  ),
                ),
              ),
            const SliverToBoxAdapter(child: SizedBox(height: 12)),
          ],
        ),
      ),
    );
  }
}

final _preview = FutureProvider.autoDispose.family<Uint8List, String>((
  ref,
  id,
) {
  final token = MediaTransferCancellation();
  ref.onDispose(token.cancel);
  return ref.watch(fileCacheProvider.notifier).fetch(id, cancellation: token);
});

class _ImageTile extends ConsumerWidget {
  const _ImageTile({super.key, required this.entry, required this.open});
  final AttachmentIndexEntry entry;
  final VoidCallback open;

  @override
  Widget build(BuildContext context, WidgetRef ref) {
    final colors = GrchatColors.of(context);
    final bytes = entry.sizeBytes > 0 && entry.sizeBytes <= 5 * 1024 * 1024
        ? ref.watch(_preview(entry.fileId)).asData?.value
        : null;
    final fallback = Icon(Icons.image_outlined, color: colors.textMuted);
    return Semantics(
      button: true,
      label: 'Открыть фото ${entry.filename}',
      child: Material(
        color: colors.surfaceElevated,
        borderRadius: BorderRadius.circular(8),
        clipBehavior: Clip.antiAlias,
        child: AtlasInteraction(
          child: Stack(
            fit: StackFit.expand,
            children: [
              bytes == null
                  ? fallback
                  : AtlasPart(
                      scale: 1.055,
                      ms: 200,
                      child: Image.memory(
                        bytes,
                        fit: BoxFit.cover,
                        cacheWidth: 192,
                        errorBuilder: (_, _, _) => fallback,
                      ),
                    ),
              Material(
                color: Colors.transparent,
                child: InkWell(
                  key: ValueKey('index.open.${entry.fileId}'),
                  onTap: open,
                  focusColor: colors.accent.withValues(alpha: .45),
                ),
              ),
            ],
          ),
        ),
      ),
    );
  }
}

class AttachmentFileRow extends StatelessWidget {
  const AttachmentFileRow({
    super.key,
    required this.entry,
    this.onTap,
    this.scope,
  });
  final Scope? scope;
  final AttachmentIndexEntry entry;
  final VoidCallback? onTap;

  @override
  Widget build(BuildContext context) {
    final a = entry;
    final colors = GrchatColors.of(context);
    final video = a.isVideo && a.mediaKind == null;
    final row = ConstrainedBox(
      constraints: const BoxConstraints(minHeight: 48),
      child: Row(
        children: [
          if (scope != null &&
              a.mediaKind == null &&
              isMusicAttachment(a.attachment))
            MusicActions.index(parent: scope!, row: a)
          else if (video)
            ClipRRect(
              borderRadius: BorderRadius.circular(8),
              child: SizedBox(
                width: 58,
                height: 40,
                child: VideoAttachmentPreview(a.attachment, compact: true),
              ),
            )
          else
            Icon(
              switch (a.mediaKind) {
                'video_note' => Icons.play_circle_outline,
                'voice_message' => Icons.graphic_eq_rounded,
                _ => Icons.insert_drive_file_outlined,
              },
              size: 20,
              color: colors.textMuted,
            ),
          const SizedBox(width: 8),
          Expanded(
            child: Column(
              crossAxisAlignment: CrossAxisAlignment.start,
              mainAxisSize: MainAxisSize.min,
              children: [
                Text(
                  a.filename,
                  maxLines: 1,
                  overflow: TextOverflow.ellipsis,
                  style: const TextStyle(fontSize: 13),
                ),
                Text(
                  formatAttachmentSize(a.sizeBytes),
                  maxLines: 1,
                  overflow: TextOverflow.ellipsis,
                  style: TextStyle(fontSize: 11, color: colors.textMuted),
                ),
              ],
            ),
          ),
          if (onTap == null) SaveAttachmentButton(attachment: a.attachment),
        ],
      ),
    );
    if (onTap == null) return row;
    return Semantics(
      button: true,
      label: video ? 'Открыть видео' : 'Открыть сообщение',
      child: InkWell(
        key: ValueKey('index.open.${a.fileId}'),
        onTap: onTap,
        borderRadius: BorderRadius.circular(8),
        child: row,
      ),
    );
  }
}

String formatAttachmentSize(int b) => b < 1024
    ? '$b Б'
    : b < 1048576
    ? '${(b / 1024).toStringAsFixed(1)} КБ'
    : '${(b / 1048576).toStringAsFixed(1)} МБ';
