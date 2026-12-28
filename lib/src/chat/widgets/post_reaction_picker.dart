import 'dart:async';
import 'dart:math' as math;

import 'package:flutter/gestures.dart';
import 'package:flutter/material.dart';
import 'package:flutter/services.dart';

import '../../widgets/action_hints.dart';
import '../../widgets/atlas_motion.dart';
import '../../app/theme.dart';
import '../post_repository.dart';

class PostReactionPicker extends StatefulWidget {
  const PostReactionPicker({
    super.key,
    required this.enabled,
    required this.selected,
    required this.recent,
    required this.onSelected,
  });

  final bool enabled;
  final PostReaction? selected;
  final ValueGetter<List<PostReaction>> recent;
  final ValueChanged<PostReaction> onSelected;

  @override
  State<PostReactionPicker> createState() => _PostReactionPickerState();
}

class _PostReactionPickerState extends State<PostReactionPicker> {
  static const _margin = GrchatSpace.x2;
  static const _quickWidth = 6 * 44.0 + 8;
  static const _quickHeight = 56.0;
  static const _expandedWidth = 296.0;
  static const _expandedHeight = 232.0;

  final _portal = OverlayPortalController();
  final _trigger = FocusNode(debugLabel: 'Выбрать реакцию');
  final _first = FocusNode(debugLabel: 'Первая реакция');
  Timer? _closeTimer;
  ScrollPosition? _scroll;
  String _search = '';
  bool _expanded = false;
  bool _overTrigger = false;
  bool _overPanel = false;
  bool _focusInPanel = false;
  bool _restoringFocus = false;

  @override
  void initState() {
    super.initState();
    _trigger.addListener(_triggerFocusChanged);
  }

  @override
  void didUpdateWidget(PostReactionPicker oldWidget) {
    super.didUpdateWidget(oldWidget);
    if (oldWidget.enabled && !widget.enabled && _portal.isShowing) {
      // The portal is being rebuilt. Hide its contents immediately and
      // detach the overlay only once the widget tree has settled.
      WidgetsBinding.instance.addPostFrameCallback((_) {
        if (mounted && !widget.enabled) _close();
      });
    }
  }

  void _triggerFocusChanged() {
    if (_trigger.hasFocus && !_restoringFocus) _openQuick();
    if (!_trigger.hasFocus) _deferClose();
  }

  @override
  void didChangeDependencies() {
    super.didChangeDependencies();
    final position = Scrollable.maybeOf(context)?.position;
    if (_scroll == position) return;
    _scroll?.removeListener(_close);
    _scroll = position;
    _scroll?.addListener(_close);
  }

  @override
  void dispose() {
    _closeTimer?.cancel();
    _scroll?.removeListener(_close);
    _trigger.removeListener(_triggerFocusChanged);
    _trigger.dispose();
    _first.dispose();
    super.dispose();
  }

  void _open({bool expanded = false, bool moveFocus = false}) {
    if (!widget.enabled) return;
    _closeTimer?.cancel();
    if (!_portal.isShowing || expanded != _expanded) {
      setState(() {
        _expanded = expanded;
        _search = '';
      });
      _portal.show();
    }
    if (moveFocus) _first.requestFocus();
  }

  void _close({bool restoreFocus = false}) {
    _closeTimer?.cancel();
    if (!_portal.isShowing) return;
    if (restoreFocus) {
      _restoringFocus = true;
      _trigger.requestFocus();
      WidgetsBinding.instance.addPostFrameCallback((_) {
        _restoringFocus = false;
      });
    }
    _overPanel = false;
    _focusInPanel = false;
    _portal.hide();
  }

  void _deferClose() {
    _closeTimer?.cancel();
    _closeTimer = Timer(const Duration(milliseconds: 260), () {
      if (!_overTrigger && !_overPanel && !_focusInPanel) _close();
    });
  }

  KeyEventResult _onKey(FocusNode _, KeyEvent event) {
    if (event is! KeyDownEvent) return KeyEventResult.ignored;
    if (event.logicalKey == LogicalKeyboardKey.escape && _portal.isShowing) {
      _close(restoreFocus: true);
      return KeyEventResult.handled;
    }
    if (event.logicalKey == LogicalKeyboardKey.arrowUp &&
        _trigger.hasPrimaryFocus) {
      _open(expanded: true, moveFocus: true);
      return KeyEventResult.handled;
    }
    return KeyEventResult.ignored;
  }

  void _openQuick() {
    if (_portal.isShowing) {
      _closeTimer?.cancel();
    } else {
      _open();
    }
  }

  @override
  Widget build(BuildContext context) {
    return OverlayPortal.overlayChildLayoutBuilder(
      controller: _portal,
      overlayChildBuilder: _buildOverlay,
      child: TapRegion(
        groupId: this,
        onTapOutside: (_) => _close(),
        child: Focus(
          onKeyEvent: _onKey,
          child: MouseRegion(
            onEnter: (_) {
              _overTrigger = true;
              _openQuick();
            },
            onExit: (_) {
              _overTrigger = false;
              _deferClose();
            },
            child: IconButton(
              focusNode: _trigger,
              tooltip: 'Выбрать реакцию',
              style: IconButton.styleFrom(
                fixedSize: const Size.square(32),
                minimumSize: Size.zero,
                padding: EdgeInsets.zero,
                shape: RoundedRectangleBorder(
                  borderRadius: BorderRadius.circular(8),
                ),
                tapTargetSize: MaterialTapTargetSize.shrinkWrap,
              ),
              onPressed: widget.enabled ? _openQuick : null,
              icon: const Icon(Icons.add_reaction_outlined, size: 18),
            ).labelOnly,
          ),
        ),
      ),
    );
  }

  Widget _buildOverlay(BuildContext context, OverlayChildLayoutInfo info) {
    if (!widget.enabled) return const SizedBox.shrink();
    final colors = GrchatColors.of(context);
    final overlaySize = info.overlaySize;
    final availableWidth = overlaySize.width - 2 * _margin;
    final availableHeight = overlaySize.height - 2 * _margin;
    if (availableWidth <= 0 || availableHeight <= 0) {
      return const SizedBox.shrink();
    }
    final anchor = MatrixUtils.transformRect(
      info.childPaintTransform,
      Offset.zero & info.childSize,
    );
    final width = math.min(
      _expanded ? _expandedWidth : _quickWidth,
      availableWidth,
    );
    final height = math.min(
      _expanded ? _expandedHeight : _quickHeight,
      availableHeight,
    );
    const anchorGap = GrchatSpace.x1;
    final above = anchor.top - _margin - anchorGap;
    final below = overlaySize.height - anchor.bottom - _margin - anchorGap;
    final top = above >= height || above >= below
        ? anchor.top - height - anchorGap
        : anchor.bottom + anchorGap;
    // Keep the quick row on the post even when the trigger follows
    // just one reaction count near its left edge.
    final left = (anchor.left - 40).clamp(
      _margin,
      overlaySize.width - width - _margin,
    );
    final origin = Alignment(
      anchor.center.dx > left + width / 2 ? 1 : -1,
      top < anchor.top ? 1 : -1,
    );

    return Stack(
      children: [
        Positioned(
          top: top.clamp(_margin, overlaySize.height - height - _margin),
          left: left,
          width: width,
          height: height,
          child: TapRegion(
            key: const ValueKey('publication-reaction-panel'),
            groupId: this,
            child: Focus(
              canRequestFocus: false,
              onKeyEvent: _onKey,
              onFocusChange: (focused) {
                _focusInPanel = focused;
                if (focused) {
                  _closeTimer?.cancel();
                } else {
                  _deferClose();
                }
              },
              child: MouseRegion(
                onEnter: (_) {
                  _overPanel = true;
                  _closeTimer?.cancel();
                },
                onExit: (_) {
                  _overPanel = false;
                  _deferClose();
                },
                child: Listener(
                  behavior: HitTestBehavior.opaque,
                  onPointerSignal: (event) {
                    if (event is PointerScrollEvent) {
                      GestureBinding.instance.pointerSignalResolver.register(
                        event,
                        (_) {
                          if (!_expanded && event.scrollDelta.dy < 0) {
                            _open(expanded: true);
                          }
                        },
                      );
                    }
                  },
                  child: TweenAnimationBuilder<double>(
                    key: ValueKey(_expanded),
                    tween: Tween(begin: 0.0, end: 1.0),
                    duration: AtlasMotion.duration(context, 145),
                    curve: AtlasMotion.out,
                    builder: (context, progress, child) => Transform.scale(
                      key: const ValueKey('reaction.menu.scale'),
                      alignment: origin,
                      transformHitTests: false,
                      scale: AtlasMotion.mix(.945, 1, progress),
                      child: Opacity(opacity: progress, child: child),
                    ),
                    child: Material(
                      color: colors.surfaceElevated,
                      elevation: GrchatDepth.overlay.elevation,
                      shadowColor: GrchatDepth.shadow(
                        Theme.brightnessOf(context),
                      ),
                      shape: RoundedRectangleBorder(
                        borderRadius: BorderRadius.circular(GrchatRadius.modal),
                      ),
                      clipBehavior: Clip.antiAlias,
                      child: _expanded ? _expandedPanel(colors) : _quickPanel(),
                    ),
                  ),
                ),
              ),
            ),
          ),
        ),
      ],
    );
  }

  Widget _quickPanel() => SingleChildScrollView(
    scrollDirection: Axis.horizontal,
    primary: false,
    padding: const EdgeInsets.all(4),
    child: Row(
      children: [
        for (final (index, reaction) in PostReaction.values.indexed)
          _reaction(reaction, first: index == 0),
        IconButton(
          key: const ValueKey('reaction.more'),
          tooltip: 'Больше реакций',
          style: IconButton.styleFrom(fixedSize: const Size.square(44)),
          onPressed: () => _open(expanded: true, moveFocus: true),
          icon: const Icon(Icons.keyboard_arrow_up, size: 20),
        ).labelOnly,
      ],
    ),
  );

  Widget _expandedPanel(GrchatColors colors) {
    final recent = widget.recent();
    final available = <PostReaction>{...recent, ...PostReaction.values};
    final query = _search.trim().toLowerCase();
    final matching = query.isEmpty
        ? available
        : available.where(
            (reaction) =>
                reaction.label.toLowerCase().contains(query) ||
                reaction.emoji.contains(query),
          );

    return Padding(
      padding: const EdgeInsets.fromLTRB(12, 4, 8, 8),
      child: SingleChildScrollView(
        child: Column(
          crossAxisAlignment: CrossAxisAlignment.start,
          children: [
            Row(
              children: [
                const Expanded(
                  child: Text(
                    'Реакции',
                    style: TextStyle(fontWeight: FontWeight.w600),
                  ),
                ),
                IconButton(
                  tooltip: 'Закрыть реакции',
                  onPressed: () => _close(restoreFocus: true),
                  visualDensity: VisualDensity.compact,
                  icon: const Icon(Icons.close, size: 18),
                ).labelOnly,
              ],
            ),
            TextField(
              onChanged: (value) => setState(() => _search = value),
              style: const TextStyle(fontSize: 13),
              decoration: InputDecoration(
                hintText: 'Поиск реакции',
                prefixIcon: const Icon(Icons.search, size: 17),
                isDense: true,
                filled: true,
                fillColor: colors.surface,
                contentPadding: const EdgeInsets.symmetric(vertical: 9),
                border: OutlineInputBorder(
                  borderRadius: BorderRadius.circular(8),
                  borderSide: BorderSide.none,
                ),
              ),
            ),
            const SizedBox(height: 8),
            Text(
              recent.isNotEmpty && query.isEmpty
                  ? 'Недавние в начале'
                  : 'Доступные реакции',
              style: TextStyle(fontSize: 11, color: colors.textMuted),
            ),
            const SizedBox(height: 4),
            if (matching.isEmpty)
              const Padding(
                padding: EdgeInsets.symmetric(vertical: 10),
                child: Text('Ничего не найдено'),
              )
            else
              Wrap(
                spacing: 4,
                runSpacing: 4,
                children: [
                  for (final (index, reaction) in matching.indexed)
                    _reaction(reaction, first: index == 0),
                ],
              ),
            Align(
              alignment: AlignmentDirectional.centerEnd,
              child: TextButton.icon(
                style: TextButton.styleFrom(
                  foregroundColor: colors.textSecondary,
                ),
                onPressed: () => _open(moveFocus: true),
                icon: const Icon(Icons.keyboard_arrow_down, size: 16),
                label: const Text('Свернуть'),
              ),
            ),
          ],
        ),
      ),
    );
  }

  Widget _reaction(PostReaction reaction, {required bool first}) {
    return _EmojiButton(
      key: ValueKey(reaction),
      reaction: reaction,
      focusNode: first ? _first : null,
      selected: widget.selected == reaction,
      onPressed: () {
        if (!mounted || !widget.enabled || !_portal.isShowing) return;
        _close(restoreFocus: _focusInPanel);
        widget.onSelected(reaction);
      },
    );
  }
}

class _EmojiButton extends StatefulWidget {
  const _EmojiButton({
    super.key,
    required this.reaction,
    required this.focusNode,
    required this.selected,
    required this.onPressed,
  });

  final PostReaction reaction;
  final FocusNode? focusNode;
  final bool selected;
  final VoidCallback onPressed;

  @override
  State<_EmojiButton> createState() => _EmojiButtonState();
}

class _EmojiButtonState extends State<_EmojiButton> {
  bool _hovered = false;
  bool _focused = false;

  @override
  Widget build(BuildContext context) {
    final colors = GrchatColors.of(context);
    return MouseRegion(
      onEnter: (_) => setState(() => _hovered = true),
      onExit: (_) => setState(() => _hovered = false),
      child: Focus(
        canRequestFocus: false,
        onFocusChange: (value) => setState(() => _focused = value),
        child: IconButton(
          focusNode: widget.focusNode,
          isSelected: widget.selected,
          tooltip: widget.reaction.label,
          onPressed: widget.onPressed,
          style: IconButton.styleFrom(
            fixedSize: const Size.square(44),
            minimumSize: Size.zero,
            padding: EdgeInsets.zero,
            backgroundColor: widget.selected ? colors.surfaceSelected : null,
            tapTargetSize: MaterialTapTargetSize.shrinkWrap,
            shape: RoundedRectangleBorder(
              borderRadius: BorderRadius.circular(8),
            ),
          ),
          icon: AnimatedScale(
            scale: _hovered || _focused ? 1.12 : 1,
            curve: AtlasMotion.out,
            duration: AtlasMotion.duration(context, 120),
            child: ExcludeSemantics(
              child: Text(
                widget.reaction.emoji,
                // This is the icon inside a 44 dp button. Its accessible
                // name comes from the label, which still scales normally.
                textScaler: TextScaler.noScaling,
                style: const TextStyle(fontSize: 23, height: 1),
              ),
            ),
          ),
        ).labelOnly,
      ),
    );
  }
}
