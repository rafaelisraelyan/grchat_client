import '../../widgets/atlas_motion.dart';

import 'dart:async';
import 'dart:io';
import 'dart:ui' as ui;

import 'package:flutter/material.dart';
import 'package:flutter/services.dart';
import 'package:flutter_riverpod/flutter_riverpod.dart';
import 'package:video_player/video_player.dart';
import 'package:window_manager/window_manager.dart';

import '../../app/file_activity.dart';
import '../../app/providers.dart';
import '../../app/theme.dart';
import '../../auth/auth_repository.dart';
import '../../transport/grchat_connection.dart';
import '../../call/call_state.dart';
import '../../call/group_call.dart';
import '../../voice/voice_state.dart';
import '../../media/media_capture.dart';
import '../../media/media_edit_file.dart';
import '../../media/media_playback.dart';
import '../home_state.dart';
import '../chat_repository.dart';
import '../models.dart';
import '../file_api.dart';
import 'attachment_save.dart';
import 'dialogs.dart';
import 'media_message_video.dart' show CircularVideoViewport;

bool isGalleryItem(Attachment a) =>
    a.mime.startsWith('image/') || a.mime.startsWith('video/');
typedef _Item = ({
  Message? owner,
  Attachment file,
  AttachmentIndexEntry? entry,
});

String? _scopeOf(Message? message) => message?.dmId != null
    ? 'd:${message!.dmId}'
    : message?.channelId != null
    ? 'c:${message!.channelId}'
    : null;

bool mediaAccessChanged(Map<String, dynamic> event, String? scope) {
  if (!const {
        'community_channel_acl_changed',
        'member_removed',
        'member_banned',
        'role_changed',
        'channel_role_changed',
        'subscription_removed',
        'session_revoked',
        'dm_removed',
        'channel_deleted',
      }.contains(event['type']) &&
      !(event['type'] == 'social_changed' && event['privacy'] == true)) {
    return false;
  }
  if (event['channel_id'] != null) return scope == 'c:${event['channel_id']}';
  if (event['dm_id'] != null) return scope == 'd:${event['dm_id']}';
  if (event['community_id'] != null && scope?.startsWith('d:') == true) {
    return false;
  }
  return true;
}

Future<void> showMediaViewer(
  BuildContext context,
  Message? owner,
  Attachment file, {
  List<AttachmentIndexEntry>? index,
  String? scopeKey,
}) async {
  if (!isGalleryItem(file) || owner?.media != null) return;
  final container = ProviderScope.containerOf(context, listen: false);
  final home = container.read(homeStateProvider);
  final scope = scopeKey ?? _scopeOf(owner) ?? home.scope?.key;
  if (index != null && (scopeKey == null || scopeKey != home.scope?.key)) {
    return;
  }
  // Never mix the attachment index with the currently loaded history. A
  // search result in a different chat may only navigate its own album.
  final inHistory =
      owner != null &&
      scope == home.scope?.key &&
      home.messages.any((m) => m.id == owner.id);
  final messages = inHistory ? home.messages : [?owner];
  final known = <String>{};
  final files = <_Item>[
    if (index != null) ...[
      for (final entry in index)
        if ((entry.isImage || entry.isVideo) &&
            entry.mediaKind == null &&
            entry.fileId.isNotEmpty &&
            entry.messageId.isNotEmpty &&
            known.add(entry.fileId))
          (owner: null, file: entry.attachment, entry: entry),
    ] else ...[
      for (final m in messages)
        if (m.media == null && (_scopeOf(m) == scope || m == owner))
          for (final a in m.attachments)
            if (isGalleryItem(a) && known.add(a.fileId))
              (owner: m, file: a, entry: null),
    ],
  ];
  var start = files.indexWhere((v) => v.file.fileId == file.fileId);
  if (start < 0) {
    if (index != null || owner != null) return;
    files.add((owner: null, file: file, entry: null));
    start = 0;
  }
  ScaffoldMessenger.maybeOf(context)?.removeCurrentSnackBar();
  await showGeneralDialog<void>(
    context: context,
    barrierLabel: 'Закрыть просмотр',
    barrierDismissible: true,
    barrierColor: Colors.black.withValues(alpha: .89),
    transitionDuration: MediaQuery.disableAnimationsOf(context)
        ? Duration.zero
        : const Duration(milliseconds: 205),
    transitionBuilder: _albumTransition,
    pageBuilder: (context, _, _) => _Viewer(files, start, scope),
  );
}

/// No file lookup, save, forwarding, thumbnails, or ordinary history access.
/// The caller checks membership before handing the viewer authenticated bytes.
Future<void> showPrivateMediaViewer(
  BuildContext context,
  Attachment file,
  Uint8List bytes, {
  required String dmId,
  required bool Function() current,
  required Future<void> Function() renew,
  bool circle = false,
}) async {
  try {
    await showGeneralDialog<void>(
      context: context,
      barrierLabel: 'Закрыть просмотр',
      barrierDismissible: true,
      barrierColor: Colors.black.withValues(alpha: .89),
      transitionDuration: MediaQuery.disableAnimationsOf(context)
          ? Duration.zero
          : const Duration(milliseconds: 205),
      transitionBuilder: _albumTransition,
      pageBuilder: (context, _, _) => _Viewer(
        [(owner: null, file: file, entry: null)],
        0,
        'd:$dmId',
        privateBytes: bytes,
        current: current,
        renew: renew,
        circle: circle,
      ),
    );
  } finally {
    bytes.fillRange(0, bytes.length, 0);
  }
}

Widget _albumTransition(
  BuildContext context,
  Animation<double> a,
  Animation<double> secondary,
  Widget child,
) {
  final t = AtlasMotion.disabled(context)
      ? 1.0
      : AtlasMotion.out.transform(a.value);
  return Opacity(
    opacity: t,
    child: Transform.translate(
      offset: Offset(0, 9 * (1 - t)),
      child: Transform.scale(scale: .976 + .024 * t, child: child),
    ),
  );
}

class _Viewer extends ConsumerStatefulWidget {
  const _Viewer(
    this.items,
    this.start,
    this.scope, {
    this.privateBytes,
    this.current,
    this.renew,
    this.circle = false,
  });
  final Uint8List? privateBytes;
  final bool Function()? current;
  final Future<void> Function()? renew;
  final bool circle;
  final String? scope;
  final List<_Item> items;
  final int start;
  @override
  ConsumerState<_Viewer> createState() => _ViewerState();
}

class _ViewerState extends ConsumerState<_Viewer> {
  late final StreamSubscription<Map<String, dynamic>> _events;
  final _active = ValueNotifier(true);
  Timer? _accessTimer;
  Message? _resolvedOwner;
  bool _verified = false;
  late int _index = widget.start;
  _Item get _item => widget.items[_index];
  late final _player = ref.read(mediaPlaybackProvider.notifier);
  final _transform = TransformationController();
  File? _source;
  ui.Image? _privateImage;
  bool _privateReady = false;
  bool _originalFrame = false;
  bool get _hasSource => _source != null || _privateReady;
  bool get _voice =>
      widget.privateBytes != null && _item.file.mime.startsWith('audio/');
  Future<void> Function()? _releaseImage;
  String? _id;
  int _epoch = 0;
  MediaTransferCancellation? _cancellation;
  double? _progress;
  bool _failed = false, _fullscreen = false;
  bool? _wasFull;
  double _volume = 1;
  bool get _blocked =>
      ref.read(callStateProvider) != null ||
      ref.read(groupCallProvider) != null ||
      ref.read(voiceSessionProvider) != null ||
      ref.read(mediaCaptureProvider).phase != MediaCapturePhase.idle;
  @override
  void initState() {
    super.initState();
    _events = ref.read(connectionProvider).pushes.listen((event) {
      if (!mounted || !_active.value) return;
      final type = event['type'];
      if (mediaAccessChanged(event, widget.scope) ||
          ((type == 'message_deleted' || type == 'message_edited') &&
              event['message_id'] != null &&
              widget.items.any(
                (item) =>
                    (item.entry?.messageId ?? item.owner?.id) ==
                    event['message_id'],
              ))) {
        _close();
      }
    });
    scheduleMicrotask(() => _load(_index));
  }

  @override
  void dispose() {
    _accessTimer?.cancel();
    _events.cancel();
    _active.dispose();
    _privateImage?.dispose();
    _epoch++;
    _cancellation?.cancel();
    unawaited(_releaseImage?.call());
    if (_id case final id?) {
      final player = _player;
      scheduleMicrotask(() => unawaited(player.stopMessage(id)));
    }
    if (_wasFull == false && _fullscreen) {
      unawaited(windowManager.setFullScreen(false));
    }
    _transform.dispose();
    super.dispose();
  }

  void _close() {
    if (!mounted || !_active.value) return;
    _accessTimer?.cancel();
    _active.value = false;
    _epoch++;
    _cancellation?.cancel();
    if (_id case final id?) unawaited(_player.stopMessage(id));
    setState(() {});
    final route = ModalRoute.of(context);
    if (route != null && route.isActive) {
      if (route.isCurrent) {
        Navigator.of(context).pop();
      } else {
        Navigator.of(context).removeRoute(route);
      }
    }
  }

  /// The server checks the message and its current scope, including for
  /// gallery entries older than the local history window.
  Future<Message?> _contextOwner(_Item item, String scope) async {
    final id = item.entry?.messageId ?? item.owner!.id;
    final messages = await ref
        .read(chatRepositoryProvider)
        .messageContext(
          id,
          dmId: scope.startsWith('d:') ? scope.substring(2) : null,
          channelId: scope.startsWith('c:') ? scope.substring(2) : null,
        );
    return messages
        .where(
          (m) =>
              m.id == id &&
              _scopeOf(m) == scope &&
              m.media == null &&
              m.attachments.any(
                (a) =>
                    a.fileId == item.file.fileId &&
                    a.sizeBytes == item.file.sizeBytes &&
                    a.mime == item.file.mime,
              ),
        )
        .firstOrNull;
  }

  void _renewAccess(int epoch, _Item item, String scope) {
    _accessTimer = Timer(const Duration(seconds: 15), () async {
      if (!mounted || _epoch != epoch) return;
      Message? owner;
      try {
        owner = await _contextOwner(item, scope);
      } catch (_) {
        // An unavailable or disconnected source must no longer be visible.
      }
      if (!mounted || _epoch != epoch) return;
      if (owner == null || owner.text != _resolvedOwner?.text) {
        _close();
      } else {
        _renewAccess(epoch, item, scope);
      }
    });
  }

  Future<void> _load(int index) =>
      windowFiles.privateTransfer(() => _prepare(index));

  Future<void> _prepare(int index) async {
    if (!mounted ||
        !_active.value ||
        index < 0 ||
        index >= widget.items.length) {
      return;
    }
    _accessTimer?.cancel();
    final epoch = ++_epoch;
    _cancellation?.cancel();
    final transfer = _cancellation = MediaTransferCancellation();
    _progress = null;
    bool current() => mounted && epoch == _epoch;
    final old = _id;
    final releaseImage = _releaseImage;
    _transform.value = Matrix4.identity();
    setState(() {
      _source = null;
      _releaseImage = null;
      _index = index;
      _resolvedOwner = null;
      _verified = false;
      _failed = false;
      _id = null;
    });
    final a = _item.file;
    final video = a.mime.startsWith('video/') || _voice;
    Directory? temp;
    try {
      try {
        if (old != null) {
          await _player.stopMessage(old);
        } else if (!_blocked) {
          await _player.pause();
        }
      } finally {
        await releaseImage?.call();
      }
      if (!current()) return;
      if (a.sizeBytes <= 0 || video && _blocked) {
        throw StateError('unavailable');
      }
      if (widget.privateBytes case final data?) {
        if (widget.current?.call() != true) {
          _close();
          return;
        }
        _accessTimer = Timer.periodic(const Duration(seconds: 1), (
          timer,
        ) async {
          if (!current()) return;
          if (widget.current?.call() != true) {
            _close();
            return;
          }
          // The DM's normal status timer sleeps while a modal is visible.
          if (timer.tick % 12 != 0) return;
          try {
            await widget.renew!().timeout(const Duration(seconds: 6));
          } catch (_) {
            if (current()) _close();
          }
        });
        if (video) {
          final id = _id = 'private:${identityHashCode(this)}:$epoch';
          await _player.openSecureAttachment(id, data, voice: _voice);
          if (!current()) {
            await _player.stopMessage(id);
            return;
          }
          final playback = ref.read(mediaPlaybackProvider);
          if (playback.id != id ||
              playback.phase == MediaPlaybackPhase.failed) {
            throw StateError('decoder');
          }
          await _player.setAttachmentVolume(id, _volume);
        } else {
          // RawImage avoids registering decrypted thumbnails in ImageCache.
          final codec = await ui.instantiateImageCodec(
            data,
            targetWidth: 2048,
            allowUpscaling: false,
          );
          try {
            final image = (await codec.getNextFrame()).image;
            if (!current() || widget.current?.call() != true) {
              image.dispose();
              if (current()) _close();
              return;
            }
            _privateImage = image;
          } finally {
            codec.dispose();
          }
        }
        if (current() && widget.current?.call() != true) {
          _close();
        } else if (current()) {
          setState(() => _privateReady = true);
        }
        return;
      }
      final scope = widget.scope;
      final features = await ref.read(messageFeaturesProvider.future);
      if (!current()) return;
      final currentScope = ref.read(homeStateProvider).scope;
      final post =
          _item.owner?.isPost == true ||
          _item.entry?.messageKind == 'post' ||
          (currentScope is ChannelScope &&
              currentScope.channel.isBroadcast &&
              scope == currentScope.key);
      // Older servers authorize posts with file_get only.
      if (scope != null &&
          (_item.owner != null || _item.entry != null) &&
          features.contains('message_reply_v') &&
          (!post || features.contains('file_recovery_v'))) {
        final owner = await _contextOwner(_item, scope);
        if (!current()) return;
        if (owner == null) {
          _close();
          return;
        }
        _verified = true;
        _resolvedOwner = owner;
        _renewAccess(epoch, _item, scope);
      } else {
        _resolvedOwner = _item.owner;
      }
      final dir = temp = await createMediaTemporaryDirectory();
      if (!current()) return;
      final suffix = switch (a.filename.split('.').last.toLowerCase()) {
        'mov' => 'mov',
        'avi' => 'avi',
        'mkv' => 'mkv',
        'webm' => 'webm',
        _ => 'mp4',
      };
      final file = File.fromUri(
        dir.uri.resolve(video ? 'clip.$suffix' : 'image'),
      );
      await ref
          .read(fileApiProvider)
          .downloadTo(
            a,
            file,
            transfer,
            onProgress: (value) {
              if (current() &&
                  (value - (_progress ?? 0) >= .02 || value == 1)) {
                setState(() => _progress = value);
              }
            },
          );
      if (!current()) return;
      if (await file.length() != a.sizeBytes) {
        throw StateError('incomplete');
      }
      if (!current()) return;
      if (video) {
        if (_blocked) throw StateError('busy');
        final id = _id = 'gallery:${identityHashCode(this)}:$epoch';
        temp = null;
        await _player.openAttachment(
          id,
          file.path,
          () => removeMediaTemporaryDirectory(dir),
        );
        if (!current()) return;
        if (ref.read(mediaPlaybackProvider).videoController == null) {
          throw StateError('decoder');
        }
        await _player.setAttachmentVolume(id, _volume);
      } else {
        _releaseImage = windowFiles.retainPreview(
          () => removeMediaTemporaryDirectory(dir),
        );
        temp = null;
      }
      if (current()) setState(() => _source = file);
    } on GrchatException catch (error) {
      if (!current()) return;
      if (const {
        'FORBIDDEN',
        'NO_PERMISSION',
        'NOT_FOUND',
        'UNAUTHORIZED',
        'FILE_NOT_FOUND',
        'ACCESS_DENIED',
      }.contains(error.code)) {
        _close();
      } else {
        setState(() => _failed = true);
      }
    } catch (_) {
      if (current()) setState(() => _failed = true);
    } finally {
      if (temp != null) await removeMediaTemporaryDirectory(temp);
    }
  }

  Future<void> _full() async {
    _wasFull ??= await windowManager.isFullScreen();
    if (!mounted) return;
    setState(() => _fullscreen = !_fullscreen);
    await windowManager.setFullScreen(_fullscreen || _wasFull!);
  }

  Widget _button(
    IconData icon,
    String hint,
    VoidCallback? onTap, {
    String? key,
  }) => IconButton(
    key: key == null ? null : ValueKey(key),
    tooltip: hint,
    color: Colors.white,
    disabledColor: Colors.white38,
    onPressed: onTap,
    icon: Icon(icon, size: 22),
    style: IconButton.styleFrom(
      visualDensity: VisualDensity.standard,
      minimumSize: const Size.square(42),
    ),
  );
  String _time(Duration t) =>
      '${t.inMinutes}:${(t.inSeconds % 60).toString().padLeft(2, '0')}';
  @override
  Widget build(BuildContext context) {
    if (!_active.value) return const SizedBox.shrink();
    ref.listen(sessionProvider.select((v) => v?.userId), (_, _) => _close());
    ref.listen(connectionProvider, (_, _) => _close());
    ref.listen(connStatusProvider, (_, next) {
      if (next.hasValue && next.value != ConnStatus.connected) _close();
    });
    ref.listen(
      homeStateProvider.select((v) => v.scope?.key),
      (_, _) => _close(),
    );
    void stopIfBusy() {
      if ((_item.file.mime.startsWith('video/') || _voice) && _blocked) {
        if (widget.privateBytes != null) {
          _close();
          return;
        }
        _epoch++;
        _cancellation?.cancel();
        if (_id case final id?) unawaited(_player.stopMessage(id));
        setState(() {
          _failed = true;
          _source = null;
        });
      }
    }

    ref.listen(callStateProvider, (_, _) => stopIfBusy());
    ref.listen(voiceSessionProvider, (_, _) => stopIfBusy());
    ref.listen(groupCallProvider, (_, _) => stopIfBusy());
    ref.listen(mediaCaptureProvider, (_, _) => stopIfBusy());
    final state = ref.watch(mediaPlaybackProvider);
    final video = _item.file.mime.startsWith('video/') || _voice;
    final controller = state.id == _id ? state.videoController : null;
    final owner = _source == null ? null : _resolvedOwner;
    final date = _source == null
        ? null
        : DateTime.tryParse(owner?.createdAt ?? _item.entry?.createdAt ?? '')
              ?.toLocal();
    final home = ref.watch(homeStateProvider);
    final inHistory =
        owner != null && home.messages.any((m) => m.id == owner.id);
    final serverForward =
        owner != null &&
        widget.privateBytes == null &&
        canForwardMessage(
          owner,
          ref.watch(messageFeaturesProvider).asData?.value,
        );
    final colors = GrchatColors.of(context);
    final compact = MediaQuery.sizeOf(context).width < 740;
    final showTimes =
        widget.privateBytes == null ||
        MediaQuery.sizeOf(context).width >=
            240 * MediaQuery.textScalerOf(context).scale(1);
    final total = state.duration.inMilliseconds;
    final playing = state.phase == MediaPlaybackPhase.playing;
    final zoom = MediaQuery.sizeOf(context).width;
    final failed =
        _failed ||
        video &&
            _hasSource &&
            (_voice
                ? state.id != _id || state.phase == MediaPlaybackPhase.failed
                : controller == null);
    final error = Center(
      child: TextButton.icon(
        onPressed: widget.privateBytes == null ? () => _load(_index) : _close,
        icon: Icon(widget.privateBytes == null ? Icons.refresh : Icons.close),
        label: Text(
          widget.privateBytes != null
              ? video && _blocked
                    ? 'Завершите звонок или запись и откройте файл снова'
                    : !Platform.isWindows && video
                    ? 'Защищённое воспроизведение доступно в Windows'
                    : _voice
                    ? 'Не удалось воспроизвести звук. Проверьте формат и аудиоустройство'
                    : video
                    ? 'Видео повреждено или кодек недоступен. Попробуйте MP4 с H.264'
                    : 'Не удалось открыть изображение. Проверьте файл и его формат'
              : video && _blocked
              ? 'Завершите звонок или запись'
              : 'Не удалось открыть. Повторить',
        ),
      ),
    );
    return CallbackShortcuts(
      bindings: {
        const SingleActivator(LogicalKeyboardKey.escape): _close,
        const SingleActivator(LogicalKeyboardKey.arrowLeft): () =>
            _load(_index - 1),
        const SingleActivator(LogicalKeyboardKey.arrowRight): () =>
            _load(_index + 1),
        if (controller != null || _voice && _privateReady && !failed)
          const SingleActivator(LogicalKeyboardKey.space): () =>
              _player.toggleAttachment(_id!),
      },
      child: Focus(
        autofocus: true,
        child: Material(
          type: MaterialType.transparency,
          child: DecoratedBox(
            decoration: const BoxDecoration(
              gradient: LinearGradient(
                begin: Alignment.topCenter,
                end: Alignment.bottomCenter,
                colors: [
                  Color(0xff080c10),
                  Color(0xf7080c10),
                  Color(0x00080c10),
                ],
                stops: [0, .065, .16],
              ),
            ),
            child: SafeArea(
              child: Padding(
                padding: EdgeInsets.symmetric(
                  horizontal: compact ? 6 : 20,
                  vertical: 10,
                ),
                child: Column(
                  children: [
                    Row(
                      children: [
                        Expanded(
                          child: Column(
                            crossAxisAlignment: CrossAxisAlignment.start,
                            children: [
                              Text(
                                !_hasSource
                                    ? (_voice
                                          ? 'Аудио'
                                          : video
                                          ? 'Видео'
                                          : 'Фото')
                                    : owner?.authorNick ??
                                          _item.entry?.authorNick ??
                                          _item.file.filename,
                                maxLines: 1,
                                overflow: TextOverflow.ellipsis,
                                style: const TextStyle(
                                  color: Colors.white,
                                  fontSize: 16,
                                  fontWeight: FontWeight.w600,
                                ),
                              ),
                              if (widget.privateBytes != null)
                                const Row(
                                  key: ValueKey('viewer.private'),
                                  children: [
                                    Icon(
                                      Icons.lock_outline_rounded,
                                      size: 15,
                                      color: Colors.white70,
                                    ),
                                    SizedBox(width: 4),
                                    Flexible(
                                      child: Text(
                                        'Секретный чат',
                                        maxLines: 1,
                                        overflow: TextOverflow.ellipsis,
                                        style: TextStyle(
                                          color: Colors.white70,
                                          fontSize: 13,
                                        ),
                                      ),
                                    ),
                                  ],
                                )
                              else
                                Text(
                                  [
                                    if (date != null)
                                      '${date.day}.${date.month}.${date.year}',
                                    '${_index + 1} из ${widget.items.length}',
                                  ].join('   ·   '),
                                  maxLines: 1,
                                  overflow: TextOverflow.ellipsis,
                                  style: const TextStyle(
                                    color: Colors.white70,
                                    fontSize: 13,
                                  ),
                                ),
                            ],
                          ),
                        ),
                        if (!video)
                          _button(
                            Icons.center_focus_strong,
                            'Исходный масштаб',
                            () => _transform.value = Matrix4.identity(),
                          ),
                        if (widget.circle && controller != null)
                          _button(
                            _originalFrame
                                ? Icons.circle_outlined
                                : Icons.fit_screen_outlined,
                            _originalFrame
                                ? 'Показать кружок'
                                : 'Показать весь кадр',
                            () => setState(
                              () => _originalFrame = !_originalFrame,
                            ),
                            key: 'viewer.frameMode',
                          ),
                        if (video && !_voice)
                          _button(
                            _fullscreen
                                ? Icons.fullscreen_exit
                                : Icons.fullscreen,
                            'Полный экран',
                            _full,
                          ),
                        if (owner != null &&
                            widget.scope == home.scope?.key &&
                            serverForward &&
                            (inHistory || _verified))
                          _button(Icons.forward_rounded, 'Переслать', () async {
                            if (_id != null) await _player.pauseMessage(_id!);
                            if (context.mounted &&
                                _active.value &&
                                _resolvedOwner == owner) {
                              await showForwardCopy(
                                context,
                                owner,
                                galleryActive: _active,
                                verified: _verified,
                              );
                            }
                          }),
                        if (widget.privateBytes == null)
                          SaveAttachmentButton(
                            attachment: _item.file,
                            source: failed ? null : _source,
                            gallery: true,
                          ),
                        _button(
                          Icons.close,
                          'Закрыть просмотр',
                          _close,
                          key: 'viewer.close',
                        ),
                      ],
                    ),
                    const SizedBox(height: 10),
                    Expanded(
                      child: Row(
                        children: [
                          if (widget.items.length > 1)
                            _button(
                              Icons.chevron_left,
                              'Предыдущее',
                              _index > 0 ? () => _load(_index - 1) : null,
                            ),
                          Expanded(
                            child: AtlasEnter(
                              ms: 205,
                              onMount: false,
                              alpha: 0,
                              trigger: _hasSource ? _item.file.fileId : null,
                              enabled: _hasSource && !failed && !_voice,
                              child: SizedBox.expand(
                                key: const ValueKey('viewer.frame'),
                                child: failed
                                    ? error
                                    : !_hasSource
                                    ? Center(
                                        child: CircularProgressIndicator(
                                          value: _progress,
                                        ),
                                      )
                                    : _voice
                                    ? const Center(
                                        child: Icon(
                                          Icons.graphic_eq_rounded,
                                          color: Colors.white,
                                          size: 72,
                                        ),
                                      )
                                    : widget.circle &&
                                          !_originalFrame &&
                                          controller != null
                                    ? Center(
                                        child: LayoutBuilder(
                                          builder: (_, bounds) =>
                                              CircularVideoViewport(
                                                controller: controller,
                                                diameter: bounds
                                                    .biggest
                                                    .shortestSide
                                                    .clamp(1, 420)
                                                    .toDouble(),
                                              ),
                                        ),
                                      )
                                    : video
                                    ? Center(
                                        child: AspectRatio(
                                          aspectRatio:
                                              controller!.value.aspectRatio,
                                          child: VideoPlayer(controller),
                                        ),
                                      )
                                    : InteractiveViewer(
                                        transformationController: _transform,
                                        minScale: 1,
                                        maxScale: 6,
                                        child: _privateImage != null
                                            ? RawImage(
                                                image: _privateImage,
                                                fit: BoxFit.contain,
                                              )
                                            : Image.file(
                                                _source!,
                                                fit: BoxFit.contain,
                                                cacheWidth: (zoom * 2)
                                                    .round()
                                                    .clamp(768, 3072),
                                                errorBuilder: (_, _, _) =>
                                                    error,
                                              ),
                                      ),
                              ),
                            ),
                          ),
                          if (widget.items.length > 1)
                            _button(
                              Icons.chevron_right,
                              'Следующее',
                              _index + 1 < widget.items.length
                                  ? () => _load(_index + 1)
                                  : null,
                            ),
                        ],
                      ),
                    ),
                    if (video &&
                        (controller != null || _voice && !failed) &&
                        _hasSource)
                      Center(
                        child: ConstrainedBox(
                          constraints: const BoxConstraints(maxWidth: 840),
                          child: Padding(
                            padding: const EdgeInsets.only(top: 12),
                            child: GrchatSurface(
                              color: colors.surfaceElevated,
                              radius: 20,
                              child: Row(
                                children: [
                                  IconButton(
                                    key: const ValueKey('viewer.play'),
                                    tooltip: playing
                                        ? 'Пауза'
                                        : 'Воспроизвести',
                                    onPressed: () =>
                                        _player.toggleAttachment(_id!),
                                    icon: Icon(
                                      playing
                                          ? Icons.pause
                                          : Icons.play_arrow_rounded,
                                    ),
                                  ),
                                  if (showTimes) Text(_time(state.position)),
                                  Expanded(
                                    child: Slider(
                                      key: const ValueKey('viewer.seek'),
                                      value: state.position.inMilliseconds
                                          .clamp(0, total)
                                          .toDouble(),
                                      max: total.toDouble(),
                                      onChanged: (v) => _player.seek(
                                        _id!,
                                        Duration(milliseconds: v.round()),
                                      ),
                                    ),
                                  ),
                                  if (showTimes) Text(_time(state.duration)),
                                  IconButton(
                                    tooltip: 'Звук',
                                    onPressed: () {
                                      setState(
                                        () => _volume = _volume == 0 ? 1 : 0,
                                      );
                                      _player.setAttachmentVolume(
                                        _id!,
                                        _volume,
                                      );
                                    },
                                    icon: Icon(
                                      _volume == 0
                                          ? Icons.volume_off
                                          : Icons.volume_up,
                                    ),
                                  ),
                                  if (widget.privateBytes == null ||
                                      showTimes &&
                                          MediaQuery.sizeOf(context).width >
                                              460 *
                                                  MediaQuery.textScalerOf(
                                                    context,
                                                  ).scale(1))
                                    SizedBox(
                                      width: compact ? 84 : 132,
                                      child: Slider(
                                        value: _volume,
                                        onChanged: (v) {
                                          setState(() => _volume = v);
                                          _player.setAttachmentVolume(_id!, v);
                                        },
                                      ),
                                    ),
                                ],
                              ),
                            ),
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
    );
  }
}
