import 'package:flutter/material.dart';
import 'package:flutter_riverpod/flutter_riverpod.dart';

import '../../app/theme.dart';
import '../../media/media_playback.dart';
import '../../media/player/global_player.dart' show globalPlayerProvider;
import '../../widgets/action_hints.dart';
import '../../widgets/atlas_motion.dart';
import '../models.dart';
import 'music_actions.dart';

class VoiceMessageBubble extends ConsumerWidget {
  const VoiceMessageBubble({
    super.key,
    required this.message,
    required this.metadata,
  });

  final Message message;
  final MediaMessageMetadata metadata;

  @override
  Widget build(BuildContext context, WidgetRef ref) {
    final playback = ref.watch(
      mediaPlaybackProvider.select(
        (state) => state.id == message.id ? state : null,
      ),
    );
    final controller = ref.read(mediaPlaybackProvider.notifier);
    final phase = playback?.phase;
    final loading = phase == MediaPlaybackPhase.loading;
    final playing = phase == MediaPlaybackPhase.playing;
    final failed = phase == MediaPlaybackPhase.failed;
    final controls =
        playing ||
        phase == MediaPlaybackPhase.paused ||
        phase == MediaPlaybackPhase.complete;
    final duration = Duration(milliseconds: metadata.durationMs);
    final position = playback?.position ?? Duration.zero;
    final colors = GrchatColors.of(context);
    final rate = playback?.rate ?? 1;
    final buttonLabel = failed
        ? 'Повторить воспроизведение'
        : playing
        ? 'Приостановить голосовое сообщение'
        : 'Воспроизвести голосовое сообщение';
    return Container(
      constraints: const BoxConstraints(maxWidth: 320),
      margin: const EdgeInsets.symmetric(vertical: 4),
      padding: const EdgeInsets.fromLTRB(6, 6, 4, 6),
      decoration: BoxDecoration(
        color: colors.surface,
        borderRadius: BorderRadius.circular(GrchatRadius.composer),
        border: Border.all(color: colors.borderSubtle),
      ),
      child: Row(
        children: [
          if (loading)
            const SizedBox(
              width: 44,
              height: 44,
              child: Center(
                child: SizedBox.square(
                  dimension: 18,
                  child: CircularProgressIndicator(
                    strokeWidth: 2,
                    semanticsLabel: 'Загрузка голосового сообщения',
                  ),
                ),
              ),
            )
          else
            IconButton.filled(
              style: IconButton.styleFrom(
                fixedSize: const Size.square(44),
                backgroundColor: colors.accent,
                foregroundColor: colors.onAccent,
                padding: EdgeInsets.zero,
                tapTargetSize: MaterialTapTargetSize.shrinkWrap,
              ),
              onPressed: () {
                final file = message.mediaAttachment;
                if (file != null &&
                    (message.dmId != null || message.channelId != null)) {
                  ref.read(globalPlayerProvider.notifier).play(message, file);
                } else {
                  // Unscoped legacy notes have no safe source action.
                  controller.toggle(message);
                }
              },
              icon: Icon(
                failed
                    ? Icons.refresh
                    : playing
                    ? Icons.pause
                    : Icons.play_arrow,
              ),
              tooltip: buttonLabel,
            ).labelOnly,
          const SizedBox(width: 8),
          Expanded(
            child: Column(
              crossAxisAlignment: CrossAxisAlignment.start,
              mainAxisSize: MainAxisSize.min,
              children: [
                _VoiceWaveform(
                  samples: metadata.waveform,
                  position: position,
                  duration: duration,
                  onSeek: controls
                      ? (position) => controller.seek(message.id, position)
                      : null,
                ),
                Text(
                  failed
                      ? 'Не удалось воспроизвести'
                      : controls
                      ? '${_clock(position)} / ${_clock(duration)}'
                      : _clock(duration),
                  maxLines: 1,
                  overflow: TextOverflow.ellipsis,
                  style: TextStyle(
                    fontSize: 12,
                    color: failed ? colors.danger : colors.textSecondary,
                  ),
                ),
              ],
            ),
          ),
          SizedBox(
            width: 44,
            child: controls
                ? PopupMenuButton<double>(
                    popUpAnimationStyle: AtlasMotion.menu(context),
                    tooltip: 'Скорость воспроизведения',
                    initialValue: rate.toDouble(),
                    onSelected: (value) {
                      if ((message.dmId != null || message.channelId != null) &&
                          ref.read(globalPlayerProvider).current?.id ==
                              message.id) {
                        ref.read(globalPlayerProvider.notifier).setRate(value);
                      } else {
                        controller.speed(message.id, value);
                      }
                    },
                    itemBuilder: (_) => [
                      for (final option in MediaPlayback.rates)
                        PopupMenuItem(
                          value: option,
                          child: Text(_speedLabel(option)),
                        ),
                    ],
                    child: Padding(
                      padding: const EdgeInsets.symmetric(
                        horizontal: 4,
                        vertical: 12,
                      ),
                      child: Text(
                        _speedLabel(rate.toDouble()),
                        maxLines: 1,
                        softWrap: false,
                        style: TextStyle(fontSize: 12, color: colors.textMuted),
                      ),
                    ),
                  ).labelOnly
                : message.mediaAttachment != null &&
                      (message.dmId != null || message.channelId != null)
                ? MusicActions.message(
                    owner: message,
                    file: message.mediaAttachment!,
                    menuOnly: true,
                  )
                : null,
          ),
        ],
      ),
    );
  }
}

class _VoiceWaveform extends StatefulWidget {
  const _VoiceWaveform({
    required this.samples,
    required this.position,
    required this.duration,
    required this.onSeek,
  });

  final List<int> samples;
  final Duration position;
  final Duration duration;
  final ValueChanged<Duration>? onSeek;

  @override
  State<_VoiceWaveform> createState() => _VoiceWaveformState();
}

class _VoiceWaveformState extends State<_VoiceWaveform> {
  double? _scrub;

  @override
  void didUpdateWidget(_VoiceWaveform oldWidget) {
    super.didUpdateWidget(oldWidget);
    if (widget.onSeek == null) _scrub = null;
  }

  Duration _toPosition(double fraction) => Duration(
    milliseconds: (widget.duration.inMilliseconds * fraction).round(),
  );

  @override
  Widget build(BuildContext context) {
    final colors = GrchatColors.of(context);
    final fraction =
        _scrub ??
        (widget.position.inMilliseconds / widget.duration.inMilliseconds).clamp(
          0.0,
          1.0,
        );
    return SizedBox(
      height: 30,
      width: double.infinity,
      child: Stack(
        fit: StackFit.expand,
        children: [
          CustomPaint(
            painter: _Waveform(
              widget.samples,
              fraction,
              colors.accent,
              colors.textMuted.withValues(alpha: 0.75),
            ),
          ),
          if (widget.onSeek case final seek?)
            Semantics(
              label: 'Позиция воспроизведения',
              child: SliderTheme(
                data: SliderTheme.of(context).copyWith(
                  trackHeight: 0,
                  thumbShape: SliderComponentShape.noThumb,
                  overlayShape: SliderComponentShape.noOverlay,
                ),
                child: Slider(
                  value: fraction,
                  padding: EdgeInsets.zero,
                  semanticFormatterCallback: (value) =>
                      _clock(_toPosition(value)),
                  onChanged: (value) => setState(() => _scrub = value),
                  onChangeEnd: (value) {
                    setState(() => _scrub = null);
                    seek(_toPosition(value));
                  },
                ),
              ),
            ),
        ],
      ),
    );
  }
}

String _clock(Duration duration) {
  final seconds = duration.inSeconds.remainder(60).toString().padLeft(2, '0');
  return '${duration.inMinutes}:$seconds';
}

String _speedLabel(double rate) => '${rate.toString().replaceAll('.', ',')}×';

class _Waveform extends CustomPainter {
  const _Waveform(this.samples, this.fraction, this.played, this.unplayed);

  final List<int> samples;
  final double fraction;
  final Color played;
  final Color unplayed;

  @override
  void paint(Canvas canvas, Size size) {
    if (samples.isEmpty || size.isEmpty) return;
    final bars = (size.width / 3).floor().clamp(1, samples.length);
    final step = size.width / bars;
    final paint = Paint()
      ..strokeCap = StrokeCap.round
      ..strokeWidth = (step * 0.55).clamp(0.6, 3.0);
    final mid = size.height / 2;
    for (var index = 0; index < bars; index++) {
      final begin = index * samples.length ~/ bars;
      final end = (index + 1) * samples.length ~/ bars;
      var peak = 0;
      for (var sample = begin; sample < end; sample++) {
        if (samples[sample] > peak) peak = samples[sample];
      }
      final bin = index + 0.5;
      final half = (peak / 255 * (mid - 2)).clamp(0.5, mid);
      paint.color = bin / bars <= fraction ? played : unplayed;
      canvas.drawLine(
        Offset(bin * step, mid - half),
        Offset(bin * step, mid + half),
        paint,
      );
    }
  }

  @override
  bool shouldRepaint(_Waveform old) =>
      samples != old.samples ||
      fraction != old.fraction ||
      played != old.played ||
      unplayed != old.unplayed;
}
