import 'reaction_motion.dart';

import 'package:flutter/material.dart';
import 'package:flutter/rendering.dart';
import 'package:flutter_riverpod/flutter_riverpod.dart';

import '../../widgets/action_hints.dart';
import '../../app/providers.dart';
import '../../app/theme.dart';
import '../../auth/auth_repository.dart';
import '../../widgets/toast.dart';
import '../home_state.dart';
import '../models.dart';
import '../post_repository.dart';
import '../post_state.dart';
import 'post_reaction_picker.dart';

final _pinnedPostPreview = FutureProvider.autoDispose
    .family<Message, (String, String)>(
      (ref, ids) => ref.watch(postRepositoryProvider).getPost(ids.$1, ids.$2),
    );

final _pinnedPostImage = FutureProvider.autoDispose.family<void, String>((
  ref,
  id,
) async {
  await ref.read(fileCacheProvider.notifier).fetch(id);
});

class PostEngagementFooter extends ConsumerWidget {
  const PostEngagementFooter({
    super.key,
    required this.channelId,
    required this.post,
    required this.canModerate,
    this.onOpenComments,
    this.onReaction,
    this.discussionSelected = false,
  });

  final String channelId;
  final Message post;
  final bool canModerate;
  final VoidCallback? onOpenComments;
  final ValueChanged<bool>? onReaction;
  final bool discussionSelected;

  @override
  Widget build(BuildContext context, WidgetRef ref) {
    if (ref.watch(channelPostsSupportedProvider).value != true) {
      return const SizedBox.shrink();
    }
    final info = ref.watch(
      postEngagementProvider(channelId).select(
        (state) => (
          stats: state.posts[post.id],
          reacting: state.reacting.contains(post.id),
        ),
      ),
    );
    final actions = ref.read(postEngagementProvider(channelId).notifier);
    final colors = GrchatColors.of(context);
    final stats = info.stats;
    final account = ref.watch(
      sessionProvider.select((session) => session?.userId),
    );
    Future<void> react(PostReaction reaction) => _run(context, () async {
      final remove = stats?.myReaction == reaction;
      final effect = ReactionStage.prepare(
        context,
        post.id,
        reaction,
        remove: remove,
      );
      await actions.react(post.id, reaction);
      if (context.mounted && ref.read(sessionProvider)?.userId == account) {
        ref.read(recentPostReactionsProvider.notifier).record(reaction);
        final current = ref
            .read(postEngagementProvider(channelId))
            .posts[post.id];
        if (current != null) {
          if (current.myReaction == (remove ? null : reaction)) {
            effect?.call();
          }
          onReaction?.call(current.myReaction != null);
        }
      }
    });
    return Padding(
      padding: const EdgeInsets.only(top: 10),
      child: Wrap(
        spacing: 6,
        runSpacing: 4,
        crossAxisAlignment: WrapCrossAlignment.center,
        children: [
          for (final entry
              in stats?.reactions.entries ??
                  const <MapEntry<PostReaction, int>>[])
            FilterChip(
              label: ReactionLabel(
                id: post.id,
                choice: entry.key,
                count: entry.value,
              ),
              labelStyle: const TextStyle(fontSize: 12),
              visualDensity: VisualDensity.compact,
              materialTapTargetSize: MaterialTapTargetSize.shrinkWrap,
              padding: const EdgeInsets.symmetric(horizontal: 2),
              tooltip: entry.key.label,
              backgroundColor: colors.surfaceElevated,
              selectedColor: colors.surfaceSelected,
              shape: const StadiumBorder(),
              showCheckmark: false,
              selected: stats?.myReaction == entry.key,
              onSelected: info.reacting ? null : (_) => react(entry.key),
            ),
          PostReactionPicker(
            key: ValueKey(post.id),
            enabled: !info.reacting,
            selected: stats?.myReaction,
            recent: () => ref.read(recentPostReactionsProvider),
            onSelected: react,
          ),
          if (onOpenComments != null)
            Semantics(
              selected: discussionSelected,
              child: TextButton.icon(
                onPressed: onOpenComments,
                style: TextButton.styleFrom(
                  backgroundColor: discussionSelected
                      ? colors.surfaceSelected
                      : null,
                  foregroundColor: discussionSelected
                      ? colors.textPrimary
                      : colors.textSecondary,
                  minimumSize: const Size(32, 32),
                  padding: const EdgeInsets.symmetric(horizontal: 8),
                  tapTargetSize: MaterialTapTargetSize.shrinkWrap,
                ),
                icon: const Icon(Icons.chat_bubble_outline, size: 16),
                label: Text(
                  stats == null
                      ? 'Комментарии'
                      : 'Комментарии ${stats.comments}',
                ),
              ),
            ),
          if (stats != null)
            Padding(
              padding: const EdgeInsets.only(left: 8),
              child: Tooltip(
                message: 'Уникальные просмотры',
                child: Row(
                  mainAxisSize: MainAxisSize.min,
                  children: [
                    Icon(
                      Icons.visibility_outlined,
                      size: 16,
                      color: colors.textMuted,
                    ),
                    const SizedBox(width: 5),
                    Text(
                      '${stats.views}',
                      style: TextStyle(fontSize: 12, color: colors.textMuted),
                    ),
                  ],
                ),
              ).labelOnly,
            ),
        ],
      ),
    );
  }

  Future<void> _run(
    BuildContext context,
    Future<void> Function() action,
  ) async {
    try {
      await action();
    } on GrchatException catch (error) {
      if (!context.mounted) return;
      Toast.error(context, switch (error.code) {
        'FORBIDDEN' || 'NOT_MEMBER' => 'Действие недоступно для вашей роли',
        'POST_NOT_FOUND' => 'Публикация недоступна',
        _ => 'Не удалось сохранить изменение',
      });
    } catch (_) {
      if (context.mounted) {
        Toast.error(context, 'Не удалось сохранить изменение');
      }
    }
  }
}

final recentPostReactionsProvider =
    NotifierProvider<RecentPostReactions, List<PostReaction>>(
      RecentPostReactions.new,
    );

class RecentPostReactions extends Notifier<List<PostReaction>> {
  @override
  List<PostReaction> build() {
    ref.watch(sessionProvider.select((session) => session?.userId));
    return const [];
  }

  void record(PostReaction reaction) {
    state = [reaction, ...state.where((previous) => previous != reaction)];
  }
}

class PinnedPostBar extends ConsumerWidget {
  const PinnedPostBar({
    super.key,
    required this.channelId,
    required this.onOpen,
    this.onShowList,
    this.posts = const [],
  });

  final String channelId;
  final ValueChanged<String> onOpen;
  final ValueChanged<String>? onShowList;
  final List<Message> posts;

  @override
  Widget build(BuildContext context, WidgetRef ref) {
    if (ref.watch(channelPostsSupportedProvider).value != true) {
      return const SizedBox.shrink();
    }
    final id = ref.watch(
      postEngagementProvider(channelId).select((state) => state.pinnedPostId),
    );
    if (id == null) return const SizedBox.shrink();
    final colors = GrchatColors.of(context);
    final post =
        posts.where((post) => post.id == id).firstOrNull ??
        ref.watch(_pinnedPostPreview((channelId, id))).value;
    final text = post?.text.trim();
    final cover = post?.attachments
        .where((attachment) => attachment.mime.startsWith('image/'))
        .firstOrNull;
    final preview =
        post?.media?.thumbnail?.jpeg ??
        (cover == null
            ? null
            : ref.watch(
                fileCacheProvider.select((cache) => cache[cover.fileId]),
              ));
    if (preview == null &&
        cover != null &&
        cover.sizeBytes <= 5 * 1024 * 1024) {
      ref.watch(_pinnedPostImage(cover.fileId));
    }
    final snippet = text != null && text.isNotEmpty
        ? text
        : post?.attachments.firstOrNull?.filename ?? 'Открыть в ленте';
    final count = ref.watch(
      postEngagementProvider(channelId).select((s) => s.pinIds?.length ?? 1),
    );
    Future<void> showList() async {
      if (count <= 1) {
        onShowList?.call(id);
        return;
      }
      final selected = await showDialog<String>(
        context: context,
        builder: (context) => _PinnedList(channelId: channelId, posts: posts),
      );
      if (context.mounted &&
          selected != null &&
          ref.read(postEngagementProvider(channelId)).isPinned(selected)) {
        onOpen(selected);
      }
    }

    return Padding(
      padding: const EdgeInsets.fromLTRB(
        GrchatSpace.x5,
        GrchatSpace.x3,
        GrchatSpace.x5,
        0,
      ),
      child: Material(
        color: colors.surfaceSelected,
        borderRadius: BorderRadius.circular(8),
        clipBehavior: Clip.antiAlias,
        child: Row(
          children: [
            Expanded(
              child: InkWell(
                onTap: () => onOpen(id),
                onLongPress: onShowList == null ? null : showList,
                onSecondaryTap: onShowList == null ? null : showList,
                child: Padding(
                  padding: const EdgeInsets.symmetric(
                    horizontal: 12,
                    vertical: 6,
                  ),
                  child: Row(
                    children: [
                      if (preview != null)
                        ClipRRect(
                          borderRadius: BorderRadius.circular(5),
                          child: Image.memory(
                            preview,
                            width: 36,
                            height: 36,
                            cacheWidth: 90,
                            fit: BoxFit.cover,
                            errorBuilder: (_, _, _) =>
                                const Icon(Icons.push_pin_outlined, size: 18),
                          ),
                        )
                      else
                        Icon(
                          Icons.push_pin_outlined,
                          size: 18,
                          color: colors.accent,
                        ),
                      const SizedBox(width: 8),
                      Expanded(
                        child: Column(
                          crossAxisAlignment: CrossAxisAlignment.start,
                          children: [
                            Text(
                              count > 1 ? 'Закреплено · $count' : 'Закреплено',
                              style: Theme.of(context).textTheme.labelMedium,
                            ),
                            Text(
                              snippet,
                              maxLines: 2,
                              overflow: TextOverflow.ellipsis,
                              style: TextStyle(
                                color: colors.textSecondary,
                                fontSize: 12,
                              ),
                            ),
                          ],
                        ),
                      ),
                    ],
                  ),
                ),
              ),
            ),
            if (onShowList != null)
              IconButton(
                tooltip: 'Список закреплений',
                onPressed: showList,
                icon: const Icon(Icons.list_rounded),
              ).labelOnly,
          ],
        ),
      ),
    );
  }
}

class _PinnedList extends ConsumerWidget {
  const _PinnedList({required this.channelId, required this.posts});
  final String channelId;
  final List<Message> posts;

  @override
  Widget build(BuildContext context, WidgetRef ref) {
    final colors = GrchatColors.of(context);
    final pins =
        ref.watch(postEngagementProvider(channelId).select((s) => s.pinIds)) ??
        const <String>[];
    return Dialog(
      backgroundColor: colors.surfaceElevated,
      shape: RoundedRectangleBorder(borderRadius: BorderRadius.circular(20)),
      child: ConstrainedBox(
        constraints: const BoxConstraints(maxWidth: 480, maxHeight: 500),
        child: Padding(
          padding: const EdgeInsets.all(12),
          child: Column(
            mainAxisSize: MainAxisSize.min,
            children: [
              Row(
                children: [
                  const SizedBox(width: 12),
                  Expanded(
                    child: Text(
                      'Закрепления · ${pins.length}',
                      style: Theme.of(context).textTheme.titleMedium,
                    ),
                  ),
                  IconButton(
                    tooltip: 'Закрыть',
                    onPressed: () => Navigator.pop(context),
                    icon: const Icon(Icons.close_rounded),
                  ).labelOnly,
                ],
              ),
              if (pins.isEmpty)
                const Padding(
                  padding: EdgeInsets.all(20),
                  child: Text('Закреплений больше нет'),
                ),
              Flexible(
                child: ListView.builder(
                  shrinkWrap: true,
                  itemCount: pins.length,
                  itemBuilder: (context, index) {
                    final id = pins[index];
                    final post = posts.where((m) => m.id == id).firstOrNull;
                    final label = post == null
                        ? 'Публикация №${pins.length - index}'
                        : post.text.trim().isNotEmpty
                        ? post.text.trim()
                        : post.attachments.firstOrNull?.filename ?? 'Медиа';
                    return ListTile(
                      shape: RoundedRectangleBorder(
                        borderRadius: BorderRadius.circular(12),
                      ),
                      leading: Icon(
                        Icons.push_pin_outlined,
                        color: colors.accent,
                        size: 18,
                      ),
                      title: Text(
                        label,
                        maxLines: 2,
                        overflow: TextOverflow.ellipsis,
                        style: TextStyle(
                          fontSize: 14,
                          color: colors.textPrimary,
                        ),
                      ),
                      subtitle: post == null
                          ? const Text('Открыть в ленте')
                          : null,
                      trailing: const Icon(
                        Icons.chevron_right_rounded,
                        size: 18,
                      ),
                      onTap: () => Navigator.pop(context, id),
                    );
                  },
                ),
              ),
            ],
          ),
        ),
      ),
    );
  }
}

/// A feed row can be built inside the scroll cache before it is visible.
/// Recording the first paint avoids counting those builds as views.
class PostViewTracker extends ConsumerWidget {
  const PostViewTracker({
    super.key,
    required this.channelId,
    required this.postId,
    required this.child,
  });

  final String channelId;
  final String postId;
  final Widget child;

  @override
  Widget build(BuildContext context, WidgetRef ref) {
    if (ref.watch(channelPostsSupportedProvider).value != true) return child;
    final engagement = ref.watch(postEngagementProvider(channelId).notifier);
    return _PostFirstPaint(
      key: ValueKey((channelId, postId)),
      onPaint: () => engagement.markPainted(postId),
      child: child,
    );
  }
}

class _PostFirstPaint extends SingleChildRenderObjectWidget {
  const _PostFirstPaint({
    super.key,
    required this.onPaint,
    required super.child,
  });

  final VoidCallback onPaint;

  @override
  RenderObject createRenderObject(BuildContext context) =>
      _RenderPostFirstPaint(onPaint);

  @override
  void updateRenderObject(
    BuildContext context,
    _RenderPostFirstPaint renderObject,
  ) {
    renderObject.onPaint = onPaint;
  }
}

class _RenderPostFirstPaint extends RenderProxyBox {
  _RenderPostFirstPaint(this.onPaint);

  VoidCallback onPaint;
  var _reported = false;

  @override
  void paint(PaintingContext context, Offset offset) {
    super.paint(context, offset);
    if (_reported || size.isEmpty) return;
    _reported = true;
    WidgetsBinding.instance.addPostFrameCallback((_) {
      if (attached) {
        onPaint();
      } else {
        _reported = false;
      }
    });
  }
}
