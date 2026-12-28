import 'dart:async';
import 'dart:io';

import 'package:file_picker/file_picker.dart';
import 'package:flutter/material.dart';
import 'package:flutter_riverpod/flutter_riverpod.dart';

import '../../app/providers.dart';
import '../../app/theme.dart';
import '../../chat/widgets/message_context.dart';
import '../../media/media_playback.dart';
import '../../media/player/global_player.dart';
import '../../widgets/atlas_motion.dart';

String playerTime(int value) {
  final seconds = value.clamp(0, 3599999);
  String pair(int n) => n.toString().padLeft(2, '0');
  return seconds >= 3600
      ? '${seconds ~/ 3600}:${pair(seconds ~/ 60 % 60)}:${pair(seconds % 60)}'
      : '${seconds ~/ 60}:${pair(seconds % 60)}';
}

(String, IconData) playerToggle(MediaPlaybackPhase phase) => switch (phase) {
  MediaPlaybackPhase.playing => ('Пауза', Icons.pause_rounded),
  MediaPlaybackPhase.loading => ('Отменить загрузку', Icons.stop_rounded),
  MediaPlaybackPhase.failed => (
    'Повторить воспроизведение',
    Icons.refresh_rounded,
  ),
  _ => ('Воспроизвести', Icons.play_arrow_rounded),
};

/// Use a ref outside the dialog for the asynchronous context fetch. The
/// dialog is already gone when the message route opens.
Future<void> showPlayerPanel(BuildContext context, WidgetRef ref) async {
  final account = ref.read(sessionProvider);
  if (account == null) return;
  final track = await showGeneralDialog<PlayerTrack>(
    barrierDismissible: true,
    transitionDuration: AtlasMotion.duration(context, 160),
    transitionBuilder: (context, animation, _, child) {
      final progress = AtlasMotion.disabled(context)
          ? 1.0
          : AtlasMotion.out.transform(animation.value);
      return Opacity(
        opacity: progress,
        child: Transform.scale(
          scale: .945 + .055 * progress,
          alignment: Alignment.topCenter,
          child: child,
        ),
      );
    },
    context: context,
    barrierLabel: 'Свернуть плеер',
    pageBuilder: (_, _, _) => const SafeArea(child: PlayerPanel()),
  );
  if (track == null ||
      !context.mounted ||
      ref.context.mounted == false ||
      ref.read(sessionProvider) != account ||
      track.isLocal) {
    return;
  }
  await showMessageContext(
    context,
    ref,
    messageId: track.messageId,
    dmId: track.dmId,
    channelId: track.channelId,
  );
}

class PlayerPanel extends ConsumerStatefulWidget {
  const PlayerPanel({super.key});
  @override
  ConsumerState<PlayerPanel> createState() => _PlayerPanelState();
}

class _PlayerPanelState extends ConsumerState<PlayerPanel> {
  String? _notice;
  bool _choosing = false;
  bool _opening = false;

  Future<void> _addFile() async {
    if (_choosing) return;
    final session = ref.read(sessionProvider);
    if (session == null) return;
    setState(() {
      _choosing = true;
      _notice = null;
    });
    try {
      final result = await FilePicker.pickFile(
        dialogTitle: 'Добавить музыку в очередь',
        type: FileType.custom,
        allowedExtensions: const ['mp3', 'm4a', 'wav', 'flac', 'ogg'],
      );
      if (!mounted || result == null || ref.read(sessionProvider) != session) {
        return;
      }
      final path = result.path;
      if (path == null ||
          !File(path).isAbsolute ||
          !ref.read(globalPlayerProvider.notifier).enqueueLocal(File(path))) {
        _notice = 'Запись уже добавлена или формат недоступен';
      }
    } catch (_) {
      if (mounted) _notice = 'Не удалось прочитать файл на устройстве';
    } finally {
      if (mounted) setState(() => _choosing = false);
    }
  }

  Future<void> _reveal() async {
    if (_opening) return;
    setState(() {
      _opening = true;
      _notice = null;
    });
    try {
      final ok = await ref
          .read(globalPlayerProvider.notifier)
          .openSource(
            reveal: (track) {
              if (mounted && ModalRoute.isCurrentOf(context) == true) {
                Navigator.pop(context, track);
              }
            },
          );
      if (mounted && !ok) _notice = 'Исходное сообщение недоступно';
    } finally {
      if (mounted) setState(() => _opening = false);
    }
  }

  @override
  Widget build(BuildContext context) {
    final colors = GrchatColors.of(context);
    if (ref.watch(sessionProvider.select((s) => s == null))) {
      return const SizedBox.shrink();
    }
    final selected = ref.watch(
      globalPlayerProvider.select(
        (p) => (
          track: p.current,
          queue: p.queue,
          index: p.index,
          open: p.canOpenSource,
          locked: p.inCall,
          error: p.error,
        ),
      ),
    );
    final player = ref.read(globalPlayerProvider.notifier);
    final track = selected.track;
    final notice = selected.error ?? _notice;
    final voice = track?.isVoice == true;
    final queue = selected.queue;
    return Dialog(
      key: const ValueKey('player.panel'),
      alignment: Alignment.topCenter,
      insetPadding: const EdgeInsets.symmetric(horizontal: 14, vertical: 12),
      shape: RoundedRectangleBorder(
        borderRadius: BorderRadius.circular(20),
        side: BorderSide(color: colors.borderSubtle),
      ),
      clipBehavior: Clip.antiAlias,
      backgroundColor: colors.surfaceElevated,
      child: IconButtonTheme(
        data: IconButtonThemeData(
          style: IconButton.styleFrom(
            minimumSize: const Size.square(44),
            visualDensity: VisualDensity.standard,
          ),
        ),
        child: ConstrainedBox(
          constraints: const BoxConstraints(maxWidth: 488, maxHeight: 624),
          child: Column(
            mainAxisSize: MainAxisSize.min,
            children: [
              Padding(
                padding: const EdgeInsets.fromLTRB(18, 8, 8, 4),
                child: Row(
                  children: [
                    Expanded(
                      child: Text(
                        voice ? 'Голосовые' : 'Музыка',
                        style: Theme.of(context).textTheme.titleMedium,
                        maxLines: 1,
                        overflow: TextOverflow.ellipsis,
                      ),
                    ),
                    if (!voice)
                      IconButton(
                        key: const ValueKey('player.add'),
                        tooltip: 'Добавить с устройства',
                        onPressed: _choosing ? null : _addFile,
                        icon: const Icon(
                          Icons.library_music_outlined,
                          size: 21,
                        ),
                      ),
                    if (queue.isNotEmpty || notice != null)
                      IconButton(
                        tooltip: 'Остановить и очистить очередь',
                        onPressed: () {
                          unawaited(player.stop());
                          Navigator.pop(context);
                        },
                        icon: const Icon(
                          Icons.playlist_remove_rounded,
                          size: 22,
                        ),
                      ),
                    IconButton(
                      key: const ValueKey('player.close'),
                      tooltip: 'Свернуть плеер',
                      onPressed: () => Navigator.pop(context),
                      icon: const Icon(Icons.close_rounded, size: 21),
                    ),
                  ],
                ),
              ),
              Flexible(
                child: CustomScrollView(
                  shrinkWrap: true,
                  slivers: [
                    if (track != null)
                      SliverToBoxAdapter(
                        child: Padding(
                          padding: const EdgeInsets.fromLTRB(18, 8, 18, 0),
                          child: Row(
                            children: [
                              Container(
                                height: 48,
                                width: 48,
                                decoration: BoxDecoration(
                                  color: colors.accentMuted,
                                  borderRadius: BorderRadius.circular(14),
                                ),
                                child: Icon(
                                  voice
                                      ? Icons.graphic_eq_rounded
                                      : Icons.music_note_rounded,
                                  color: colors.accent,
                                ),
                              ),
                              const SizedBox(width: 12),
                              Expanded(
                                child: Column(
                                  crossAxisAlignment: CrossAxisAlignment.start,
                                  children: [
                                    Text(
                                      track.title,
                                      style: Theme.of(context)
                                          .textTheme
                                          .titleSmall,
                                      maxLines: 2,
                                      overflow: TextOverflow.ellipsis,
                                    ),
                                    if (track.sourceTitle.isNotEmpty)
                                      Text(
                                        track.sourceTitle,
                                        style: TextStyle(
                                          color: colors.textSecondary,
                                          fontSize: 13,
                                        ),
                                        maxLines: 1,
                                        overflow: TextOverflow.ellipsis,
                                      ),
                                  ],
                                ),
                              ),
                              if (selected.open)
                                IconButton(
                                  tooltip: 'К исходному сообщению',
                                  key: const ValueKey('player.reveal'),
                                  onPressed: _opening ? null : _reveal,
                                  icon: const Icon(
                                    Icons.open_in_new_rounded,
                                    size: 19,
                                  ),
                                ),
                            ],
                          ),
                        ),
                      ),
                    if (notice != null || selected.locked)
                      SliverToBoxAdapter(
                        child: Padding(
                          padding: const EdgeInsets.fromLTRB(18, 12, 18, 0),
                          child: Semantics(
                            liveRegion: true,
                            child: Text(
                              selected.locked
                                  ? 'Воспроизведение приостановлено на время звонка'
                                  : notice!,
                              style: TextStyle(
                                color: selected.locked
                                    ? colors.textSecondary
                                    : colors.danger,
                              ),
                            ),
                          ),
                        ),
                      ),
                    if (track != null) ...[
                      SliverToBoxAdapter(
                        child: _SeekLine(key: ValueKey(track.id)),
                      ),
                      SliverToBoxAdapter(
                        child: _PlaybackControls(voice: voice),
                      ),
                    ],
                    if (queue.isEmpty)
                      SliverToBoxAdapter(
                        child: Padding(
                          padding: const EdgeInsets.fromLTRB(18, 16, 18, 30),
                          child: Text(
                            'Добавьте музыку с устройства или из переписки. Воспроизведение начнётся по вашей команде.',
                            style: TextStyle(color: colors.textSecondary),
                          ),
                        ),
                      )
                    else ...[
                      SliverToBoxAdapter(
                        child: Padding(
                          padding: const EdgeInsets.fromLTRB(18, 12, 18, 8),
                          child: Text(
                            'Очередь · ${queue.length}',
                            style: Theme.of(context).textTheme.titleSmall,
                          ),
                        ),
                      ),
                      SliverList.builder(
                        itemCount: queue.length,
                        itemBuilder: (_, index) => _TrackRow(
                          key: ValueKey(queue[index].id),
                          track: queue[index],
                          index: index,
                          current: index == selected.index,
                          count: queue.length,
                          locked: selected.locked,
                        ),
                      ),
                    ],
                    const SliverToBoxAdapter(child: SizedBox(height: 12)),
                  ],
                ),
              ),
            ],
          ),
        ),
      ),
    );
  }
}

class _SeekLine extends ConsumerStatefulWidget {
  const _SeekLine({super.key});
  @override
  ConsumerState<_SeekLine> createState() => _SeekLineState();
}

class _SeekLineState extends ConsumerState<_SeekLine> {
  double? _scrub;
  @override
  Widget build(BuildContext context) {
    final colors = GrchatColors.of(context);
    final (position, duration, loading, locked) = ref.watch(
      globalPlayerProvider.select(
        (p) => (
          p.position.inMilliseconds,
          p.duration.inMilliseconds,
          p.phase == MediaPlaybackPhase.loading,
          p.inCall,
        ),
      ),
    );
    final canSeek = duration > 0 && !loading && !locked;
    final value = (_scrub ?? position.toDouble()).clamp(0, duration).toDouble();
    return Padding(
      padding: const EdgeInsets.symmetric(horizontal: 20),
      child: Column(
        children: [
          if (loading)
            const SizedBox(
              height: 44,
              child: Center(child: LinearProgressIndicator()),
            )
          else
            Semantics(
              label: 'Позиция в записи',
              child: Slider(
                key: const ValueKey('player.seek'),
                padding: const EdgeInsets.symmetric(vertical: 12),
                value: value,
                max: duration > 0 ? duration.toDouble() : 1,
                semanticFormatterCallback: (v) => playerTime(v ~/ 1000),
                onChanged: canSeek ? (v) => setState(() => _scrub = v) : null,
                onChangeEnd: canSeek
                    ? (v) {
                        setState(() => _scrub = null);
                        unawaited(
                          ref
                              .read(globalPlayerProvider.notifier)
                              .seek(Duration(milliseconds: v.round())),
                        );
                      }
                    : null,
              ),
            ),
          DefaultTextStyle(
            style: TextStyle(
              fontSize: 12,
              color: colors.textSecondary,
              fontFeatures: const [FontFeature.tabularFigures()],
            ),
            child: Row(
              mainAxisAlignment: MainAxisAlignment.spaceBetween,
              children: [
                Text(playerTime(value ~/ 1000)),
                Text(playerTime(duration ~/ 1000)),
              ],
            ),
          ),
        ],
      ),
    );
  }
}

class _PlaybackControls extends ConsumerWidget {
  const _PlaybackControls({required this.voice});
  final bool voice;

  @override
  Widget build(BuildContext context, WidgetRef ref) {
    final colors = GrchatColors.of(context);
    final state = ref.watch(
      globalPlayerProvider.select(
        (p) => (
          phase: p.phase,
          repeat: p.repeat,
          shuffle: p.shuffled,
          count: p.queue.length,
          previous: p.canPrevious,
          next: p.canNext,
          rate: p.rate,
          volume: p.volume,
          locked: p.inCall,
        ),
      ),
    );
    final player = ref.read(globalPlayerProvider.notifier);
    final (label, icon) = playerToggle(state.phase);
    final repeat = switch (state.repeat) {
      PlayerRepeat.off => 'Повтор выключен',
      PlayerRepeat.one => 'Повтор записи',
      PlayerRepeat.all => 'Повтор очереди',
    };
    return Column(
      children: [
        Wrap(
          alignment: WrapAlignment.center,
          crossAxisAlignment: WrapCrossAlignment.center,
          children: [
            if (!voice)
              AtlasInteraction(
                child: IconButton(
                  tooltip: state.shuffle
                      ? 'Вернуть исходный порядок'
                      : 'Перемешать',
                  isSelected: state.shuffle,
                  onPressed: state.count > 1 ? player.toggleShuffle : null,
                  icon: AtlasPart(
                    ms: 155,
                    scale: 1.04,
                    press: .91,
                    child: Icon(
                      Icons.shuffle_rounded,
                      color: state.shuffle ? colors.accent : null,
                      size: 20,
                    ),
                  ),
                ),
              ),
            IconButton(
              tooltip: 'Предыдущая запись',
              onPressed: state.previous ? player.previous : null,
              icon: const Icon(Icons.skip_previous_rounded),
            ),
            AtlasInteraction(
              child: IconButton.filled(
                key: const ValueKey('player.toggle'),
                tooltip: label,
                onPressed: state.locked ? null : player.toggle,
                style: IconButton.styleFrom(minimumSize: const Size.square(48)),
                icon: AtlasPart(
                  ms: 155,
                  scale: 1.04,
                  press: .92,
                  child: Icon(icon, size: 27),
                ),
              ),
            ),
            IconButton(
              tooltip: 'Следующая запись',
              onPressed: state.next ? player.next : null,
              icon: const Icon(Icons.skip_next_rounded),
            ),
            if (!voice)
              AtlasInteraction(
                child: IconButton(
                  tooltip: repeat,
                  onPressed: player.cycleRepeat,
                  isSelected: state.repeat != PlayerRepeat.off,
                  icon: AtlasPart(
                    ms: 155,
                    scale: 1.04,
                    press: .91,
                    child: Icon(
                      state.repeat == PlayerRepeat.one
                          ? Icons.repeat_one_rounded
                          : Icons.repeat_rounded,
                      color: state.repeat == PlayerRepeat.off
                          ? null
                          : colors.accent,
                      size: 20,
                    ),
                  ),
                ),
              ),
          ],
        ),
        Padding(
          padding: const EdgeInsets.fromLTRB(14, 4, 14, 0),
          child: Row(
            children: [
              IconButton(
                tooltip: state.volume == 0 ? 'Включить звук' : 'Выключить звук',
                onPressed: player.toggleMute,
                icon: Icon(
                  state.volume == 0
                      ? Icons.volume_off_rounded
                      : Icons.volume_up_outlined,
                  size: 21,
                ),
              ),
              Expanded(
                child: Semantics(
                  label: 'Громкость',
                  child: Slider(
                    key: const ValueKey('player.volume'),
                    value: state.volume,
                    onChanged: player.setVolume,
                    semanticFormatterCallback: (v) => '${(v * 100).round()}%',
                  ),
                ),
              ),
              if (voice)
                PopupMenuButton<double>(
                  popUpAnimationStyle: AtlasMotion.menu(context),
                  tooltip: 'Скорость воспроизведения',
                  initialValue: state.rate,
                  itemBuilder: (_) => [
                    for (final rate in MediaPlayback.rates)
                      PopupMenuItem(value: rate, child: Text('$rate×')),
                  ],
                  onSelected: player.setRate,
                  child: Padding(
                    padding: const EdgeInsets.all(12),
                    child: Text(
                      '${state.rate}×',
                      style: TextStyle(color: colors.accent),
                    ),
                  ),
                ),
            ],
          ),
        ),
      ],
    );
  }
}

enum _QueueAction { up, down, remove }

class _TrackRow extends ConsumerWidget {
  const _TrackRow({
    super.key,
    required this.track,
    required this.index,
    required this.current,
    required this.count,
    required this.locked,
  });

  final PlayerTrack track;
  final int index;
  final int count;
  final bool current;
  final bool locked;

  @override
  Widget build(BuildContext context, WidgetRef ref) {
    final colors = GrchatColors.of(context);
    final player = ref.read(globalPlayerProvider.notifier);

    // Re-resolve by identity after a popup. Revocations and discovery can
    // change queue order while the menu is open.
    int locate() => ref.read(globalPlayerProvider).queue.indexOf(track);
    return Padding(
      padding: const EdgeInsets.symmetric(horizontal: 10, vertical: 1),
      child: Material(
        borderRadius: BorderRadius.circular(10),
        color: current ? colors.surfaceSelected : Colors.transparent,
        child: ListTile(
          minTileHeight: 52,
          contentPadding: const EdgeInsets.only(left: 12, right: 2),
          leading: SizedBox(
            width: 24,
            child: Center(
              child: current
                  ? Icon(
                      Icons.graphic_eq_rounded,
                      size: 19,
                      color: colors.accent,
                    )
                  : FittedBox(
                      fit: BoxFit.scaleDown,
                      child: Text(
                        '${index + 1}',
                        style: TextStyle(color: colors.textSecondary),
                      ),
                    ),
            ),
          ),
          selected: current,
          title: Text(
            track.title,
            maxLines: 1,
            overflow: TextOverflow.ellipsis,
            style: TextStyle(
              fontSize: 14,
              color: current ? colors.accent : colors.textPrimary,
            ),
          ),
          subtitle: Text(
            track.sourceTitle,
            maxLines: 1,
            overflow: TextOverflow.ellipsis,
            style: TextStyle(fontSize: 12, color: colors.textSecondary),
          ),
          onTap: locked
              ? null
              : () {
                  final at = locate();
                  if (at >= 0) {
                    unawaited(
                      at == ref.read(globalPlayerProvider).index
                          ? player.toggle()
                          : player.playAt(at),
                    );
                  }
                },
          trailing: PopupMenuButton<_QueueAction>(
            popUpAnimationStyle: AtlasMotion.menu(context),
            tooltip: 'Действия с записью',
            icon: const Icon(Icons.more_horiz_rounded),
            itemBuilder: (_) => [
              if (index > 0)
                const PopupMenuItem(
                  value: _QueueAction.up,
                  child: Text('Переместить выше'),
                ),
              if (index + 1 < count)
                const PopupMenuItem(
                  value: _QueueAction.down,
                  child: Text('Переместить ниже'),
                ),
              const PopupMenuItem(
                value: _QueueAction.remove,
                child: Text('Убрать из очереди'),
              ),
            ],
            onSelected: (action) {
              if (!context.mounted) return;
              final at = locate();
              if (at < 0) return;
              switch (action) {
                case _QueueAction.up:
                  player.move(at, at - 1);
                case _QueueAction.down:
                  player.move(at, at + 1);
                case _QueueAction.remove:
                  unawaited(player.removeAt(at));
              }
            },
          ),
        ),
      ),
    );
  }
}
