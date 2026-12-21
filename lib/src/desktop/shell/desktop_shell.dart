import 'dart:async';
import 'dart:math' as math;

import 'package:flutter/material.dart';
import 'package:flutter/services.dart';
import 'package:flutter_riverpod/flutter_riverpod.dart';

import '../../app/providers.dart';
import '../../call/call_state.dart';
import '../../call/group_call.dart';
import '../../update/update_service.dart';
import '../../voice/voice_state.dart';
import '../../widgets/connection_banner.dart';
import '../motion_window.dart';
import 'native_caption.dart';
import 'player_panel.dart';
import 'shell_activity.dart';
import 'shell_bar.dart';
import 'update_panel.dart';

/// The native controls own the right edge. The app navigator keeps its own
/// overlays, including call routes, below the caption. This outer overlay is
/// for tooltips in the caption, which otherwise lack an Overlay ancestor.
class DesktopShell extends ConsumerStatefulWidget {
  const DesktopShell({
    super.key,
    required this.caption,
    required this.navigator,
    required this.child,
  });

  final NativeCaption caption;
  final GlobalKey<NavigatorState> navigator;
  final Widget child;

  @override
  ConsumerState<DesktopShell> createState() => _DesktopShellState();
}

class _DesktopShellState extends ConsumerState<DesktopShell> {
  late final _entry = OverlayEntry(builder: _content);
  bool _presenting = false;
  final _header = FocusScopeNode(
    debugLabel: 'Window controls',
    traversalEdgeBehavior: TraversalEdgeBehavior.parentScope,
  );
  FocusNode? _previous;

  // A Navigator can keep tab traversal inside its current route. F6 moves
  // between the app and title bar without disturbing editor tab order.
  KeyEventResult _focusHeader(FocusNode _, KeyEvent event) {
    if (event is! KeyDownEvent ||
        _presenting ||
        _header.context == null ||
        (event.logicalKey != LogicalKeyboardKey.f6 &&
            !(event.logicalKey == LogicalKeyboardKey.escape &&
                _header.hasFocus))) {
      return KeyEventResult.ignored;
    }
    final keys = HardwareKeyboard.instance;
    if (keys.isControlPressed || keys.isAltPressed || keys.isMetaPressed) {
      return KeyEventResult.ignored;
    }
    if (_header.hasFocus) {
      final previous = _previous;
      _previous = null;
      if (previous != null &&
          previous.context?.mounted == true &&
          previous.canRequestFocus) {
        previous.requestFocus();
      } else {
        _header.unfocus();
      }
      return KeyEventResult.handled;
    }
    final focus = FocusManager.instance.primaryFocus;
    final owner = focus?.context;
    if (owner != null && owner.mounted && ModalRoute.of(owner) is PopupRoute) {
      return KeyEventResult.ignored;
    }
    final nodes = _header.traversalDescendants.where(
      (n) => n.canRequestFocus && !n.skipTraversal,
    );
    if (nodes.isEmpty) return KeyEventResult.ignored;
    _previous = focus;
    (keys.isShiftPressed ? nodes.last : nodes.first).requestFocus();
    return KeyEventResult.handled;
  }

  @override
  void didUpdateWidget(DesktopShell oldWidget) {
    super.didUpdateWidget(oldWidget);
    _entry.markNeedsBuild();
  }

  @override
  void dispose() {
    _entry.remove();
    _entry.dispose();
    _header.dispose();
    super.dispose();
  }

  Future<void> _open(Future<void> Function(BuildContext) present) async {
    final target = widget.navigator.currentState?.overlay?.context;
    if (_presenting || target == null || !target.mounted) return;
    _presenting = true;
    try {
      await present(target);
    } finally {
      _presenting = false;
    }
  }

  void _activate(ShellActivity activity) {
    switch (activity.process) {
      case ShellProcess.offline:
      case ShellProcess.reconnecting:
        ref.read(connectionProvider).retryNow();
      case ShellProcess.call:
        switch (activity.call) {
          case ShellCall.direct:
            ref.read(callStateProvider.notifier).setMinimized(false);
          case ShellCall.group:
            ref.read(groupCallProvider.notifier).setMinimized(false);
          case ShellCall.voice:
            ref.read(voiceSessionProvider.notifier).setMinimized(false);
          case null:
            break;
        }
      case ShellProcess.player:
        unawaited(_open((context) => showPlayerPanel(context, ref)));
      case ShellProcess.critical:
      case ShellProcess.notice:
        ref.read(shellNoticeProvider.notifier).clear();
      case ShellProcess.none:
      case ShellProcess.restored:
      case ShellProcess.files:
        break;
    }
  }

  Widget _content(BuildContext context) => ValueListenableBuilder<CaptionFrame>(
    valueListenable: widget.caption,
    child: widget.child,
    builder: (context, frame, content) {
      final media = MediaQuery.of(context);
      final active = frame.height > 0;
      final height = math.min(frame.height, media.size.height);
      return Column(
        children: [
          SizedBox(
            width: double.infinity,
            height: height,
            child: active
                ? FocusScope(
                    node: _header,
                    child: ShellBar(
                      caption: widget.caption,
                      frame: frame,
                      onActivate: _activate,
                      onPlayer: () => unawaited(
                        _open((context) => showPlayerPanel(context, ref)),
                      ),
                      onUpdate: () => unawaited(_open(showUpdatePanel)),
                    ),
                  )
                : null,
          ),
          Expanded(
            child: ConnectionInCaption(
              visible: active,
              child: MediaQuery(
                data: media.copyWith(
                  size: Size(media.size.width, media.size.height - height),
                ),
                child: content!,
              ),
            ),
          ),
        ],
      );
    },
  );

  @override
  Widget build(BuildContext context) {
    ref.listen(updateCenterProvider.select((s) => s.status), (before, after) {
      if (before == after) return;
      final notice = ref.read(shellNoticeProvider.notifier);
      if (after == UpdateStatus.error && before != UpdateStatus.checking) {
        notice.show(
          ref.read(updateCenterProvider).message ??
              'Не удалось подготовить обновление',
          critical: true,
        );
      } else if (after == UpdateStatus.ready) {
        notice.show('Обновление проверено');
      } else if (after == UpdateStatus.available &&
          before == UpdateStatus.idle) {
        notice.show('Доступно обновление GRChat');
      }
    });
    return Focus(
      canRequestFocus: false,
      skipTraversal: true,
      onKeyEvent: _focusHeader,
      child: MotionWindow(child: Overlay(initialEntries: [_entry])),
    );
  }
}
