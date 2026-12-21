import 'dart:typed_data';
import 'dart:math' as math;
import 'dart:ui' as ui;

import 'package:flutter/material.dart';
import 'package:flutter/rendering.dart';

import '../../desktop/motion_window.dart';
import '../../widgets/atlas_motion.dart';

/// The old geometry is still valid when the authoritative removal arrives.
/// No text, media or provider state is kept by the animation.
class HistoryMotion extends StatefulWidget {
  const HistoryMotion({
    super.key,
    required this.scope,
    required this.surface,
    required this.accent,
    required this.ink,
    required this.child,
  });
  final Object scope;
  final Color surface, accent, ink;
  final Widget child;
  @override
  HistoryMotionState createState() => HistoryMotionState();
}

class HistoryMotionState extends State<HistoryMotion>
    with
        SingleTickerProviderStateMixin,
        WidgetsBindingObserver,
        MotionActivity {
  final _rows = <_RowBox>{};
  final _old = <String, Rect>{};
  final _parts = <String, double>{};

  /// Do not merge two independently visible cards through the hole left
  /// by a deletion. Cold / paginated rows still use normal grouping.
  bool separated(String previous, String next) {
    final a = _old[previous];
    final b = _old[next];
    return a != null && b != null && a != b;
  }

  final _ghosts = <_Ghost>[];
  ui.Image? _sprite;

  // One tiny alpha mask for the entire removal. The per-row batches reuse
  // typed arrays and issue one textured draw instead of thousands of paths.
  ui.Image _makeDot() {
    final recorder = ui.PictureRecorder();
    final canvas = Canvas(recorder);
    canvas.drawCircle(const Offset(8, 8), 7.5, Paint()..color = Colors.white);
    final picture = recorder.endRecording();
    try {
      return picture.toImageSync(16, 16);
    } finally {
      picture.dispose();
    }
  }

  late final _clock = AnimationController(
    vsync: this,
    duration: const Duration(milliseconds: 965),
    value: 1,
  )..addListener(_tick);
  Size _size = Size.zero;
  double _delay = 0;
  bool _off = true;
  double get _ms => _clock.value * 965;

  @visibleForTesting
  int get particleCount => _ghosts.fold(0, (total, g) => total + g.dots.length);
  @visibleForTesting
  int get imageCount => _ghosts.where((g) => g.image != null).length;

  @override
  void didUpdateWidget(HistoryMotion oldWidget) {
    super.didUpdateWidget(oldWidget);
    if (oldWidget.scope != widget.scope) cancel();
  }

  @override
  void didChangeDependencies() {
    super.didChangeDependencies();
    _off = AtlasMotion.disabled(context);
    if (_off) cancel();
  }

  @override
  void cancelMotion() => cancel();

  @override
  void dispose() {
    _clock.dispose();
    _clear();
    super.dispose();
  }

  void _clear() {
    for (final g in _ghosts) {
      g.release();
    }
    _ghosts.clear();
    _sprite?.dispose();
    _sprite = null;
    _old.clear();
    _parts.clear();
    for (final row in _rows) {
      row._stop();
    }
  }

  void cancel() {
    if (_ghosts.isEmpty) return;
    _clear();
    _clock.value = 1;
  }

  void _tick() {
    if (_clock.isCompleted) {
      _clear();
      return;
    }
    for (final g in _ghosts) {
      if (_ms >= 390 + g.delay) g.release();
    }
    for (final row in _rows) {
      if (row._moving) row.markNeedsPaint();
    }
  }

  void removing(Set<String> ids) {
    if (ids.isEmpty || _off || !MotionWindow.active(context) || _size.isEmpty) {
      return;
    }
    final root = context.findRenderObject();
    if (root == null || !root.attached) return;
    final extend = _ms == 0 && _ghosts.isNotEmpty;
    if (!extend) cancel();
    final clip = Offset.zero & _size;
    for (final row in _rows) {
      if (!row.attached || !row.hasSize || row.size.isEmpty) continue;
      final rect = row.localToGlobal(Offset.zero, ancestor: root) & row.size;
      final visible = rect.intersect(clip);
      if (visible.isEmpty || !visible.isFinite) continue;
      final parts = row.parts();
      final affected = parts.where((part) => ids.contains(part.id)).toList();
      for (final part in parts) {
        if (!ids.contains(part.id)) {
          _old[part.id] = rect;
          _parts[part.id] = part.rect.top;
        }
      }
      if (affected.isEmpty) continue;
      final complete = parts.length == affected.length;
      for (final part in complete ? [affected.first] : affected) {
        if (_ghosts.any((g) => g.id == part.id)) continue;
        final crop = complete
            ? visible
            : part.rect.shift(rect.topLeft).intersect(visible);
        if (crop.isEmpty) continue;
        // Never include a visible context action bar in the temporary image.
        final raster = affected.any((item) => item.actions)
            ? null
            : row._capture(crop.shift(-rect.topLeft));
        _ghosts.add(
          _Ghost(
            part.id,
            crop,
            raster,
            row.mine ? widget.accent : widget.surface,
          ),
        );
      }
    }
    if (_ghosts.isEmpty) {
      _old.clear();
      _parts.clear();
      return;
    }
    _ghosts.sort((a, b) => a.rect.top.compareTo(b.rect.top));
    final total = _ghosts.fold<double>(0, (area, g) => area + g.area);
    final step = math.max(3.0, math.sqrt(total / 4600));
    for (final (i, g) in _ghosts.indexed) {
      g.delay = math.min(85.0, 17.0 * i);
      g.populate(
        step,
        (4600 * g.area / total).floor(),
        widget.ink,
        widget.accent,
      );
    }
    _sprite ??= _makeDot();
    _delay = 300 + _ghosts.last.delay;
    for (final row in _rows) {
      row._start();
    }
    _clock.forward(from: 0);
  }

  @override
  Widget build(BuildContext context) => LayoutBuilder(
    builder: (context, box) {
      if (_size != box.biggest) {
        cancel();
        _size = box.biggest;
      }
      return NotificationListener<ScrollUpdateNotification>(
        onNotification: (update) {
          if ((update.scrollDelta ?? 0).abs() > 1) cancel();
          return false;
        },
        child: Listener(
          onPointerDown: (_) => cancel(),
          child: Stack(
            fit: StackFit.expand,
            children: [
              widget.child,
              IgnorePointer(
                child: RepaintBoundary(
                  child: CustomPaint(painter: _Cloud(this)),
                ),
              ),
            ],
          ),
        ),
      );
    },
  );
}

class _Part {
  const _Part(this.id, this.actions);
  final String id;
  final bool actions;
}

/// A group can contain more than one message. Mark only its inner content,
/// so a partial deletion can crop the corresponding message independently.
Widget historyMotionPart(
  String id, {
  required bool actions,
  required Widget child,
}) => _Body(id, actions, child: child);

class _Body extends SingleChildRenderObjectWidget {
  const _Body(this.id, this.actions, {required super.child});
  final String id;
  final bool actions;
  @override
  RenderObject createRenderObject(BuildContext context) =>
      _BodyBox(_Part(id, actions));
  @override
  void updateRenderObject(
    BuildContext context,
    covariant RenderMetaData renderObject,
  ) {
    renderObject.metaData = _Part(id, actions);
  }
}

/// Keep the avatar pinned to the bottom of the same shrinking card. Its
/// measured slot includes the gutter and is not a message to snapshot.
class HistoryMotionAvatar extends SingleChildRenderObjectWidget {
  const HistoryMotionAvatar({super.key, required super.child});
  @override
  RenderObject createRenderObject(BuildContext context) => _BodyBox(null);
}

class _BodyBox extends RenderMetaData {
  _BodyBox(_Part? part) : super(metaData: part);
  _RowBox? _row;

  @override
  void attach(PipelineOwner owner) {
    super.attach(owner);
    RenderObject? ancestor = parent;
    while (ancestor != null && ancestor is! _RowBox) {
      ancestor = ancestor.parent;
    }
    if (ancestor is _RowBox) {
      _row = ancestor;
      if (metaData == null) ancestor._avatar = this;
    }
  }

  @override
  void detach() {
    if (_row?._avatar == this) _row?._avatar = null;
    _row = null;
    super.detach();
  }

  @override
  void paint(PaintingContext context, Offset offset) {
    final row = _row;
    if (row != null && row._moving) {
      final host = row._host;
      final part = metaData as _Part?;
      final previous = part == null
          ? host?._old[row.id]?.height
          : host?._parts[part.id];
      if (host != null && previous != null) {
        final delta =
            previous -
            (part == null
                ? row.size.height
                : localToGlobal(Offset.zero, ancestor: row).dy);
        if (delta.abs() >= 1) {
          final q = AtlasMotion.closeGap.transform(
            ((host._ms - host._delay) / 270).clamp(0, 1),
          );
          super.paint(context, offset + Offset(0, delta * (1 - q)));
          return;
        }
      }
    }
    super.paint(context, offset);
  }
}

/// Move the complete card, including its backdrop, timestamp and avatar.

class HistoryMotionRow extends SingleChildRenderObjectWidget {
  const HistoryMotionRow({
    super.key,
    required this.id,
    this.mine = false,
    required super.child,
  });
  final String id;
  final bool mine;
  @override
  RenderObject createRenderObject(BuildContext context) =>
      _RowBox()..bind(context, id, mine);
  @override
  void updateRenderObject(
    BuildContext context,
    covariant RenderRepaintBoundary renderObject,
  ) {
    (renderObject as _RowBox).bind(context, id, mine);
  }
}

class _RowBox extends RenderRepaintBoundary {
  _BodyBox? _avatar;
  HistoryMotionState? _host;
  String id = '';
  bool mine = false;
  double? _delta;
  bool _moving = false;
  void bind(BuildContext context, String key, bool own) {
    final host = context.findAncestorStateOfType<HistoryMotionState>();
    if (host == _host && id == key && mine == own) return;
    _host?._rows.remove(this);
    _host = host;
    id = key;
    mine = own;
    if (attached) _register();
  }

  void _register() {
    _host?._rows.add(this);
    if (_host?._ghosts.isNotEmpty == true) {
      _start();
    } else {
      _stop();
    }
  }

  @override
  void attach(PipelineOwner owner) {
    super.attach(owner);
    _register();
  }

  @override
  void detach() {
    _host?._rows.remove(this);
    super.detach();
  }

  void _start() {
    _delta = null;
    _moving = true;
    markNeedsPaint();
  }

  void _stop() {
    if (!_moving) return;
    _moving = false;
    _delta = null;
    markNeedsPaint();
  }

  List<({String id, Rect rect, bool actions})> parts() {
    final items = <({String id, Rect rect, bool actions})>[];
    void visit(RenderObject child) {
      if (child is RenderMetaData && child.metaData is _Part) {
        final part = child.metaData! as _Part;
        if (child.hasSize) {
          items.add((
            id: part.id,
            rect: child.localToGlobal(Offset.zero, ancestor: this) & child.size,
            actions: part.actions,
          ));
        }
        return;
      }
      child.visitChildren(visit);
    }

    visitChildren(visit);
    return items.isNotEmpty
        ? items
        : [(id: id, rect: Offset.zero & size, actions: false)];
  }

  ui.Image? _capture(Rect region) {
    final current = layer;
    if (current is! OffsetLayer || !current.attached || _moving) return null;
    // Only the visible area, once, at 1x. A real-time texture can be
    // unavailable. Never block a mutation or a frame waiting for pixels.
    try {
      return current.toImageSync(region);
    } on Object {
      return null;
    }
  }

  @override
  void paint(PaintingContext context, Offset offset) {
    final host = _host;
    if (!_moving || host == null || host._ghosts.isEmpty) {
      super.paint(context, offset);
      return;
    }
    final root = host.context.findRenderObject();
    final before = host._old[id];
    final delta = _delta ??= before == null || root == null
        ? double.infinity
        : before.top - localToGlobal(Offset.zero, ancestor: root).dy;
    final elapsed = host._ms - host._delay;
    final grew = before != null && size.height > before.height + 1;
    final shrank = before != null && size.height < before.height - 1;
    if (delta.abs() < 1 && !grew && !shrank || elapsed >= 270) {
      _moving = false;
      super.paint(context, offset);
      return;
    }
    if (delta.abs() >= host._size.height * .85) {
      final opacity = AtlasMotion.easeOut.transform(
        (elapsed / 175).clamp(0, 1),
      );
      if (opacity > 0) {
        context.pushOpacity(offset, (opacity * 255).round(), super.paint);
      }
      return;
    }
    final q = AtlasMotion.closeGap.transform((elapsed / 270).clamp(0, 1));
    final origin = offset + Offset(0, delta * (1 - q));
    if (shrank) {
      // A deletion inside an author run shortens the backing card before
      // the remaining body rows have settled. Keep their backdrop in sync.
      final h = AtlasMotion.mix(before.height, size.height, q);
      final left = _avatar?.size.width ?? 0;
      context.canvas.drawRRect(
        RRect.fromRectAndCorners(
          Rect.fromLTWH(origin.dx + left, origin.dy, size.width - left, h),
          topLeft: const Radius.circular(18),
          topRight: const Radius.circular(18),
          bottomLeft: Radius.circular(mine ? 18 : 4),
          bottomRight: Radius.circular(mine ? 4 : 18),
        ),
        Paint()..color = mine ? host.widget.accent : host.widget.surface,
      );
    }
    if (grew) {
      // Removing the gap between two runs of the same author can merge
      // their cards. Reveal the added height only as the gap closes.
      final h = AtlasMotion.mix(before.height, size.height, q);
      context.pushClipRect(
        needsCompositing,
        origin,
        Rect.fromLTWH(0, 0, size.width, h),
        super.paint,
      );
    } else {
      super.paint(context, origin);
    }
  }
}

typedef _Dot = ({
  Offset origin,
  double birth,
  double life,
  double dx,
  double dy,
  double curl,
  double radius,
  int rgb,
});

class _Ghost {
  _Ghost(this.id, this.rect, this.image, this.tint);
  final String id;
  final Rect rect;
  ui.Image? image;
  final Color tint;
  final dots = <_Dot>[];
  late Float32List _transforms, _rects;
  late Int32List _colors;
  double delay = 0;
  double get area => rect.width * rect.height;
  void release() {
    image?.dispose();
    image = null;
  }

  void populate(double step, int limit, Color ink, Color accent) {
    dots.clear();
    final random = math.Random(id.hashCode);
    final r = random.nextDouble;
    samples:
    for (double y = rect.top + step / 2; y < rect.bottom; y += step) {
      for (double x = rect.left + step / 2; x < rect.right; x += step) {
        if (dots.length >= limit) break samples;
        final u = (x - rect.left) / rect.width;
        final stroke = (y - rect.top) % 18 < 5 && u > .06 && u < .72;
        dots.add((
          origin: Offset(x, y),
          birth: delay + 390 * (1.225 - u + (r() - .5) * .24) / 1.45,
          life: 245 + 245 * r(),
          dx: (r() - .26) * 82,
          dy: 15 + 75 * r(),
          curl: 24 * r() - 12,
          radius: step * (.26 + .4 * r()),
          rgb:
              (stroke
                      ? ink
                      : r() < .18
                      ? accent
                      : tint)
                  .toARGB32() &
              0xffffff,
        ));
      }
    }
    _transforms = Float32List(dots.length * 4);
    _rects = Float32List(dots.length * 4);
    _colors = Int32List(dots.length);
    for (int i = 0; i < dots.length; i++) {
      _rects[i * 4 + 2] = 16;
      _rects[i * 4 + 3] = 16;
    }
  }

  void paintDots(Canvas canvas, ui.Image sprite, double ms, Paint brush) {
    int n = 0;
    for (final dot in dots) {
      final t = (ms - dot.birth) / dot.life;
      if (t < 0 || t >= 1) continue;
      final spread = t * (1.6 - .6 * t);
      final radius = dot.radius * (1 - .74 * t);
      final alpha = .82 * (1 - t * t) * math.min(1.0, 9 * t);
      final index = n * 4;
      _transforms[index] = radius / 8;
      _transforms[index + 2] =
          dot.origin.dx + dot.dx * spread + dot.curl * math.sin(5 * t) - radius;
      _transforms[index + 3] =
          dot.origin.dy - dot.dy * spread + 18 * t * t - radius;
      _colors[n++] = ((alpha * 255).round() << 24) | dot.rgb;
    }
    if (n == 0) return;
    canvas.drawRawAtlas(
      sprite,
      Float32List.sublistView(_transforms, 0, n * 4),
      Float32List.sublistView(_rects, 0, n * 4),
      Int32List.sublistView(_colors, 0, n),
      BlendMode.modulate,
      null,
      brush,
    );
  }
}

class _Cloud extends CustomPainter {
  _Cloud(this.host) : super(repaint: host._clock);
  final HistoryMotionState host;
  @override
  bool shouldRepaint(_Cloud oldDelegate) => host != oldDelegate.host;
  @override
  void paint(Canvas canvas, Size size) {
    if (host._ghosts.isEmpty) return;
    canvas.save();
    canvas.clipRect(Offset.zero & size);
    final brush = Paint();
    final ms = host._ms;
    for (final g in host._ghosts) {
      final p = ((ms - g.delay) / 390).clamp(0.0, 1.0);
      if (p < 1) {
        final bounds = g.rect;
        canvas.saveLayer(
          bounds,
          Paint()..color = Colors.white.withValues(alpha: 1 - p * p * p * p),
        );
        final image = g.image;
        if (image != null) {
          canvas.drawImageRect(
            image,
            Rect.fromLTWH(
              0,
              0,
              image.width.toDouble(),
              image.height.toDouble(),
            ),
            bounds,
            brush,
          );
        } else {
          canvas.drawRRect(
            RRect.fromRectAndRadius(bounds, const Radius.circular(12)),
            Paint()..color = g.tint,
          );
        }
        final middle = 1.225 - 1.45 * p;
        final mask = Rect.fromLTWH(
          bounds.left + (middle - 1.225) * bounds.width,
          bounds.top,
          bounds.width * 2.45,
          bounds.height,
        );
        canvas.drawRect(
          bounds,
          Paint()
            ..blendMode = BlendMode.dstIn
            ..shader = const LinearGradient(
              colors: [Colors.white, Color(0x00ffffff)],
              stops: [.43, .57],
            ).createShader(mask),
        );
        canvas.restore();
      }
      g.paintDots(canvas, host._sprite!, ms, brush);
    }
    canvas.restore();
  }
}
