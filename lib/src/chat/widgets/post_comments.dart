import 'dart:async';

import 'package:flutter/material.dart';
import 'package:flutter/services.dart';
import 'package:flutter_riverpod/flutter_riverpod.dart';

import '../../app/providers.dart';
import '../../app/theme.dart';
import '../../widgets/action_hints.dart';
import '../../widgets/atlas_motion.dart';
import '../../widgets/avatar.dart';
import '../../widgets/esc_pop.dart';
import '../post_repository.dart';
import '../post_state.dart';

typedef _ReadingPosition = ({String commentId, double offset});

/// The publication workspace retains an unfinished composer by post.
class PostDiscussionDraft {
  final input = TextEditingController();
  PostComment? reply;
  PostComment? editing;
  _ReadingPosition? _reading;
  _ReadingPosition? _returnTo;
  int _olderPages = 0;
  bool _disposed = false;

  void dispose() {
    _disposed = true;
    input.dispose();
  }
}

class PostDiscussionPane extends ConsumerStatefulWidget {
  const PostDiscussionPane({
    super.key,
    required this.id,
    required this.canModerate,
    required this.postText,
    required this.postAuthor,
    required this.draft,
    required this.onClose,
    this.compact = false,
  });

  final PostDiscussionId id;
  final bool canModerate;
  final String postText;
  final String postAuthor;
  final PostDiscussionDraft draft;
  final VoidCallback onClose;
  final bool compact;

  @override
  ConsumerState<PostDiscussionPane> createState() => _PostDiscussionPaneState();
}

class _PostDiscussionPaneState extends ConsumerState<PostDiscussionPane> {
  final _focus = FocusNode();
  final _returnFocus = FocusNode();
  final _quoteFocus = FocusNode();
  final _commentListKey = GlobalKey();
  late final ScrollController _scroll;
  String? _centerId;
  String? _highlightedId;
  String? _quoteFocusId;
  Timer? _highlight;
  int _navigation = 0;
  int _olderPages = 0;
  double? _listWidth;
  bool _restoreStarted = false;
  bool _restored = false;
  bool _rememberScheduled = false;
  TextEditingController get _input => widget.draft.input;
  PostComment? get _reply => widget.draft.reply;
  set _reply(PostComment? value) => widget.draft.reply = value;
  PostComment? get _editing => widget.draft.editing;
  set _editing(PostComment? value) => widget.draft.editing = value;

  @override
  void initState() {
    super.initState();
    _scroll = ScrollController(keepScrollOffset: false)
      ..addListener(_rememberReadingAfterLayout);
  }

  @override
  void dispose() {
    _highlight?.cancel();
    _returnFocus.dispose();
    _quoteFocus.dispose();
    _focus.dispose();
    _scroll.dispose();
    super.dispose();
  }

  _ReadingPosition? _readingPosition({String? commentId}) {
    final list = _commentListKey.currentContext;
    final viewport = list?.findRenderObject();
    if (list == null || viewport is! RenderBox || !viewport.hasSize) {
      return null;
    }
    final viewportTop = viewport.localToGlobal(Offset.zero).dy;
    var closestTop = double.infinity;
    _ReadingPosition? result;
    void visit(Element element) {
      final key = element.widget.key;
      if (element.widget is Padding && key is ValueKey<String>) {
        if (commentId != null && key.value != commentId) return;
        final row = element.renderObject;
        if (row is! RenderBox || !row.attached || !row.hasSize) return;
        final top = row.localToGlobal(Offset.zero).dy - viewportTop;
        if (top < closestTop &&
            top < viewport.size.height &&
            top + row.size.height > 0) {
          closestTop = top;
          result = (commentId: key.value, offset: -top);
        }
        return;
      }
      element.visitChildElements(visit);
    }

    list.visitChildElements(visit);
    return result;
  }

  void _rememberReadingAfterLayout() {
    if (!_restored || _rememberScheduled) return;
    _rememberScheduled = true;
    WidgetsBinding.instance.addPostFrameCallback((_) {
      _rememberScheduled = false;
      if (!mounted) return;
      final reading = _readingPosition();
      if (reading != null) widget.draft._reading = reading;
    });
  }

  void _jumpTo(
    _ReadingPosition position, {
    bool highlight = false,
    FocusNode? focusAfterJump,
  }) {
    final comments = ref.read(postDiscussionProvider(widget.id)).comments;
    if (!comments.any((comment) => comment.id == position.commentId)) return;
    final navigation = ++_navigation;
    setState(() {
      _centerId = position.commentId;
      if (highlight) _highlightedId = position.commentId;
    });
    if (highlight) {
      _highlight?.cancel();
      _highlight = Timer(const Duration(milliseconds: 1300), () {
        if (mounted) setState(() => _highlightedId = null);
      });
    }
    WidgetsBinding.instance.addPostFrameCallback((_) {
      if (!mounted || navigation != _navigation || !_scroll.hasClients) {
        return;
      }
      final metrics = _scroll.position;
      _scroll.jumpTo(
        position.offset.clamp(metrics.minScrollExtent, metrics.maxScrollExtent),
      );
      final reading = _readingPosition();
      if (reading != null) widget.draft._reading = reading;
      if (focusAfterJump != null) {
        WidgetsBinding.instance.addPostFrameCallback((_) {
          if (mounted &&
              navigation == _navigation &&
              focusAfterJump.context != null) {
            focusAfterJump.requestFocus();
          }
        });
        WidgetsBinding.instance.ensureVisualUpdate();
      }
    });
  }

  void _followQuote(String replyId, String parentId) {
    widget.draft._returnTo =
        _readingPosition(commentId: replyId) ?? (commentId: replyId, offset: 0);
    _jumpTo(
      (commentId: parentId, offset: 0),
      highlight: true,
      focusAfterJump: _returnFocus,
    );
  }

  void _returnToReply() {
    final target = widget.draft._returnTo;
    if (target == null) return;
    widget.draft._returnTo = null;
    _quoteFocusId = target.commentId;
    _jumpTo(target, highlight: true, focusAfterJump: _quoteFocus);
  }

  Future<void> _restoreReading(_ReadingPosition mark) async {
    final provider = postDiscussionProvider(widget.id);
    final actions = ref.read(provider.notifier);
    final navigation = _navigation;
    var state = ref.read(provider);
    // Reopen only pages already requested during an earlier visit.
    final depth = widget.draft._olderPages;
    while (_olderPages < depth &&
        state.hasMore &&
        !state.comments.any((comment) => comment.id == mark.commentId)) {
      final count = state.comments.length;
      await actions.loadOlder();
      if (!mounted) return;
      state = ref.read(provider);
      if (navigation != _navigation || state.comments.length <= count) break;
      _olderPages++;
    }
    if (!mounted) return;
    _restored = true;
    if (navigation == _navigation &&
        state.comments.any((comment) => comment.id == mark.commentId)) {
      _jumpTo(mark);
    } else {
      _rememberReadingAfterLayout();
    }
  }

  Future<void> _loadOlder(PostDiscussion actions) async {
    if (!_scroll.hasClients) return;
    final provider = postDiscussionProvider(widget.id);
    final count = ref.read(provider).comments.length;
    final before = _scroll.position.maxScrollExtent;
    final offset = _scroll.offset;
    final navigation = _navigation;
    await actions.loadOlder();
    if (!mounted || ref.read(provider).comments.length <= count) return;
    widget.draft._olderPages = ++_olderPages;
    if (_centerId != null) return;
    WidgetsBinding.instance.addPostFrameCallback((_) {
      if (!mounted ||
          navigation != _navigation ||
          !_scroll.hasClients ||
          _scroll.offset != offset) {
        return;
      }
      final max = _scroll.position.maxScrollExtent;
      _scroll.jumpTo((offset + max - before).clamp(0.0, max));
    });
  }

  Future<void> _submit() async {
    final text = _input.text.trim();
    if (text.isEmpty || text.length > 2000) return;
    final draft = widget.draft;
    final editing = _editing;
    final ok = await ref
        .read(postDiscussionProvider(widget.id).notifier)
        .send(text, replyTo: _reply?.id, editId: editing?.id);
    if (!ok || draft._disposed) return;
    draft.reply = null;
    draft.editing = null;
    draft.input.clear();
    if (!mounted) return;
    setState(() {});
    if (editing == null) {
      WidgetsBinding.instance.addPostFrameCallback((_) {
        if (mounted && _scroll.hasClients) {
          _scroll.jumpTo(_scroll.position.maxScrollExtent);
        }
      });
    }
    _focus.requestFocus();
  }

  void _clearContext() {
    setState(() {
      _reply = null;
      _editing = null;
    });
  }

  Future<void> _commentAction(
    _CommentAction action,
    PostComment comment,
  ) async {
    switch (action) {
      case _CommentAction.reply:
        if (_editing != null) _input.clear();
        setState(() {
          _reply = comment;
          _editing = null;
        });
        _focus.requestFocus();
      case _CommentAction.edit:
        setState(() {
          _editing = comment;
          _reply = null;
        });
        _input.value = TextEditingValue(
          text: comment.text,
          selection: TextSelection.collapsed(offset: comment.text.length),
        );
        _focus.requestFocus();
      case _CommentAction.delete:
        final confirm = await showEscDialog<bool>(
          context: context,
          builder: (context) => AlertDialog(
            title: const Text('Удалить комментарий?'),
            actions: [
              TextButton(
                onPressed: () => Navigator.pop(context, false),
                child: const Text('Отмена'),
              ),
              FilledButton(
                onPressed: () => Navigator.pop(context, true),
                child: const Text('Удалить'),
              ),
            ],
          ),
        );
        if (confirm != true || !mounted) return;
        final removed = await ref
            .read(postDiscussionProvider(widget.id).notifier)
            .delete(comment.id);
        if (!removed || !mounted) return;
        if (_editing?.id == comment.id) {
          _input.clear();
          _clearContext();
        } else if (_reply?.id == comment.id) {
          _clearContext();
        }
    }
  }

  @override
  Widget build(BuildContext context) {
    final state = ref.watch(postDiscussionProvider(widget.id));
    final actions = ref.read(postDiscussionProvider(widget.id).notifier);
    final account = ref.watch(sessionProvider)?.userId;
    final colors = GrchatColors.of(context);
    final source = _editing ?? _reply;
    final busy = state.loading || state.writing;
    if (!_restoreStarted && !state.loading && state.comments.isNotEmpty) {
      _restoreStarted = true;
      final saved = widget.draft._reading;
      if (saved == null) {
        _restored = true;
        _rememberReadingAfterLayout();
      } else {
        WidgetsBinding.instance.addPostFrameCallback((_) {
          if (mounted) unawaited(_restoreReading(saved));
        });
      }
    }
    final returnTo = widget.draft._returnTo;
    return GrchatSurface(
      color: colors.bgSidebar,
      radius: 0,
      child: Column(
        crossAxisAlignment: CrossAxisAlignment.stretch,
        children: [
          Padding(
            padding: const EdgeInsets.symmetric(horizontal: 14, vertical: 4),
            child: Row(
              children: [
                if (widget.compact)
                  IconButton(
                    onPressed: widget.onClose,
                    tooltip: 'Вернуться к ленте',
                    icon: const Icon(Icons.arrow_back, size: 18),
                  ).labelOnly,
                Expanded(
                  child: Text(
                    'Обсуждение',
                    style: Theme.of(context).textTheme.titleMedium
                        ?.copyWith(fontWeight: FontWeight.w700),
                  ),
                ),
                if (!widget.compact)
                  IconButton(
                    onPressed: widget.onClose,
                    tooltip: 'Закрыть обсуждение',
                    icon: const Icon(Icons.close, size: 18),
                  ).labelOnly,
              ],
            ),
          ),
          const SizedBox(height: 2),
          Padding(
            padding: const EdgeInsets.all(14),
            child: _CommentQuote(
              icon: Icons.article_outlined,
              title: widget.postAuthor,
              text: widget.postText.trim().isEmpty
                  ? 'Публикация с вложением'
                  : widget.postText,
            ),
          ),
          if (returnTo != null &&
              state.comments.any((comment) => comment.id == returnTo.commentId))
            Padding(
              padding: const EdgeInsets.symmetric(horizontal: 14),
              child: Align(
                alignment: AlignmentDirectional.centerStart,
                child: TextButton.icon(
                  focusNode: _returnFocus,
                  onPressed: _returnToReply,
                  icon: const Icon(Icons.arrow_back, size: 16),
                  label: const Text('Вернуться к ответу'),
                ),
              ),
            ),
          Expanded(
            child: LayoutBuilder(
              builder: (context, constraints) {
                final oldWidth = _listWidth;
                _listWidth = constraints.maxWidth;
                final reading = widget.draft._reading;
                if (_restored &&
                    reading != null &&
                    oldWidth != null &&
                    oldWidth != _listWidth) {
                  final navigation = _navigation;
                  WidgetsBinding.instance.addPostFrameCallback((_) {
                    if (mounted && navigation == _navigation) _jumpTo(reading);
                  });
                }
                return _CommentList(
                  key: _commentListKey,
                  state: state,
                  controller: _scroll,
                  currentUserId: account,
                  canModerate: widget.canModerate,
                  centerId: _centerId,
                  highlightedId: _highlightedId,
                  quoteFocusId: _quoteFocusId,
                  quoteFocus: _quoteFocus,
                  onFollowQuote: _followQuote,
                  onAction: _commentAction,
                  loadOlder: () => _loadOlder(actions),
                  reload: actions.reload,
                );
              },
            ),
          ),
          if (!state.unavailable) ...[
            const SizedBox(height: 3),
            if (state.error case final error? when state.comments.isNotEmpty)
              Padding(
                padding: const EdgeInsets.all(6),
                child: Text(error, style: TextStyle(color: colors.danger)),
              ),
            if (source != null)
              Padding(
                padding: const EdgeInsets.fromLTRB(12, 6, 12, 0),
                child: DecoratedBox(
                  key: const ValueKey('quote.body'),
                  decoration: BoxDecoration(
                    color: colors.accentMuted,
                    borderRadius: BorderRadius.circular(12),
                  ),
                  child: Padding(
                    padding: const EdgeInsets.fromLTRB(10, 6, 4, 6),
                    child: Row(
                      children: [
                        Icon(
                          _editing == null ? Icons.reply : Icons.edit,
                          size: 18,
                          color: colors.accent,
                        ),
                        const SizedBox(width: 8),
                        Expanded(
                          child: Column(
                            crossAxisAlignment: CrossAxisAlignment.start,
                            children: [
                              Text(
                                _editing == null
                                    ? 'Ответ · ${source.authorNick}'
                                    : 'Редактирование',
                                maxLines: 1,
                                overflow: TextOverflow.ellipsis,
                                style: TextStyle(
                                  color: colors.accent,
                                  fontWeight: FontWeight.w700,
                                  fontSize: 13,
                                ),
                              ),
                              Text(
                                source.text,
                                maxLines: 1,
                                overflow: TextOverflow.ellipsis,
                                style: TextStyle(
                                  color: colors.textSecondary,
                                  fontSize: 13,
                                ),
                              ),
                            ],
                          ),
                        ),
                        IconButton(
                          key: const ValueKey("quote.cancel"),
                          onPressed: busy
                              ? null
                              : () {
                                  if (_editing != null) _input.clear();
                                  _clearContext();
                                },
                          tooltip: _editing == null
                              ? 'Отменить ответ'
                              : 'Отменить правку',
                          icon: const Icon(Icons.close, size: 18),
                        ).labelOnly,
                      ],
                    ),
                  ),
                ),
              ),
            Padding(
              padding: const EdgeInsets.fromLTRB(12, 8, 12, 12),
              child: CallbackShortcuts(
                bindings: {
                  if (!busy)
                    const SingleActivator(
                      LogicalKeyboardKey.enter,
                      control: true,
                    ): _submit,
                },
                child: ListenableBuilder(
                  listenable: _focus,
                  builder: (context, child) => GrchatSurface(
                    depth: GrchatDepth.composer,
                    color: colors.surfaceElevated,
                    outline: _focus.hasFocus ? colors.accent : null,
                    child: child!,
                  ),
                  child: Padding(
                    padding: const EdgeInsets.fromLTRB(10, 4, 4, 4),
                    child: Row(
                      crossAxisAlignment: CrossAxisAlignment.end,
                      children: [
                        Expanded(
                          child: TextField(
                            controller: _input,
                            focusNode: _focus,
                            readOnly: state.writing,
                            minLines: 1,
                            maxLines: 3,
                            maxLength: 2000,
                            style: const TextStyle(fontSize: 13),
                            decoration: InputDecoration(
                              hintText: _editing == null
                                  ? 'Написать комментарий…'
                                  : 'Изменить комментарий',
                              counterText: '',
                              filled: false,
                              enabledBorder: InputBorder.none,
                              focusedBorder: InputBorder.none,
                              border: InputBorder.none,
                              isDense: true,
                              contentPadding: const EdgeInsets.symmetric(
                                vertical: 10,
                              ),
                            ),
                          ),
                        ),
                        ValueListenableBuilder<TextEditingValue>(
                          valueListenable: _input,
                          builder: (context, value, _) => IconButton.filled(
                            onPressed: busy || value.text.trim().isEmpty
                                ? null
                                : _submit,
                            tooltip: _editing == null
                                ? 'Отправить комментарий'
                                : 'Сохранить комментарий',
                            icon: Icon(
                              _editing == null
                                  ? Icons.send_rounded
                                  : Icons.check,
                              size: 18,
                            ),
                          ).labelOnly,
                        ),
                      ],
                    ),
                  ),
                ),
              ),
            ),
          ],
        ],
      ),
    );
  }
}

enum _CommentAction { reply, edit, delete }

class _CommentList extends StatelessWidget {
  const _CommentList({
    super.key,
    required this.state,
    required this.controller,
    required this.currentUserId,
    required this.canModerate,
    required this.centerId,
    required this.highlightedId,
    required this.quoteFocusId,
    required this.quoteFocus,
    required this.onFollowQuote,
    required this.onAction,
    required this.loadOlder,
    required this.reload,
  });

  final PostDiscussionState state;
  final ScrollController controller;
  final String? currentUserId;
  final bool canModerate;
  final String? centerId;
  final String? highlightedId;
  final String? quoteFocusId;
  final FocusNode quoteFocus;
  final void Function(String replyId, String parentId) onFollowQuote;
  final void Function(_CommentAction action, PostComment comment) onAction;
  final VoidCallback loadOlder;
  final VoidCallback reload;

  @override
  Widget build(BuildContext context) {
    if (state.unavailable) {
      return const Center(child: Text('Обсуждение недоступно'));
    }
    final comments = state.comments;
    if (comments.isEmpty) {
      if (state.loading) {
        return const Center(child: CircularProgressIndicator());
      }
      if (state.error case final error?) {
        return Center(
          child: Column(
            mainAxisSize: MainAxisSize.min,
            children: [
              Text(error),
              TextButton(onPressed: reload, child: const Text('Повторить')),
            ],
          ),
        );
      }
      return Center(
        child: Padding(
          padding: const EdgeInsets.all(18),
          child: Column(
            mainAxisSize: MainAxisSize.min,
            children: [
              Icon(
                Icons.chat_bubble_outline,
                color: GrchatColors.of(context).textMuted,
              ),
              const SizedBox(height: 8),
              const Text('Комментариев пока нет', textAlign: TextAlign.center),
            ],
          ),
        ),
      );
    }

    final colors = GrchatColors.of(context);
    final byId = {for (final entry in comments) entry.id: entry};
    final indices = {
      for (var index = 0; index < comments.length; index++)
        comments[index].id: index,
    };
    final anchor = indices[centerId];
    final centerIndex = anchor ?? 0;
    final earlierInFront = state.hasMore && anchor == null;
    final earlierBehind = state.hasMore && anchor != null;
    const centerKey = ValueKey('discussion-reading-center');
    const earlierKey = ValueKey('discussion-load-older');

    Widget earlierButton() => Center(
      key: earlierKey,
      child: TextButton(
        onPressed: state.loading || state.writing ? null : loadOlder,
        child: const Text('Показать более ранние'),
      ),
    );

    Widget commentRow(PostComment comment) {
      final highlighted = comment.id == highlightedId;
      final target = byId[comment.replyTo];
      final mine = comment.authorId == currentUserId;
      final date = DateTime.tryParse(comment.createdAt)?.toLocal();
      final time = date == null
          ? ''
          : TimeOfDay.fromDateTime(date).format(context);
      return Padding(
        key: ValueKey(comment.id),
        padding: EdgeInsets.fromLTRB(comment.replyTo == null ? 3 : 16, 9, 3, 9),
        child: Semantics(
          selected: highlighted ? true : null,
          child: DecoratedBox(
            decoration: BoxDecoration(
              color: highlighted ? colors.surfaceElevated : null,
              borderRadius: BorderRadius.circular(GrchatRadius.control),
            ),
            child: Row(
              crossAxisAlignment: CrossAxisAlignment.start,
              children: [
                Avatar(comment.authorNick, radius: 15),
                const SizedBox(width: 9),
                Expanded(
                  child: Column(
                    crossAxisAlignment: CrossAxisAlignment.start,
                    children: [
                      Wrap(
                        spacing: 8,
                        children: [
                          Text(
                            comment.authorNick,
                            style: const TextStyle(fontWeight: FontWeight.w600),
                          ),
                          if (time.isNotEmpty)
                            Text(
                              time,
                              style: TextStyle(
                                fontSize: 12,
                                color: colors.textMuted,
                              ),
                            ),
                          if (comment.editedAt != null)
                            Text(
                              'изменено',
                              style: TextStyle(
                                fontSize: 12,
                                color: colors.textMuted,
                              ),
                            ),
                        ],
                      ),
                      if (comment.replyTo != null)
                        Padding(
                          padding: const EdgeInsets.symmetric(vertical: 4),
                          child: _CommentQuote(
                            icon: Icons.reply,
                            text: target == null
                                ? 'Исходный комментарий не загружен или удалён'
                                : '${target.authorNick} · ${target.text}',
                            onTap: target == null
                                ? null
                                : () => onFollowQuote(comment.id, target.id),
                            focusNode: comment.id == quoteFocusId
                                ? quoteFocus
                                : null,
                          ),
                        ),
                      SelectableText(
                        comment.text,
                        style: const TextStyle(fontSize: 13, height: 1.4),
                      ),
                    ],
                  ),
                ),
                PopupMenuButton<_CommentAction>(
                  popUpAnimationStyle: AtlasMotion.menu(context),
                  tooltip: 'Действия с комментарием',
                  onSelected: (action) => onAction(action, comment),
                  enabled: !state.writing && !state.loading,
                  padding: EdgeInsets.zero,
                  icon: const Icon(Icons.more_horiz, size: 18),
                  itemBuilder: (_) => [
                    const PopupMenuItem(
                      value: _CommentAction.reply,
                      child: Text('Ответить'),
                    ),
                    if (mine)
                      const PopupMenuItem(
                        value: _CommentAction.edit,
                        child: Text('Изменить'),
                      ),
                    if (mine || canModerate)
                      const PopupMenuItem(
                        value: _CommentAction.delete,
                        child: Text('Удалить'),
                      ),
                  ],
                ).labelOnly,
              ],
            ),
          ),
        ),
      );
    }

    // The chosen comment is at offset zero. Slivers on either side remain
    // lazy, so navigating works with loaded rows of unknown heights.
    return CustomScrollView(
      controller: controller,
      center: centerKey,
      slivers: [
        if (centerIndex != 0 || earlierBehind)
          SliverPadding(
            padding: const EdgeInsets.fromLTRB(12, 6, 12, 0),
            sliver: SliverList.builder(
              key: ValueKey((before: centerId)),
              itemCount: centerIndex + (earlierBehind ? 1 : 0),
              findChildIndexCallback: (key) {
                if (key == earlierKey) {
                  return earlierBehind ? centerIndex : null;
                }
                final index = key is ValueKey<String>
                    ? indices[key.value]
                    : null;
                return index == null || index >= centerIndex
                    ? null
                    : centerIndex - index - 1;
              },
              itemBuilder: (context, index) => index == centerIndex
                  ? earlierButton()
                  : commentRow(comments[centerIndex - index - 1]),
            ),
          ),
        SliverPadding(
          key: centerKey,
          padding: EdgeInsets.fromLTRB(12, anchor == null ? 6 : 0, 12, 6),
          sliver: SliverList.builder(
            key: ValueKey((after: centerId)),
            itemCount: comments.length - centerIndex + (earlierInFront ? 1 : 0),
            findChildIndexCallback: (key) {
              if (key == earlierKey) return earlierInFront ? 0 : null;
              final index = key is ValueKey<String> ? indices[key.value] : null;
              return index == null || index < centerIndex
                  ? null
                  : index - centerIndex + (earlierInFront ? 1 : 0);
            },
            itemBuilder: (context, index) => index == 0 && earlierInFront
                ? earlierButton()
                : commentRow(
                    comments[centerIndex + index - (earlierInFront ? 1 : 0)],
                  ),
          ),
        ),
      ],
    );
  }
}

class _CommentQuote extends StatelessWidget {
  const _CommentQuote({
    required this.icon,
    required this.text,
    this.title,
    this.onTap,
    this.focusNode,
  });

  final IconData icon;
  final String text;
  final String? title;
  final VoidCallback? onTap;
  final FocusNode? focusNode;

  @override
  Widget build(BuildContext context) {
    final colors = GrchatColors.of(context);
    final radius = BorderRadius.circular(GrchatRadius.control);
    final content = Padding(
      padding: const EdgeInsets.symmetric(vertical: 6, horizontal: 8),
      child: Row(
        children: [
          Icon(icon, size: 15, color: colors.accent),
          const SizedBox(width: 6),
          Expanded(
            child: Column(
              crossAxisAlignment: CrossAxisAlignment.start,
              children: [
                if (title case final author?)
                  Text(
                    author,
                    maxLines: 1,
                    overflow: TextOverflow.ellipsis,
                    style: TextStyle(
                      fontSize: 12,
                      fontWeight: FontWeight.w600,
                      color: colors.textPrimary,
                    ),
                  ),
                Text(
                  text,
                  maxLines: title == null ? 1 : 2,
                  overflow: TextOverflow.ellipsis,
                  style: TextStyle(fontSize: 12, color: colors.textSecondary),
                ),
              ],
            ),
          ),
        ],
      ),
    );
    if (onTap != null) {
      return Tooltip(
        message: 'Перейти к исходному комментарию',
        child: Semantics(
          button: true,
          child: Material(
            color: colors.surface,
            borderRadius: radius,
            child: InkWell(
              borderRadius: radius,
              focusNode: focusNode,
              onTap: onTap,
              child: content,
            ),
          ),
        ),
      ).labelOnly;
    }
    return DecoratedBox(
      decoration: BoxDecoration(borderRadius: radius, color: colors.surface),
      child: content,
    );
  }
}
