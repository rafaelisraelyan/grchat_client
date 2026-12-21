import 'dart:async';

import 'package:flutter/services.dart';

import '../../widgets/atlas_motion.dart';
import 'history_motion.dart';
import 'message_motion.dart';
import 'reaction_motion.dart';

import 'package:flutter/gestures.dart'
    show kPrimaryMouseButton, kSecondaryMouseButton, PointerDeviceKind;

import 'dialogs.dart';
import 'forward_composer.dart';
import 'saved_messages.dart';

import 'package:flutter/material.dart';
import 'package:flutter/rendering.dart';
import 'package:flutter_riverpod/flutter_riverpod.dart';

import 'media_viewer.dart';
import 'media_thumbnail.dart';
import 'attachment_save.dart';
import 'music_actions.dart';
import '../../media/player/global_player.dart' show isMusicAttachment;
import 'message_context.dart';
import 'ordinary_pins.dart';
import 'post_reaction_picker.dart';
import 'post_engagement.dart' show recentPostReactionsProvider;
import '../post_repository.dart' show PostReaction;

import '../../widgets/action_hints.dart';
import '../../app/theme.dart';
import '../../widgets/avatar.dart';
import '../home_state.dart';
import '../history_rows.dart';
import '../../widgets/esc_pop.dart';
import '../../widgets/toast.dart';
import '../models.dart';
import 'call_card.dart';
import 'media_message_video.dart';
import 'media_message_voice.dart';

const _months = [
  '',
  'января',
  'февраля',
  'марта',
  'апреля',
  'мая',
  'июня',
  'июля',
  'августа',
  'сентября',
  'октября',
  'ноября',
  'декабря',
];

String _hhmm(String iso) {
  final dt = DateTime.tryParse(iso)?.toLocal();
  if (dt == null) return '';
  final h = dt.hour.toString().padLeft(2, '0');
  final m = dt.minute.toString().padLeft(2, '0');
  return '$h:$m';
}

String _dayLabel(DateTime day) {
  final now = DateTime.now();
  final today = DateTime(now.year, now.month, now.day);
  final d = DateTime(day.year, day.month, day.day);
  final diff = today.difference(d).inDays;
  if (diff == 0) return 'Сегодня';
  if (diff == 1) return 'Вчера';
  return '${day.day} ${_months[day.month]}';
}

typedef MessageViewportAnchor = ({String messageId, double leading});

bool visibleMessageEnd(double top, double height, double extent) =>
    extent > 0 &&
    height > 0 &&
    top + height <= extent + 0.5 &&
    top + height >= height.clamp(0, extent) * .65;

class _MessageMarker {
  const _MessageMarker(this.id);

  final String id;
}

Widget markMessageViewport(String id, Widget child, {Key? key}) => MetaData(
  key: key ?? ValueKey(('anchor', id)),
  metaData: _MessageMarker(id),
  child: child,
);

/// Samples the first message that is actually laid out in the viewport,
/// including a partially visible row. Date headings are not anchors.
MessageViewportAnchor? visibleMessageViewportAnchor(
  BuildContext context,
  ScrollPosition position,
) {
  MessageViewportAnchor? first;
  for (final (marker, offset) in _messageOffsets(context)) {
    final leading = offset - position.pixels;
    final box = marker.box;
    if (leading < position.viewportDimension &&
        leading + box.size.height > 1 &&
        (first == null || leading < first.leading)) {
      first = (messageId: marker.id, leading: leading);
    }
  }
  return first;
}

double? messageViewportOffset(
  BuildContext context,
  MessageViewportAnchor anchor,
) {
  for (final (marker, offset) in _messageOffsets(context)) {
    if (marker.id != anchor.messageId) continue;
    final leading = anchor.leading.clamp(
      -marker.box.size.height + 1,
      double.infinity,
    );
    return offset - leading;
  }
  return null;
}

Iterable<(({String id, RenderMetaData box}), double)> _messageOffsets(
  BuildContext context,
) sync* {
  final root = context.findRenderObject();
  if (root == null || !root.attached) return;
  final markers = <({String id, RenderMetaData box})>[];
  void visit(RenderObject child) {
    if (child is RenderMetaData && child.metaData is _MessageMarker) {
      final marker = child.metaData! as _MessageMarker;
      if (child.attached && child.hasSize) {
        markers.add((id: marker.id, box: child));
      }
      return;
    }
    child.visitChildren(visit);
  }

  root.visitChildren(visit);
  for (final marker in markers) {
    final viewport = RenderAbstractViewport.maybeOf(marker.box);
    if (viewport == null) continue;
    yield (marker, viewport.getOffsetToReveal(marker.box, 0).offset);
  }
}

/// Grouped message stream: one avatar+name per author run.
class MessageList extends StatefulWidget {
  const MessageList({
    super.key,
    required this.messages,
    required this.myId,
    this.controller,
    this.onOpenOriginal,
  });

  final ValueChanged<String>? onOpenOriginal;
  final List<Message> messages;
  final String myId;
  final ScrollController? controller;

  @override
  State<MessageList> createState() => MessageListState();
}

class MessageListState extends State<MessageList> {
  final _highlight = ValueNotifier<String?>(null);
  Timer? _timer;

  void highlight(String id) {
    _timer?.cancel();
    _highlight.value = id;
    _timer = Timer(
      const Duration(milliseconds: 1800),
      () => _highlight.value = null,
    );
  }

  @override
  void dispose() {
    _timer?.cancel();
    _highlight.dispose();
    super.dispose();
  }

  /// Reading is different from scroll restoration. Ignore clipped rows,
  /// except for a tall message whose end has actually been reached.
  Set<String> visibleForRead(ScrollPosition position) => {
    for (final (marker, offset) in _messageOffsets(context))
      if (visibleMessageEnd(
        offset - position.pixels,
        marker.box.size.height,
        position.viewportDimension,
      ))
        marker.id,
  };

  MessageViewportAnchor? visibleAnchor(ScrollPosition position) =>
      visibleMessageViewportAnchor(context, position);

  double? scrollOffsetFor(MessageViewportAnchor anchor) =>
      messageViewportOffset(context, anchor);

  final _rows = HistoryRows();
  static const _center = ValueKey('history.current');

  @override
  Widget build(BuildContext context) {
    _rows.update(widget.messages);
    return CustomScrollView(
      controller: widget.controller,
      center: _center,
      semanticChildCount: _rows.older.length + _rows.current.length,
      slivers: [_side(_rows.older), _side(_rows.current)],
    );
  }

  Widget _side(HistorySide side) => SliverPadding(
    key: side.reverse ? null : _center,
    padding: EdgeInsets.fromLTRB(
      16,
      side.reverse == (_rows.older.length > 0) ? 8 : 0,
      16,
      side.reverse ? 0 : 8,
    ),
    sliver: SliverList(
      delegate: SliverChildBuilderDelegate(
        (context, index) {
          final row = side[index];
          final first = row.messages.first;
          return Column(
            key: ValueKey(('history', row.anchorId)),
            crossAxisAlignment: CrossAxisAlignment.stretch,
            mainAxisSize: MainAxisSize.min,
            children: [
              if (_rows.startsDay(side, index))
                _DaySeparator(
                  key: ValueKey(row.day),
                  label: _dayLabel(row.day!),
                ),
              if (first.isCall)
                markMessageViewport(
                  first.id,
                  CallCard(message: first, myId: widget.myId),
                )
              else
                _VisibleRun(messages: row.messages, myId: widget.myId),
            ],
          );
        },
        childCount: side.length,
        findChildIndexCallback: (key) => key is ValueKey<(String, String)>
            ? side.indexOf(key.value.$2)
            : null,
        semanticIndexCallback: (_, index) =>
            side.reverse ? side.length - index - 1 : _rows.older.length + index,
      ),
    ),
  );
}

class _DaySeparator extends StatelessWidget {
  const _DaySeparator({super.key, required this.label});

  final String label;

  @override
  Widget build(BuildContext context) {
    final c = GrchatColors.of(context);
    return Padding(
      padding: const EdgeInsets.symmetric(vertical: 12),
      child: Align(
        alignment: Alignment.center,
        child: Container(
          padding: const EdgeInsets.symmetric(horizontal: 16, vertical: 5),
          decoration: BoxDecoration(
            color: c.surface,
            borderRadius: BorderRadius.circular(20),
          ),
          child: Text(
            label,
            style: TextStyle(
              fontSize: 12,
              fontWeight: FontWeight.w600,
              color: c.textMuted,
            ),
          ),
        ),
      ),
    );
  }
}

/// Keep the timestamps of adjacent cards while their intervening row is
/// being erased. The seam belongs to this sliver element only. No message,
/// history row, offset or grouping metadata is written back to the model.
class _VisibleRun extends StatefulWidget {
  const _VisibleRun({required this.messages, required this.myId});
  final List<Message> messages;
  final String myId;
  @override
  State<_VisibleRun> createState() => _VisibleRunState();
}

class _VisibleRunState extends State<_VisibleRun> {
  final _seams = <String>{};
  Object? _scope;
  @override
  Widget build(BuildContext context) {
    final motion = context.findAncestorStateOfType<HistoryMotionState>();
    final messages = widget.messages;
    if (_scope != motion?.widget.scope) {
      _seams.clear();
      _scope = motion?.widget.scope;
    }
    _seams.removeWhere((id) => !messages.any((m) => m.id == id));
    final cards = <Widget>[];
    int start = 0;
    for (int i = 1; i <= messages.length; i++) {
      if (i < messages.length) {
        final id = messages[i].id;
        if (motion?.separated(messages[i - 1].id, id) == true) _seams.add(id);
        if (!_seams.contains(id)) continue;
      }
      cards.add(
        MessageGroup(
          key: ValueKey(('message.group', messages[start].id)),
          messages: start == 0 && i == messages.length
              ? messages
              : messages.sublist(start, i),
          myId: widget.myId,
        ),
      );
      start = i;
    }
    return Column(
      crossAxisAlignment: CrossAxisAlignment.stretch,
      mainAxisSize: MainAxisSize.min,
      children: cards,
    );
  }
}

class MessageGroup extends ConsumerWidget {
  const MessageGroup({super.key, required this.messages, required this.myId});

  final List<Message> messages;
  final String myId;

  @override
  Widget build(BuildContext context, WidgetRef ref) {
    final list = context.findAncestorStateOfType<MessageListState>();
    final first = messages.first;
    final mine = first.authorId == myId;
    final direct =
        first.dmId != null &&
        ref.watch(
          homeStateProvider.select(
            (state) => switch (state.scope) {
              DmScope(:final thread) =>
                thread.id == first.dmId && !thread.isGroup,
              _ => false,
            },
          ),
        );
    final c = GrchatColors.of(context);
    return LayoutBuilder(
      builder: (context, box) {
        final compact = box.maxWidth < 460;
        final plain =
            messages.length == 1 &&
            first.attachments.isEmpty &&
            first.text.length < 160 &&
            first.action.replyTo == null &&
            !first.action.forwarded;
        final limit = compact
            ? box.maxWidth
            : (box.maxWidth * .84).clamp(
                0.0,
                plain
                    ? ((mine ? 240 : 168) + first.text.length * 8.5).clamp(
                        mine ? 340.0 : 276.0,
                        670.0,
                      )
                    : first.attachments.length == 1 &&
                          first.attachments.first.mime.startsWith('video/')
                    ? 360.0
                    : first.attachments.length == 1 &&
                          first.attachments.first.mime.startsWith('image/')
                    ? 452.0
                    : 548.0,
              );
        return Padding(
          padding: EdgeInsets.symmetric(
            vertical: 6,
            horizontal: compact ? 2 : 12,
          ),
          child: Align(
            alignment: mine ? Alignment.centerRight : Alignment.centerLeft,
            child: HistoryMotionRow(
              id: first.id,
              mine: mine,
              child: Row(
                mainAxisSize: MainAxisSize.min,
                crossAxisAlignment: CrossAxisAlignment.end,
                mainAxisAlignment: mine
                    ? MainAxisAlignment.end
                    : MainAxisAlignment.start,
                children: [
                  if (!mine && !compact)
                    HistoryMotionAvatar(
                      child: Padding(
                        padding: const EdgeInsets.only(right: 10),
                        child: Avatar(first.authorNick, radius: 20),
                      ),
                    ),
                  Flexible(
                    child: ArrivalBubble(
                      id: messages.length == 1 ? first.id : null,
                      mine: mine,
                      child: Container(
                        constraints: BoxConstraints(maxWidth: limit),
                        padding: EdgeInsets.fromLTRB(compact ? 8 : 14, 9, 8, 6),
                        decoration: BoxDecoration(
                          color: mine ? c.accentMuted : c.surface,
                          borderRadius: BorderRadius.only(
                            topLeft: const Radius.circular(18),
                            topRight: const Radius.circular(18),
                            bottomLeft: Radius.circular(mine ? 18 : 4),
                            bottomRight: Radius.circular(mine ? 4 : 18),
                          ),
                        ),
                        child: Column(
                          mainAxisSize: MainAxisSize.min,
                          crossAxisAlignment: CrossAxisAlignment.start,
                          children: [
                            Row(
                              children: [
                                if (mine || direct)
                                  const Spacer()
                                else
                                  Expanded(
                                    child: Text(
                                      first.authorNick,
                                      maxLines: 1,
                                      overflow: TextOverflow.ellipsis,
                                      style: TextStyle(
                                        color: c.accent,
                                        fontWeight: FontWeight.w700,
                                        fontSize: 14,
                                      ),
                                    ),
                                  ),
                                Text(
                                  _hhmm(first.createdAt),
                                  style: TextStyle(
                                    fontSize: 12,
                                    color: c.textMuted,
                                  ),
                                ),
                                const SizedBox(width: 6),
                              ],
                            ),
                            for (final m in messages)
                              markMessageViewport(
                                m.id,
                                ArrivalBubble(
                                  id: messages.length == 1 ? null : m.id,
                                  mine: mine,
                                  child: _row(list, m, mine),
                                ),
                              ),
                          ],
                        ),
                      ),
                    ),
                  ),
                ],
              ),
            ),
          ),
        );
      },
    );
  }

  Widget _row(MessageListState? list, Message m, bool mine) {
    final row = _MessageRow(
      key: ValueKey(m.id),
      message: m,
      mine: mine,
      onOpenOriginal: list?.widget.onOpenOriginal,
    );
    if (list == null) return row;
    return ValueListenableBuilder<String?>(
      valueListenable: list._highlight,
      child: row,
      builder: (context, id, child) => AnimatedContainer(
        duration: MediaQuery.disableAnimationsOf(context)
            ? Duration.zero
            : const Duration(milliseconds: 250),
        decoration: BoxDecoration(
          color: GrchatColors.of(context).accent
              .withValues(alpha: id == m.id ? .15 : 0),
          borderRadius: BorderRadius.circular(10),
        ),
        child: child,
      ),
    );
  }
}

class _MessageRow extends ConsumerStatefulWidget {
  const _MessageRow({
    super.key,
    required this.message,
    required this.mine,
    this.onOpenOriginal,
  });

  final ValueChanged<String>? onOpenOriginal;

  final Message message;
  final bool mine;

  @override
  ConsumerState<_MessageRow> createState() => _MessageRowState();
}

class _MessageRowState extends ConsumerState<_MessageRow> {
  bool _reacting = false;
  Future<void> _react(PostReaction choice) async {
    if (_reacting) return;
    final m = widget.message;
    final remove = m.action.mine == choice.name;
    final effect = ReactionStage.prepare(context, m.id, choice, remove: remove);
    setState(() => _reacting = true);
    try {
      await ref
          .read(homeStateProvider.notifier)
          .reactTo(m, m.action.mine == choice.name ? null : choice.name);
      if (mounted) {
        final after = ref
            .read(homeStateProvider)
            .messages
            .where((item) => item.id == m.id)
            .firstOrNull;
        if (after != null &&
            after.action.mine == (remove ? null : choice.name)) {
          effect?.call();
        }
        ref.read(recentPostReactionsProvider.notifier).record(choice);
      }
    } catch (_) {
      if (mounted) Toast.error(context, 'Не удалось изменить реакцию.');
    } finally {
      if (mounted) setState(() => _reacting = false);
    }
  }

  bool _enabled(String feature) =>
      !widget.message.isCall &&
      !widget.message.isPost &&
      ref.read(messageFeaturesProvider).value?.contains(feature) == true;

  bool _hover = false;
  Offset? _lastPoint;
  final _clickClock = Stopwatch();
  String _selected = '';

  void _reply([String? quote]) {
    if (!_enabled('message_reply_v')) return;
    ref.read(editingMessageProvider.notifier).clear();
    ref
        .read(replyingMessageProvider.notifier)
        .begin(widget.message, quote: quote);
  }

  bool _focused = false;

  @override
  Widget build(BuildContext context) {
    final m = widget.message;
    final features =
        ref.watch(messageFeaturesProvider).value ?? const <String>{};
    final reactions =
        features.contains('message_reaction_v') && !m.isPost && !m.isCall;
    final forward = canForwardMessage(m, features);
    final colors = GrchatColors.of(context);
    final showActions = _hover || _focused;
    return Focus(
      skipTraversal: true,
      onFocusChange: (focused) => setState(() => _focused = focused),
      child: MouseRegion(
        onEnter: (_) => setState(() => _hover = true),
        onExit: (_) => setState(() => _hover = false),
        child: GestureDetector(
          behavior: HitTestBehavior.opaque,
          onLongPressStart: m.attachments.isNotEmpty
              ? (details) => _rowMenu(context, details.globalPosition)
              : null,
          child: Listener(
            behavior: HitTestBehavior.opaque,
            onPointerDown: (e) {
              // Keep the touch double-tap shortcut. Mouse double click
              // belongs to SelectableText so that words can be copied.
              if (widget.mine &&
                  !m.action.forwarded &&
                  m.mediaAttachment == null &&
                  e.kind == PointerDeviceKind.touch &&
                  e.localPosition.dx < context.size!.width - 150) {
                if (_lastPoint != null &&
                    _clickClock.elapsedMilliseconds < 380 &&
                    (e.position - _lastPoint!).distance < 12) {
                  _lastPoint = null;
                  beginInlineEdit(context, m);
                } else {
                  _lastPoint = e.position;
                  _clickClock
                    ..reset()
                    ..start();
                }
              }
              if (e.buttons == kSecondaryMouseButton) {
                _rowMenu(context, e.position);
              }
            },
            child: LayoutBuilder(
              builder: (context, box) {
                final overlay = m.attachments.isNotEmpty || box.maxWidth < 240;
                final content = historyMotionPart(
                  m.id,
                  actions: showActions || _selected.isNotEmpty,
                  child: SizedBox(
                    width: double.infinity,
                    child: ConstrainedBox(
                      constraints: BoxConstraints(minHeight: 38, maxWidth: 760),
                      child: Column(
                        crossAxisAlignment: CrossAxisAlignment.start,
                        mainAxisAlignment: MainAxisAlignment.center,
                        mainAxisSize: MainAxisSize.min,
                        children: [
                          if (m.action.forwarded) ForwardLabel(m),
                          if (m.action.replyTo != null || m.action.unavailable)
                            ConstrainedBox(
                              constraints: const BoxConstraints(maxWidth: 560),
                              child: ReplyPreview(
                                m,
                                onOpenOriginal: widget.onOpenOriginal,
                              ),
                            ),
                          if (m.text.isNotEmpty)
                            Padding(
                              padding: const EdgeInsets.symmetric(vertical: 1),
                              child: _TextLine(
                                message: m,
                                onSelection: (text) => _selected = text,
                                allowQuote: _enabled('message_quote_v'),
                                onReply: _enabled('message_reply_v')
                                    ? _reply
                                    : null,
                              ),
                            ),
                          for (final attachment in m.attachments)
                            AttachmentView(attachment: attachment, message: m),
                          if (reactions && m.action.counts.isNotEmpty)
                            Wrap(
                              spacing: 4,
                              runSpacing: 3,
                              children: [
                                for (final choice in PostReaction.values)
                                  if ((m.action.counts[choice.name] ?? 0) > 0)
                                    FilterChip(
                                      label: ReactionLabel(
                                        id: m.id,
                                        choice: choice,
                                        count: m.action.counts[choice.name]!,
                                      ),
                                      tooltip: choice.label,
                                      labelStyle: TextStyle(
                                        color: colors.textPrimary,
                                      ),
                                      backgroundColor: colors.surfaceElevated,
                                      selectedColor: colors.surfaceSelected,
                                      selected: m.action.mine == choice.name,
                                      showCheckmark: false,
                                      shape: const StadiumBorder(),
                                      visualDensity: VisualDensity.compact,
                                      materialTapTargetSize:
                                          MaterialTapTargetSize.shrinkWrap,
                                      onSelected: _reacting
                                          ? null
                                          : (_) => _react(choice),
                                    ),
                              ],
                            ),
                        ],
                      ),
                    ),
                  ),
                );
                if (!(widget.mine ||
                    m.text.isNotEmpty ||
                    forward ||
                    reactions ||
                    _enabled("message_reply_v"))) {
                  return content;
                }
                final bar = Padding(
                  padding: const EdgeInsets.only(left: 4, right: 4),
                  child: IgnorePointer(
                    ignoring: !showActions,
                    child: AnimatedOpacity(
                      duration: MediaQuery.disableAnimationsOf(context)
                          ? Duration.zero
                          : const Duration(milliseconds: 120),
                      opacity: showActions ? 1 : 0,
                      child: AtlasEnter(
                        trigger: showActions,
                        enabled: showActions,
                        onMount: false,
                        ms: 170,
                        offset: const Offset(0, 3),
                        scale: .93,
                        alpha: 1,
                        alignment: widget.mine
                            ? Alignment.centerRight
                            : Alignment.centerLeft,
                        child: GrchatSurface(
                          key: const ValueKey('actions.bar'),
                          color: GrchatColors.of(context).surfaceElevated,
                          depth: GrchatDepth.overlay,
                          radius: 12,
                          child: Wrap(
                            children: [
                              if (reactions)
                                PostReactionPicker(
                                  enabled: !_reacting,
                                  selected: PostReaction.values
                                      .asNameMap()[m.action.mine],
                                  recent: () =>
                                      ref.read(recentPostReactionsProvider),
                                  onSelected: _react,
                                ),
                              if (widget.mine &&
                                  !m.action.forwarded &&
                                  m.mediaAttachment == null)
                                _action(
                                  Icons.edit_outlined,
                                  'Изменить',
                                  () => beginInlineEdit(context, m),
                                  key: 'actions.edit',
                                ),
                              if (_enabled('message_reply_v'))
                                _action(
                                  Icons.reply_rounded,
                                  'Ответить',
                                  _reply,
                                  key: 'actions.reply',
                                ),
                              if (widget.mine)
                                _action(
                                  Icons.delete_outline,
                                  'Удалить',
                                  () => _deleteConfirm(context),
                                  key: 'actions.delete',
                                ),
                              _action(
                                Icons.more_horiz,
                                'Действия с сообщением',
                                null,
                                key: 'actions.more',
                              ),
                            ],
                          ),
                        ),
                      ),
                    ),
                  ),
                );
                return overlay
                    ? Stack(
                        alignment: AlignmentDirectional.topEnd,
                        children: [content, bar],
                      )
                    : Row(
                        crossAxisAlignment: CrossAxisAlignment.start,
                        children: [
                          Expanded(child: content),
                          bar,
                        ],
                      );
              },
            ),
          ),
        ),
      ),
    );
  }

  Widget _action(
    IconData icon,
    String hint,
    VoidCallback? press, {
    required String key,
  }) => Builder(
    builder: (anchor) => AtlasInteraction(
      child: IconButton(
        key: ValueKey(key),
        tooltip: hint,
        style: IconButton.styleFrom(
          visualDensity: VisualDensity.standard,
          padding: EdgeInsets.zero,
          minimumSize: const Size.square(36),
          tapTargetSize: MaterialTapTargetSize.shrinkWrap,
        ),
        icon: AtlasPart(
          ms: 160,
          scale: 1.09,
          offset: const Offset(0, -1),
          press: .89,
          curve: AtlasMotion.touch,
          child: Icon(icon, size: 19),
        ),
        onPressed:
            press ??
            () {
              final box = anchor.findRenderObject()! as RenderBox;
              _rowMenu(context, box.localToGlobal(Offset(0, box.size.height)));
            },
      ).labelOnly,
    ),
  );
  Future<void> _rowMenu(BuildContext context, Offset at) async {
    final m = widget.message;
    final scopeKey = _enabled('message_pins_v')
        ? ref.read(homeStateProvider).scope?.key
        : null;
    final pins = scopeKey == null
        ? null
        : ref.read(ordinaryPinsProvider(scopeKey)).asData?.value;
    final pinned = pins?.items.any((item) => item.id == m.id) ?? false;
    final selected = _selected;
    final colors = GrchatColors.of(context);
    final box = Overlay.of(context).context.findRenderObject()! as RenderBox;
    PopupMenuItem<String> item(String id, String label, IconData icon) =>
        PopupMenuItem(
          value: id,
          height: 42,
          child: Row(
            children: [
              Icon(
                icon,
                size: 18,
                color: id == 'delete' ? colors.danger : colors.textSecondary,
              ),
              const SizedBox(width: 12),
              Flexible(child: Text(label)),
            ],
          ),
        );
    final items = [
      if (selected.isNotEmpty)
        item('part', 'Копировать выделенное', Icons.content_copy),
      if (m.text.isNotEmpty)
        item('copy', 'Копировать текст', Icons.copy_all_rounded),
      if (_enabled('read_state_v'))
        item('read', 'Прочитать до этого сообщения', Icons.done_all_rounded),
      if (_enabled('message_reply_v'))
        item('reply', 'Ответить', Icons.reply_rounded),
      if (pins?.canPin == true)
        item(
          'pin',
          pinned ? 'Открепить' : 'Закрепить',
          pinned ? Icons.push_pin : Icons.push_pin_outlined,
        ),
      if (_enabled('forward_privacy_v') && !m.isCall) ...[
        item('forward', 'Переслать', Icons.forward_rounded),
        item('forward-many', 'Выбрать несколько', Icons.checklist_rounded),
        if (_enabled('saved_messages_v') &&
            !isSavedScope(ref.read(homeStateProvider).scope))
          item('saved', 'В избранное', Icons.bookmark_border_rounded),
      ],
      if (widget.mine && !m.action.forwarded && m.mediaAttachment == null)
        item('edit', 'Изменить', Icons.edit_outlined),
      if (widget.mine) item('delete', 'Удалить', Icons.delete_outline),
    ];
    if (items.isEmpty) return;
    final choice = await showMenu<String>(
      popUpAnimationStyle: AtlasMotion.menu(context),
      context: context,
      color: colors.surfaceElevated,
      shape: RoundedRectangleBorder(borderRadius: BorderRadius.circular(14)),
      position: RelativeRect.fromRect(
        box.globalToLocal(at) & Size.zero,
        Offset.zero & box.size,
      ),
      items: items,
    );
    if (!mounted || !context.mounted || widget.message.id != m.id) return;
    switch (choice) {
      case 'copy':
      case 'part':
        await Clipboard.setData(
          ClipboardData(text: choice == 'part' ? selected : m.text),
        );
        if (context.mounted) Toast.success(context, 'Текст скопирован');
      case 'read':
        try {
          await ref.read(homeStateProvider.notifier).markRead(m);
          if (context.mounted) Toast.success(context, 'Отмечено прочитанным');
        } catch (_) {
          if (context.mounted) {
            Toast.error(context, 'Не удалось отметить прочитанным.');
          }
        }
      case 'reply':
        _reply();
      case 'pin':
        if (scopeKey != null) {
          await changeOrdinaryPin(context, ref, scopeKey, m.id, !pinned);
        }
      case 'edit':
        beginInlineEdit(context, m);
      case 'delete':
        _deleteConfirm(context);
      case 'forward':
        await showForwardCopy(context, m);
      case 'forward-many':
        await selectForwardMessages(context, ref, m);
      case 'saved':
        await saveMessage(context, ref, m);
    }
  }

  Future<void> _deleteConfirm(BuildContext context) async {
    final ref = ProviderScope.containerOf(context);
    final ok = await showEscDialog<bool>(
      context: context,
      builder: (ctx) => AlertDialog(
        title: const Text('Удалить сообщение?'),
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
    if (ok == true && context.mounted) {
      try {
        await ref
            .read(homeStateProvider.notifier)
            .deleteMessage(widget.message.id);
      } catch (e) {
        if (context.mounted) Toast.error(context, '$e');
      }
    }
  }
}

class _TextLine extends StatefulWidget {
  const _TextLine({
    required this.message,
    required this.allowQuote,
    required this.onSelection,
    this.onReply,
  });
  final ValueChanged<String> onSelection;
  final ValueChanged<String?>? onReply;
  final bool allowQuote;
  final Message message;

  @override
  State<_TextLine> createState() => _TextLineState();
}

class _TextLineState extends State<_TextLine> {
  final _portal = OverlayPortalController();
  final _focus = FocusNode();
  ScrollPosition? _position;
  Offset? _lastEmpty;
  Duration? _lastUp;
  Offset? _down;
  TextSelection? _selection;
  Rect _anchor = Rect.zero;

  @override
  void initState() {
    super.initState();
    _focus.addListener(_focusChanged);
  }

  @override
  void didChangeDependencies() {
    super.didChangeDependencies();
    if (_portal.isShowing) {
      WidgetsBinding.instance.addPostFrameCallback((_) {
        if (mounted) _hide();
      });
    }
  }

  @override
  void didUpdateWidget(_TextLine oldWidget) {
    super.didUpdateWidget(oldWidget);
    if (oldWidget.message.text != widget.message.text ||
        (oldWidget.allowQuote && !widget.allowQuote) ||
        (oldWidget.onReply != null && widget.onReply == null)) {
      _selection = null;
      widget.onSelection('');
      WidgetsBinding.instance.addPostFrameCallback((_) {
        if (mounted && _selection == null) _hide();
      });
    }
  }

  @override
  void dispose() {
    _position?.removeListener(_hide);
    _focus.dispose();
    super.dispose();
  }

  void _focusChanged() {
    if (!_focus.hasFocus) _hide();
  }

  void _hide() {
    _position?.removeListener(_hide);
    _position = null;
    if (_portal.isShowing) _portal.hide();
  }

  RenderEditable? get _editable {
    RenderEditable? result;
    void visit(RenderObject child) {
      if (child is RenderEditable) {
        result = child;
      } else if (result == null) {
        child.visitChildren(visit);
      }
    }

    context.findRenderObject()?.visitChildren(visit);
    return result;
  }

  void _select(TextSelection range, SelectionChangedCause? cause) {
    final text = widget.message.text;
    final value = range.isValid && range.end <= text.length
        ? range.textInside(text)
        : '';
    widget.onSelection(value);
    _selection = range;
    _hide();
    if (!widget.allowQuote ||
        widget.onReply == null ||
        value.trim().isEmpty ||
        value.length > 1024) {
      return;
    }
    WidgetsBinding.instance.addPostFrameCallback((_) {
      if (!mounted ||
          !identical(_selection, range) ||
          !_focus.hasFocus ||
          ModalRoute.of(context)?.isCurrent != true) {
        return;
      }
      final render = _editable;
      if (render == null || !render.hasSize) return;
      final boxes = render.getBoxesForSelection(range);
      if (boxes.isEmpty) return;
      final box = (range.extentOffset == range.end ? boxes.last : boxes.first)
          .toRect();
      _anchor = Rect.fromPoints(
        render.localToGlobal(box.topLeft),
        render.localToGlobal(box.bottomRight),
      );
      _position = Scrollable.maybeOf(context)?.position;
      _position?.addListener(_hide);
      _portal.show();
    });
  }

  void _mouseDown(PointerDownEvent event) {
    _down = null;
    if (widget.onReply == null ||
        event.kind != PointerDeviceKind.mouse ||
        event.buttons != kPrimaryMouseButton) {
      _hide();
      _lastEmpty = null;
      return;
    }
    final render = _editable;
    if (render == null) return;
    final local = render.globalToLocal(event.position);
    final boxes = render.getBoxesForSelection(
      TextSelection(baseOffset: 0, extentOffset: widget.message.text.length),
    );
    if (boxes.any((box) => box.toRect().inflate(2).contains(local))) {
      _lastEmpty = null;
      return;
    }
    _down = event.position;
  }

  void _mouseUp(PointerUpEvent event) {
    if (_down == null || (event.position - _down!).distance > 4) return;
    _down = null;
    if (_lastEmpty != null &&
        (event.position - _lastEmpty!).distance < 6 &&
        event.timeStamp - _lastUp! <= const Duration(milliseconds: 350)) {
      _lastEmpty = null;
      _selection = null;
      _hide();
      widget.onReply?.call(null);
    } else {
      _lastEmpty = event.position;
      _lastUp = event.timeStamp;
    }
  }

  Widget _toolbar(BuildContext context) {
    final range = _selection;
    if (range == null || widget.onReply == null) return const SizedBox.shrink();
    final colors = GrchatColors.of(context);
    return TextSelectionToolbar(
      // Leave the author and timestamp on the line above the selection legible.
      anchorAbove:
          _anchor.topCenter -
          Offset(0, MediaQuery.textScalerOf(context).scale(23)),
      anchorBelow: _anchor.bottomCenter,
      toolbarBuilder: (_, child) => TextFieldTapRegion(
        child: GrchatSurface(
          color: colors.surfaceElevated,
          depth: GrchatDepth.overlay,
          radius: 12,
          child: child,
        ),
      ),
      children: [
        TextButton.icon(
          key: const ValueKey('selection.quote'),
          style: TextButton.styleFrom(
            foregroundColor: colors.accent,
            minimumSize: const Size(0, 36),
            tapTargetSize: MaterialTapTargetSize.shrinkWrap,
          ),
          onPressed: () {
            if (_selection != range) return;
            _hide();
            widget.onReply?.call(range.textInside(widget.message.text));
          },
          icon: const Icon(Icons.format_quote_rounded, size: 18),
          label: const Text('Цитировать'),
        ),
      ],
    );
  }

  @override
  Widget build(BuildContext context) {
    final m = widget.message;
    final c = GrchatColors.of(context);
    return Row(
      crossAxisAlignment: CrossAxisAlignment.start,
      children: [
        Expanded(
          child: OverlayPortal(
            controller: _portal,
            overlayChildBuilder: _toolbar,
            child: Listener(
              behavior: HitTestBehavior.opaque,
              onPointerDown: _mouseDown,
              onPointerUp: _mouseUp,
              child: SelectableText(
                m.text,
                focusNode: _focus,
                contextMenuBuilder: (_, _) => const SizedBox.shrink(),
                onSelectionChanged: _select,
                style: const TextStyle(fontSize: 15, height: 1.4),
              ),
            ),
          ),
        ),
        if (m.editedAt != null)
          Padding(
            padding: const EdgeInsets.only(left: 6, top: 2),
            child: Text(
              '(изм.)',
              style: TextStyle(fontSize: 12, color: c.textMuted),
            ),
          ),
      ],
    );
  }
}

void beginInlineEdit(BuildContext context, Message message) =>
    ProviderScope.containerOf(context)
        .read(editingMessageProvider.notifier)
        .begin(message);

class AttachmentView extends ConsumerWidget {
  const AttachmentView({
    super.key,
    required this.attachment,
    this.message,
    this.tile = false,
  });
  final bool tile;

  final Attachment attachment;
  final Message? message;

  @override
  Widget build(BuildContext context, WidgetRef ref) {
    final owner = message;
    final media = owner?.media;
    if (owner != null &&
        media != null &&
        owner.mediaAttachment?.fileId == attachment.fileId) {
      return switch (media.kind) {
        MediaMessageKind.voice => VoiceMessageBubble(
          key: ValueKey(attachment.fileId),
          message: owner,
          metadata: media,
        ),
        MediaMessageKind.video => VideoNoteMessageBubble(
          key: ValueKey(attachment.fileId),
          message: owner,
          metadata: media,
        ),
      };
    }
    if (media == null && isGalleryItem(attachment)) {
      final video = attachment.mime.startsWith('video/');
      final cached = video
          ? null
          : ref.watch(
              fileCacheProvider.select((files) => files[attachment.fileId]),
            );
      if (!video && cached == null && attachment.sizeBytes <= 5 * 1024 * 1024) {
        ref
            .read(fileCacheProvider.notifier)
            .fetch(attachment.fileId)
            .then<void>((_) {})
            .catchError((Object _) {});
      }
      Widget fallback() => tile
          ? ColoredBox(
              color: GrchatColors.of(context).surfaceElevated,
              child: Center(
                child: FittedBox(
                  fit: BoxFit.scaleDown,
                  child: SaveAttachmentButton(attachment: attachment),
                ),
              ),
            )
          : _FileCard(attachment: attachment);
      return Padding(
        padding: tile ? EdgeInsets.zero : const EdgeInsets.only(top: 6),
        child: ConstrainedBox(
          constraints: tile
              ? const BoxConstraints.expand()
              : const BoxConstraints(maxWidth: 520, maxHeight: 360),
          child: ClipRRect(
            borderRadius: BorderRadius.circular(tile ? 0 : 14),
            child: AtlasInteraction(
              child: InkWell(
                key: ValueKey('open.${attachment.fileId}'),
                onTap: () => showMediaViewer(context, owner, attachment),
                child: video
                    ? AtlasPart(
                        scale: 1.035,
                        ms: 280,
                        child: AspectRatio(
                          aspectRatio: 16 / 9,
                          child: VideoAttachmentPreview(attachment),
                        ),
                      )
                    : cached == null
                    ? fallback()
                    : AtlasPart(
                        scale: 1.035,
                        ms: 280,
                        child: Image.memory(
                          cached,
                          cacheWidth: 720,
                          frameBuilder: (context, child, frame, _) =>
                              frame == null ? fallback() : child,
                          fit: tile ? BoxFit.cover : BoxFit.contain,
                          errorBuilder: (_, _, _) => fallback(),
                        ),
                      ),
              ),
            ),
          ),
        ),
      );
    }
    return _FileCard(attachment: attachment, owner: owner);
  }
}

class _FileCard extends StatelessWidget {
  const _FileCard({required this.attachment, this.owner});
  final Message? owner;

  final Attachment attachment;

  @override
  Widget build(BuildContext context) {
    final c = GrchatColors.of(context);
    final music =
        owner != null &&
        !owner!.isCall &&
        owner!.media == null &&
        (owner!.dmId != null || owner!.channelId != null) &&
        isMusicAttachment(attachment);
    return Container(
      margin: const EdgeInsets.only(top: 6),
      constraints: const BoxConstraints(maxWidth: 300),
      padding: const EdgeInsets.all(10),
      decoration: BoxDecoration(
        color: c.surface,
        border: Border.all(color: c.borderSubtle),
        borderRadius: BorderRadius.circular(10),
      ),
      child: LayoutBuilder(
        builder: (context, limits) => Row(
          children: [
            if (music)
              MusicActions.message(
                owner: owner!,
                file: attachment,
                menuOnly: limits.maxWidth < 212,
              )
            else if (limits.maxWidth >= 164) ...[
              Container(
                width: 34,
                height: 34,
                decoration: BoxDecoration(
                  color: c.surfaceElevated,
                  borderRadius: BorderRadius.circular(8),
                ),
                alignment: Alignment.center,
                child: Icon(
                  Icons.insert_drive_file,
                  size: 18,
                  color: c.textSecondary,
                ),
              ),
              const SizedBox(width: 10),
            ],
            Expanded(
              child: Column(
                crossAxisAlignment: CrossAxisAlignment.start,
                mainAxisSize: MainAxisSize.min,
                children: [
                  Text(
                    attachment.filename,
                    maxLines: 1,
                    overflow: TextOverflow.ellipsis,
                    style: const TextStyle(fontSize: 14),
                  ),
                  Text(
                    formatSize(attachment.sizeBytes),
                    maxLines: 1,
                    overflow: TextOverflow.ellipsis,
                    style: TextStyle(fontSize: 12, color: c.textMuted),
                  ),
                ],
              ),
            ),
            SaveAttachmentButton(attachment: attachment),
          ],
        ),
      ),
    );
  }
}

String formatSize(int b) => b < 1024
    ? '$b Б'
    : b < 1048576
    ? '${(b / 1024).toStringAsFixed(1)} КБ'
    : '${(b / 1048576).toStringAsFixed(1)} МБ';
