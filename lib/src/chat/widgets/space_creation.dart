import 'package:flutter/material.dart';

import '../../app/theme.dart';

class CreateHub extends StatelessWidget {
  const CreateHub({super.key});

  @override
  Widget build(BuildContext context) {
    final colors = GrchatColors.of(context);
    return Dialog(
      backgroundColor: colors.surfaceElevated,
      insetPadding: const EdgeInsets.all(16),
      shape: RoundedRectangleBorder(
        borderRadius: BorderRadius.circular(22),
        side: BorderSide(color: colors.borderSubtle),
      ),
      child: SizedBox(
        width: 756,
        child: SingleChildScrollView(
          padding: const EdgeInsets.fromLTRB(24, 18, 24, 16),
          child: Column(
            crossAxisAlignment: CrossAxisAlignment.stretch,
            children: [
              Row(
                children: [
                  Expanded(
                    child: Text(
                      'Создайте своё пространство',
                      style: Theme.of(context).textTheme.headlineSmall
                          ?.copyWith(
                            fontWeight: FontWeight.w700,
                            letterSpacing: -.5,
                          ),
                    ),
                  ),
                  IconButton(
                    tooltip: 'Закрыть',
                    onPressed: () => Navigator.pop(context),
                    icon: const Icon(Icons.close),
                  ),
                ],
              ),
              const SizedBox(height: 18),
              LayoutBuilder(
                builder: (context, box) {
                  const cards = [
                    _SpaceCard(server: true),
                    _SpaceCard(server: false),
                  ];
                  if (box.maxWidth < 554 ||
                      MediaQuery.textScalerOf(context).scale(14) > 20) {
                    return const Column(
                      crossAxisAlignment: CrossAxisAlignment.stretch,
                      children: [
                        _SpaceCard(server: true),
                        SizedBox(height: 14),
                        _SpaceCard(server: false),
                      ],
                    );
                  }
                  return IntrinsicHeight(
                    child: Row(
                      crossAxisAlignment: CrossAxisAlignment.stretch,
                      children: [
                        Expanded(child: cards.first),
                        const SizedBox(width: 16),
                        Expanded(child: cards.last),
                      ],
                    ),
                  );
                },
              ),
              const SizedBox(height: 16),
              Divider(color: colors.borderSubtle),
              Align(
                alignment: Alignment.centerLeft,
                child: TextButton.icon(
                  onPressed: () => Navigator.pop(context, 'invite'),
                  icon: const Icon(Icons.link_rounded),
                  label: const Text('Присоединиться по приглашению'),
                ),
              ),
            ],
          ),
        ),
      ),
    );
  }
}

class _SpaceCard extends StatelessWidget {
  const _SpaceCard({required this.server});
  final bool server;
  @override
  Widget build(BuildContext context) {
    final c = GrchatColors.of(context);
    final kind = server ? 'server' : 'channel';
    final accent = server ? c.accent : Color.lerp(c.accent, c.success, .53)!;
    return Material(
      key: ValueKey('hub.$kind'),
      color: c.bgChat,
      shape: RoundedRectangleBorder(
        borderRadius: BorderRadius.circular(16),
        side: BorderSide(color: c.borderSubtle),
      ),
      clipBehavior: Clip.antiAlias,
      child: InkWell(
        hoverColor: accent.withValues(alpha: .07),
        focusColor: accent.withValues(alpha: .12),
        splashColor: accent.withValues(alpha: .18),
        onTap: () => Navigator.pop(context, kind),
        child: Padding(
          padding: const EdgeInsets.all(18),
          child: Column(
            mainAxisSize: MainAxisSize.min,
            crossAxisAlignment: CrossAxisAlignment.stretch,
            children: [
              SizedBox(
                height: MediaQuery.sizeOf(context).width < 650 ? 104 : 148,
                child: CustomPaint(painter: _SpaceScene(c, accent, server)),
              ),
              const SizedBox(height: 18),
              Row(
                mainAxisAlignment: MainAxisAlignment.spaceBetween,
                children: [
                  Flexible(
                    child: Text(
                      server ? 'Создать сервер' : 'Создать канал',
                      style: const TextStyle(
                        fontSize: 19,
                        fontWeight: FontWeight.w700,
                        letterSpacing: -.3,
                      ),
                    ),
                  ),
                  Icon(Icons.arrow_forward_rounded, color: accent, size: 21),
                ],
              ),
              const SizedBox(height: 8),
              Text(
                server
                    ? 'Соберите команду и общайтесь в текстовых и голосовых комнатах.'
                    : 'Публикуйте новости и делитесь материалами с подписчиками.',
                style: TextStyle(
                  color: c.textSecondary,
                  fontSize: 14,
                  height: 1.45,
                ),
              ),
            ],
          ),
        ),
      ),
    );
  }
}

// Two miniature Atlas scenes share the same scale, light and perspective.
class _SpaceScene extends CustomPainter {
  _SpaceScene(this.c, this.ink, this.server);
  final GrchatColors c;
  final Color ink;
  final bool server;
  @override
  void paint(Canvas canvas, Size size) {
    canvas.translate(size.width / 2, size.height / 2);
    final paint = Paint();
    void panel(double x, double y, double w, double h, double r, Color color) {
      canvas.drawRRect(
        RRect.fromRectAndRadius(Rect.fromLTWH(x, y, w, h), Radius.circular(r)),
        paint..color = color,
      );
    }

    void dot(double x, double y, double r, Color color) =>
        canvas.drawCircle(Offset(x, y), r, paint..color = color);
    final soft = Color.lerp(c.bgChat, ink, .19)!;
    final mid = Color.lerp(c.bgChat, ink, .44)!;
    final paper = Color.lerp(c.bgChat, ink, .86)!;
    final base = Offset(-size.width / 2, -size.height / 2) & size;
    canvas.drawRRect(
      RRect.fromRectAndRadius(base, const Radius.circular(12)),
      paint
        ..shader = RadialGradient(
          colors: [mid, soft.withValues(alpha: .45)],
          radius: .95,
        ).createShader(base),
    );
    paint.shader = null;
    canvas.clipRRect(RRect.fromRectAndRadius(base, const Radius.circular(12)));
    for (var i = 0; i < 3; i++) {
      canvas.drawCircle(
        Offset.zero,
        44 + i * 22,
        Paint()
          ..style = PaintingStyle.stroke
          ..color = ink.withValues(alpha: .15),
      );
    }
    canvas.scale(
      (size.width / 260).clamp(.5, (size.height / 140).clamp(.5, 1.0)),
    );
    for (final point in [
      const Offset(-95, -31),
      const Offset(91, 33),
      const Offset(82, -52),
      const Offset(-85, 48),
    ]) {
      panel(point.dx - 4, point.dy, 9, 1.5, 1, ink);
      panel(point.dx, point.dy - 4, 1.5, 9, 1, ink);
    }
    if (server) {
      canvas.save();
      canvas.rotate(-.08);
      panel(-69, -41, 120, 83, 12, c.bgRail);
      for (var i = 0; i < 3; i++) {
        dot(-51, -20 + i * 20, 5, [ink, mid, c.success][i]);
        panel(-39, -23 + i * 20, 58 - i * 9, 6, 3, i == 0 ? paper : mid);
      }
      canvas.restore();
      panel(1, -13, 75, 52, 13, paper);
      for (var i = 0; i < 9; i++) {
        final h = [8, 18, 11, 26, 32, 14, 23, 16, 6][i].toDouble();
        panel(12 + i * 6, 13 - h / 2, 3.4, h, 2, c.bgRail);
      }
      for (var i = 0; i < 2; i++) {
        final x = 31 + i * 25.0;
        dot(x, -36, 17, c.bgChat);
        dot(x, -36, 14, i == 0 ? mid : paper);
        dot(x, -39, 4, c.bgRail);
        panel(x - 7, -33, 14, 6, 4, c.bgRail);
      }
    } else {
      canvas.save();
      canvas.rotate(.1);
      panel(-41, -46, 112, 90, 12, mid);
      canvas.restore();
      panel(-59, -47, 112, 94, 12, c.bgRail);
      panel(-49, -37, 92, 44, 7, soft);
      dot(23, -24, 8, paper);
      canvas.drawPath(
        Path()
          ..moveTo(-48, 3)
          ..lineTo(-18, -28)
          ..lineTo(0, -8)
          ..lineTo(10, -16)
          ..lineTo(39, 7)
          ..lineTo(-45, 7)
          ..close(),
        paint..color = mid,
      );
      panel(-47, 17, 68, 5, 3, paper);
      panel(-47, 29, 44, 4, 2, mid);
      panel(23, 16, 56, 29, 14, paper);
      canvas.drawPath(
        Path()
          ..moveTo(51, 39)
          ..cubicTo(27, 24, 49, 20, 51, 27)
          ..cubicTo(55, 20, 75, 24, 51, 39),
        paint..color = c.bgRail,
      );
    }
  }

  @override
  bool shouldRepaint(_SpaceScene old) =>
      old.c != c || old.ink != ink || old.server != server;
}

class AccessChoices extends StatelessWidget {
  const AccessChoices({
    super.key,
    required this.isPrivate,
    required this.onChanged,
    this.channel = false,
  });
  final bool isPrivate;
  final bool channel;
  final ValueChanged<bool> onChanged;
  @override
  Widget build(BuildContext context) {
    final c = GrchatColors.of(context);
    Widget option(bool private) {
      final selected = isPrivate == private;
      return Semantics(
        selected: selected,
        child: Material(
          color: selected ? c.surfaceSelected : c.bgChat,
          shape: RoundedRectangleBorder(
            borderRadius: BorderRadius.circular(13),
            side: BorderSide(color: selected ? c.accent : c.borderSubtle),
          ),
          child: InkWell(
            onTap: () => onChanged(private),
            borderRadius: BorderRadius.circular(13),
            child: Padding(
              padding: const EdgeInsets.all(14),
              child: Column(
                crossAxisAlignment: CrossAxisAlignment.start,
                children: [
                  Row(
                    children: [
                      Icon(
                        private ? Icons.lock_outline : Icons.public,
                        size: 19,
                        color: selected ? c.accent : c.textSecondary,
                      ),
                      const SizedBox(width: 8),
                      Expanded(
                        child: Text(
                          channel
                              ? (private ? 'Приватный' : 'Открытый')
                              : (private ? 'Приватное' : 'Открытое'),
                          style: const TextStyle(fontWeight: FontWeight.w600),
                        ),
                      ),
                      if (selected)
                        Icon(
                          Icons.check_circle_rounded,
                          size: 18,
                          color: c.accent,
                        ),
                    ],
                  ),
                  const SizedBox(height: 6),
                  Text(
                    private ? 'Только по приглашению' : 'Доступно в поиске',
                    style: TextStyle(color: c.textSecondary, fontSize: 13),
                  ),
                ],
              ),
            ),
          ),
        ),
      );
    }

    return LayoutBuilder(
      builder: (context, box) =>
          box.maxWidth < 440 || MediaQuery.textScalerOf(context).scale(14) > 18
          ? Column(
              crossAxisAlignment: CrossAxisAlignment.stretch,
              children: [
                option(false),
                const SizedBox(height: 10),
                option(true),
              ],
            )
          : IntrinsicHeight(
              child: Row(
                crossAxisAlignment: CrossAxisAlignment.stretch,
                children: [
                  Expanded(child: option(false)),
                  const SizedBox(width: 12),
                  Expanded(child: option(true)),
                ],
              ),
            ),
    );
  }
}

class SpaceField extends StatelessWidget {
  const SpaceField(
    this.label,
    this.controller, {
    super.key,
    this.limit,
    this.lines = 1,
    this.onChanged,
    this.prefix,
    this.hint,
  });
  final String label;
  final TextEditingController controller;
  final int? limit;
  final int lines;
  final ValueChanged<String>? onChanged;
  final String? prefix, hint;
  @override
  Widget build(BuildContext context) {
    final c = GrchatColors.of(context);
    return Padding(
      padding: const EdgeInsets.only(bottom: 14),
      child: Column(
        crossAxisAlignment: CrossAxisAlignment.stretch,
        children: [
          Row(
            children: [
              Expanded(
                child: Text(
                  label,
                  style: const TextStyle(fontWeight: FontWeight.w600),
                ),
              ),
              if (limit != null)
                ValueListenableBuilder(
                  valueListenable: controller,
                  builder: (_, value, _) => Text(
                    '${value.text.characters.length} / $limit',
                    style: TextStyle(fontSize: 12, color: c.textMuted),
                  ),
                ),
            ],
          ),
          const SizedBox(height: 7),
          Semantics(
            label: label,
            child: TextField(
              controller: controller,
              maxLength: limit,
              maxLines: lines,
              onChanged: onChanged,
              decoration: InputDecoration(
                counterText: '',
                filled: true,
                fillColor: c.bgChat,
                prefixText: prefix,
                hintText: hint,
                enabledBorder: OutlineInputBorder(
                  borderRadius: BorderRadius.circular(11),
                  borderSide: BorderSide(color: c.borderSubtle),
                ),
              ),
            ),
          ),
        ],
      ),
    );
  }
}
