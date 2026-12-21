import 'dart:async';

import 'package:flutter/material.dart';
import 'package:flutter_riverpod/flutter_riverpod.dart';

import '../../app/providers.dart';
import '../../app/theme.dart';
import '../../desktop/shell/player_panel.dart';
import '../../media/player/global_player.dart';
import '../../widgets/atlas_motion.dart';
import '../../widgets/toast.dart';
import '../home_state.dart';
import '../models.dart';

class PlayerLauncher extends ConsumerWidget {
  const PlayerLauncher({super.key});

  @override
  Widget build(BuildContext context, WidgetRef ref) => IconButton(
    key: const ValueKey('player.launcher'),
    tooltip: 'Музыка и очередь',
    onPressed: () => showPlayerPanel(context, ref),
    icon: const Icon(Icons.queue_music_rounded, size: 21),
  );
}

enum _MusicAction { play, enqueue, queue }

/// Keep the filename and the existing download action usable on compact
/// layouts. Voice controls already have a primary button in the bubble.
class MusicActions extends ConsumerWidget {
  const MusicActions.message({
    super.key,
    required Message owner,
    required this.file,
    this.menuOnly = false,
  }) : message = owner,
       scope = null,
       entry = null;

  MusicActions.index({
    super.key,
    required Scope parent,
    required AttachmentIndexEntry row,
  }) : message = null,
       file = row.attachment,
       scope = parent,
       entry = row,
       menuOnly = true;

  final Message? message;
  final Attachment file;
  final Scope? scope;
  final AttachmentIndexEntry? entry;
  final bool menuOnly;

  @override
  Widget build(BuildContext context, WidgetRef ref) {
    final session = ref.watch(sessionProvider.select((s) => s?.userId));
    if (session == null) return const SizedBox.shrink();
    final selected = ref.watch(
      globalPlayerProvider.select((p) {
        final current = p.current;
        final active =
            current?.fileId == file.fileId &&
            current?.messageId == (message?.id ?? entry?.messageId);
        return (
          phase: active ? p.phase : MediaPlaybackPhase.idle,
          busy: p.inCall,
        );
      }),
    );
    final (label, icon) = playerToggle(selected.phase);
    void act(_MusicAction action) {
      if (!context.mounted || ref.read(sessionProvider)?.userId != session) {
        return;
      }
      final player = ref.read(globalPlayerProvider.notifier);
      switch (action) {
        case _MusicAction.play:
          unawaited(
            message != null
                ? player.play(message!, file)
                : player.playIndex(scope!, entry!),
          );
        case _MusicAction.enqueue:
          final added = message != null
              ? player.enqueue(message!, file)
              : player.enqueueIndex(scope!, entry!);
          if (added) {
            Toast.show(context, 'Добавлено в очередь');
          } else {
            Toast.warning(
              context,
              'Проверьте доступ и тип записи. Повторно добавить её нельзя.',
            );
          }
        case _MusicAction.queue:
          unawaited(showPlayerPanel(context, ref));
      }
    }

    return Row(
      mainAxisSize: MainAxisSize.min,
      children: [
        if (!menuOnly)
          IconButton(
            key: ValueKey('music.play.${file.fileId}'),
            tooltip: label,
            color: GrchatColors.of(context).accent,
            onPressed: selected.busy ? null : () => act(_MusicAction.play),
            icon: Icon(icon, size: 22),
          ),
        SizedBox.square(
          dimension: 44,
          child: PopupMenuButton<_MusicAction>(
            popUpAnimationStyle: AtlasMotion.menu(context),
            key: ValueKey('music.menu.${file.fileId}'),
            tooltip: 'Действия с аудиозаписью',
            icon: Icon(
              menuOnly ? Icons.queue_music_rounded : Icons.more_horiz_rounded,
              size: 20,
            ),
            iconSize: 20,
            padding: EdgeInsets.zero,
            onSelected: act,
            itemBuilder: (_) => [
              if (menuOnly && message?.media == null)
                PopupMenuItem(
                  value: _MusicAction.play,
                  enabled: !selected.busy,
                  child: Text(label),
                ),
              const PopupMenuItem(
                value: _MusicAction.enqueue,
                child: Text('Добавить в очередь'),
              ),
              const PopupMenuItem(
                value: _MusicAction.queue,
                child: Text('Открыть плеер'),
              ),
            ],
          ),
        ),
      ],
    );
  }
}
