import '../../widgets/atlas_motion.dart';

import 'dart:math' as math;

import 'package:flutter/material.dart';

import '../../app/theme.dart';
import '../../media/media_edit.dart';

String formatMediaTime(Duration elapsed) {
  final seconds = elapsed.inSeconds;
  return '${seconds ~/ 60}:${(seconds % 60).toString().padLeft(2, '0')}';
}

/// The two input rows share media content, but seeking cannot move a trim
/// boundary. Standard sliders retain keyboard and accessibility support.
class MediaComposerTimeline extends StatelessWidget {
  const MediaComposerTimeline({
    super.key,
    required this.duration,
    required this.range,
    required this.position,
    required this.samples,
    required this.isVideo,
    required this.thumbnails,
    required this.onPositionChanged,
    required this.onPositionEnd,
    required this.showTrim,
    required this.onTrimStart,
    required this.onTrimChanged,
    required this.onTrimEnd,
  });

  final double duration;
  final RangeValues range;
  final double position;
  final List<int> samples;
  final bool isVideo;
  final Future<List<MediaEditThumbnail>>? thumbnails;
  final ValueChanged<double>? onPositionChanged;
  final ValueChanged<double> onPositionEnd;
  final bool showTrim;
  final ValueChanged<RangeValues> onTrimStart;
  final ValueChanged<RangeValues>? onTrimChanged;
  final ValueChanged<RangeValues> onTrimEnd;

  String _describeTime(double milliseconds) =>
      formatMediaTime(Duration(milliseconds: milliseconds.round()));

  @override
  Widget build(BuildContext context) {
    final colors = GrchatColors.of(context);
    final scrubber = SliderTheme(
      data: SliderTheme.of(context).copyWith(
        trackHeight: 0,
        showValueIndicator: ShowValueIndicator.never,
        thumbShape: const RoundSliderThumbShape(enabledThumbRadius: 4),
        overlayShape: const RoundSliderOverlayShape(overlayRadius: 8),
      ),
      child: Semantics(
        label: 'Позиция предпросмотра',
        child: Slider(
          value: position,
          max: duration,
          allowedInteraction: SliderInteraction.tapAndSlide,
          onChanged: onPositionChanged,
          onChangeEnd: onPositionEnd,
          semanticFormatterCallback: _describeTime,
          padding: const EdgeInsets.symmetric(horizontal: 8),
        ),
      ),
    );
    return SizedBox(
      height: 48,
      child: Stack(
        fit: StackFit.expand,
        children: [
          Positioned.fill(
            top: 3,
            bottom: 3,
            left: 8,
            right: 8,
            child: ClipRRect(
              borderRadius: BorderRadius.circular(4),
              child: ColoredBox(
                color: colors.bgChat,
                child: isVideo
                    ? _Filmstrip(thumbnails: thumbnails)
                    : MediaWaveform(samples: samples, color: colors.accent),
              ),
            ),
          ),
          Positioned.fill(
            top: 3,
            bottom: 3,
            left: 8,
            right: 8,
            child: IgnorePointer(
              child: CustomPaint(
                painter: _TimelineOverlay(
                  start: range.start / duration,
                  end: range.end / duration,
                  position: position / duration,
                  background: colors.bgChat,
                  marker: colors.textPrimary,
                ),
              ),
            ),
          ),
          if (showTrim)
            Column(
              children: [
                Expanded(
                  child: SliderTheme(
                    data: SliderTheme.of(context).copyWith(
                      trackHeight: 1,
                      activeTrackColor: colors.accent,
                      inactiveTrackColor: Colors.transparent,
                      showValueIndicator: ShowValueIndicator.never,
                      rangeThumbShape: const RoundRangeSliderThumbShape(
                        enabledThumbRadius: 6,
                      ),
                      overlayShape: const RoundSliderOverlayShape(
                        overlayRadius: 8,
                      ),
                    ),
                    child: Semantics(
                      label: 'Начало и конец обрезки',
                      child: RangeSlider(
                        values: range,
                        max: duration,
                        onChangeStart: onTrimStart,
                        onChanged: onTrimChanged,
                        onChangeEnd: onTrimEnd,
                        semanticFormatterCallback: _describeTime,
                        padding: const EdgeInsets.symmetric(horizontal: 8),
                      ),
                    ),
                  ),
                ),
                Expanded(child: scrubber),
              ],
            )
          else
            scrubber,
        ],
      ),
    );
  }
}

class _Filmstrip extends StatelessWidget {
  const _Filmstrip({required this.thumbnails});

  final Future<List<MediaEditThumbnail>>? thumbnails;

  @override
  Widget build(BuildContext context) => FutureBuilder<List<MediaEditThumbnail>>(
    future: thumbnails,
    builder: (context, snapshot) {
      final frames = snapshot.data;
      if (frames == null || frames.isEmpty) return const SizedBox.expand();
      return Row(
        crossAxisAlignment: CrossAxisAlignment.stretch,
        children: [
          for (final frame in frames)
            Expanded(
              child: Image.memory(
                frame.image.jpeg,
                fit: BoxFit.cover,
                filterQuality: FilterQuality.low,
                excludeFromSemantics: true,
                errorBuilder: (_, _, _) => const SizedBox.expand(),
              ),
            ),
        ],
      );
    },
  );
}

class _TimelineOverlay extends CustomPainter {
  const _TimelineOverlay({
    required this.start,
    required this.end,
    required this.position,
    required this.background,
    required this.marker,
  });

  final double start;
  final double end;
  final double position;
  final Color background;
  final Color marker;

  @override
  void paint(Canvas canvas, Size size) {
    final shade = Paint()..color = background.withValues(alpha: 0.7);
    canvas.drawRect(
      Rect.fromLTRB(0, 0, size.width * start, size.height),
      shade,
    );
    canvas.drawRect(
      Rect.fromLTRB(size.width * end, 0, size.width, size.height),
      shade,
    );
    final x = (size.width * position).clamp(0, size.width).toDouble();
    canvas.drawLine(
      Offset(x, 0),
      Offset(x, size.height),
      Paint()
        ..color = marker
        ..strokeWidth = 2,
    );
  }

  @override
  bool shouldRepaint(_TimelineOverlay oldDelegate) =>
      oldDelegate.start != start ||
      oldDelegate.end != end ||
      oldDelegate.position != position ||
      oldDelegate.background != background ||
      oldDelegate.marker != marker;
}

class MediaWaveform extends StatelessWidget {
  const MediaWaveform({super.key, required this.samples, required this.color});

  final List<int> samples;
  final Color color;

  @override
  Widget build(BuildContext context) => CustomPaint(
    painter: _WaveformPainter(samples, color),
    child: const SizedBox(height: 24),
  );
}

class LiveMediaWaveform extends StatefulWidget {
  const LiveMediaWaveform({
    super.key,
    required this.samples,
    required this.running,
    required this.color,
  });

  final List<({Duration at, int peak})> samples;
  final bool running;
  final Color color;

  @override
  State<LiveMediaWaveform> createState() => _LiveMediaWaveformState();
}

class _LiveMediaWaveformState extends State<LiveMediaWaveform>
    with SingleTickerProviderStateMixin {
  late final _animation = AnimationController(vsync: this, value: 1);
  Duration _interval = const Duration(milliseconds: 100);
  bool _reduceMotion = false;

  @override
  void didChangeDependencies() {
    super.didChangeDependencies();
    _reduceMotion = AtlasMotion.disabled(context);
    if (_reduceMotion) _animation.stop();
  }

  @override
  void didUpdateWidget(LiveMediaWaveform oldWidget) {
    super.didUpdateWidget(oldWidget);
    if (!widget.running || _reduceMotion) {
      _animation.value = 1;
      return;
    }
    final samples = widget.samples;
    if (samples.isEmpty ||
        samples.last.at == oldWidget.samples.lastOrNull?.at) {
      return;
    }
    if (samples.length >= 2) {
      final elapsed = samples.last.at - samples[samples.length - 2].at;
      _interval = Duration(milliseconds: elapsed.inMilliseconds.clamp(40, 250));
    }
    _animation.duration = _interval;
    _animation.forward(from: 0);
  }

  @override
  void dispose() {
    _animation.dispose();
    super.dispose();
  }

  @override
  Widget build(BuildContext context) => RepaintBoundary(
    child: ClipRect(
      child: CustomPaint(
        painter: _LiveWaveformPainter(
          widget.samples,
          widget.color,
          _interval,
          _animation,
          _reduceMotion,
        ),
        child: const SizedBox(height: 24),
      ),
    ),
  );
}

// Timing probe for the Windows Profile harness. No audio levels leave the painter.
void Function(int sampleUs)? waveformPaintProbe;

class _LiveWaveformPainter extends CustomPainter {
  _LiveWaveformPainter(
    this.samples,
    this.color,
    this.interval,
    this.animation,
    this.reduceMotion,
  ) : super(repaint: reduceMotion ? null : animation);

  final List<({Duration at, int peak})> samples;
  final Color color;
  final Duration interval;
  final Animation<double> animation;
  final bool reduceMotion;

  @override
  void paint(Canvas canvas, Size size) {
    if (samples.isEmpty) return;
    final progress = reduceMotion ? 1.0 : animation.value;
    final latest = samples.last.at.inMicroseconds;
    if (const bool.fromEnvironment('GRCHAT_PROFILE_CAPTURE')) {
      waveformPaintProbe?.call(latest);
    }
    // Resample measured peaks on a 70 ms presentation grid. Capture and
    // stored waveform bins keep their original sampling contract.
    const count = 66;
    const step = 70000;
    final spacing = size.width / count;
    final paint = Paint()
      ..color = color
      ..strokeCap = StrokeCap.round
      ..strokeWidth = math.min(2.0, spacing * .61);
    final head =
        latest -
        (reduceMotion ? 0 : (interval.inMicroseconds * (1 - progress)).round());
    int index = samples.length - 1;
    for (int col = 0; col < count; col++) {
      final at = head - col * step;
      while (index > 0 && samples[index].at.inMicroseconds > at) {
        index--;
      }
      final current = samples[index];
      final start = current.at.inMicroseconds;
      double peak = start <= at ? current.peak.toDouble() : 0;
      if (index + 1 < samples.length && start <= at) {
        final next = samples[index + 1];
        final duration = next.at.inMicroseconds - start;
        if (duration > 0) {
          peak = AtlasMotion.mix(
            peak,
            next.peak.toDouble(),
            ((at - start) / duration).clamp(0, 1),
          );
        }
      }
      final x = size.width - (col + .5) * spacing;
      final height = (1 + peak / 255 * (size.height - 2)) / 2;
      canvas.drawLine(
        Offset(x, size.height / 2 - height),
        Offset(x, size.height / 2 + height),
        paint,
      );
    }
  }

  @override
  bool shouldRepaint(_LiveWaveformPainter oldDelegate) =>
      oldDelegate.color != color ||
      oldDelegate.samples != samples ||
      oldDelegate.interval != interval ||
      oldDelegate.reduceMotion != reduceMotion;
}

class _WaveformPainter extends CustomPainter {
  const _WaveformPainter(this.samples, this.color);

  final List<int> samples;
  final Color color;

  @override
  void paint(Canvas canvas, Size size) {
    final count = math.min(samples.length, (size.width / 4).floor());
    if (count == 0) return;
    final step = size.width / count;
    final paint = Paint()
      ..color = color
      ..strokeCap = StrokeCap.round
      ..strokeWidth = math.min(2, step / 2);
    for (var index = 0; index < count; index++) {
      final level = samples[index * samples.length ~/ count] / 255;
      final height = (1 + level * (size.height - 2)) / 2;
      final x = (index + 0.5) * step;
      canvas.drawLine(
        Offset(x, size.height / 2 - height),
        Offset(x, size.height / 2 + height),
        paint,
      );
    }
  }

  @override
  bool shouldRepaint(_WaveformPainter oldDelegate) =>
      oldDelegate.color != color || oldDelegate.samples != samples;
}
