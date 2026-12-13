import 'dart:async';
import 'dart:math' as math;

import 'package:flutter/material.dart';
import 'package:flutter/services.dart';
import 'package:flutter/gestures.dart' show EagerGestureRecognizer;
import 'package:flutter/rendering.dart'
    show MatrixUtils, RenderAbstractViewport;
import 'package:flutter_riverpod/flutter_riverpod.dart';
import 'package:video_player/video_player.dart';

import '../../widgets/action_hints.dart';
import '../../app/theme.dart';
import '../../media/media_playback.dart';
import '../../media/video_note_previews.dart';
import '../models.dart';

/// Attaches a circular viewport to the existing decoder. Resizing keeps the
/// same controller, playback cursor and volume.
class CircularVideoViewport extends StatelessWidget {
  const CircularVideoViewport({
    super.key,
    required this.controller,
    required this.diameter,
  });

  final VideoPlayerController controller;
  final double diameter;

  @override
  Widget build(BuildContext context) {
    final source = controller.value.size;
    return SizedBox.square(
      dimension: diameter,
      child: ClipOval(
        child: ColoredBox(
          color: Colors.black,
          child: source.isEmpty
              ? const SizedBox.expand()
              : FittedBox(
                  fit: BoxFit.cover,
                  child: SizedBox(
                    width: source.width,
                    height: source.height,
                    child: VideoPlayer(controller),
                  ),
                ),
        ),
      ),
    );
  }
}

class VideoNoteMessageBubble extends ConsumerStatefulWidget {
  const VideoNoteMessageBubble({
    super.key,
    required this.message,
    required this.metadata,
  });

  final Message message;
  final MediaMessageMetadata metadata;

  @override
  ConsumerState<VideoNoteMessageBubble> createState() =>
      _VideoNoteMessageBubbleState();
}

class _VideoNoteMessageBubbleState
    extends ConsumerState<VideoNoteMessageBubble> {
  late final MediaPlayback _playback;
  late final VideoNotePreviewPool _previews;
  late final AppLifecycleListener _lifecycle;
  final _circle = GlobalKey();
  ScrollPosition? _scroll;
  List<Uint8List> _frames = const [];
  bool _requestedPreview = false;
  bool _visibilityScheduled = false;
  bool _routeVisible = true;
  bool _reduceMotion = false;

  @override
  void initState() {
    super.initState();
    _playback = ref.read(mediaPlaybackProvider.notifier);
    _previews = ref.read(videoNotePreviewPoolProvider);
    _lifecycle = AppLifecycleListener(
      onStateChange: (state) {
        if (state == AppLifecycleState.resumed) {
          _scheduleVisibility();
        } else {
          _leavePreview();
          unawaited(_playback.pauseMessage(widget.message.id));
        }
      },
    );
  }

  @override
  void didChangeDependencies() {
    super.didChangeDependencies();
    final position = Scrollable.maybeOf(context)?.position;
    if (position == _scroll) return;
    _scroll?.removeListener(_scheduleVisibility);
    _scroll = position;
    _scroll?.addListener(_scheduleVisibility);
  }

  @override
  void didUpdateWidget(covariant VideoNoteMessageBubble oldWidget) {
    super.didUpdateWidget(oldWidget);
    if (oldWidget.message.id == widget.message.id &&
        oldWidget.metadata.sha256 == widget.metadata.sha256) {
      return;
    }
    _previews.hide(this);
    _requestedPreview = false;
    _frames = const [];
    final oldId = oldWidget.message.id;
    scheduleMicrotask(() => unawaited(_playback.stopMessage(oldId)));
  }

  @override
  void dispose() {
    _lifecycle.dispose();
    _scroll?.removeListener(_scheduleVisibility);
    _previews.hide(this);
    final id = widget.message.id;
    // Keep the player alive until the viewport leaves the widget tree.
    scheduleMicrotask(() => unawaited(_playback.stopMessage(id)));
    super.dispose();
  }

  void _scheduleVisibility() {
    if (_visibilityScheduled) return;
    _visibilityScheduled = true;
    WidgetsBinding.instance.addPostFrameCallback((_) {
      _visibilityScheduled = false;
      if (mounted) _syncVisibility();
    });
    WidgetsBinding.instance.ensureVisualUpdate();
  }

  bool _isOnScreen() {
    final lifecycle = WidgetsBinding.instance.lifecycleState;
    if (lifecycle != null && lifecycle != AppLifecycleState.resumed) {
      return false;
    }
    if (!_routeVisible) return false;
    final box = _circle.currentContext?.findRenderObject();
    if (box is! RenderBox || !box.attached || !box.hasSize) return false;
    final bounds = box.paintBounds;
    for (
      RenderObject? parent = RenderAbstractViewport.maybeOf(box);
      parent != null;
      parent = RenderAbstractViewport.maybeOf(parent.parent)
    ) {
      final inViewport = MatrixUtils.transformRect(
        box.getTransformTo(parent),
        bounds,
      );
      if (!inViewport.overlaps(parent.paintBounds)) return false;
    }
    final inWindow = MatrixUtils.transformRect(
      box.getTransformTo(null),
      bounds,
    );
    return inWindow.overlaps(Offset.zero & MediaQuery.sizeOf(context));
  }

  void _syncVisibility() {
    final message = widget.message;
    final playback = ref.read(mediaPlaybackProvider);
    final phase = playback.id == message.id ? playback.phase : null;
    final visible = _isOnScreen();
    if (phase == MediaPlaybackPhase.complete) {
      unawaited(_playback.stopMessage(message.id));
    } else if (!visible &&
        (phase == MediaPlaybackPhase.loading ||
            phase == MediaPlaybackPhase.playing)) {
      unawaited(_playback.pauseMessage(message.id));
    }
    final preview =
        visible &&
        !_reduceMotion &&
        (phase == null ||
            phase == MediaPlaybackPhase.idle ||
            phase == MediaPlaybackPhase.complete);
    if (!preview) {
      _leavePreview();
    } else if (!_requestedPreview) {
      _requestedPreview = true;
      final load = ref.read(videoNotePreviewLoaderProvider);
      _previews.show(
        this,
        load: (cancelled) => load(message, cancelled),
        display: (frames) {
          if (mounted && _requestedPreview) setState(() => _frames = frames);
        },
      );
    }
  }

  void _leavePreview() {
    if (!_requestedPreview) return;
    _requestedPreview = false;
    _previews.hide(this);
    if (_frames.isNotEmpty) setState(() => _frames = const []);
  }

  @override
  Widget build(BuildContext context) {
    final id = widget.message.id;
    final state = ref.watch(
      mediaPlaybackProvider.select((state) => state.id == id ? state : null),
    );
    // Subscribe to route changes and recheck after layout on resize or playback.
    _routeVisible =
        ModalRoute.isCurrentOf(context) != false &&
        TickerMode.valuesOf(context).enabled;
    _reduceMotion = MediaQuery.disableAnimationsOf(context);
    _scheduleVisibility();
    final phase = state?.phase ?? MediaPlaybackPhase.idle;
    final pending = phase == MediaPlaybackPhase.loading;
    final playing = phase == MediaPlaybackPhase.playing;
    final failed = phase == MediaPlaybackPhase.failed;
    final active = playing || phase == MediaPlaybackPhase.paused;
    final controller = active ? state?.videoController : null;
    final duration = Duration(milliseconds: widget.metadata.durationMs);
    final position = state?.position ?? Duration.zero;
    final colors = GrchatColors.of(context);
    final thumbnail = widget.metadata.thumbnail;
    final placeholder = DecoratedBox(
      decoration: BoxDecoration(
        color: colors.surfaceElevated,
        shape: BoxShape.circle,
        border: Border.all(color: colors.borderSubtle),
      ),
      child: const SizedBox.expand(),
    );
    final Widget poster = thumbnail == null
        ? placeholder
        : Image.memory(
            thumbnail.jpeg,
            key: const ValueKey('video-note-thumbnail'),
            fit: BoxFit.cover,
            excludeFromSemantics: true,
            frameBuilder: (context, child, frame, sync) =>
                frame != null || sync ? child : placeholder,
            errorBuilder: (context, error, stackTrace) => placeholder,
          );

    return LayoutBuilder(
      builder: (context, constraints) {
        final compact = math.min(
          constraints.maxWidth,
          constraints.maxWidth < 240 ? 160.0 : 184.0,
        );
        final diameter = active
            ? math.min(constraints.maxWidth, compact * 1.45)
            : compact;
        final progress =
            (position.inMilliseconds / math.max(1, duration.inMilliseconds))
                .clamp(0.0, 1.0);
        final animations = !_reduceMotion;
        final tooltip = failed
            ? 'Повторить воспроизведение видеосообщения'
            : playing
            ? 'Приостановить видеосообщение'
            : 'Воспроизвести видеосообщение';
        final VoidCallback toggle = playing
            ? () => unawaited(_playback.pauseMessage(id))
            : () => unawaited(_playback.toggle(widget.message));
        return Padding(
          padding: const EdgeInsets.symmetric(vertical: 5),
          child: Column(
            crossAxisAlignment: CrossAxisAlignment.start,
            mainAxisSize: MainAxisSize.min,
            children: [
              TweenAnimationBuilder<double>(
                tween: Tween(end: diameter),
                duration: animations
                    ? const Duration(milliseconds: 220)
                    : Duration.zero,
                curve: Curves.easeInOutCubic,
                builder: (context, size, _) => KeyedSubtree(
                  key: _circle,
                  child: SizedBox.square(
                    key: const ValueKey('video-note-circle'),
                    dimension: math.min(size, constraints.maxWidth),
                    child: Stack(
                      alignment: Alignment.center,
                      children: [
                        if (controller != null)
                          CircularVideoViewport(
                            controller: controller,
                            diameter: size,
                          )
                        else
                          Positioned.fill(
                            child: ClipOval(
                              child: _frames.isEmpty || pending
                                  ? poster
                                  : _LoopPreview(
                                      frames: _frames,
                                      poster: poster,
                                    ),
                            ),
                          ),
                        if (pending)
                          const Positioned.fill(
                            child: CircularProgressIndicator(
                              semanticsLabel: 'Загрузка видеосообщения',
                            ),
                          ),
                        if (!pending) ...[
                          Positioned.fill(
                            child: MouseRegion(
                              cursor: SystemMouseCursors.click,
                              child: GestureDetector(
                                excludeFromSemantics: true,
                                onTap: toggle,
                              ),
                            ),
                          ),
                          if (controller != null && duration > Duration.zero)
                            Positioned.fill(
                              child: _VideoNoteSeek(
                                key: ValueKey(id),
                                duration: duration,
                                progress: progress,
                                playing: playing,
                                onSeek: (position) =>
                                    _playback.seek(id, position),
                              ),
                            ),
                          IconButton.filled(
                            key: const ValueKey('timeline.center'),
                            style: IconButton.styleFrom(
                              backgroundColor: Colors.black.withValues(
                                alpha: .64,
                              ),
                              foregroundColor: Colors.white,
                              fixedSize: const Size.square(38),
                              padding: EdgeInsets.zero,
                              tapTargetSize: MaterialTapTargetSize.shrinkWrap,
                            ),
                            onPressed: toggle,
                            tooltip: tooltip,
                            iconSize: 20,
                            icon: Icon(
                              failed
                                  ? Icons.refresh
                                  : playing
                                  ? Icons.pause
                                  : Icons.play_arrow,
                            ),
                          ).labelOnly,
                        ],
                      ],
                    ),
                  ),
                ),
              ),
              const SizedBox(height: 3),
              Wrap(
                crossAxisAlignment: WrapCrossAlignment.center,
                spacing: 4,
                children: [
                  Padding(
                    padding: const EdgeInsets.symmetric(horizontal: 4),
                    child: Text(
                      failed
                          ? 'Не удалось воспроизвести'
                          : active
                          ? '${_clock(position)} / ${_clock(duration)}'
                          : _clock(duration),
                      style: TextStyle(
                        fontSize: 12,
                        color: failed ? colors.danger : colors.textMuted,
                      ),
                    ),
                  ),
                  if (controller != null)
                    IconButton(
                      style: _compactVideoAction,
                      onPressed: () => _playback.toggleMute(id),
                      tooltip: state!.muted
                          ? 'Включить звук'
                          : 'Выключить звук',
                      icon: Icon(
                        state.muted ? Icons.volume_off : Icons.volume_up,
                      ),
                    ).labelOnly,
                ],
              ),
            ],
          ),
        );
      },
    );
  }
}

class _VideoNoteSeek extends StatefulWidget {
  const _VideoNoteSeek({
    super.key,
    required this.duration,
    required this.progress,
    required this.onSeek,
    required this.playing,
  });

  final Duration duration;
  final double progress;
  final bool playing;
  final Future<void> Function(Duration) onSeek;

  @override
  State<_VideoNoteSeek> createState() => _VideoNoteSeekState();
}

class _VideoNoteSeekState extends State<_VideoNoteSeek> {
  double? _scrub, _next;
  int? _pointer;
  bool _busy = false, _hover = false, _focused = false;
  final _focus = FocusNode();
  @override
  void dispose() {
    _focus.dispose();
    super.dispose();
  }

  Duration _positionAt(double f) =>
      Duration(microseconds: (widget.duration.inMicroseconds * f).round());
  void _update(double f) {
    setState(() => _scrub = _next = f.clamp(0.0, 1.0));
    if (!_busy) unawaited(_drain());
  }

  Future<void> _drain() async {
    _busy = true;
    try {
      while (mounted && _next != null) {
        final goal = _next!;
        _next = null;
        await widget.onSeek(_positionAt(goal));
      }
    } finally {
      _busy = false;
      if (mounted && _pointer == null) setState(() => _scrub = null);
    }
  }

  void _end(PointerEvent e) {
    if (e.pointer != _pointer) return;
    setState(() {
      _pointer = null;
      if (!_busy) _scrub = null;
    });
  }

  @override
  Widget build(BuildContext context) {
    final f = _scrub ?? widget.progress;
    final strong = _hover || _focused || !widget.playing || _pointer != null;
    void step(int direction) =>
        _update(f + direction * 1000 / widget.duration.inMilliseconds);
    return LayoutBuilder(
      builder: (context, box) {
        final center = box.biggest.center(Offset.zero);
        void move(PointerEvent e, {bool initial = false}) {
          if (e.pointer != _pointer) return;
          final d = e.localPosition - center;
          if (d.distance < center.dx * .48) return;
          _update(circularSeekFraction(d, initial ? null : _scrub));
        }

        return Semantics(
          label: 'Перемотка видеосообщения',
          increasedValue: _clock(
            _positionAt(
              (f + 1000 / widget.duration.inMilliseconds).clamp(0, 1),
            ),
          ),
          decreasedValue: _clock(
            _positionAt(
              (f - 1000 / widget.duration.inMilliseconds).clamp(0, 1),
            ),
          ),
          value: '${_clock(_positionAt(f))} из ${_clock(widget.duration)}',
          onIncrease: () => step(1),
          onDecrease: () => step(-1),
          child: Focus(
            focusNode: _focus,
            onFocusChange: (v) => setState(() => _focused = v),
            onKeyEvent: (_, e) {
              if (e is KeyUpEvent) return KeyEventResult.ignored;
              if (e.logicalKey == LogicalKeyboardKey.arrowRight) {
                step(1);
              } else if (e.logicalKey == LogicalKeyboardKey.arrowLeft) {
                step(-1);
              } else if (e.logicalKey == LogicalKeyboardKey.home) {
                _update(0);
              } else if (e.logicalKey == LogicalKeyboardKey.end) {
                _update(1);
              } else {
                return KeyEventResult.ignored;
              }
              return KeyEventResult.handled;
            },
            child: MouseRegion(
              opaque: false,
              hitTestBehavior: HitTestBehavior.deferToChild,
              cursor: SystemMouseCursors.click,
              onEnter: (_) => setState(() => _hover = true),
              onExit: (_) => setState(() => _hover = false),
              child: Listener(
                onPointerDown: (e) {
                  if (_pointer != null || e.buttons != 1) return;
                  _pointer = e.pointer;
                  _focus.requestFocus();
                  move(e, initial: true);
                },
                onPointerMove: move,
                onPointerCancel: _end,
                onPointerUp: _end,
                child: RawGestureDetector(
                  behavior: HitTestBehavior.deferToChild,
                  gestures: {
                    EagerGestureRecognizer:
                        GestureRecognizerFactoryWithHandlers<
                          EagerGestureRecognizer
                        >(EagerGestureRecognizer.new, (_) {}),
                  },
                  child: TweenAnimationBuilder<double>(
                    tween: Tween(end: strong ? 1.0 : .66),
                    duration: MediaQuery.disableAnimationsOf(context)
                        ? Duration.zero
                        : const Duration(milliseconds: 140),
                    builder: (context, alpha, _) =>
                        TweenAnimationBuilder<double>(
                          tween: Tween(end: f),
                          duration:
                              _scrub != null ||
                                  !widget.playing ||
                                  MediaQuery.disableAnimationsOf(context)
                              ? Duration.zero
                              : const Duration(milliseconds: 95),
                          builder: (context, value, _) => CustomPaint(
                            key: const ValueKey('timeline.ring'),
                            painter: _RingPainter(
                              center,
                              value,
                              alpha,
                              GrchatColors.of(context).accent,
                            ),
                          ),
                        ),
                  ),
                ),
              ),
            ),
          ),
        );
      },
    );
  }
}

double circularSeekFraction(Offset d, double? previous) {
  final next = (math.atan2(d.dx, -d.dy) / (2 * math.pi) + 1) % 1;
  if (previous != null) {
    if (previous > .8 && next < .2) return 1;
    if (previous < .2 && next > .8) return 0;
  }
  return next;
}

class _RingPainter extends CustomPainter {
  const _RingPainter(this.center, this.value, this.alpha, this.accent);
  final Offset center;
  final double value, alpha;
  final Color accent;
  @override
  bool hitTest(Offset p) {
    final distance = (p - center).distance;
    return distance >= math.max(22, center.dx - 28) &&
        distance <= center.dx + 1;
  }

  @override
  void paint(Canvas canvas, Size size) {
    final radius = math.max(0.0, center.dx - 10);
    final bounds = Rect.fromCircle(center: center, radius: radius);
    final pen = Paint()
      ..style = PaintingStyle.stroke
      ..strokeCap = StrokeCap.round;
    canvas.drawCircle(
      center,
      radius,
      pen
        ..color = Colors.black.withValues(alpha: .58 * alpha)
        ..strokeWidth = 6,
    );
    canvas.drawCircle(
      center,
      radius,
      pen
        ..color = Colors.white.withValues(alpha: .46 * alpha)
        ..strokeWidth = 3,
    );
    final angle = math.pi * 2 * value;
    canvas.drawArc(
      bounds,
      -math.pi / 2,
      angle,
      false,
      pen
        ..color = accent.withValues(alpha: alpha)
        ..strokeWidth = 4,
    );
    final marker = center + Offset(math.sin(angle), -math.cos(angle)) * radius;
    canvas.drawCircle(
      marker,
      7,
      Paint()..color = Colors.black.withValues(alpha: .6 * alpha),
    );
    canvas.drawCircle(
      marker,
      5.2,
      Paint()..color = Colors.white.withValues(alpha: alpha),
    );
  }

  @override
  bool shouldRepaint(_RingPainter old) =>
      old.center != center ||
      old.value != value ||
      old.alpha != alpha ||
      old.accent != accent;
}

class _LoopPreview extends StatefulWidget {
  const _LoopPreview({required this.frames, required this.poster});

  final List<Uint8List> frames;
  final Widget poster;

  @override
  State<_LoopPreview> createState() => _LoopPreviewState();
}

class _LoopPreviewState extends State<_LoopPreview> {
  late List<MemoryImage> _images;
  late final Timer _ticker;
  int _frame = 0;

  @override
  void initState() {
    super.initState();
    _images = [for (final bytes in widget.frames) MemoryImage(bytes)];
    _ticker = Timer.periodic(videoNoteFrameInterval, (_) {
      setState(() => _frame = (_frame + 1) % _images.length);
    });
  }

  @override
  void didUpdateWidget(covariant _LoopPreview oldWidget) {
    super.didUpdateWidget(oldWidget);
    if (oldWidget.frames == widget.frames) return;
    _evict();
    _images = [for (final bytes in widget.frames) MemoryImage(bytes)];
    _frame = 0;
  }

  void _evict() {
    for (final image in _images) {
      unawaited(image.evict());
    }
  }

  @override
  void dispose() {
    _ticker.cancel();
    _evict();
    super.dispose();
  }

  @override
  Widget build(BuildContext context) => Image(
    key: const ValueKey('video-note-preview'),
    image: _images[_frame],
    fit: BoxFit.cover,
    gaplessPlayback: true,
    excludeFromSemantics: true,
    errorBuilder: (context, error, stackTrace) => widget.poster,
  );
}

const _compactVideoAction = ButtonStyle(
  minimumSize: WidgetStatePropertyAll(Size.square(32)),
  padding: WidgetStatePropertyAll(EdgeInsets.zero),
  tapTargetSize: MaterialTapTargetSize.shrinkWrap,
  iconSize: WidgetStatePropertyAll(18),
);

String _clock(Duration duration) {
  final seconds = duration.inSeconds.remainder(60).toString().padLeft(2, '0');
  return '${duration.inMinutes}:$seconds';
}
