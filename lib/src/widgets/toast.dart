import 'atlas_motion.dart';

import 'dart:async';

import 'package:flutter/material.dart';

import '../app/theme.dart';

enum _Kind {
  info('Информация', Icons.info_outline_rounded, 2600),
  success('Готово', Icons.check_circle_outline_rounded, 2600),
  warning('Внимание', Icons.warning_amber_rounded, 4500),
  error('Ошибка', Icons.error_outline_rounded, 6500);

  const _Kind(this.label, this.icon, this.milliseconds);

  final String label;
  final IconData icon;
  final int milliseconds;
}

class _Notice {
  const _Notice(this.kind, this.text, {this.critical = false});

  final _Kind kind;
  final String text;
  final bool critical;
}

/// One transient notice per conversation or overlay. Banners and call actions
/// keep their independent lifetimes.
abstract final class Toast {
  static void show(BuildContext context, String text) =>
      _show(context, _Notice(_Kind.info, text));

  static void success(BuildContext context, String text) =>
      _show(context, _Notice(_Kind.success, text));

  static void warning(BuildContext context, String text) =>
      _show(context, _Notice(_Kind.warning, text));

  static void error(
    BuildContext context,
    String text, {
    bool critical = false,
  }) => _show(context, _Notice(_Kind.error, text, critical: critical));

  // Events may originate above the reading area (e.g. the chat toolbar).
  // Scope the host to its route so dialogs never paint behind their barriers.
  static final _hosts = Expando<_ToastViewportState>();
  static final _floating = Expando<OverlayEntry>();
  static final _persistent = Expando<List<_Notice>>();

  static void _show(BuildContext context, _Notice notice) {
    if (!context.mounted || notice.text.trim().isEmpty) return;
    final overlay = Overlay.maybeOf(context);
    if (overlay == null) return;
    final pending = _persistent[overlay];
    if (pending != null) {
      _enqueueCritical(pending, notice);
      return;
    }
    final route = ModalRoute.of(context);
    final host = route == null ? null : _hosts[route];
    if (host != null && host.mounted) {
      host.present(notice);
      return;
    }

    _showFloating(overlay, notice);
    if (!notice.critical && route is PopupRoute) {
      // Do not leave a dialog's confirmation over a different conversation.
      final entry = _floating[overlay];
      route.popped.then((_) {
        if (overlay.mounted && _floating[overlay] == entry) _remove(overlay);
      });
    }
  }

  static void _enqueueCritical(List<_Notice> pending, _Notice notice) {
    if (notice.critical && !pending.any((item) => item.text == notice.text)) {
      pending.add(notice);
    }
  }

  // A logout failure must remain readable after the settings route pops.
  static void _showFloating(OverlayState overlay, _Notice notice) {
    _remove(overlay);
    late final OverlayEntry entry;
    entry = OverlayEntry(
      builder: (context) => Positioned.fill(
        child: SafeArea(
          child: Padding(
            padding: EdgeInsets.only(
              bottom: MediaQuery.viewInsetsOf(context).bottom,
            ),
            child: _ToastCard(
              notice: notice,
              onDone: () {
                if (_floating[overlay] != entry) return;
                final pending = _persistent[overlay];
                _remove(overlay);
                if (pending != null && pending.length > 1) {
                  pending.removeAt(0);
                  _showFloating(overlay, pending.first);
                  _persistent[overlay] = pending;
                }
              },
            ),
          ),
        ),
      ),
    );
    _floating[overlay] = entry;
    if (notice.critical) _persistent[overlay] = [notice];
    overlay.insert(entry);
  }

  static void _remove(OverlayState overlay) {
    final entry = _floating[overlay];
    _floating[overlay] = null;
    _persistent[overlay] = null;
    entry?.remove();
    entry?.dispose();
  }
}

/// Occupies exactly the existing history rectangle above the growing composer.
class ToastViewport extends StatefulWidget {
  const ToastViewport({super.key, required this.child});

  final Widget child;

  @override
  State<ToastViewport> createState() => _ToastViewportState();
}

class _ToastViewportState extends State<ToastViewport> {
  ModalRoute<dynamic>? _route;
  final List<_Notice> _pending = [];

  @override
  void didChangeDependencies() {
    super.didChangeDependencies();
    final route = ModalRoute.of(context);
    if (route == _route) return;
    _detach();
    _route = route;
    if (route != null) Toast._hosts[route] = this;
  }

  void _detach() {
    final route = _route;
    if (route != null && Toast._hosts[route] == this) {
      Toast._hosts[route] = null;
    }
  }

  @override
  void dispose() {
    _detach();
    super.dispose();
  }

  void present(_Notice notice) {
    if (_pending.firstOrNull?.critical == true) {
      Toast._enqueueCritical(_pending, notice);
      return;
    }
    setState(() {
      _pending
        ..clear()
        ..add(notice);
    });
  }

  @override
  Widget build(BuildContext context) => Stack(
    fit: StackFit.expand,
    children: [
      widget.child,
      if (_pending.firstOrNull case final notice?)
        _ToastCard(
          key: ObjectKey(notice),
          notice: notice,
          onDone: () {
            if (_pending.firstOrNull == notice) {
              setState(() => _pending.removeAt(0));
            }
          },
        ),
    ],
  );
}

class _ToastCard extends StatefulWidget {
  const _ToastCard({super.key, required this.notice, required this.onDone});

  final _Notice notice;
  final VoidCallback onDone;

  @override
  State<_ToastCard> createState() => _ToastCardState();
}

class _ToastCardState extends State<_ToastCard>
    with SingleTickerProviderStateMixin {
  late final _animation = AnimationController(
    vsync: this,
    duration: const Duration(milliseconds: 205),
    reverseDuration: const Duration(milliseconds: 120),
  );
  Timer? _timer;
  bool _started = false;
  bool _dismissing = false;

  @override
  void didChangeDependencies() {
    super.didChangeDependencies();
    final reduced = MediaQuery.disableAnimationsOf(context);
    final accessible = MediaQuery.accessibleNavigationOf(context);
    if (_dismissing) return;
    if (reduced) _animation.value = 1;
    if (accessible) {
      _timer?.cancel();
      _timer = null;
    }
    if (!_started && !reduced) _animation.forward();
    _started = true;
    if (!widget.notice.critical && !accessible) {
      _timer ??= Timer(
        Duration(milliseconds: widget.notice.kind.milliseconds),
        _dismiss,
      );
    }
  }

  Future<void> _dismiss() async {
    if (_dismissing) return;
    _dismissing = true;
    _timer?.cancel();
    if (!MediaQuery.disableAnimationsOf(context)) {
      await _animation.reverse();
    }
    if (mounted) widget.onDone();
  }

  @override
  void dispose() {
    _timer?.cancel();
    _animation.dispose();
    super.dispose();
  }

  @override
  Widget build(BuildContext context) {
    final theme = Theme.of(context);
    final colors =
        theme.extension<GrchatColors>() ??
        (theme.brightness == Brightness.dark
            ? grchatDarkColors
            : grchatLightColors);
    final notice = widget.notice;
    final color = switch (notice.kind) {
      _Kind.info => colors.accent,
      _Kind.success => colors.success,
      _Kind.warning => colors.warning,
      _Kind.error => colors.danger,
    };
    final closable =
        notice.critical || MediaQuery.accessibleNavigationOf(context);
    final style = theme.textTheme.bodyMedium!.copyWith(
      fontSize: 13,
      height: 1.35,
      fontWeight: FontWeight.w500,
      color: colors.textPrimary,
    );
    final message = Padding(
      padding: const EdgeInsets.symmetric(vertical: 8),
      child: Semantics(
        liveRegion: true,
        label: '${notice.kind.label}. ${notice.text}',
        excludeSemantics: true,
        child: Text(notice.text, style: style),
      ),
    );
    return Padding(
      padding: const EdgeInsets.all(12),
      child: Align(
        alignment: Alignment.bottomCenter,
        child: FadeTransition(
          opacity: _animation,
          child: AnimatedBuilder(
            animation: _animation,
            builder: (context, item) {
              final p = AtlasMotion.out.transform(_animation.value);
              return Transform.translate(
                offset: Offset(0, -8 * (1 - p)),
                child: Transform.scale(scale: .97 + .03 * p, child: item),
              );
            },
            child: ConstrainedBox(
              constraints: const BoxConstraints(maxWidth: 360, minHeight: 38),
              child: LayoutBuilder(
                builder: (context, bounds) {
                  // Reserve the same space as the row. Short statuses must not
                  // introduce another scroll target or consume the user's click.
                  final right = closable ? 4.0 : 12.0;
                  final controls = 12 + 18 + 8 + right + (closable ? 48 : 0);
                  final painter =
                      TextPainter(
                        text: TextSpan(text: notice.text, style: style),
                        textDirection: Directionality.of(context),
                        textScaler: MediaQuery.textScalerOf(context),
                      )..layout(
                        maxWidth: (bounds.maxWidth - controls).clamp(0, 360),
                      );
                  final overflow = painter.height + 16 > bounds.maxHeight;
                  painter.dispose();
                  return IgnorePointer(
                    ignoring: !closable && !overflow,
                    child: DecoratedBox(
                      key: const ValueKey('gr-toast'),
                      decoration: BoxDecoration(
                        color: colors.surfaceElevated,
                        borderRadius: BorderRadius.circular(14),
                        border: Border.all(color: colors.borderSubtle),
                        boxShadow: [
                          BoxShadow(
                            color: theme.shadowColor.withValues(alpha: .14),
                            blurRadius: 12,
                            offset: const Offset(0, 3),
                          ),
                        ],
                      ),
                      child: Material(
                        type: MaterialType.transparency,
                        child: Padding(
                          padding: EdgeInsets.only(left: 12, right: right),
                          child: Row(
                            mainAxisSize: MainAxisSize.min,
                            children: [
                              Icon(notice.kind.icon, color: color, size: 18),
                              const SizedBox(width: 8),
                              Flexible(
                                child: overflow
                                    ? SingleChildScrollView(
                                        primary: false,
                                        child: message,
                                      )
                                    : message,
                              ),
                              if (closable)
                                SizedBox.square(
                                  dimension: 48,
                                  child: IconButton(
                                    tooltip: 'Закрыть уведомление',
                                    icon: const Icon(
                                      Icons.close_rounded,
                                      size: 18,
                                    ),
                                    onPressed: _dismiss,
                                  ),
                                ),
                            ],
                          ),
                        ),
                      ),
                    ),
                  );
                },
              ),
            ),
          ),
        ),
      ),
    );
  }
}
