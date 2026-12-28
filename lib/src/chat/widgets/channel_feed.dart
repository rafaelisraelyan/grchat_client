import 'dart:math' as math;
import 'dart:ui' as ui;

import 'package:flutter/material.dart';
import 'package:flutter/rendering.dart';
import 'package:flutter/services.dart';
import 'package:flutter_riverpod/flutter_riverpod.dart';

import '../../app/theme.dart';
import '../../widgets/action_hints.dart';
import '../../widgets/atlas_motion.dart';
import '../../widgets/avatar.dart';
import '../../widgets/esc_pop.dart';
import '../../widgets/toast.dart';
import '../home_state.dart';
import '../models.dart';
import '../post_repository.dart';
import '../post_state.dart';
import 'dialogs.dart';
import 'forward_composer.dart';
import 'media_viewer.dart' show isGalleryItem;
import 'message_list.dart';
import 'publication_tools.dart';
import 'saved_messages.dart';

/// A broadcast post: standalone content block, not a chat bubble.
/// The channel can grant editing and removal independently.
class PostCard extends ConsumerStatefulWidget {
  const PostCard({
    super.key,
    required this.message,
    required this.canModerate,
    this.engagement,
    this.inChannel = false,
    this.discussionSelected = false,
    this.highlighted = false,
    this.canEdit,
    this.canDelete,
    this.moderationChannel,
  });

  final Message message;
  final bool canModerate;
  final bool inChannel;
  final Widget? engagement;
  final bool discussionSelected;
  final bool highlighted;
  final bool? canEdit;
  final bool? canDelete;
  final String? moderationChannel;

  @override
  ConsumerState<PostCard> createState() => _PostCardState();
}

class _PostCardState extends ConsumerState<PostCard> {
  bool _hover = false;
  bool _focused = false;
  bool get _canEdit => widget.canEdit ?? widget.canModerate;
  bool get _canDelete => widget.canDelete ?? widget.canModerate;

  @override
  Widget build(BuildContext context) {
    final message = widget.message;
    final colors = GrchatColors.of(context);
    final channelId = widget.moderationChannel;
    final pinAvailable =
        widget.canModerate &&
        channelId != null &&
        ref.watch(channelPostsSupportedProvider).value == true;
    final pin = pinAvailable
        ? ref.watch(
            postEngagementProvider(channelId).select(
              (state) =>
                  (pinned: state.isPinned(message.id), busy: state.savingPin),
            ),
          )
        : null;
    final flags = ref.watch(messageFeaturesProvider).asData?.value;
    final actions = [
      if (canForwardMessage(message, flags)) ...[
        const PopupMenuItem(value: 'forward', child: Text('Переслать')),
        if (message.channelId != null &&
            ref.watch(homeStateProvider.select((h) => h.scope?.key)) ==
                'c:${message.channelId}')
          const PopupMenuItem(
            value: 'forward-many',
            child: Text('Выбрать несколько'),
          ),
        if (flags?.contains('saved_messages_v') == true)
          const PopupMenuItem(value: 'saved', child: Text('В избранное')),
      ],
      if (pin != null)
        PopupMenuItem(
          value: 'pin',
          enabled: !pin.busy,
          child: Text(
            pin.pinned ? 'Открепить публикацию' : 'Закрепить публикацию',
          ),
        ),
      if (_canEdit && !message.action.forwarded)
        const PopupMenuItem(value: 'edit', child: Text('Редактировать')),
      if (_canDelete)
        const PopupMenuItem(value: 'delete', child: Text('Удалить')),
      if (message.text.isNotEmpty)
        const PopupMenuItem(value: 'copy', child: Text('Копировать текст')),
    ];
    final hasActions = actions.isNotEmpty;
    final platform = Theme.of(context).platform;
    final showActions =
        _hover ||
        _focused ||
        MediaQuery.sizeOf(context).width < 700 ||
        platform == TargetPlatform.android ||
        platform == TargetPlatform.iOS;
    final time = postTime(message.createdAt);

    return Focus(
      skipTraversal: true,
      onFocusChange: (value) => setState(() => _focused = value),
      child: MouseRegion(
        onEnter: (_) => setState(() => _hover = true),
        onExit: (_) => setState(() => _hover = false),
        child: GestureDetector(
          behavior: HitTestBehavior.translucent,
          onLongPressStart: hasActions
              ? (details) => _openMenu(details.globalPosition, actions)
              : null,
          onSecondaryTapDown: hasActions
              ? (details) => _openMenu(details.globalPosition, actions)
              : null,
          child: Padding(
            padding: const EdgeInsets.only(bottom: 12),
            child: GrchatSurface(
              depth: GrchatDepth.card,
              color: widget.discussionSelected || widget.highlighted
                  ? colors.surfaceSelected
                  : colors.surface,
              radius: 16,
              child: Padding(
                padding: const EdgeInsets.fromLTRB(18, 16, 18, 12),
                child: Column(
                  crossAxisAlignment: CrossAxisAlignment.start,
                  mainAxisSize: MainAxisSize.min,
                  children: [
                    Row(
                      children: [
                        if (!widget.inChannel) ...[
                          AtlasInteraction(
                            child: AtlasPart(
                              ms: 180,
                              scale: 1.08,
                              child: Avatar(message.authorNick, radius: 17),
                            ),
                          ),
                          const SizedBox(width: 8),
                        ],
                        Expanded(
                          child: Column(
                            crossAxisAlignment: CrossAxisAlignment.start,
                            children: [
                              if (message.action.forwarded)
                                ForwardLabel(message),
                              if (!widget.inChannel)
                                Text(
                                  message.authorNick,
                                  maxLines: 1,
                                  overflow: TextOverflow.ellipsis,
                                  style: TextStyle(
                                    color: colors.textPrimary,
                                    fontWeight: FontWeight.w600,
                                  ),
                                ),
                              Wrap(
                                spacing: 6,
                                children: [
                                  if (time.isNotEmpty)
                                    Text(
                                      time,
                                      style: TextStyle(
                                        fontSize: 12,
                                        color: colors.textSecondary,
                                      ),
                                    ),
                                  if (message.editedAt != null)
                                    Text(
                                      'изменено',
                                      style: TextStyle(
                                        fontSize: 12,
                                        color: colors.textMuted,
                                      ),
                                    ),
                                ],
                              ),
                            ],
                          ),
                        ),
                        if (hasActions)
                          IgnorePointer(
                            ignoring: !showActions,
                            child: AnimatedOpacity(
                              opacity: showActions ? 1 : 0,
                              duration: const Duration(milliseconds: 120),
                              child: PopupMenuButton<String>(
                                popUpAnimationStyle: AtlasMotion.menu(context),
                                padding: EdgeInsets.zero,
                                constraints: const BoxConstraints(
                                  minWidth: 168,
                                ),
                                icon: const Icon(Icons.more_horiz, size: 20),
                                tooltip: 'Действия',
                                onSelected: _run,
                                itemBuilder: (_) => actions,
                              ).labelOnly,
                            ),
                          ),
                      ],
                    ),
                    if (message.text.isNotEmpty ||
                        message.attachments.isNotEmpty)
                      Padding(
                        padding: const EdgeInsets.only(top: 10, bottom: 12),
                        child: PostBody(message: message),
                      ),
                    ?widget.engagement,
                  ],
                ),
              ),
            ),
          ),
        ),
      ),
    );
  }

  Future<void> _openMenu(
    Offset globalPosition,
    List<PopupMenuEntry<String>> actions,
  ) async {
    final overlay =
        Overlay.of(context).context.findRenderObject()! as RenderBox;
    final position = overlay.globalToLocal(globalPosition);
    final action = await showMenu<String>(
      popUpAnimationStyle: AtlasMotion.menu(context),
      context: context,
      position: RelativeRect.fromSize(position & Size.zero, overlay.size),
      items: actions,
    );
    if (action != null && mounted) await _run(action);
  }

  Future<void> _run(String action) async {
    final m = widget.message;
    switch (action) {
      case 'forward':
        await showForwardCopy(context, m);
      case 'forward-many':
        await selectForwardMessages(context, ref, m);
      case 'saved':
        await saveMessage(context, ref, m);
      case 'pin':
        final channelId = widget.moderationChannel;
        if (channelId == null || !widget.canModerate) return;
        try {
          await ref
              .read(postEngagementProvider(channelId).notifier)
              .togglePin(m.id);
        } catch (_) {
          if (mounted) Toast.error(context, 'Не удалось изменить закрепление');
        }
      case 'copy':
        await Clipboard.setData(ClipboardData(text: m.text));
        if (mounted) Toast.success(context, 'Текст скопирован');
      case 'edit':
        if (!_canEdit) return;
        var text = m.text;
        var side = m.captionSide;
        final positionable =
            m.attachments.isNotEmpty &&
            ref
                    .read(messageFeaturesProvider)
                    .value
                    ?.contains('caption_side_v') ==
                true;
        final ok = await showEscDialog<bool>(
          context: context,
          autofocus: false,
          builder: (ctx) => AlertDialog(
            title: const Text('Редактировать публикацию'),
            scrollable: true,
            content: Column(
              mainAxisSize: MainAxisSize.min,
              children: [
                TextFormField(
                  initialValue: text,
                  onChanged: (value) => text = value,
                  maxLength: 2000,
                  maxLines: 6,
                  autofocus: true,
                  decoration: const InputDecoration(
                    hintText: 'Текст публикации',
                  ),
                ),
                if (positionable)
                  CaptionPositionField(side, (value) => side = value),
              ],
            ),
            actions: [
              TextButton(
                onPressed: () => Navigator.pop(ctx, false),
                child: const Text('Отмена'),
              ),
              FilledButton(
                onPressed: () => Navigator.pop(ctx, true),
                child: const Text('Сохранить'),
              ),
            ],
          ),
        );
        if (ok == true && mounted && _canEdit) {
          final changed = positionable && side != m.captionSide;
          if (changed &&
              ref
                      .read(messageFeaturesProvider)
                      .value
                      ?.contains('caption_side_v') !=
                  true) {
            Toast.error(context, 'Сервер больше не поддерживает выбор подписи');
            return;
          }
          try {
            await ref
                .read(homeStateProvider.notifier)
                .editMessage(m.id, text, captionSide: changed ? side : null);
          } catch (e) {
            if (mounted) Toast.error(context, '$e');
          }
        }
      case 'delete':
        if (!_canDelete) return;
        final hasFiles = m.attachments.isNotEmpty;
        final ok = await showEscDialog<bool>(
          context: context,
          builder: (ctx) => AlertDialog(
            title: const Text('Удалить публикацию?'),
            content: Text(
              hasFiles
                  ? 'Вложения этой публикации также будут удалены.'
                  : 'Публикация исчезнет из ленты.',
            ),
            actions: [
              TextButton(
                onPressed: () => Navigator.pop(ctx, false),
                child: const Text('Отмена'),
              ),
              FilledButton(
                onPressed: () => Navigator.pop(ctx, true),
                child: const Text('Удалить'),
              ),
            ],
          ),
        );
        if (ok == true && mounted && _canDelete) {
          try {
            await ref.read(homeStateProvider.notifier).deleteMessage(m.id);
          } catch (e) {
            if (mounted) Toast.error(context, '$e');
          }
        }
    }
  }
}

class PostBody extends StatelessWidget {
  const PostBody({super.key, required this.message});

  final Message message;

  @override
  Widget build(BuildContext context) {
    final text = ConstrainedBox(
      constraints: const BoxConstraints(maxWidth: 620),
      child: SelectableText(
        message.text,
        style: TextStyle(
          fontSize: 14,
          height: 1.5,
          color: GrchatColors.of(context).textSecondary,
        ),
      ),
    );
    final attachments = message.attachments;
    if (attachments.isEmpty) return text;
    Widget media(Attachment attachment) => ConstrainedBox(
      constraints: const BoxConstraints(maxWidth: 440),
      child: AttachmentView(attachment: attachment, message: message),
    );

    final above =
        message.captionSide == CaptionSide.above && message.text.isNotEmpty;
    final gallery = attachments.where(isGalleryItem).toList();
    if (message.media == null && gallery.length > 1) {
      return Column(
        crossAxisAlignment: CrossAxisAlignment.start,
        children: [
          if (above) ...[text, const SizedBox(height: 8)],
          ClipRRect(
            borderRadius: BorderRadius.circular(13),
            child: Column(
              children: [
                for (final row in albumRows(gallery.length)) ...[
                  if (row.start > 0) const SizedBox(height: 3),
                  AspectRatio(
                    aspectRatio: row.ratio,
                    child: _AlbumStrip(
                      message,
                      gallery.sublist(row.start, row.start + row.count),
                    ),
                  ),
                ],
              ],
            ),
          ),
          for (final a in attachments)
            if (!isGalleryItem(a)) media(a),
          if (!above && message.text.isNotEmpty) ...[
            const SizedBox(height: 8),
            text,
          ],
        ],
      );
    }
    if (message.captionSide == null &&
        attachments.length == 1 &&
        message.text.isNotEmpty &&
        (attachments.single.mime.startsWith('image/') ||
            message.media?.kind == MediaMessageKind.video)) {
      return _EditorialMedia(children: [media(attachments.single), text]);
    }
    return Column(
      crossAxisAlignment: CrossAxisAlignment.start,
      children: [
        if (above) ...[text, const SizedBox(height: 8)],
        for (final attachment in attachments) media(attachment),
        if (!above && message.text.isNotEmpty) ...[
          const SizedBox(height: 8),
          text,
        ],
      ],
    );
  }
}

class _EditorialMedia extends MultiChildRenderObjectWidget {
  const _EditorialMedia({required super.children});

  @override
  RenderObject createRenderObject(BuildContext context) =>
      _EditorialMediaLayout(Directionality.of(context));

  @override
  void updateRenderObject(
    BuildContext context,
    _EditorialMediaLayout renderObject,
  ) {
    renderObject.direction = Directionality.of(context);
  }
}

class _EditorialMediaData extends ContainerBoxParentData<RenderBox> {}

class _EditorialMediaLayout extends RenderBox
    with
        ContainerRenderObjectMixin<RenderBox, _EditorialMediaData>,
        RenderBoxContainerDefaultsMixin<RenderBox, _EditorialMediaData> {
  _EditorialMediaLayout(this._direction);

  TextDirection _direction;
  set direction(TextDirection value) {
    if (value == _direction) return;
    _direction = value;
    markNeedsLayout();
  }

  @override
  void setupParentData(RenderBox child) {
    if (child.parentData is! _EditorialMediaData) {
      child.parentData = _EditorialMediaData();
    }
  }

  @override
  void performLayout() {
    final media = firstChild!;
    final caption = lastChild!;
    final width = constraints.maxWidth;
    media.layout(
      BoxConstraints(maxWidth: math.min(width, 440)),
      parentUsesSize: true,
    );
    final remaining = width - media.size.width - 16;
    var columns = width >= 660 && media.size.height >= 90 && remaining >= 260;
    if (columns) {
      caption.layout(BoxConstraints(maxWidth: remaining), parentUsesSize: true);
      columns =
          caption.size.height >= media.size.height * .44 &&
          caption.size.height <= media.size.height * 1.24;
    }
    if (!columns) {
      caption.layout(BoxConstraints(maxWidth: width), parentUsesSize: true);
    }
    final rtl = _direction == TextDirection.rtl;
    (media.parentData! as _EditorialMediaData).offset = Offset(
      rtl ? width - media.size.width : 0,
      columns ? 0 : caption.size.height + 8,
    );
    (caption.parentData! as _EditorialMediaData).offset = columns
        ? Offset(
            rtl ? remaining - caption.size.width : media.size.width + 16,
            0,
          )
        : Offset(rtl ? width - caption.size.width : 0, 0);
    size = constraints.constrain(
      Size(
        width,
        columns
            ? math.max(media.size.height, caption.size.height)
            : media.size.height + 8 + caption.size.height,
      ),
    );
  }

  @override
  void paint(PaintingContext context, Offset offset) =>
      defaultPaint(context, offset);

  @override
  bool hitTestChildren(BoxHitTestResult result, {required Offset position}) =>
      defaultHitTestChildren(result, position: position);
}

String postTime(String createdAt) {
  final dt = DateTime.tryParse(createdAt)?.toLocal();
  if (dt == null) return '';
  final now = DateTime.now();
  final hm =
      '${dt.hour.toString().padLeft(2, '0')}:${dt.minute.toString().padLeft(2, '0')}';
  if (dt.year == now.year && dt.month == now.month && dt.day == now.day) {
    return hm;
  }
  final yesterday = now.subtract(const Duration(days: 1));
  if (dt.year == yesterday.year &&
      dt.month == yesterday.month &&
      dt.day == yesterday.day) {
    return 'Вчера · $hm';
  }
  return '${dt.day.toString().padLeft(2, '0')}.${dt.month.toString().padLeft(2, '0')} · $hm';
}

/// Preserve selection order in batches of five, including a final singleton.
Iterable<({int start, int count, double ratio})> albumRows(int total) sync* {
  for (int start = 0; start < total;) {
    final n = math.min(5, total - start);
    final counts = switch (n) {
      5 => [2, 1, 2],
      4 => [2, 2],
      3 => [1, 2],
      _ => [n],
    };
    for (final count in counts) {
      yield (
        start: start,
        count: count,
        ratio: count == 1
            ? 1.55
            : n == 5
            ? 3.15
            : n == 2
            ? 2.0
            : 2.55,
      );
      start += count;
    }
  }
}

int albumWeight(double? ratio, double? other) =>
    ratio == null || other == null ? 100 : (ratio.clamp(.9, 1.7) * 100).round();

// Read only encoded dimensions. Keep no decoded image or extra file cache.
final _ratio = FutureProvider.autoDispose.family<double?, String>((
  ref,
  id,
) async {
  final bytes = ref.watch(fileCacheProvider.select((files) => files[id]));
  if (bytes == null || bytes.isEmpty) return null;
  try {
    final buffer = await ui.ImmutableBuffer.fromUint8List(bytes);
    try {
      final descriptor = await ui.ImageDescriptor.encoded(buffer);
      try {
        return descriptor.width / descriptor.height;
      } finally {
        descriptor.dispose();
      }
    } finally {
      buffer.dispose();
    }
  } on Exception {
    return null;
  }
});

class _AlbumStrip extends ConsumerWidget {
  const _AlbumStrip(this.message, this.items);
  final Message message;
  final List<Attachment> items;
  @override
  Widget build(BuildContext context, WidgetRef ref) {
    double? ratio(Attachment a) => a.mime.startsWith('video/')
        ? null
        : ref.watch(_ratio(a.fileId)).asData?.value;
    final weights = items.length == 2 ? items.map(ratio).toList() : [null];
    return Row(
      crossAxisAlignment: CrossAxisAlignment.stretch,
      children: [
        for (int i = 0; i < items.length; i++) ...[
          if (i > 0) const SizedBox(width: 3),
          Expanded(
            flex: albumWeight(weights[i], weights[items.length - 1 - i]),
            child: AttachmentView(
              attachment: items[i],
              message: message,
              tile: true,
            ),
          ),
        ],
      ],
    );
  }
}
