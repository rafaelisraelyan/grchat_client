import 'player_volume.dart';
import '../../widgets/atlas_motion.dart';

import 'dart:math' as math;

import 'package:flutter/material.dart';
import 'package:flutter_riverpod/flutter_riverpod.dart';

import '../../app/theme.dart';
import '../../media/player/global_player.dart';
import '../../update/update_service.dart';
import 'native_caption.dart';
import 'player_panel.dart';
import 'shell_activity.dart';
import 'update_panel.dart';

Duration _motion(BuildContext context) =>
    MediaQuery.disableAnimationsOf(context)
    ? Duration.zero
    : const Duration(milliseconds: 170);

/// Keep the caption's hit-test rectangles in dp. DWM owns the strip to the
/// right of [CaptionFrame.reserved], including native hover, Snap and UIA.
class ShellBar extends ConsumerStatefulWidget {
  const ShellBar({
    super.key,
    required this.caption,
    required this.frame,
    required this.onActivate,
    required this.onPlayer,
    required this.onUpdate,
  });

  final NativeCaption caption;
  final CaptionFrame frame;
  final ValueChanged<ShellActivity> onActivate;
  final VoidCallback onPlayer;
  final VoidCallback onUpdate;

  @override
  ConsumerState<ShellBar> createState() => _ShellBarState();
}

class _ShellBarState extends ConsumerState<ShellBar> {
  CaptionRegions? _requested;

  @override
  void didUpdateWidget(ShellBar oldWidget) {
    super.didUpdateWidget(oldWidget);
    if (widget.caption != oldWidget.caption) _requested = null;
  }

  void _regions(CaptionRegions regions) {
    if (_requested == regions) return;
    _requested = regions;
    final caption = widget.caption;
    WidgetsBinding.instance.addPostFrameCallback((_) {
      if (mounted && widget.caption == caption && _requested == regions) {
        caption.configure(regions);
      }
    });
  }

  @override
  Widget build(BuildContext context) {
    final colors = GrchatColors.of(context);
    final dark = Theme.of(context).brightness == Brightness.dark;
    final activity = ref.watch(shellActivityProvider);
    final updating = ref.watch(
      updateCenterProvider.select((u) => u.info != null),
    );
    final scale = MediaQuery.textScalerOf(context).scale(13) / 13;
    final fill = colors.bgRail.withAlpha(255);
    return Material(
      key: const ValueKey('shell.caption'),
      color: fill,
      child: LayoutBuilder(
        builder: (context, box) {
          final width = box.maxWidth;
          final usable = width - widget.frame.reserved;
          final compactMedia =
              usable >= 370 &&
              activity.hasMedia &&
              activity.process != ShellProcess.player;
          final compactFile =
              usable >= 550 &&
              activity.files > 0 &&
              activity.process != ShellProcess.files;
          final indicators =
              (compactMedia ? 36.0 : 0.0) + (compactFile ? 36.0 : 0.0);
          final requested = switch (activity.process) {
            ShellProcess.none => 0.0,
            ShellProcess.player => 432 + 120.0 * (scale - 1).clamp(0, 1),
            _ => math.min(width * .58, 252.0 + 92 * (scale - 1).clamp(0, 1)),
          };
          final layout = captionLayout(
            width: width,
            reserved: widget.frame.reserved,
            statusWidth: requested,
            updateWidth: updating ? 110 + 70.0 * (scale - 1).clamp(0, 1) : 0,
            indicators: indicators,
          );
          final right = indicators + layout.update;
          _regions((
            end: right > 0 ? right + 6 : 0,
            centerStart: layout.centerStart,
            centerEnd: layout.centerStart + layout.centerWidth,
            dark: dark,
            background: fill.toARGB32(),
          ));
          return Stack(
            children: [
              if (layout.usable >= 40)
                Positioned(
                  left: 12,
                  top: 0,
                  bottom: 0,
                  child: _Brand(showName: layout.showWordmark && scale < 1.65),
                ),
              if (layout.centerWidth > 0)
                Positioned(
                  left: layout.centerStart,
                  top: 0,
                  bottom: 0,
                  width: layout.centerWidth,
                  child: SizedBox(
                    key: const ValueKey('shell.status'),
                    child: activity.process == ShellProcess.player
                        ? AtlasEnter(
                            ms: 180,
                            alpha: 0,
                            offset: const Offset(0, 8),
                            child: _MiniPlayer(onOpen: widget.onPlayer),
                          )
                        : _StatusPill(
                            activity: activity,
                            onActivate: () => widget.onActivate(activity),
                          ),
                  ),
                ),
              if (right > 0)
                Positioned(
                  right: widget.frame.reserved + 6,
                  top: 0,
                  bottom: 0,
                  width: right,
                  child: Row(
                    children: [
                      if (compactMedia)
                        _CaptionAction(
                          icon: Icons.queue_music_rounded,
                          label: 'Очередь воспроизведения',
                          onTap: widget.onPlayer,
                          actionKey: 'shell.media.queue',
                        ),
                      if (compactFile)
                        Tooltip(
                          message: 'Передача файлов · ${activity.files}',
                          child: SizedBox(
                            width: 36,
                            height: 36,
                            child: Icon(
                              Icons.swap_vert_rounded,
                              color: colors.textSecondary,
                              size: 17,
                              semanticLabel:
                                  'Передача файлов · ${activity.files}',
                            ),
                          ),
                        ),
                      if (layout.update > 0)
                        _UpdateAction(
                          width: layout.update,
                          onOpen: widget.onUpdate,
                        ),
                    ],
                  ),
                ),
              if (layout.usable >= 1)
                Positioned(
                  right: widget.frame.reserved,
                  top: 11,
                  bottom: 11,
                  child: ColoredBox(
                    color: colors.borderSubtle,
                    child: const SizedBox(width: 1),
                  ),
                ),
              Positioned(
                left: 0,
                right: 0,
                bottom: 0,
                child: ColoredBox(
                  color: colors.borderSubtle,
                  child: const SizedBox(height: 1),
                ),
              ),
            ],
          );
        },
      ),
    );
  }
}

class _Brand extends StatelessWidget {
  const _Brand({required this.showName});

  final bool showName;

  @override
  Widget build(BuildContext context) {
    final colors = GrchatColors.of(context);
    return Semantics(
      label: 'GRChat',
      excludeSemantics: true,
      child: Row(
        mainAxisSize: MainAxisSize.min,
        children: [
          DecoratedBox(
            decoration: BoxDecoration(
              borderRadius: BorderRadius.circular(6),
              color: colors.accent,
            ),
            child: SizedBox.square(
              dimension: 20,
              child: Center(
                child: CustomPaint(
                  size: const Size.square(14),
                  painter: _WaveMark(colors.onAccent),
                ),
              ),
            ),
          ),
          if (showName) ...[
            const SizedBox(width: 8),
            Text(
              'GRChat',
              maxLines: 1,
              style: TextStyle(
                color: colors.textPrimary,
                fontSize: 13,
                fontWeight: FontWeight.w600,
              ),
            ),
          ],
        ],
      ),
    );
  }
}

/// Seven centered strokes from the approved Atlas 4 caption reference.
class _WaveMark extends CustomPainter {
  const _WaveMark(this.color);
  final Color color;
  @override
  void paint(Canvas canvas, Size size) {
    final paint = Paint()
      ..color = color
      ..strokeCap = StrokeCap.round
      ..strokeWidth = 1.1;
    const heights = [0.1, 3.5, 8.2, 11.7, 8.2, 3.5, 0.1];
    for (var i = 0; i < heights.length; i++) {
      final x = size.width * (1 + i) / 8;
      canvas.drawLine(
        Offset(x, (size.height - heights[i]) / 2),
        Offset(x, (size.height + heights[i]) / 2),
        paint,
      );
    }
  }

  @override
  bool shouldRepaint(_WaveMark oldDelegate) => oldDelegate.color != color;
}

class _CaptionAction extends StatelessWidget {
  const _CaptionAction({
    required this.icon,
    required this.label,
    required this.onTap,
    this.actionKey,
    this.tint,
  });

  final IconData icon;
  final String label;
  final VoidCallback? onTap;
  final String? actionKey;
  final Color? tint;
  @override
  Widget build(BuildContext context) => SizedBox(
    key: actionKey == null ? null : ValueKey<String>(actionKey!),
    width: 36,
    height: 36,
    child: AtlasInteraction(
      child: IconButton(
        tooltip: label,
        onPressed: onTap,
        icon: AtlasPart(
          ms: 150,
          scale: 1.04,
          press: actionKey == "shell.media.play" ? .92 : .89,
          child: Icon(icon),
        ),
        iconSize: 18,
        color: tint ?? GrchatColors.of(context).textSecondary,
        padding: EdgeInsets.zero,
        constraints: const BoxConstraints.tightFor(width: 36, height: 36),
      ),
    ),
  );
}

/// The outer slot stays fixed. Only the button inside it grows to the left.
/// DWM's right edge and the center controls never shift as focus changes.
class _UpdateAction extends ConsumerStatefulWidget {
  const _UpdateAction({required this.width, required this.onOpen});
  final double width;
  final VoidCallback onOpen;
  @override
  ConsumerState<_UpdateAction> createState() => _UpdateActionState();
}

class _UpdateActionState extends ConsumerState<_UpdateAction> {
  bool _hover = false;
  bool _focused = false;
  @override
  Widget build(BuildContext context) {
    final colors = GrchatColors.of(context);
    final state = ref.watch(updateCenterProvider);
    final expanded = (_hover || _focused) && widget.width > 40;
    final progress = state.status == UpdateStatus.downloading;
    final waiting =
        state.status == UpdateStatus.installing ||
        state.status == UpdateStatus.verifying;
    final failed = state.status == UpdateStatus.error;
    final tint = failed ? colors.danger : colors.accent;
    final label = progress
        ? '${((state.progress ?? 0) * 100).round()}%'
        : failed
        ? 'Подробнее'
        : 'Обновить';
    final tooltip = '${updateActionLabel(state)} · F6';
    return SizedBox(
      width: widget.width,
      child: Align(
        alignment: Alignment.centerRight,
        child: Tooltip(
          message: tooltip,
          excludeFromSemantics: true,
          child: Semantics(
            button: true,
            label: 'Обновить GRChat. $tooltip',
            excludeSemantics: true,
            onTap: widget.onOpen,
            child: InkWell(
              key: const ValueKey('shell.update'),
              onFocusChange: (value) => setState(() => _focused = value),
              onHover: (value) => setState(() => _hover = value),
              onTap: widget.onOpen,
              borderRadius: BorderRadius.circular(9),
              child: AnimatedContainer(
                key: const ValueKey('shell.update.motion'),
                duration: _motion(context),
                curve: Curves.easeOutCubic,
                width: expanded ? widget.width : 36,
                height: 36,
                padding: const EdgeInsets.all(4),
                child: DecoratedBox(
                  decoration: BoxDecoration(
                    borderRadius: BorderRadius.circular(7),
                    color: tint.withValues(alpha: .14),
                    border: Border.all(
                      color: tint.withValues(alpha: _focused ? 1 : .25),
                    ),
                  ),
                  child: Row(
                    children: [
                      Expanded(
                        child: ClipRect(
                          child: OverflowBox(
                            alignment: Alignment.centerRight,
                            minWidth: 0,
                            maxWidth: widget.width,
                            child: expanded
                                ? Text(
                                    label,
                                    maxLines: 1,
                                    style: TextStyle(
                                      color: tint,
                                      fontSize: 12,
                                      fontWeight: FontWeight.w600,
                                    ),
                                  )
                                : null,
                          ),
                        ),
                      ),
                      SizedBox.square(
                        dimension: 28,
                        child: Center(
                          child: waiting || progress
                              ? SizedBox.square(
                                  dimension: 15,
                                  child: CircularProgressIndicator(
                                    strokeWidth: 1.8,
                                    color: tint,
                                    value: progress ? state.progress : null,
                                  ),
                                )
                              : Icon(
                                  failed
                                      ? Icons.error_outline
                                      : state.status == UpdateStatus.ready
                                      ? Icons.restart_alt_rounded
                                      : Icons.download_outlined,
                                  size: 18,
                                  color: tint,
                                ),
                        ),
                      ),
                    ],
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

class _StatusPill extends StatelessWidget {
  const _StatusPill({required this.activity, required this.onActivate});
  final ShellActivity activity;
  final VoidCallback onActivate;

  @override
  Widget build(BuildContext context) {
    final colors = GrchatColors.of(context);
    final (tint, icon, action) = switch (activity.process) {
      ShellProcess.offline => (
        colors.danger,
        Icons.wifi_off_rounded,
        'Повторить подключение',
      ),
      ShellProcess.reconnecting => (
        colors.warning,
        Icons.sync_rounded,
        'Повторить подключение',
      ),
      ShellProcess.critical => (colors.danger, Icons.error_outline, 'Скрыть'),
      ShellProcess.restored => (colors.success, Icons.check_circle_outline, ''),
      ShellProcess.call => (
        colors.success,
        Icons.call_rounded,
        'Открыть звонок',
      ),
      ShellProcess.files => (colors.accent, Icons.swap_vert_rounded, ''),
      _ => (colors.textSecondary, Icons.info_outline, 'Скрыть'),
    };
    final message = [activity.label, if (action.isNotEmpty) action].join('. ');
    return Tooltip(
      message: message,
      excludeFromSemantics: true,
      child: Semantics(
        excludeSemantics: true,
        label: message,
        button: action.isNotEmpty,
        onTap: action.isEmpty ? null : onActivate,
        liveRegion: activity.process != ShellProcess.files,
        child: InkWell(
          onTap: action.isEmpty ? null : onActivate,
          borderRadius: BorderRadius.circular(10),
          child: Center(
            child: AnimatedContainer(
              duration: _motion(context),
              height: 28,
              decoration: BoxDecoration(
                borderRadius: BorderRadius.circular(8),
                color: tint.withValues(alpha: .10),
              ),
              padding: const EdgeInsets.symmetric(horizontal: 8),
              child: LayoutBuilder(
                builder: (context, box) => Row(
                  mainAxisSize: MainAxisSize.min,
                  children: [
                    Icon(icon, size: 16, color: tint),
                    if (box.maxWidth >= 64) ...[
                      const SizedBox(width: 6),
                      Flexible(
                        child: Text(
                          activity.label,
                          maxLines: 1,
                          overflow: TextOverflow.ellipsis,
                          style: TextStyle(
                            fontWeight: FontWeight.w600,
                            fontSize: 12,
                            color: colors.textPrimary,
                          ),
                        ),
                      ),
                    ],
                  ],
                ),
              ),
            ),
          ),
        ),
      ),
    );
  }
}

class _MiniPlayer extends ConsumerWidget {
  const _MiniPlayer({required this.onOpen});
  final VoidCallback onOpen;

  @override
  Widget build(BuildContext context, WidgetRef ref) {
    final colors = GrchatColors.of(context);
    // Keep progress ticks out of the rest of the window and of DWM.
    final selected = ref.watch(
      globalPlayerProvider.select(
        (p) => (
          track: p.current,
          seconds: p.position.inSeconds,
          length: p.duration.inSeconds,
          phase: p.phase,
          error: p.error,
          canPrevious: p.canPrevious,
          canNext: p.canNext,
          count: p.queue.length,
          locked: p.inCall,
        ),
      ),
    );
    final player = ref.read(globalPlayerProvider.notifier);
    final track = selected.track;
    final title = selected.error ?? track?.title ?? 'Очередь';
    final fullTime =
        '${playerTime(selected.seconds)} / ${playerTime(selected.length)}';
    final (label, icon) = playerToggle(selected.phase);
    return LayoutBuilder(
      builder: (context, box) {
        final width = box.maxWidth;
        final scale = MediaQuery.textScalerOf(context).scale(12) / 12;
        final skip = width >= 280 && selected.count > 1;
        final showTime = width >= (skip ? 354 : 268) && scale <= 1.3;
        return Row(
          children: [
            if (width >= 236) ...[
              Icon(
                track?.isVoice == true
                    ? Icons.mic_none_rounded
                    : Icons.music_note_rounded,
                color: colors.accent,
                size: 17,
              ),
              const SizedBox(width: 6),
            ],
            if (skip)
              _CaptionAction(
                icon: Icons.skip_previous_rounded,
                label: 'Предыдущая запись',
                onTap: selected.canPrevious ? player.previous : null,
              ),
            if (width >= 72)
              _CaptionAction(
                icon: icon,
                label: label,
                onTap: track == null || selected.locked ? null : player.toggle,
                actionKey: 'shell.media.play',
                tint: colors.accent,
              ),
            if (skip)
              _CaptionAction(
                icon: Icons.skip_next_rounded,
                label: 'Следующая запись',
                onTap: selected.canNext ? player.next : null,
              ),
            Expanded(
              child: Tooltip(
                message: '$title · $fullTime',
                child: InkWell(
                  onTap: onOpen,
                  borderRadius: BorderRadius.circular(7),
                  child: Stack(
                    fit: StackFit.expand,
                    children: [
                      if (width > 105)
                        Padding(
                          padding: EdgeInsets.only(
                            bottom: selected.length > 0 ? 5 : 0,
                          ),
                          child: Row(
                            children: [
                              Expanded(
                                child: Text(
                                  title,
                                  style: TextStyle(
                                    color: colors.textPrimary,
                                    fontSize: 12,
                                    fontWeight: FontWeight.w600,
                                  ),
                                  overflow: TextOverflow.ellipsis,
                                  maxLines: 1,
                                ),
                              ),
                              if (showTime) ...[
                                const SizedBox(width: 8),
                                Text(
                                  fullTime,
                                  maxLines: 1,
                                  style: TextStyle(
                                    color: colors.textSecondary,
                                    fontSize: 11,
                                    fontFeatures: const [
                                      FontFeature.tabularFigures(),
                                    ],
                                  ),
                                ),
                              ],
                            ],
                          ),
                        ),
                      if (selected.length > 0)
                        Positioned(
                          left: 0,
                          right: 0,
                          bottom: 2,
                          child: ExcludeSemantics(
                            child: LinearProgressIndicator(
                              minHeight: 2,
                              color: colors.accent,
                              backgroundColor: colors.borderSubtle,
                              value: (selected.seconds / selected.length).clamp(
                                0,
                                1,
                              ),
                            ),
                          ),
                        ),
                    ],
                  ),
                ),
              ),
            ),
            if (width >= 340 && track != null) const PlayerVolume(),
            _CaptionAction(
              actionKey: 'shell.media.queue',
              icon: Icons.queue_music_rounded,
              label: 'Очередь воспроизведения',
              onTap: onOpen,
            ),
          ],
        );
      },
    );
  }
}
