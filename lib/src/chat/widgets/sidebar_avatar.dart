import 'dart:async';

import 'package:flutter/material.dart';
import 'package:flutter/services.dart';

import '../../app/theme.dart';

/// The collapsed row has no hidden preview or row-level badge, including
/// the semantics tree. A name is available by hover, keyboard or screen reader.
class SidebarAvatar extends StatefulWidget {
  const SidebarAvatar({
    super.key,
    required this.name,
    required this.avatar,
    required this.selected,
    required this.onTap,
    this.onLongPress,
  });
  final String name;
  final Widget avatar;
  final bool selected;
  final VoidCallback onTap;
  final VoidCallback? onLongPress;

  @override
  State<SidebarAvatar> createState() => _SidebarAvatarState();
}

class _SidebarAvatarState extends State<SidebarAvatar> {
  final _hint = OverlayPortalController();
  final _anchor = LayerLink();
  Timer? _timer;
  bool _hover = false, _keyboard = false;

  void _dismiss() {
    _timer?.cancel();
    if (_hint.isShowing) _hint.hide();
  }

  void _onHover(bool active) {
    _hover = active;
    if (_keyboard) return;
    _dismiss();
    if (active) {
      _timer = Timer(const Duration(milliseconds: 220), () {
        if (mounted && _hover && ModalRoute.isCurrentOf(context) != false) {
          _hint.show();
        }
      });
    }
  }

  void _onFocus(bool focused) {
    _keyboard =
        focused &&
        !_hover &&
        FocusManager.instance.highlightMode == FocusHighlightMode.traditional;
    if (_keyboard) {
      _timer?.cancel();
      _hint.show();
    } else if (!_hover) {
      _dismiss();
    }
  }

  void _activate() {
    _dismiss();
    widget.onTap();
  }

  @override
  void dispose() {
    _timer?.cancel();
    super.dispose();
  }

  @override
  Widget build(BuildContext context) {
    final colors = GrchatColors.of(context);
    return Semantics(
      button: true,
      selected: widget.selected,
      label: widget.name,
      onTap: _activate,
      onLongPress: widget.onLongPress,
      excludeSemantics: true,
      child: Focus(
        canRequestFocus: false,
        onKeyEvent: (_, event) {
          if (event is KeyDownEvent &&
              event.logicalKey == LogicalKeyboardKey.escape &&
              _hint.isShowing) {
            _dismiss();
            return KeyEventResult.handled;
          }
          return KeyEventResult.ignored;
        },
        child: OverlayPortal(
          controller: _hint,
          overlayChildBuilder: (context) => Positioned(
            left: 0,
            top: 0,
            child: IgnorePointer(
              child: CompositedTransformFollower(
                link: _anchor,
                showWhenUnlinked: false,
                targetAnchor: Alignment.centerRight,
                followerAnchor: Alignment.centerLeft,
                offset: const Offset(12, 0),
                child: ExcludeSemantics(
                  child: Material(
                    elevation: 3,
                    color: colors.surfaceElevated,
                    shape: RoundedRectangleBorder(
                      side: BorderSide(color: colors.borderSubtle),
                      borderRadius: BorderRadius.circular(10),
                    ),
                    child: Container(
                      constraints: const BoxConstraints(maxWidth: 288),
                      padding: const EdgeInsets.symmetric(
                        vertical: 7,
                        horizontal: 12,
                      ),
                      child: Text(
                        widget.name,
                        key: const ValueKey('sidebar.avatar.name'),
                        maxLines: 2,
                        overflow: TextOverflow.ellipsis,
                        style: TextStyle(
                          color: colors.textPrimary,
                          fontSize: 13,
                          fontWeight: FontWeight.w600,
                        ),
                      ),
                    ),
                  ),
                ),
              ),
            ),
          ),
          child: CompositedTransformTarget(
            link: _anchor,
            child: InkWell(
              onTap: _activate,
              onLongPress: widget.onLongPress == null
                  ? null
                  : () {
                      _dismiss();
                      widget.onLongPress?.call();
                    },
              onHover: _onHover,
              onFocusChange: _onFocus,
              borderRadius: BorderRadius.circular(14),
              child: AnimatedContainer(
                duration: MediaQuery.disableAnimationsOf(context)
                    ? Duration.zero
                    : const Duration(milliseconds: 150),
                height: 58,
                decoration: BoxDecoration(
                  color: widget.selected
                      ? colors.surfaceSelected
                      : Colors.transparent,
                  borderRadius: BorderRadius.circular(14),
                ),
                alignment: Alignment.center,
                child: ExcludeSemantics(child: widget.avatar),
              ),
            ),
          ),
        ),
      ),
    );
  }
}
