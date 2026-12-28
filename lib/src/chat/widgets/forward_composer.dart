import '../../widgets/atlas_motion.dart';

import 'package:flutter/material.dart';
import 'package:flutter_riverpod/flutter_riverpod.dart';

import '../../app/providers.dart';
import '../../app/theme.dart';
import '../../widgets/avatar.dart';
import '../../widgets/esc_pop.dart';
import '../../widgets/toast.dart';
import '../chat_repository.dart';
import '../forward_access.dart';
import '../forward_draft.dart';
import '../home_state.dart';
import '../models.dart';
import 'media_thumbnail.dart';

/// The ordinary composer stays mounted, including its unsent text, selection
/// and any pending broadcast edit. Comments have a separate controller.
class ForwardComposerSlot extends ConsumerWidget {
  const ForwardComposerSlot({
    super.key,
    required this.scope,
    this.short = false,
    required this.child,
  });
  final Scope scope;
  final bool short;
  final Widget child;

  @override
  Widget build(BuildContext context, WidgetRef ref) {
    final draft = ref.watch(
      forwardDraftsProvider.select((drafts) => drafts[scope.key]),
    );
    return Column(
      mainAxisSize: MainAxisSize.min,
      children: [
        Offstage(
          offstage: draft != null,
          child: ExcludeFocus(excluding: draft != null, child: child),
        ),
        if (draft != null)
          AtlasEnter(
            ms: 160,
            offset: const Offset(0, 4),
            alpha: 0,
            curve: AtlasMotion.easeOut,
            trigger: draft.requestId,
            child: _ForwardComposer(
              key: ValueKey(draft.requestId),
              draft: draft,
              short: short,
            ),
          ),
      ],
    );
  }
}

class _ForwardComposer extends ConsumerWidget {
  const _ForwardComposer({
    required super.key,
    required this.draft,
    required this.short,
  });
  final bool short;
  final ForwardDraft draft;

  @override
  Widget build(BuildContext context, WidgetRef ref) {
    final c = GrchatColors.of(context);
    final actions = ref.read(forwardDraftsProvider.notifier);
    final first = draft.messages.first;
    final author = _nameOf(first);
    final title = draft.messages.length > 1
        ? 'Пересылка · ${draft.messages.length} сообщ.'
        : draft.anonymous || author.isEmpty
        ? 'Пересылка без имени'
        : 'Пересылка · $author';
    final label = draft.uncertain ? 'Повторить отправку' : 'Отправить';
    return GrchatSurface(
      depth: GrchatDepth.composer,
      color: c.surface,
      radius: 18,
      child: Padding(
        padding: const EdgeInsets.fromLTRB(10, 6, 8, 6),
        child: Column(
          mainAxisSize: MainAxisSize.min,
          children: [
            Row(
              children: [
                Expanded(
                  child: Tooltip(
                    message: short
                        ? 'Предпросмотр и настройки пересылки\n${forwardSummary(first, removeCaption: draft.removeCaption)}'
                        : 'Предпросмотр и настройки пересылки',
                    child: InkWell(
                      key: const ValueKey('forward.preview'),
                      focusColor: c.accentMuted,
                      borderRadius: BorderRadius.circular(12),
                      onTap: draft.locked ? null : () => _preview(context, ref),
                      child: Padding(
                        padding: const EdgeInsets.symmetric(
                          vertical: 6,
                          horizontal: 6,
                        ),
                        child: Row(
                          children: [
                            Icon(
                              Icons.forward_rounded,
                              color: c.accent,
                              size: 21,
                            ),
                            const SizedBox(width: 10),
                            Expanded(
                              child: Column(
                                crossAxisAlignment: CrossAxisAlignment.start,
                                children: [
                                  AtlasEnter(
                                    trigger: draft.anonymous,
                                    alpha: 0,
                                    ms: 145,
                                    child: Text(
                                      title,
                                      maxLines: 1,
                                      overflow: TextOverflow.ellipsis,
                                      style: TextStyle(
                                        color: c.accent,
                                        fontWeight: FontWeight.w600,
                                        fontSize: 13,
                                      ),
                                    ),
                                  ),
                                  if (!short)
                                    Text(
                                      forwardSummary(
                                        first,
                                        removeCaption: draft.removeCaption,
                                      ),
                                      maxLines: 1,
                                      overflow: TextOverflow.ellipsis,
                                      style: TextStyle(
                                        color: c.textSecondary,
                                        fontSize: 13,
                                      ),
                                    ),
                                ],
                              ),
                            ),
                            Icon(
                              Icons.tune_rounded,
                              color: c.textSecondary,
                              size: 18,
                            ),
                          ],
                        ),
                      ),
                    ),
                  ),
                ),
                IconButton(
                  key: const ValueKey('forward.cancel'),
                  tooltip: 'Отменить пересылку',
                  constraints: const BoxConstraints(
                    minWidth: 44,
                    minHeight: 44,
                  ),
                  onPressed: draft.sending ? null : () => actions.cancel(draft),
                  icon: const Icon(Icons.close_rounded, size: 20),
                ),
              ],
            ),
            if (draft.error case final String error)
              Semantics(
                liveRegion: true,
                child: Text(
                  error,
                  style: TextStyle(color: c.danger, fontSize: 13),
                ),
              ),
            Row(
              children: [
                Expanded(
                  child: TextFormField(
                    key: const ValueKey('forward.comment'),
                    initialValue: draft.comment,
                    autofocus: true,
                    readOnly: draft.locked,
                    minLines: 1,
                    maxLines: short ? 1 : 3,
                    textInputAction: TextInputAction.newline,
                    decoration: InputDecoration(
                      hintText: 'Добавить комментарий…',
                      filled: false,
                      border: InputBorder.none,
                      enabledBorder: InputBorder.none,
                      focusedBorder: OutlineInputBorder(
                        borderSide: BorderSide(color: c.accent, width: 1.5),
                        borderRadius: BorderRadius.circular(12),
                      ),
                      contentPadding: const EdgeInsets.symmetric(
                        vertical: 12,
                        horizontal: 8,
                      ),
                    ),
                    onChanged: (v) => actions.edit(draft, comment: v),
                  ),
                ),
                IconButton.filled(
                  key: const ValueKey('forward.send'),
                  tooltip: label,
                  style: IconButton.styleFrom(
                    minimumSize: const Size.square(44),
                    backgroundColor: c.accent,
                    foregroundColor: Theme.of(context).colorScheme.onPrimary,
                  ),
                  onPressed: draft.sending
                      ? null
                      : () => actions.send(draft.target),
                  icon: draft.sending
                      ? const SizedBox.square(
                          dimension: 18,
                          child: CircularProgressIndicator(strokeWidth: 2),
                        )
                      : Icon(
                          draft.uncertain
                              ? Icons.refresh_rounded
                              : Icons.send_rounded,
                          size: 20,
                        ),
                ),
              ],
            ),
          ],
        ),
      ),
    );
  }

  Future<void> _preview(BuildContext context, WidgetRef ref) async {
    final actions = ref.read(forwardDraftsProvider.notifier);
    var showName = !draft.anonymous;
    var caption = !draft.removeCaption;
    final result = await showEscDialog<bool>(
      context: context,
      builder: (ctx) => Consumer(
        builder: (context, watch, _) {
          final active = watch.watch(
            forwardDraftsProvider.select((d) => d[draft.target]),
          );
          if (active == null ||
              active.requestId != draft.requestId ||
              active.allowAuthor != draft.allowAuthor ||
              watch.watch(homeStateProvider.select((h) => h.scope?.key)) !=
                  draft.target) {
            final route = ModalRoute.of(ctx);
            WidgetsBinding.instance.addPostFrameCallback((_) {
              if (ctx.mounted && route?.isActive == true) {
                Navigator.of(ctx).removeRoute(route!);
              }
            });
            return const SizedBox.shrink();
          }
          final c = GrchatColors.of(ctx);
          return StatefulBuilder(
            builder: (context, update) => AlertDialog(
              key: const ValueKey('forward.settings'),
              // Keep the switches reachable when a large title and IME
              // share a short viewport. Actions stay outside the scroll view.
              scrollable: true,
              backgroundColor: c.surfaceElevated,
              insetPadding: const EdgeInsets.symmetric(
                horizontal: 16,
                vertical: 18,
              ),
              shape: RoundedRectangleBorder(
                borderRadius: BorderRadius.circular(22),
              ),
              title: Text(
                draft.messages.length == 1
                    ? 'Пересылка сообщения'
                    : 'Пересылка сообщений',
              ),
              content: SizedBox(
                width: 420,
                child: Column(
                  mainAxisSize: MainAxisSize.min,
                  crossAxisAlignment: CrossAxisAlignment.stretch,
                  children: [
                    for (final m in draft.messages)
                      AtlasEnter(
                        trigger: caption,
                        ms: 185,
                        offset: const Offset(0, 5),
                        child: Container(
                          decoration: BoxDecoration(
                            color: c.surface,
                            borderRadius: BorderRadius.circular(14),
                          ),
                          margin: const EdgeInsets.only(bottom: 8),
                          padding: const EdgeInsets.all(14),
                          child: Column(
                            crossAxisAlignment: CrossAxisAlignment.start,
                            children: [
                              AtlasEnter(
                                trigger: showName,
                                ms: 145,
                                alpha: 0,
                                child: Text(
                                  showName && _nameOf(m).isNotEmpty
                                      ? 'Переслано · ${_nameOf(m)}'
                                      : 'Пересланное сообщение',
                                  style: TextStyle(
                                    color: c.accent,
                                    fontWeight: FontWeight.w600,
                                    fontSize: 13,
                                  ),
                                ),
                              ),
                              const SizedBox(height: 6),
                              for (final file in m.attachments)
                                _ForwardAttachment(file, m.media),
                              if (m.text.isNotEmpty &&
                                  (m.attachments.isEmpty || caption))
                                Text(m.text),
                            ],
                          ),
                        ),
                      ),
                    if (draft.allowAuthor)
                      SwitchListTile.adaptive(
                        key: const ValueKey('forward.author'),
                        contentPadding: EdgeInsets.zero,
                        title: const Text('Показывать имя автора'),
                        value: showName,
                        onChanged: (v) => update(() => showName = v),
                      )
                    else
                      Text(
                        'Имя автора скрыто по настройкам приватности.',
                        style: TextStyle(color: c.textSecondary),
                      ),
                    if (draft.hasCaption)
                      SwitchListTile.adaptive(
                        key: const ValueKey('forward.caption'),
                        contentPadding: EdgeInsets.zero,
                        title: const Text('Сохранить подпись к медиафайлу'),
                        value: caption,
                        onChanged: (v) => update(() => caption = v),
                      ),
                  ],
                ),
              ),
              actions: [
                TextButton(
                  style: TextButton.styleFrom(
                    minimumSize: const Size(86, 44),
                    visualDensity: VisualDensity.standard,
                  ),
                  onPressed: () => Navigator.pop(ctx),
                  child: const Text('Отмена'),
                ),
                FilledButton(
                  key: const ValueKey('forward.apply'),
                  style: FilledButton.styleFrom(
                    visualDensity: VisualDensity.standard,
                    minimumSize: const Size(96, 44),
                  ),
                  onPressed: () => Navigator.pop(ctx, true),
                  child: const Text('Готово'),
                ),
              ],
            ),
          );
        },
      ),
    );
    if (context.mounted && result == true) {
      actions.edit(draft, hideAuthor: !showName, removeCaption: !caption);
    }
  }
}

/// Keep previews local to the authenticated selection. Opening the options
/// does not trigger a file transfer, a gallery route or media playback.
class _ForwardAttachment extends ConsumerWidget {
  const _ForwardAttachment(this.file, this.media);
  final Attachment file;
  final MediaMessageMetadata? media;
  @override
  Widget build(BuildContext context, WidgetRef ref) {
    final colors = GrchatColors.of(context);
    final image = file.mime.startsWith('image/');
    final video = file.mime.startsWith('video/');
    final cached = image
        ? ref.watch(fileCacheProvider.select((files) => files[file.fileId]))
        : null;
    final videoPoster = media?.thumbnail?.jpeg;
    final icon = image
        ? Icons.photo_outlined
        : file.mime.startsWith('audio/')
        ? Icons.audiotrack_rounded
        : Icons.insert_drive_file_outlined;
    Widget placeholder() => ColoredBox(
      color: colors.surfaceElevated,
      child: Icon(icon, size: 22, color: colors.accent),
    );
    final pixels = cached ?? videoPoster;
    return Padding(
      padding: const EdgeInsets.only(bottom: 6),
      child: Row(
        children: [
          ClipRRect(
            borderRadius: BorderRadius.circular(9),
            child: SizedBox.square(
              dimension: image || video ? 64 : 44,
              key: ValueKey('forward.file.${file.fileId}'),
              child: pixels != null
                  ? Image.memory(
                      pixels,
                      cacheWidth: 160,
                      fit: BoxFit.cover,
                      excludeFromSemantics: true,
                      errorBuilder: (_, _, _) => placeholder(),
                    )
                  : video
                  ? VideoAttachmentPreview(file, compact: true)
                  : placeholder(),
            ),
          ),
          const SizedBox(width: 10),
          Expanded(
            child: Text(
              file.filename,
              maxLines: 3,
              overflow: TextOverflow.ellipsis,
            ),
          ),
        ],
      ),
    );
  }
}

String _nameOf(Message m) =>
    m.action.forwarded ? m.action.origin?.author ?? '' : m.authorNick;

/// The only profile key sent over the wire is the destination message.
/// A legacy origin cannot be used to enter another conversation.
class ForwardLabel extends ConsumerWidget {
  const ForwardLabel(this.message, {super.key});
  final Message message;

  @override
  Widget build(BuildContext context, WidgetRef ref) {
    final c = GrchatColors.of(context);
    final origin = message.action.origin;
    final target = message.dmId != null
        ? 'd:${message.dmId}'
        : message.channelId != null
        ? 'c:${message.channelId}'
        : null;
    if (origin == null ||
        target == null ||
        ref
                .watch(messageFeaturesProvider)
                .asData
                ?.value
                .contains('forward_privacy_v') !=
            true) {
      return Text(
        'Переслано',
        style: TextStyle(color: c.textSecondary, fontSize: 12),
      );
    }
    return Material(
      color: Colors.transparent,
      child: InkWell(
        borderRadius: BorderRadius.circular(8),
        key: ValueKey('forward.profile.${message.id}'),
        onTap: () => _open(context, ref, target, origin),
        child: Padding(
          padding: const EdgeInsets.symmetric(vertical: 6),
          child: ConstrainedBox(
            constraints: const BoxConstraints(minHeight: 32, minWidth: 44),
            child: Row(
              mainAxisSize: MainAxisSize.min,
              children: [
                Icon(Icons.forward_rounded, color: c.accent, size: 17),
                const SizedBox(width: 6),
                Flexible(
                  child: Text(
                    'Переслано · ${origin.author}',
                    maxLines: 2,
                    overflow: TextOverflow.ellipsis,
                    style: TextStyle(
                      color: c.accent,
                      fontSize: 13,
                      fontWeight: FontWeight.w600,
                    ),
                  ),
                ),
              ],
            ),
          ),
        ),
      ),
    );
  }

  Future<void> _open(
    BuildContext context,
    WidgetRef ref,
    String target,
    ForwardOrigin origin,
  ) async {
    final session = ref.read(sessionProvider);
    final connection = ref.read(connectionProvider);
    final generation = connection.socketGeneration;
    final access = ref.read(forwardAccessProvider);
    bool valid() =>
        context.mounted &&
        session != null &&
        ref.read(sessionProvider) == session &&
        ref.read(forwardAccessProvider) == access &&
        identical(ref.read(connectionProvider), connection) &&
        connection.socketGeneration == generation;
    try {
      final profile = await ref
          .read(chatRepositoryProvider)
          .forwardProfile(target, message.id);
      if (!context.mounted || !valid()) return;
      if (profile == null || profile.authorId != origin.authorId) {
        Toast.warning(context, 'Профиль недоступен.');
        return;
      }
      await showEscDialog<void>(
        context: context,
        builder: (ctx) => Consumer(
          builder: (context, watch, _) {
            watch.watch(connStatusProvider);
            if (watch.watch(forwardAccessProvider) != access ||
                watch.watch(sessionProvider) != session ||
                !identical(watch.watch(connectionProvider), connection) ||
                connection.socketGeneration != generation) {
              final route = ModalRoute.of(ctx);
              WidgetsBinding.instance.addPostFrameCallback((_) {
                if (ctx.mounted && route?.isActive == true) {
                  Navigator.of(ctx).removeRoute(route!);
                }
              });
              return const SizedBox.shrink();
            }
            return AlertDialog(
              title: const Text('Профиль автора'),
              content: Row(
                mainAxisSize: MainAxisSize.min,
                children: [
                  Avatar(profile.author, radius: 24),
                  const SizedBox(width: 12),
                  Flexible(
                    child: Text(
                      profile.author,
                      style: Theme.of(ctx).textTheme.titleMedium,
                    ),
                  ),
                ],
              ),
              actions: [
                TextButton(
                  onPressed: () => Navigator.pop(ctx),
                  child: const Text('Закрыть'),
                ),
              ],
            );
          },
        ),
      );
    } catch (_) {
      if (context.mounted && valid()) {
        Toast.warning(context, 'Профиль недоступен.');
      }
    }
  }
}
