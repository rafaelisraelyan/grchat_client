import 'message_motion.dart';
import '../../widgets/atlas_motion.dart';

import 'dart:async';
import 'dart:math' as math;

import 'package:flutter/foundation.dart';
import 'package:flutter/material.dart';
import 'package:flutter/semantics.dart' show CustomSemanticsAction;
import 'package:flutter/services.dart';
import 'package:flutter_riverpod/flutter_riverpod.dart';
import 'package:video_player/video_player.dart';

import '../../app/providers.dart';
import '../../app/theme.dart';
import '../../media/media_capture.dart';
import '../../media/media_edit.dart';
import '../../media/media_playback.dart';
import '../../media/video_thumbnail.dart';
import '../../transport/client_request_id.dart';
import '../../transport/grchat_connection.dart';
import '../../widgets/action_hints.dart';
import '../../widgets/esc_pop.dart';
import '../../widgets/toast.dart';
import '../file_api.dart';
import '../home_state.dart';
import '../models.dart';
import 'media_composer_timeline.dart';
import 'media_message_video.dart';

const _mediaMessages = bool.fromEnvironment(
  'GRCHAT_MEDIA_MESSAGES',
  defaultValue: true,
);
const _videoNotes = bool.fromEnvironment(
  'GRCHAT_VIDEO_NOTES',
  defaultValue: true,
);

final mediaComposerSupportedProvider = FutureProvider.autoDispose<bool>((
  ref,
) async {
  if (!_mediaMessages || kIsWeb || ref.watch(sessionProvider) == null) {
    return false;
  }
  if (defaultTargetPlatform != TargetPlatform.windows &&
      defaultTargetPlatform != TargetPlatform.macOS) {
    return false;
  }
  if (ref.watch(connStatusProvider).value == ConnStatus.offline) return false;
  try {
    return await ref.watch(fileApiProvider).supportsMedia();
  } catch (_) {
    return false;
  }
});

final _draftRanges = Expando<RangeValues>();
final _draftSends = Expando<_DraftSend>();

class _DraftSend {
  _DraftSend(MediaCaptureDraft draft) {
    draft.onClosing(() async {
      cancellation?.cancel();
      await settling?.future;
      await cropped?.dispose();
      cropped = null;
    });
  }

  final uploadId = newClientRequestId();
  MediaEditRange? transmission;
  MediaEditExport? cropped;
  MediaTransferCancellation? cancellation;
  Completer<void>? settling;
}

typedef TextComposerBuilder = Widget Function(
  BuildContext context,
  Widget? recordActions,
);

/// Shares recording controls across chat and broadcasts. The caller retains
/// the text controller, keyboard handling and any persisted text draft.
class UnifiedMediaComposer extends ConsumerStatefulWidget {
  const UnifiedMediaComposer({
    super.key,
    required this.scope,
    this.readingArea,
    required this.textBuilder,
    this.canRecord = true,
    this.showRecorder = true,
  });

  final GlobalKey? readingArea;
  final Scope scope;
  final TextComposerBuilder textBuilder;
  final bool canRecord;
  final bool showRecorder;

  @override
  ConsumerState<UnifiedMediaComposer> createState() =>
      _UnifiedMediaComposerState();
}

class _UnifiedMediaComposerState extends ConsumerState<UnifiedMediaComposer> {
  final _videoOverlay = OverlayPortalController();
  final _recordingFocus = FocusScopeNode(
    debugLabel: 'Video recording',
    traversalEdgeBehavior: TraversalEdgeBehavior.closedLoop,
  );
  FocusNode? _focusBeforeRecording;
  bool _starting = false;
  MediaCaptureKind? _replacing;
  String? _cameraId;

  @override
  void dispose() {
    _recordingFocus.dispose();
    super.dispose();
  }

  bool get _hasVideo =>
      _videoNotes && defaultTargetPlatform == TargetPlatform.windows;

  Future<void> _record(MediaCaptureKind kind, {bool replace = false}) async {
    if (_starting || !widget.canRecord) return;
    final scopeKey = widget.scope.key;
    final account = ref.read(sessionProvider)?.userId;
    final capture = ref.read(mediaCaptureProvider.notifier);
    final playback = ref.read(mediaPlaybackProvider.notifier);
    setState(() {
      _starting = true;
      if (replace) _replacing = kind;
    });
    try {
      await playback.stop();
      if (!_isCurrent(scopeKey, account)) return;

      if (kind == MediaCaptureKind.voice) {
        await capture.startVoice(scopeKey, retake: replace);
      } else {
        await capture.startVideo(
          scopeKey,
          cameraId: _cameraId,
          retake: replace,
        );
      }
    } finally {
      if (mounted) {
        setState(() {
          _starting = false;
          _replacing = null;
        });
      }
    }
  }

  Future<void> _selectCamera() async {
    final scopeKey = widget.scope.key;
    final account = ref.read(sessionProvider)?.userId;
    final camera = ref.read(mediaCaptureProvider.notifier);
    List<MediaCaptureCamera> devices;
    try {
      devices = await camera.videoCameras();
    } catch (_) {
      devices = const [];
    }
    if (!mounted || !_isCurrent(scopeKey, account)) return;
    if (devices.isEmpty) {
      Toast.warning(context, 'Камера недоступна');
      return;
    }
    final choice = await showEscDialog<String>(
      context: context,
      builder: (context) => SimpleDialog(
        title: const Text('Камера для видеокружочка'),
        children: [
          SimpleDialogOption(
            onPressed: () => Navigator.pop(context, ''),
            child: const Text('Автоматический выбор'),
          ),
          for (final device in devices)
            SimpleDialogOption(
              onPressed: () => Navigator.pop(context, device.id),
              child: Text(device.label),
            ),
        ],
      ),
    );
    if (choice != null && _isCurrent(scopeKey, account)) {
      setState(() => _cameraId = choice.isEmpty ? null : choice);
    }
  }

  Widget _startButton({required bool video, required bool enabled}) {
    final button = _ComposerIcon(
      primary:
          !video &&
          (widget.scope is! ChannelScope ||
              (widget.scope as ChannelScope).community != null),
      important: true,
      tooltip: video
          ? 'Записать видеокружочек'
          : 'Записать голосовое сообщение',
      icon: video ? Icons.videocam_outlined : Icons.mic_none,
      onPressed: enabled
          ? () =>
                _record(video ? MediaCaptureKind.video : MediaCaptureKind.voice)
          : null,
    );
    if (!video || !enabled) return button;
    return CallbackShortcuts(
      bindings: {
        const SingleActivator(LogicalKeyboardKey.contextMenu): _selectCamera,
      },
      child: Semantics(
        customSemanticsActions: {
          const CustomSemanticsAction(label: 'Выбрать камеру'): _selectCamera,
        },
        child: GestureDetector(
          onSecondaryTapUp: (_) => unawaited(_selectCamera()),
          child: button,
        ),
      ),
    );
  }

  bool _isCurrent(String scopeKey, String? account) =>
      mounted &&
      widget.canRecord &&
      widget.scope.key == scopeKey &&
      ref.read(homeStateProvider).scope?.key == scopeKey &&
      ref.read(sessionProvider)?.userId == account;

  @override
  Widget build(BuildContext context) {
    final capture = ref.watch(
      mediaCaptureProvider.select(
        (state) =>
            (phase: state.phase, scopeKey: state.scopeKey, kind: state.kind),
      ),
    );
    final editing =
        _replacing != null ||
        (capture.phase != MediaCapturePhase.idle &&
            capture.scopeKey == widget.scope.key);
    final videoEditing =
        editing && (_replacing ?? capture.kind) == MediaCaptureKind.video;
    if (videoEditing != _videoOverlay.isShowing) {
      WidgetsBinding.instance.addPostFrameCallback((_) {
        if (!mounted) return;
        final current = ref.read(mediaCaptureProvider);
        final show =
            _replacing == MediaCaptureKind.video ||
            (current.phase != MediaCapturePhase.idle &&
                current.scopeKey == widget.scope.key &&
                current.kind == MediaCaptureKind.video);
        if (show == _videoOverlay.isShowing) return;
        if (show) {
          _focusBeforeRecording = FocusManager.instance.primaryFocus;
          _videoOverlay.show();
        } else {
          _videoOverlay.hide();
          final previous = _focusBeforeRecording;
          _focusBeforeRecording = null;
          if (previous?.context?.mounted == true) previous!.requestFocus();
        }
      });
    }

    Widget editor() => _MediaEditorPanel(
      scope: widget.scope,
      starting: _starting,
      pendingKind: _replacing,
      onRecordAgain: (kind) => _record(kind, replace: true),
    );
    if (editing && !videoEditing) {
      return _transition(context, editor());
    }

    final hasOtherTake =
        capture.scopeKey != null &&
        capture.scopeKey != widget.scope.key &&
        capture.phase != MediaCapturePhase.idle &&
        capture.phase != MediaCapturePhase.failed;
    final showRecord =
        widget.showRecorder &&
        ref.watch(mediaComposerSupportedProvider).value == true;
    final canStart =
        widget.canRecord && !_starting && !hasOtherTake && !editing;

    return OverlayPortal.overlayChildLayoutBuilder(
      controller: _videoOverlay,
      overlayChildBuilder: (context, info) {
        final field = MatrixUtils.transformRect(
          info.childPaintTransform,
          Offset.zero & info.childSize,
        );
        final area =
            widget.readingArea?.currentContext?.findRenderObject()
                as RenderBox?;
        final overlay = Overlay.of(context).context.findRenderObject();
        final reading = area != null && area.attached && area.hasSize
            ? area.localToGlobal(Offset.zero, ancestor: overlay) & area.size
            : Rect.fromLTRB(
                field.left,
                0,
                field.right,
                info.overlaySize.height - 64,
              );
        final height = area == null
            ? info.overlaySize.height
            : math.max(0.0, field.bottom - reading.top);
        return Stack(
          children: [
            const Positioned.fill(
              child: ModalBarrier(
                dismissible: false,
                color: Colors.transparent,
                barrierSemanticsDismissible: false,
              ),
            ),
            Positioned.fromRect(
              rect: reading,
              child: ColoredBox(
                color: GrchatDepth.shadow(Theme.brightnessOf(context))
                    .withValues(alpha: .28),
              ),
            ),
            Positioned(
              left: field.left,
              width: field.width,
              top: reading.top,
              height: height,
              child: FocusScope(
                autofocus: true,
                node: _recordingFocus,
                child: Material(
                  type: MaterialType.transparency,
                  child: editor(),
                ),
              ),
            ),
          ],
        );
      },
      child: Visibility(
        visible: !videoEditing,
        maintainState: true,
        maintainAnimation: true,
        maintainSize: true,
        child: _transition(
          context,
          Column(
            mainAxisSize: MainAxisSize.min,
            crossAxisAlignment: CrossAxisAlignment.stretch,
            children: [
              if (hasOtherTake)
                Padding(
                  padding: const EdgeInsets.fromLTRB(4, 0, 4, 4),
                  child: Text(
                    'Запись осталась в исходном чате',
                    style: Theme.of(context).textTheme.bodySmall,
                  ),
                ),
              widget.textBuilder(
                context,
                showRecord
                    ? Row(
                        mainAxisSize: MainAxisSize.min,
                        children: [
                          if (_hasVideo)
                            _startButton(video: true, enabled: canStart),
                          _startButton(video: false, enabled: canStart),
                        ],
                      )
                    : null,
              ),
            ],
          ),
        ),
      ),
    );
  }

  Widget _transition(BuildContext context, Widget child) => AnimatedSize(
    alignment: Alignment.bottomCenter,
    duration: MediaQuery.disableAnimationsOf(context)
        ? Duration.zero
        : const Duration(milliseconds: 150),
    curve: Curves.easeOutCubic,
    child: child,
  );
}

class _MediaEditorPanel extends ConsumerStatefulWidget {
  const _MediaEditorPanel({
    required this.scope,
    required this.starting,
    required this.pendingKind,
    required this.onRecordAgain,
  });

  final Scope scope;
  final bool starting;
  final MediaCaptureKind? pendingKind;
  final Future<void> Function(MediaCaptureKind kind) onRecordAgain;

  @override
  ConsumerState<_MediaEditorPanel> createState() => _MediaEditorPanelState();
}

class _MediaEditorPanelState extends ConsumerState<_MediaEditorPanel> {
  final _previewId = 'recording-preview:${newClientRequestId()}';
  late final MediaPlayback _playback;
  MediaTransferCancellation? _upload;

  double? _progress;
  String? _error;
  bool _leaving = false;

  @override
  void initState() {
    super.initState();
    _playback = ref.read(mediaPlaybackProvider.notifier);
  }

  @override
  void dispose() {
    _upload?.cancel();
    // Disposing this panel can happen while Flutter finalizes the tree.
    scheduleMicrotask(() => unawaited(_playback.stopMessage(_previewId)));
    super.dispose();
  }

  Future<void> _send(MediaCaptureDraft draft, MediaEditRange range) async {
    if (_upload != null || widget.starting || _leaving) return;
    final pending = _draftSends[draft] ??= _DraftSend(draft);
    if (pending.settling != null) {
      setState(() => _error = 'Предыдущая попытка ещё завершается');
      return;
    }
    final selection = pending.transmission ?? range;
    final scope = widget.scope;
    final account = ref.read(sessionProvider)?.userId;
    final capture = ref.read(mediaCaptureProvider.notifier);
    final editor = ref.read(mediaEditorProvider);
    final cancellation = pending.cancellation = MediaTransferCancellation();
    final settled = pending.settling = Completer<void>();
    setState(() {
      _upload = cancellation;
      _progress = null;
      _error = null;
    });
    bool current() =>
        mounted &&
        !cancellation.isCancelled &&
        widget.scope.key == scope.key &&
        ref.read(homeStateProvider).scope?.key == scope.key &&
        ref.read(sessionProvider)?.userId == account &&
        identical(ref.read(mediaCaptureProvider).draft, draft);

    MediaEditExport? borrowed;
    var uploaded = false;
    try {
      await _playback.stopMessage(_previewId);
      if (!current()) return;
      final export =
          pending.cropped ??
          (borrowed = await editor.prepare(draft, selection));
      if (!current()) return;
      if (!selection.isFull(draft.duration)) {
        pending.cropped = export;
        borrowed = null;
      }
      // An interrupted response may follow a successful server commit.
      // Keep that attempt's payload and ID until the draft is closed.
      pending.transmission = selection;
      final api = ref.read(fileApiProvider);
      setState(() => _progress = 0);
      await api.uploadMedia(
        channelId: scope is ChannelScope ? scope.channel.id : null,
        dmId: scope is DmScope ? scope.thread.id : null,
        file: export.file,
        media: export.metadata,
        uploadId: pending.uploadId,
        cancellation: cancellation,
        onProgress: (progress) {
          if (current()) setState(() => _progress = progress);
        },
      );
      uploaded = true;
    } on MediaEditException catch (error) {
      if (mounted) setState(() => _error = error.message);
    } catch (_) {
      if (mounted) {
        setState(
          () => _error = pending.transmission == null
              ? 'Не удалось подготовить запись. Измените границы или повторите.'
              : 'Отправка остановлена. Запись можно отправить снова.',
        );
      }
    } finally {
      try {
        await borrowed?.dispose();
      } finally {
        pending.cancellation = null;
        pending.settling = null;
        settled.complete();
        if (mounted && !uploaded) setState(() => _upload = null);
      }
    }
    if (uploaded) {
      try {
        await capture.markSent(draft);
      } finally {
        if (mounted) setState(() => _upload = null);
      }
    }
  }

  Future<void> _discard(MediaCaptureController capture) async {
    await _exit(() => capture.cancel());
  }

  Future<void> _cancelRecording(MediaCaptureController capture) async {
    await _exit(capture.cancelRecording, allowWhileStarting: true);
  }

  Future<void> _recordAgain(MediaCaptureKind kind) async {
    await _exit(() => widget.onRecordAgain(kind));
  }

  Future<void> _exit(
    Future<void> Function() next, {
    bool allowWhileStarting = false,
  }) async {
    if (_upload != null ||
        (widget.starting && !allowWhileStarting) ||
        _leaving) {
      return;
    }
    setState(() => _leaving = true);
    try {
      await _playback.stopMessage(_previewId);
      if (mounted) {
        setState(() => _error = null);
        await next();
      }
    } finally {
      if (mounted) setState(() => _leaving = false);
    }
  }

  @override
  Widget build(BuildContext context) {
    final take = ref.watch(mediaCaptureProvider);
    final controller = ref.read(mediaCaptureProvider.notifier);
    final draft = take.draft;
    final isVideo = (take.kind ?? widget.pendingKind) == MediaCaptureKind.video;
    final busy = _upload != null || widget.starting || _leaving;
    final preparing = take.phase == MediaCapturePhase.preparing;
    final finishing = preparing || take.phase == MediaCapturePhase.finishing;
    final canCancelRecording =
        _upload == null && !_leaving && (!widget.starting || preparing);
    final recording =
        take.phase == MediaCapturePhase.recording ||
        take.phase == MediaCapturePhase.paused;
    final error = _error ?? take.error;
    return Focus(
      autofocus: true,
      onKeyEvent: (_, event) {
        if (event is! KeyDownEvent ||
            event.logicalKey != LogicalKeyboardKey.escape) {
          return KeyEventResult.ignored;
        }
        if (preparing && canCancelRecording) {
          unawaited(_cancelRecording(controller));
        } else if (!busy && recording) {
          unawaited(controller.stop());
        } else if (draft != null) {
          unawaited(_playback.stopMessage(_previewId));
        } else if (!busy && take.phase == MediaCapturePhase.failed) {
          unawaited(_cancelRecording(controller));
        }
        return KeyEventResult.handled;
      },
      child: draft != null
          ? AtlasEnter(
              trigger: ObjectKey(draft),
              ms: 175,
              alpha: 0,
              offset: const Offset(0, 8),
              child: _DraftReview(
                key: ObjectKey(draft),
                id: _previewId,
                draft: draft,
                busy: busy,
                sending: _upload != null,
                progress: _progress,
                error:
                    error ??
                    (_upload == null && _draftSends[draft]?.transmission != null
                        ? 'Запись готова к повторной отправке'
                        : null),
                rangeLocked: _draftSends[draft]?.transmission != null,
                onCancelUpload: _upload?.cancel,
                onDiscard: () => _discard(controller),
                onRecordAgain: () => _recordAgain(draft.kind),
                onRestorePrevious: take.canRestorePrevious
                    ? () => _exit(() => controller.restorePrevious(draft))
                    : null,
                onSend: (range) => _send(draft, range),
              ),
            )
          : LayoutBuilder(
              builder: (context, constraints) => Column(
                mainAxisSize: MainAxisSize.min,
                crossAxisAlignment: CrossAxisAlignment.stretch,
                children: [
                  if (isVideo && take.phase == MediaCapturePhase.failed)
                    const Spacer(),
                  if (take.canRestorePrevious)
                    Padding(
                      padding: const EdgeInsets.only(bottom: 6),
                      child: Semantics(
                        liveRegion: true,
                        child: Text(
                          'Предыдущая запись сохранена',
                          style: Theme.of(context).textTheme.bodySmall,
                        ),
                      ),
                    ),
                  if (isVideo && take.phase != MediaCapturePhase.failed)
                    Expanded(
                      child: _VideoStage(
                        builder: (diameter) => _VideoCircle(
                          diameter: diameter,
                          recording: take.videoPreview,
                          recordingProgress: recording ? take : null,
                        ),
                      ),
                    ),
                  _ComposerSurface(
                    key: isVideo ? const ValueKey("video.controls") : null,
                    child: Row(
                      children: [
                        _ComposerIcon(
                          important: true,
                          tooltip: 'Отменить запись',
                          icon: Icons.close,
                          onPressed: canCancelRecording
                              ? () => _cancelRecording(controller)
                              : null,
                        ),
                        if (recording &&
                            (!isVideo || take.videoPreview?.canPause == true))
                          _ComposerIcon(
                            tooltip: take.phase == MediaCapturePhase.paused
                                ? 'Продолжить запись'
                                : 'Поставить запись на паузу',
                            icon: take.phase == MediaCapturePhase.paused
                                ? Icons.play_arrow
                                : Icons.pause,
                            onPressed: take.phase == MediaCapturePhase.paused
                                ? controller.resume
                                : controller.pause,
                          ),
                        Expanded(
                          child: error != null
                              ? _Status(error, isError: true)
                              : _RecordingStatus(take: take),
                        ),
                        if (recording)
                          _ComposerIcon(
                            primary: true,
                            important: true,
                            tooltip: 'Завершить запись',
                            icon: Icons.stop,
                            onPressed: controller.stop,
                          )
                        else if (finishing || busy)
                          const _Activity()
                        else
                          _ComposerIcon(
                            primary: true,
                            tooltip: 'Повторить запись',
                            icon: isVideo ? Icons.videocam : Icons.mic,
                            onPressed: () => _recordAgain(
                              isVideo
                                  ? MediaCaptureKind.video
                                  : MediaCaptureKind.voice,
                            ),
                          ),
                      ],
                    ),
                  ),
                ],
              ),
            ),
    );
  }
}

class _RecordingStatus extends StatelessWidget {
  const _RecordingStatus({required this.take});

  final MediaCaptureState take;

  @override
  Widget build(BuildContext context) {
    final video = take.kind == MediaCaptureKind.video;
    final paused = take.phase == MediaCapturePhase.paused;
    final colors = GrchatColors.of(context);
    return Row(
      children: [
        _RecordingLight(
          elapsed: take.elapsed,
          running: take.phase == MediaCapturePhase.recording,
          paused: paused,
        ),
        const SizedBox(width: 8),
        Text(
          formatMediaTime(take.elapsed),
          style: const TextStyle(
            fontFeatures: [FontFeature.tabularFigures()],
            fontWeight: FontWeight.w600,
          ),
          semanticsLabel: paused
              ? 'Запись на паузе, ${formatMediaTime(take.elapsed)}'
              : 'Длительность записи ${formatMediaTime(take.elapsed)}',
        ),
        const SizedBox(width: 8),
        if (video)
          Expanded(
            child: _Status(
              paused
                  ? 'На паузе'
                  : take.videoPreview?.cameraLabel ??
                        (take.phase == MediaCapturePhase.finishing
                            ? 'Сохранение записи…'
                            : 'Подключение камеры…'),
            ),
          )
        else
          Expanded(
            child: LiveMediaWaveform(
              samples: take.liveWaveform,
              running: take.phase == MediaCapturePhase.recording,
              color: colors.accent,
            ),
          ),
      ],
    );
  }
}

/// The halo follows elapsed recording time. A paused or hidden recorder
/// doesn't keep a decorative ticker running.
class _RecordingLight extends StatelessWidget {
  const _RecordingLight({
    required this.elapsed,
    required this.running,
    required this.paused,
  });
  final Duration elapsed;
  final bool running, paused;
  @override
  Widget build(BuildContext context) {
    final colors = GrchatColors.of(context);
    final stationary = !running || AtlasMotion.disabled(context);
    final color = paused ? colors.textMuted : colors.danger;
    return SizedBox.square(
      dimension: 7,
      child: TweenAnimationBuilder<double>(
        duration: Duration(milliseconds: stationary ? 0 : 100),
        tween: Tween(end: elapsed.inMilliseconds.toDouble()),
        builder: (context, ms, child) {
          final p = stationary
              ? 0.0
              : AtlasMotion.easeInOut.transform(
                  1 - ((ms % 1600) / 800 - 1).abs(),
                );
          return DecoratedBox(
            decoration: BoxDecoration(
              shape: BoxShape.circle,
              color: color,
              boxShadow: p == 0
                  ? null
                  : [
                      BoxShadow(
                        color: color.withValues(alpha: .28 * p),
                        spreadRadius: p * 5,
                      ),
                    ],
            ),
          );
        },
      ),
    );
  }
}

class _DraftReview extends ConsumerStatefulWidget {
  const _DraftReview({
    super.key,
    required this.id,
    required this.draft,
    required this.busy,
    required this.sending,
    required this.progress,
    required this.error,
    required this.rangeLocked,
    required this.onCancelUpload,
    required this.onDiscard,
    required this.onRecordAgain,
    required this.onRestorePrevious,
    required this.onSend,
  });

  final String id;
  final MediaCaptureDraft draft;
  final bool busy;
  final bool sending;
  final double? progress;
  final String? error;
  final bool rangeLocked;
  final VoidCallback? onCancelUpload;
  final VoidCallback onDiscard;
  final VoidCallback onRecordAgain;
  final VoidCallback? onRestorePrevious;
  final void Function(MediaEditRange) onSend;

  @override
  ConsumerState<_DraftReview> createState() => _DraftReviewState();
}

class _DraftReviewState extends ConsumerState<_DraftReview> {
  late RangeValues _range;
  late final Future<List<MediaEditThumbnail>>? _thumbnails;
  Duration? _pendingPosition;
  bool _draggingTrim = false;

  bool get _video => widget.draft.kind == MediaCaptureKind.video;
  double get _duration => widget.draft.duration.inMilliseconds.toDouble();
  Duration get _start => Duration(milliseconds: _range.start.round());
  Duration get _end => Duration(milliseconds: _range.end.round());

  @override
  void initState() {
    super.initState();
    _range = _draftRanges[widget.draft] ?? RangeValues(0, _duration);
    final editor = ref.read(mediaEditorProvider);
    _thumbnails = _video && editor.supports(widget.draft.kind)
        ? editor.thumbnails(widget.draft)
        : null;
  }

  Duration _withinRange(Duration position) => Duration(
    milliseconds: position.inMilliseconds.clamp(
      _start.inMilliseconds,
      _end.inMilliseconds,
    ),
  );

  Future<void> _playAt(Duration position, {required bool autoPlay}) => ref
      .read(mediaPlaybackProvider.notifier)
      .playPreview(
        id: widget.id,
        path: widget.draft.file.path,
        durationMs: widget.draft.duration.inMilliseconds,
        kind: _video ? MediaMessageKind.video : MediaMessageKind.voice,
        draft: widget.draft,
        startAt: _start,
        endAt: _end,
        position: _withinRange(position),
        autoPlay: autoPlay,
      );

  void _updateRange(RangeValues next) {
    final minimum = math.min(
      MediaEditRange.minimumDuration.inMilliseconds.toDouble(),
      _duration,
    );
    var start = next.start.roundToDouble();
    var end = next.end.roundToDouble();
    if (end - start < minimum) {
      if (next.start != _range.start) {
        start = math.max(0, end - minimum).toDouble();
      } else {
        end = math.min(_duration, start + minimum);
      }
    }
    final bounded = RangeValues(start, end);
    final player = ref.read(mediaPlaybackProvider);
    setState(() {
      _range = bounded;
      _draftRanges[widget.draft] = bounded;
      _pendingPosition = _withinRange(
        _pendingPosition ?? (player.id == widget.id ? player.position : _start),
      );
    });
    if (!_draggingTrim) _applyRange();
  }

  void _applyRange() {
    final position = _pendingPosition ?? _start;
    setState(() {
      _draggingTrim = false;
      _pendingPosition = null;
    });
    unawaited(_playAt(position, autoPlay: false));
  }

  @override
  Widget build(BuildContext context) {
    final player = ref.watch(
      mediaPlaybackProvider.select(
        (state) => state.id == widget.id ? state : null,
      ),
    );
    final manager = ref.read(mediaPlaybackProvider.notifier);
    final editingSupported =
        widget.draft.duration > MediaEditRange.minimumDuration &&
        ref.watch(mediaEditorProvider).supports(widget.draft.kind);
    final playing = player?.phase == MediaPlaybackPhase.playing;
    final loading = player?.phase == MediaPlaybackPhase.loading;
    final position = _withinRange(
      _pendingPosition ?? player?.position ?? _start,
    );
    final error =
        widget.error ??
        (player?.phase == MediaPlaybackPhase.failed
            ? 'Не удалось воспроизвести запись. Повторите попытку.'
            : null);
    return LayoutBuilder(
      builder: (context, constraints) {
        final compact = constraints.maxWidth < 440;
        final transport = _ComposerIcon(
          tooltip: playing
              ? 'Пауза предпросмотра'
              : (_video ? 'Просмотреть запись' : 'Прослушать запись'),
          icon: playing ? Icons.pause : Icons.play_arrow,
          onPressed: widget.busy || loading
              ? null
              : () => playing
                    ? manager.pause()
                    : _playAt(
                        position >= _end ? _start : position,
                        autoPlay: true,
                      ),
        );
        final timeline = MediaComposerTimeline(
          duration: _duration,
          range: _range,
          position: position.inMilliseconds.toDouble(),
          samples: widget.draft.waveform,
          isVideo: _video,
          thumbnails: _thumbnails,
          onPositionChanged: widget.busy
              ? null
              : (value) => setState(() {
                  _pendingPosition = Duration(milliseconds: value.round());
                }),
          onPositionEnd: (value) {
            setState(() => _pendingPosition = null);
            unawaited(
              _playAt(Duration(milliseconds: value.round()), autoPlay: playing),
            );
          },
          showTrim: editingSupported,
          onTrimStart: (_) {
            if (playing) unawaited(manager.pause());
            _draggingTrim = true;
            _pendingPosition = position;
          },
          onTrimChanged: widget.busy || widget.rangeLocked || !editingSupported
              ? null
              : _updateRange,
          onTrimEnd: (_) => _applyRange(),
        );
        final time = Text(
          '${formatMediaTime(position - _start)} / ${formatMediaTime(_end - _start)}',
          style: Theme.of(context).textTheme.labelSmall
              ?.copyWith(fontFeatures: const [FontFeature.tabularFigures()]),
        );
        return Column(
          mainAxisSize: MainAxisSize.min,
          crossAxisAlignment: CrossAxisAlignment.stretch,
          children: [
            if (_video)
              Expanded(
                child: _VideoStage(
                  builder: (diameter) => _VideoCircle(
                    diameter: diameter,
                    playback: player?.videoController,
                    poster: widget.draft.thumbnail,
                  ),
                ),
              ),
            _ComposerSurface(
              child: Column(
                mainAxisSize: MainAxisSize.min,
                children: [
                  if (widget.sending)
                    Padding(
                      padding: const EdgeInsets.fromLTRB(8, 8, 8, 0),
                      child: LinearProgressIndicator(
                        value: widget.progress,
                        semanticsLabel: widget.progress == null
                            ? 'Подготовка записи'
                            : 'Отправка записи',
                      ),
                    ),
                  if (error != null)
                    Padding(
                      padding: const EdgeInsets.fromLTRB(8, 6, 8, 0),
                      child: _Status(error, isError: true),
                    ),
                  if (compact)
                    Padding(
                      padding: const EdgeInsets.symmetric(horizontal: 6),
                      child: timeline,
                    ),
                  Row(
                    children: [
                      transport,
                      if (compact)
                        Expanded(child: Center(child: time))
                      else ...[
                        time,
                        const SizedBox(width: 4),
                        Expanded(child: timeline),
                      ],
                      _ComposerIcon(
                        tooltip: 'Перезаписать',
                        icon: Icons.replay,
                        onPressed: widget.busy ? null : widget.onRecordAgain,
                      ),
                      if (widget.onRestorePrevious != null)
                        _ComposerIcon(
                          tooltip: 'Вернуть предыдущую запись',
                          icon: Icons.undo,
                          onPressed: widget.busy
                              ? null
                              : widget.onRestorePrevious,
                        ),
                      _ComposerIcon(
                        tooltip: widget.sending
                            ? 'Остановить загрузку'
                            : 'Удалить запись',
                        icon: widget.sending
                            ? Icons.close
                            : Icons.delete_outline,
                        onPressed: widget.sending
                            ? widget.onCancelUpload
                            : (widget.busy ? null : widget.onDiscard),
                      ),
                      _ComposerIcon(
                        primary: true,
                        tooltip: _video
                            ? 'Отправить видеокружочек'
                            : 'Отправить голосовое сообщение',
                        icon: Icons.send,
                        onPressed: widget.busy
                            ? null
                            : () => widget.onSend(
                                MediaEditRange(start: _start, end: _end),
                              ),
                      ),
                    ],
                  ),
                ],
              ),
            ),
          ],
        );
      },
    );
  }
}

class _VideoStage extends StatelessWidget {
  const _VideoStage({required this.builder});
  final Widget Function(double) builder;
  @override
  Widget build(BuildContext context) => LayoutBuilder(
    builder: (context, box) {
      final diameter = math.min(
        270.0,
        math.min(box.maxWidth * .52, box.maxHeight * .78),
      );
      if (diameter < 24) return const SizedBox.shrink();
      return Center(
        child: SizedBox(width: diameter, child: builder(diameter)),
      );
    },
  );
}

class _VideoCircle extends StatelessWidget {
  const _VideoCircle({
    required this.diameter,
    this.recording,
    this.recordingProgress,
    this.playback,
    this.poster,
  });

  final double diameter;
  final MediaCaptureVideoPreview? recording;
  final MediaCaptureState? recordingProgress;
  final VideoPlayerController? playback;
  final Future<VideoNoteThumbnail?>? poster;

  @override
  Widget build(BuildContext context) {
    final colors = GrchatColors.of(context);
    final activeRecording = recording;
    final decoder = playback;
    return Center(
      child: Padding(
        padding: const EdgeInsets.only(bottom: 8),
        child: Stack(
          key: const ValueKey('video.circle'),
          alignment: Alignment.center,
          children: [
            DecoratedBox(
              decoration: BoxDecoration(
                color: colors.bgChat,
                shape: BoxShape.circle,
                boxShadow: [
                  BoxShadow(
                    color: GrchatDepth.shadow(Theme.brightnessOf(context))
                        .withValues(alpha: .28),
                    blurRadius: 28,
                    offset: const Offset(0, 10),
                  ),
                ],
                border: Border.all(
                  color: recordingProgress == null
                      ? colors.accent
                      : colors.borderSubtle,
                  width: 3,
                ),
              ),
              child: Padding(
                padding: const EdgeInsets.all(3),
                child: SizedBox.square(
                  dimension: diameter - 6,
                  child: decoder != null
                      ? CircularVideoViewport(
                          controller: decoder,
                          diameter: diameter - 6,
                        )
                      : ClipOval(
                          child: activeRecording != null
                              ? FittedBox(
                                  fit: BoxFit.cover,
                                  child: SizedBox.fromSize(
                                    size: activeRecording.size,
                                    child: activeRecording.build(),
                                  ),
                                )
                              : FutureBuilder<VideoNoteThumbnail?>(
                                  future: poster,
                                  builder: (context, snapshot) {
                                    final image = snapshot.data;
                                    return image == null
                                        ? ColoredBox(
                                            color: colors.surface,
                                            child: Icon(
                                              Icons.videocam_outlined,
                                              color: colors.textSecondary,
                                            ),
                                          )
                                        : Image.memory(
                                            image.jpeg,
                                            fit: BoxFit.cover,
                                            filterQuality: FilterQuality.medium,
                                            errorBuilder: (_, _, _) =>
                                                const Icon(
                                                  Icons.videocam_outlined,
                                                ),
                                          );
                                  },
                                ),
                        ),
                ),
              ),
            ),
            if (recordingProgress case final progress?)
              Positioned.fill(
                child: IgnorePointer(
                  child: RepaintBoundary(child: _CaptureDial(progress)),
                ),
              ),
          ],
        ),
      ),
    );
  }
}

class _CaptureDial extends StatefulWidget {
  const _CaptureDial(this.take);
  final MediaCaptureState take;
  @override
  State<_CaptureDial> createState() => _CaptureDialState();
}

class _CaptureDialState extends State<_CaptureDial>
    with SingleTickerProviderStateMixin {
  late final _pulse = AnimationController(
    vsync: this,
    duration: const Duration(seconds: 1),
  );
  void _sync() {
    if (widget.take.phase == MediaCapturePhase.recording &&
        !MediaQuery.disableAnimationsOf(context)) {
      if (!_pulse.isAnimating) _pulse.repeat();
    } else {
      _pulse.stop();
    }
  }

  @override
  void didChangeDependencies() {
    super.didChangeDependencies();
    _sync();
  }

  @override
  void didUpdateWidget(_CaptureDial old) {
    super.didUpdateWidget(old);
    _sync();
  }

  @override
  void dispose() {
    _pulse.dispose();
    super.dispose();
  }

  @override
  Widget build(BuildContext context) => Semantics(
    label: 'Длительность видеозаписи',
    value: formatMediaTime(widget.take.elapsed),
    child: CustomPaint(
      painter: _CaptureArc(
        widget.take,
        GrchatColors.of(context).danger,
        _pulse,
      ),
    ),
  );
}

void Function(int)? captureArcProbe;

class _CaptureArc extends CustomPainter {
  _CaptureArc(this.take, this.color, Listenable tick) : super(repaint: tick);
  final MediaCaptureState take;
  final Color color;
  @override
  void paint(Canvas canvas, Size size) {
    final elapsed = take.sampleClock?.call() ?? take.elapsed;
    captureArcProbe?.call(elapsed.inMicroseconds);
    final fraction =
        (elapsed.inMicroseconds /
                MediaCaptureController.videoMaxDuration.inMicroseconds)
            .clamp(0.0, 1.0);
    canvas.drawArc(
      (Offset.zero & size).deflate(1.5),
      -math.pi / 2,
      2 * math.pi * fraction,
      false,
      Paint()
        ..style = PaintingStyle.stroke
        ..strokeWidth = 6
        ..strokeCap = StrokeCap.round
        ..color = Colors.black54,
    );
    canvas.drawArc(
      (Offset.zero & size).deflate(1.5),
      -math.pi / 2,
      2 * math.pi * fraction,
      false,
      Paint()
        ..style = PaintingStyle.stroke
        ..strokeWidth = 3
        ..strokeCap = StrokeCap.round
        ..color = color,
    );
  }

  @override
  bool shouldRepaint(_CaptureArc old) => old.take != take || old.color != color;
}

class _ComposerSurface extends StatelessWidget {
  const _ComposerSurface({super.key, required this.child});
  final Widget child;

  @override
  Widget build(BuildContext context) {
    final colors = GrchatColors.of(context);
    return Container(
      constraints: const BoxConstraints(minHeight: 48),
      padding: const EdgeInsets.symmetric(horizontal: 4, vertical: 3),
      decoration: BoxDecoration(
        border: Border.all(color: colors.borderSubtle),
        borderRadius: BorderRadius.circular(GrchatRadius.composer),
        color: colors.surface,
      ),
      child: child,
    );
  }
}

class _ComposerIcon extends StatelessWidget {
  const _ComposerIcon({
    required this.tooltip,
    required this.icon,
    required this.onPressed,
    this.primary = false,
    this.important = false,
  });

  final String tooltip;
  final IconData icon;
  final VoidCallback? onPressed;
  static const double dimension = 40;
  final bool primary;
  final bool important;

  @override
  Widget build(BuildContext context) {
    final style = IconButton.styleFrom(
      minimumSize: Size.square(dimension),
      maximumSize: Size.square(dimension),
      visualDensity: VisualDensity.standard,
      tapTargetSize: MaterialTapTargetSize.shrinkWrap,
      padding: EdgeInsets.zero,
    );
    final mic = icon == Icons.mic_none;
    final glyph = AtlasPart(
      ms: 160,
      press: .89,
      scale: 1.04,
      child: AtlasEnter(
        alpha: 0,
        scale: .56,
        angle: mic ? 32 : -32,
        ms: 165,
        trigger: icon,
        child: Icon(icon, key: ValueKey(icon)),
      ),
    );
    final button = primary
        ? IconButton.filled(
            iconSize: 20,
            tooltip: tooltip,
            icon: glyph,
            style: style,
            onPressed: onPressed,
          )
        : IconButton(
            iconSize: 20,
            tooltip: tooltip,
            icon: glyph,
            style: style,
            onPressed: onPressed,
          );
    final control = AtlasInteraction(
      child: important ? button.shortHint : button.labelOnly,
    );
    return mic ? SendMotionSlot(microphone: true, child: control) : control;
  }
}

class _Status extends StatelessWidget {
  const _Status(this.message, {this.isError = false});

  final String message;
  final bool isError;

  @override
  Widget build(BuildContext context) => Semantics(
    liveRegion: isError,
    child: Text(
      message,
      maxLines: 2,
      overflow: TextOverflow.ellipsis,
      style: Theme.of(context).textTheme.bodySmall
          ?.copyWith(color: isError ? GrchatColors.of(context).danger : null),
    ),
  );
}

class _Activity extends StatelessWidget {
  const _Activity();

  @override
  Widget build(BuildContext context) => const SizedBox.square(
    dimension: 40,
    child: Center(
      child: SizedBox.square(
        dimension: 18,
        child: CircularProgressIndicator(strokeWidth: 2),
      ),
    ),
  );
}
