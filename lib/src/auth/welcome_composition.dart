part of 'welcome_canvas.dart';

const _stageSize = Size(560, 420);
// Authoring positions in the original illustration. The playback duration
// is WelcomeCanvas.cycleDuration. All cues share the rescaled clock.
const _period = 24.0;

class _LivingWelcome extends StatelessWidget {
  const _LivingWelcome(this.clock);

  final Animation<double> clock;

  @override
  Widget build(BuildContext context) {
    final colors = GrchatColors.of(context);
    return Stack(
      fit: StackFit.expand,
      children: [
        RepaintBoundary(
          child: CustomPaint(painter: _AtlasField(colors, clock)),
        ),
        Positioned.fill(
          left: 18,
          right: 18,
          top: 20,
          bottom: 156 + MediaQuery.textScalerOf(context).scale(44),
          child: MediaQuery.withClampedTextScaling(
            maxScaleFactor: 1.12,
            child: FittedBox(
              fit: BoxFit.contain,
              alignment: Alignment.center,
              child: SizedBox.fromSize(
                size: _stageSize,
                child: _ConversationStage(clock),
              ),
            ),
          ),
        ),
        Positioned(
          right: 26,
          bottom: 21,
          child: RepaintBoundary(
            child: CustomPaint(
              key: WelcomeCanvas.progressKey,
              size: const Size(60, 8),
              painter: _WelcomeProgress(clock, colors.accent),
            ),
          ),
        ),
      ],
    );
  }
}

class _WelcomeProgress extends CustomPainter {
  _WelcomeProgress(this.clock, this.color) : super(repaint: clock);

  final Animation<double> clock;
  final Color color;

  @override
  void paint(Canvas canvas, Size size) {
    final paint = Paint();
    double x = 0;
    for (int i = 0; i < WelcomeCanvas.scenes; i++) {
      final w = WelcomeCanvas.markerWidth(clock.value, i);
      paint.color = color.withValues(alpha: .35 + .65 * ((w - 8) / 24));
      canvas.drawRRect(
        RRect.fromRectAndRadius(
          Rect.fromLTWH(x, 0, w, size.height),
          const Radius.circular(4),
        ),
        paint,
      );
      x += w + 6;
    }
  }

  @override
  bool shouldRepaint(_WelcomeProgress oldDelegate) =>
      clock != oldDelegate.clock || color != oldDelegate.color;
}

class _Cue {
  const _Cue(
    this.bounds,
    this.start,
    this.end,
    this.arrival,
    this.departure, {
    this.reveal = .74,
    this.leave = .68,
  });

  final Rect bounds;
  final double start;
  final double end;
  final Offset arrival;
  final Offset departure;
  final double reveal;
  final double leave;

  double enter(double time) =>
      Curves.easeOutCubic.transform(((time - start) / reveal).clamp(0, 1));
  double exit(double time) =>
      Curves.easeInOutSine.transform(((end - time) / leave).clamp(0, 1));
}

const _message = _Cue(
  Rect.fromLTWH(22, 24, 245, 76),
  .08,
  7.15,
  Offset(-18, 8),
  Offset(-9, -9),
  reveal: .72,
);
const _reply = _Cue(
  Rect.fromLTWH(282, 76, 254, 71),
  2.45,
  9.35,
  Offset(17, -8),
  Offset(10, -7),
  reveal: .86,
);
const _post = _Cue(
  Rect.fromLTWH(55, 162, 312, 133),
  3.28,
  23.88,
  Offset(-8, 15),
  Offset(6, -6),
  reveal: .95,
  leave: .92,
);
const _voice = _Cue(
  Rect.fromLTWH(24, 322, 267, 73),
  6.55,
  12.96,
  Offset(-17, 15),
  Offset(-8, 10),
  reveal: .8,
);
const _video = _Cue(
  Rect.fromLTWH(397, 167, 127, 127),
  8.82,
  16.19,
  Offset(20, 7),
  Offset(7, -13),
  reveal: .96,
);
const _audioCall = _Cue(
  Rect.fromLTWH(314, 319, 226, 82),
  11.59,
  15.68,
  Offset(9, 17),
  Offset(13, 5),
  reveal: .59,
);
const _videoCall = _Cue(
  Rect.fromLTWH(314, 319, 226, 82),
  16.33,
  21.3,
  Offset(18, 8),
  Offset(7, 11),
  reveal: .77,
);
const _room = _Cue(
  Rect.fromLTWH(25, 318, 270, 83),
  17.65,
  23.55,
  Offset(-12, 16),
  Offset(-6, 8),
  reveal: .83,
);

class _ConversationStage extends StatelessWidget {
  const _ConversationStage(this.clock);
  final Animation<double> clock;

  @override
  Widget build(BuildContext context) {
    final colors = GrchatColors.of(context);
    final subjects = <(_Cue, Key, Widget)>[
      (_post, WelcomeCanvas.postKey, _ProjectPost(clock)),
      (_message, WelcomeCanvas.conversationKey, _Message(clock: clock)),
      (_reply, WelcomeCanvas.replyKey, const _Reply()),
      (_voice, WelcomeCanvas.voiceKey, _VoiceNote(clock)),
      (_video, WelcomeCanvas.videoKey, const _VideoNote()),
      (_audioCall, WelcomeCanvas.callKey, const _Call(video: false)),
      (_videoCall, WelcomeCanvas.callKey, const _Call(video: true)),
      (_room, WelcomeCanvas.roomKey, _Room(clock)),
    ];
    return AnimatedBuilder(
      animation: clock,
      child: RepaintBoundary(
        child: CustomPaint(painter: _Connections(colors, clock)),
      ),
      builder: (context, connections) {
        final time = clock.value * _period;
        return Stack(
          fit: StackFit.expand,
          children: [
            connections!,
            for (final (cue, key, content) in subjects)
              if (time > cue.start && time < cue.end)
                _positioned(cue, key, content, time),
          ],
        );
      },
    );
  }

  Widget _positioned(_Cue cue, Key key, Widget content, double time) {
    final ingress = cue.enter(time);
    final egress = cue.exit(time);
    final opacity = ingress * egress;
    final delta = cue.arrival * (1 - ingress) + cue.departure * (1 - egress);
    final cached = RepaintBoundary(child: content);
    final envelope = opacity == 1
        ? cached
        : Opacity(
            opacity: opacity,
            child: Transform.scale(scale: .966 + .034 * opacity, child: cached),
          );
    return Positioned.fromRect(
      key: key,
      rect: cue.bounds.shift(delta),
      child: envelope,
    );
  }
}

class _Panel extends StatelessWidget {
  const _Panel({
    required this.child,
    this.depth = GrchatDepth.composer,
    this.featured = false,
  });

  final Widget child;
  final GrchatDepth depth;
  final bool featured;

  @override
  Widget build(BuildContext context) {
    final colors = GrchatColors.of(context);
    return GrchatSurface(
      color: featured ? colors.surfaceSelected : colors.surfaceElevated,
      depth: depth,
      radius: 15,
      child: Padding(padding: const EdgeInsets.all(12), child: child),
    );
  }
}

TextStyle _title(BuildContext context, [double size = 14]) => TextStyle(
  color: GrchatColors.of(context).textPrimary,
  fontSize: size,
  fontWeight: FontWeight.w700,
  height: 1.18,
);

TextStyle _detail(BuildContext context, [double size = 12]) => TextStyle(
  color: GrchatColors.of(context).textSecondary,
  fontSize: size,
  height: 1.14,
);

Widget _line(String content, TextStyle style) => FittedBox(
  fit: BoxFit.scaleDown,
  alignment: AlignmentDirectional.centerStart,
  child: Text(content, style: style, maxLines: 1, softWrap: false),
);

class _Message extends StatelessWidget {
  const _Message({required this.clock});
  final Animation<double> clock;

  @override
  Widget build(BuildContext context) {
    final colors = GrchatColors.of(context);
    return _Panel(
      depth: GrchatDepth.card,
      child: Row(
        children: [
          const Avatar('Мира', radius: 16),
          const SizedBox(width: 10),
          Expanded(
            child: Column(
              mainAxisAlignment: MainAxisAlignment.center,
              crossAxisAlignment: CrossAxisAlignment.start,
              children: [
                _line('Мира', _title(context, 13)),
                const SizedBox(height: 4),
                _line('Покажем кино у маяка?', _detail(context, 13)),
              ],
            ),
          ),
          AnimatedBuilder(
            animation: clock,
            child: CustomPaint(
              key: WelcomeCanvas.typingKey,
              size: const Size(20, 9),
              painter: _Activity(colors.accent, clock, dots: true),
            ),
            builder: (_, dots) => clock.value * _period < _reply.start
                ? dots!
                : const SizedBox(width: 20),
          ),
        ],
      ),
    );
  }
}

class _Reply extends StatelessWidget {
  const _Reply();

  @override
  Widget build(BuildContext context) {
    final colors = GrchatColors.of(context);
    return _Panel(
      child: Row(
        children: [
          const Avatar('Лена', radius: 16),
          const SizedBox(width: 10),
          Expanded(
            child: Column(
              mainAxisAlignment: MainAxisAlignment.center,
              crossAxisAlignment: CrossAxisAlignment.start,
              children: [
                Row(
                  children: [
                    Icon(Icons.reply_rounded, size: 13, color: colors.accent),
                    const SizedBox(width: 4),
                    Expanded(
                      child: _line('Лена · ответ Мире', _detail(context, 12)),
                    ),
                  ],
                ),
                const SizedBox(height: 4),
                _line('Да, экран уже привезли.', _title(context, 13)),
              ],
            ),
          ),
        ],
      ),
    );
  }
}

class _ProjectPost extends StatelessWidget {
  const _ProjectPost(this.clock);
  final Animation<double> clock;

  @override
  Widget build(BuildContext context) {
    final colors = GrchatColors.of(context);
    return _Panel(
      featured: true,
      depth: Theme.brightnessOf(context) == Brightness.light
          ? GrchatDepth.composer
          : GrchatDepth.overlay,
      child: Row(
        children: [
          ClipRRect(
            borderRadius: BorderRadius.circular(9),
            child: SizedBox(
              width: 73,
              height: 105,
              child: CustomPaint(painter: _Lighthouse(colors, poster: true)),
            ),
          ),
          const SizedBox(width: 13),
          Expanded(
            child: Column(
              crossAxisAlignment: CrossAxisAlignment.start,
              mainAxisAlignment: MainAxisAlignment.center,
              children: [
                _line(
                  'ПРИЧАЛ · СОБЫТИЯ',
                  _detail(context, 10).copyWith(letterSpacing: 1.1),
                ),
                const SizedBox(height: 4),
                _line('Кино у воды', _title(context, 23)),
                const SizedBox(height: 5),
                _line('Суббота · 20:30', _detail(context, 13)),
                const SizedBox(height: 7),
                SizedBox(
                  height: 24,
                  child: AnimatedBuilder(
                    animation: clock,
                    child: _Reaction(clock),
                    builder: (_, child) => clock.value * _period >= 13.05
                        ? child!
                        : const SizedBox.shrink(),
                  ),
                ),
              ],
            ),
          ),
        ],
      ),
    );
  }
}

class _Reaction extends StatelessWidget {
  const _Reaction(this.clock);
  final Animation<double> clock;

  @override
  Widget build(BuildContext context) {
    final colors = GrchatColors.of(context);
    return AnimatedBuilder(
      animation: clock,
      builder: (_, _) {
        final time = clock.value * _period;
        final progress = ((time - 13.05) / .52).clamp(0.0, 1.0);
        final scale = .84 + .16 * Curves.easeOutBack.transform(progress);
        return Align(
          alignment: AlignmentDirectional.centerStart,
          child: Transform.scale(
            scale: scale,
            child: DecoratedBox(
              key: WelcomeCanvas.reactionKey,
              decoration: BoxDecoration(
                color: colors.surfaceElevated,
                borderRadius: BorderRadius.circular(16),
              ),
              child: Padding(
                padding: const EdgeInsets.symmetric(horizontal: 8, vertical: 3),
                child: Row(
                  mainAxisSize: MainAxisSize.min,
                  children: [
                    Icon(
                      Icons.favorite_rounded,
                      size: 12,
                      color: colors.accent,
                    ),
                    const SizedBox(width: 4),
                    Text(time < 16.55 ? '2' : '5', style: _title(context, 11)),
                  ],
                ),
              ),
            ),
          ),
        );
      },
    );
  }
}

class _VoiceNote extends StatelessWidget {
  const _VoiceNote(this.clock);
  final Animation<double> clock;

  @override
  Widget build(BuildContext context) {
    final colors = GrchatColors.of(context);
    return _Panel(
      child: Row(
        children: [
          _ActionDisc(Icons.play_arrow_rounded, colors.accent, colors.onAccent),
          const SizedBox(width: 10),
          Expanded(
            child: Column(
              crossAxisAlignment: CrossAxisAlignment.start,
              mainAxisAlignment: MainAxisAlignment.center,
              children: [
                _line('Саша · проверил звук', _title(context, 13)),
                const SizedBox(height: 5),
                SizedBox(
                  height: 17,
                  width: double.infinity,
                  child: CustomPaint(painter: _Activity(colors.accent, clock)),
                ),
              ],
            ),
          ),
          const SizedBox(width: 8),
          Text('0:12', style: _detail(context, 11)),
        ],
      ),
    );
  }
}

class _VideoNote extends StatelessWidget {
  const _VideoNote();

  @override
  Widget build(BuildContext context) {
    final colors = GrchatColors.of(context);
    return GrchatSurface(
      radius: 64,
      depth: GrchatDepth.overlay,
      color: colors.surfaceSelected,
      child: Padding(
        padding: const EdgeInsets.all(3),
        child: ClipOval(
          child: Stack(
            fit: StackFit.expand,
            children: [
              CustomPaint(painter: _Lighthouse(colors)),
              Positioned(
                bottom: 10,
                left: 22,
                right: 22,
                child: DecoratedBox(
                  decoration: BoxDecoration(
                    borderRadius: BorderRadius.circular(10),
                    color: colors.bgApp,
                  ),
                  child: Padding(
                    padding: const EdgeInsets.symmetric(vertical: 4),
                    child: Text(
                      'Лена · 0:08',
                      style: _detail(context, 10),
                      textAlign: TextAlign.center,
                    ),
                  ),
                ),
              ),
            ],
          ),
        ),
      ),
    );
  }
}

class _ActionDisc extends StatelessWidget {
  const _ActionDisc(this.icon, this.fill, this.foreground, {this.radius = 16});
  final IconData icon;
  final Color fill;
  final Color foreground;
  final double radius;

  @override
  Widget build(BuildContext context) => CircleAvatar(
    radius: radius,
    backgroundColor: fill,
    foregroundColor: foreground,
    child: Icon(icon, size: radius * 1.05),
  );
}

class _Call extends StatelessWidget {
  const _Call({required this.video});
  final bool video;

  @override
  Widget build(BuildContext context) {
    final colors = GrchatColors.of(context);
    return _Panel(
      depth: GrchatDepth.overlay,
      child: Row(
        children: [
          Avatar(video ? 'Лена' : 'Саша', radius: 16),
          const SizedBox(width: 9),
          Expanded(
            child: Column(
              crossAxisAlignment: CrossAxisAlignment.start,
              mainAxisAlignment: MainAxisAlignment.center,
              children: [
                Text(video ? 'Лена' : 'Саша', style: _title(context, 14)),
                const SizedBox(height: 4),
                _line(
                  video ? 'С площадки' : 'Проверка звука',
                  _detail(context, 11),
                ),
              ],
            ),
          ),
          _ActionDisc(
            Icons.call_end_rounded,
            colors.danger,
            colors.bgApp,
            radius: 13,
          ),
          const SizedBox(width: 6),
          _ActionDisc(
            video ? Icons.videocam_rounded : Icons.call_rounded,
            colors.accent,
            colors.onAccent,
            radius: 14,
          ),
        ],
      ),
    );
  }
}

class _Room extends StatelessWidget {
  const _Room(this.clock);
  final Animation<double> clock;

  @override
  Widget build(BuildContext context) {
    final colors = GrchatColors.of(context);
    return _Panel(
      featured: true,
      child: Row(
        children: [
          _ActionDisc(Icons.headphones_rounded, colors.accent, colors.onAccent),
          const SizedBox(width: 10),
          Expanded(
            child: Column(
              crossAxisAlignment: CrossAxisAlignment.start,
              mainAxisAlignment: MainAxisAlignment.center,
              children: [
                _line('Монтажная', _title(context, 14)),
                const SizedBox(height: 4),
                _line('Команда в сборе', _detail(context, 11)),
              ],
            ),
          ),
          AnimatedBuilder(
            animation: clock,
            child: const Avatar('Саша', radius: 11),
            builder: (_, sasha) {
              final join = Curves.easeOutCubic.transform(
                ((clock.value * _period - 19.3) / .48).clamp(0, 1),
              );
              return Row(
                children: [
                  const Avatar('Мира', radius: 11),
                  const SizedBox(width: 3),
                  const Avatar('Лена', radius: 11),
                  const SizedBox(width: 3),
                  SizedBox.square(
                    dimension: 22,
                    child: Opacity(
                      opacity: join,
                      child: Transform.scale(
                        scale: .80 + .20 * join,
                        child: sasha,
                      ),
                    ),
                  ),
                  const SizedBox(width: 5),
                  CustomPaint(
                    size: const Size(13, 12),
                    painter: _Activity(colors.online, clock, dots: true),
                  ),
                ],
              );
            },
          ),
        ],
      ),
    );
  }
}

class _Activity extends CustomPainter {
  _Activity(this.color, this.clock, {this.dots = false})
    : super(repaint: clock);

  final Color color;
  final Animation<double> clock;
  final bool dots;

  @override
  void paint(Canvas canvas, Size size) {
    final phase = clock.value * math.pi * 2;
    final paint = Paint()
      ..strokeWidth = 2
      ..strokeCap = StrokeCap.round;
    final count = dots ? 3 : 26;
    final elapsedMs = clock.value * WelcomeCanvas.cycleDuration.inMilliseconds;
    final envelope = .75 - .25 * math.cos(math.pi * elapsedMs / 1260);
    for (var index = 0; index < count; index++) {
      final unit = index / (count - 1);
      final x = 1.5 + (size.width - 3) * unit;
      final wave = math.sin(phase * (dots ? 12 : 7) - index * .65);
      paint.color = color.withValues(alpha: .64 + .30 * wave);
      if (dots) {
        canvas.drawCircle(Offset(x, size.height / 2 - wave * 1.2), 1.6, paint);
      } else {
        final amplitude =
            3 +
            math.sin(unit * math.pi) *
                size.height *
                (.48 + .30 * math.sin(index * 2.6).abs()) *
                (.83 + .17 * wave) *
                envelope;
        canvas.drawLine(
          Offset(x, (size.height - amplitude) / 2),
          Offset(x, (size.height + amplitude) / 2),
          paint,
        );
      }
    }
  }

  @override
  bool shouldRepaint(_Activity oldDelegate) =>
      oldDelegate.color != color ||
      oldDelegate.dots != dots ||
      oldDelegate.clock != clock;
}

class _Lighthouse extends CustomPainter {
  const _Lighthouse(this.colors, {this.poster = false});
  final GrchatColors colors;
  final bool poster;

  @override
  void paint(Canvas canvas, Size size) {
    final w = size.width;
    final h = size.height;
    final sky = Color.lerp(colors.bgRail, colors.accent, .30)!;
    final water = Color.lerp(colors.bgRail, colors.accent, .17)!;
    final ground = Color.lerp(colors.bgRail, colors.accent, .09)!;
    final gold = colors.warning;
    final paint = Paint();
    canvas.drawRect(Offset.zero & size, paint..color = sky);
    final sun = Offset(w * .65, h * (poster ? .25 : .29));
    canvas.drawCircle(sun, w * .15, paint..color = gold.withValues(alpha: .88));
    canvas.drawRect(
      Rect.fromLTWH(0, h * .53, w, h * .47),
      paint..color = water,
    );
    final coast = Path()
      ..moveTo(0, h * .73)
      ..quadraticBezierTo(w * .42, h * .48, w, h * .85)
      ..lineTo(w, h)
      ..lineTo(0, h)
      ..close();
    canvas.drawPath(coast, paint..color = ground);
    final tower = Rect.fromLTWH(w * .28, h * .30, w * .10, h * .31);
    canvas.drawRRect(
      RRect.fromRectAndRadius(tower, const Radius.circular(1.5)),
      paint..color = colors.textPrimary,
    );
    final roof = Path()
      ..moveTo(w * .26, h * .31)
      ..lineTo(w * .33, h * .24)
      ..lineTo(w * .40, h * .31)
      ..close();
    canvas.drawPath(roof, paint..color = ground);
    canvas.drawRect(
      Rect.fromLTWH(w * .31, h * .35, w * .045, h * .05),
      paint..color = gold,
    );
    if (!poster) {
      final bloom = Path()
        ..moveTo(w * .36, h * .36)
        ..lineTo(w, h * .25)
        ..lineTo(w, h * .50)
        ..close();
      canvas.drawPath(bloom, paint..color = gold.withValues(alpha: .19));
    }
    paint.color = colors.accent.withValues(alpha: .40);
    paint.strokeWidth = 1;
    for (var n = 0; n < 4; n++) {
      final y = h * (.56 + .045 * n);
      canvas.drawLine(Offset(w * (.65 + n * .02), y), Offset(w * .9, y), paint);
    }
  }

  @override
  bool shouldRepaint(_Lighthouse oldDelegate) =>
      oldDelegate.colors != colors || oldDelegate.poster != poster;
}

class _AtlasField extends CustomPainter {
  _AtlasField(this.colors, this.clock) : super(repaint: clock);
  final GrchatColors colors;
  final Animation<double> clock;

  @override
  void paint(Canvas canvas, Size size) {
    final phase = clock.value * math.pi * 2;
    final second = HSLColor.fromColor(colors.accent);
    final violet = second.withHue((second.hue + 73) % 360).toColor();
    final glow = Paint();
    void lightAt(Offset center, double radius, Color tint, double alpha) {
      glow.shader = RadialGradient(
        colors: [
          tint.withValues(alpha: alpha),
          Colors.transparent,
        ],
      ).createShader(Rect.fromCircle(center: center, radius: radius));
      canvas.drawCircle(center, radius, glow);
    }

    lightAt(
      Offset(size.width * .13, size.height * .13),
      size.width * .50,
      colors.accent,
      .12 + .014 * math.sin(phase),
    );
    lightAt(
      Offset(size.width * .84, size.height * .67),
      size.width * .46,
      violet,
      .10 + .013 * math.cos(phase),
    );

    final center = Offset(
      size.width * (.67 + .025 * math.sin(phase)),
      size.height * (.44 + .023 * math.cos(phase)),
    );
    final ink = Paint()
      ..style = PaintingStyle.stroke
      ..strokeWidth = 1;
    final step = size.shortestSide * .063;
    for (var ring = 0; ring < 10; ring++) {
      final radius = step * (ring + 1.6) * (1 + .044 * math.sin(phase));
      final rx = radius * 1.42;
      final warp = radius * math.sin(phase + ring * .15) * .065;
      final x = center.dx;
      final y = center.dy;
      final line = Path()
        ..moveTo(x - rx, y + warp)
        ..cubicTo(
          x - rx,
          y - radius * .59,
          x - rx * .62,
          y - radius,
          x + warp,
          y - radius,
        )
        ..cubicTo(
          x + rx * .58,
          y - radius,
          x + rx,
          y - radius * .56,
          x + rx,
          y - warp,
        )
        ..cubicTo(
          x + rx,
          y + radius * .64,
          x + rx * .48,
          y + radius,
          x - warp,
          y + radius,
        )
        ..cubicTo(
          x - rx * .69,
          y + radius,
          x - rx,
          y + radius * .48,
          x - rx,
          y + warp,
        );
      ink.color = colors.accent.withValues(alpha: .18 - ring * .010);
      canvas.drawPath(line..close(), ink);
    }
  }

  @override
  bool shouldRepaint(_AtlasField oldDelegate) =>
      oldDelegate.colors != colors || oldDelegate.clock != clock;
}

class _Connections extends CustomPainter {
  _Connections(this.colors, this.clock) : super(repaint: clock);
  final GrchatColors colors;
  final Animation<double> clock;

  @override
  void paint(Canvas canvas, Size size) {
    final t = clock.value * _period;
    final paint = Paint()
      ..style = PaintingStyle.stroke
      ..strokeWidth = 1.15;
    void line(Path path, _Cue start, _Cue end) {
      final opacity =
          start.enter(t) * start.exit(t) * end.enter(t) * end.exit(t);
      if (opacity <= 0) return;
      paint.color = colors.accent.withValues(alpha: opacity * .40);
      canvas.drawPath(path, paint);
    }

    line(
      Path()
        ..moveTo(265, 55)
        ..cubicTo(294, 52, 272, 96, 284, 104),
      _message,
      _reply,
    );
    line(
      Path()
        ..moveTo(357, 196)
        ..cubicTo(384, 185, 381, 222, 401, 223),
      _post,
      _video,
    );
    line(
      Path()
        ..moveTo(146, 292)
        ..cubicTo(152, 306, 117, 308, 115, 326),
      _post,
      _room,
    );
  }

  @override
  bool shouldRepaint(_Connections oldDelegate) =>
      oldDelegate.colors != colors || oldDelegate.clock != clock;
}
