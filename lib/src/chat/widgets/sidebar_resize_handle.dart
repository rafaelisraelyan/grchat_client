import 'package:flutter/gestures.dart';
import 'package:flutter/material.dart';
import 'package:flutter/services.dart';

import '../../app/theme.dart';
import '../adaptive_workspace.dart';

class SidebarResizeHandle extends StatefulWidget {
  const SidebarResizeHandle({
    super.key,
    required this.layout,
    required this.preference,
    required this.rooms,
    required this.onPreview,
    required this.onCommit,
  });

  final AdaptiveWorkspaceLayout layout;
  final SidebarSize preference;
  final bool rooms;
  final ValueChanged<SidebarSize?> onPreview;
  final ValueChanged<SidebarSize> onCommit;

  static const hitWidth = 8.0;

  @override
  State<SidebarResizeHandle> createState() => _SidebarResizeHandleState();
}

class _SidebarResizeHandleState extends State<SidebarResizeHandle> {
  bool _hover = false, _focused = false;
  double _origin = 0, _width = 0;
  SidebarSize? _drag;
  late SidebarSize _initial;
  final _focus = FocusNode(debugLabel: 'sidebar resize');
  FocusNode? _previousFocus;

  @override
  void dispose() {
    _focus.dispose();
    super.dispose();
  }

  void _start(DragStartDetails details) {
    if (!_focus.hasFocus) {
      _previousFocus = FocusManager.instance.primaryFocus;
      _focus.requestFocus();
    }
    _origin = details.globalPosition.dx;
    _width = widget.layout.sidebar;
    _initial = widget.preference;
    setState(() => _drag = _initial);
  }

  void _update(DragUpdateDetails details) {
    final old = _drag;
    if (old == null) return;
    final delta = details.globalPosition.dx - _origin;
    final width = _width + delta;
    final next = SidebarGeometry.drag(
      old,
      width,
      budget: widget.layout.sidebarBudget,
      rooms: widget.rooms,
    );
    // Remember the width at grab time, not the narrowest drag sample.
    _drag = next.compact && !widget.rooms
        ? (width: _initial.width, compact: true)
        : next;
    if (_drag != old) widget.onPreview(_drag);
  }

  void _end({bool cancel = false}) {
    final result = _drag;
    if (result == null || !mounted) return;
    final previous = _previousFocus;
    _previousFocus = null;
    if (_focus.hasPrimaryFocus &&
        (previous?.context?.mounted ?? false) &&
        previous!.canRequestFocus) {
      previous.requestFocus();
    }
    setState(() {
      _drag = null;
      _hover = false;
      _focused = false;
    });
    if (cancel) {
      widget.onPreview(null);
    } else {
      widget.onCommit(result);
    }
  }

  void _toggle() {
    if (widget.rooms || _drag != null) return;
    final p = widget.preference;
    widget.onCommit((width: p.width, compact: !p.compact));
  }

  SidebarSize _adjusted(bool grow) {
    final current = widget.layout.sidebar;
    if (!widget.rooms &&
        (widget.layout.avatarsOnly ||
            (!grow && current <= SidebarGeometry.minimum))) {
      return (width: widget.preference.width, compact: !grow);
    }
    return SidebarGeometry.drag(
      widget.preference,
      current + (grow ? SidebarGeometry.step : -SidebarGeometry.step),
      budget: widget.layout.sidebarBudget,
      rooms: widget.rooms,
    );
  }

  void _adjust(bool grow) {
    if (_drag != null || !_canAdjust(grow)) return;
    widget.onCommit(_adjusted(grow));
  }

  bool _canAdjust(bool grow) {
    if (widget.layout.avatarsOnly) return grow;
    return grow
        ? widget.layout.sidebar < widget.layout.sidebarBudget
        : !widget.rooms || widget.layout.sidebar > SidebarGeometry.minimum;
  }

  String _announce(bool grow) {
    final next = _adjusted(grow);
    if (!widget.rooms && next.compact) return 'Только аватары';
    final width = next.width ?? widget.layout.expandedSidebar;
    return width
        .clamp(SidebarGeometry.minimum, widget.layout.sidebarBudget)
        .round()
        .toString();
  }

  @override
  Widget build(BuildContext context) {
    final compact = widget.layout.avatarsOnly;
    final toggle = compact ? 'Развернуть список' : 'Свернуть список';
    final visible = _hover || _focused || _drag != null;
    return Semantics(
      slider: true,
      label: 'Ширина боковой панели',
      value: compact ? 'Только аватары' : '${widget.layout.sidebar.round()}',
      increasedValue: _canAdjust(true) ? _announce(true) : null,
      decreasedValue: _canAdjust(false) ? _announce(false) : null,
      hint: widget.rooms ? 'Стрелки влево и вправо' : '$toggle, Enter',
      onIncrease: _canAdjust(true) ? () => _adjust(true) : null,
      onDecrease: _canAdjust(false) ? () => _adjust(false) : null,
      onTap: widget.rooms ? null : _toggle,
      child: CallbackShortcuts(
        bindings: {
          const SingleActivator(LogicalKeyboardKey.arrowLeft): () =>
              _adjust(false),
          const SingleActivator(LogicalKeyboardKey.arrowRight): () =>
              _adjust(true),
          if (!widget.rooms)
            const SingleActivator(LogicalKeyboardKey.enter): _toggle,
          if (!widget.rooms)
            const SingleActivator(LogicalKeyboardKey.space): _toggle,
          if (_drag != null)
            const SingleActivator(LogicalKeyboardKey.escape): () =>
                _end(cancel: true),
        },
        child: FocusableActionDetector(
          focusNode: _focus,
          mouseCursor: SystemMouseCursors.resizeColumn,
          onShowFocusHighlight: (value) => setState(() => _focused = value),
          child: MouseRegion(
            onEnter: (_) => setState(() => _hover = true),
            onExit: (_) => setState(() => _hover = false),
            cursor: SystemMouseCursors.resizeColumn,
            child: Listener(
              onPointerCancel: (_) => _end(cancel: true),
              child: GestureDetector(
                behavior: HitTestBehavior.opaque,
                excludeFromSemantics: true,
                onDoubleTap: widget.rooms ? null : _toggle,
                dragStartBehavior: DragStartBehavior.down,
                onHorizontalDragStart: _start,
                onHorizontalDragUpdate: _update,
                onHorizontalDragEnd: (_) => _end(),
                onHorizontalDragCancel: () => _end(cancel: true),
                child: Center(
                  child: AnimatedContainer(
                    key: const ValueKey('atlas.resize.indicator'),
                    width: 2,
                    height: double.infinity,
                    duration: MediaQuery.disableAnimationsOf(context)
                        ? Duration.zero
                        : const Duration(milliseconds: 100),
                    color: visible
                        ? GrchatColors.of(context).accent
                        : Colors.transparent,
                  ),
                ),
              ),
            ),
          ),
        ),
      ),
    );
  }
}
