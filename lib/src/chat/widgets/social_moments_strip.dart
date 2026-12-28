import '../../widgets/atlas_motion.dart';

import 'dart:async';
import 'dart:io';
import 'dart:math' as math;
import 'dart:ui' as ui;

import 'package:file_picker/file_picker.dart';
import 'package:flutter/material.dart';
import 'package:flutter/services.dart';
import 'package:flutter_riverpod/flutter_riverpod.dart';
import 'package:video_player/video_player.dart';

import '../../app/providers.dart';
import '../../app/theme.dart';
import '../../auth/auth_repository.dart';
import '../../media/media_playback.dart';
import '../../media/moment_video.dart';
import '../../transport/client_request_id.dart';
import '../../widgets/avatar.dart';
import '../file_api.dart' show MediaTransferCancelled;
import '../social_moments.dart';

part 'moment_editor.dart';
part 'moment_media.dart';
part 'moment_viewer.dart';

/// Place below the feed filters. Old peers render no strip or reserved space.
class SocialMomentsStrip extends ConsumerWidget {
  const SocialMomentsStrip({super.key});

  @override
  Widget build(BuildContext context, WidgetRef ref) {
    final shelf = ref.watch(socialMomentsProvider);
    if (!shelf.available) return const SizedBox.shrink();
    final repo = ref.watch(socialMomentsRepositoryProvider);
    return LayoutBuilder(
      builder: (_, bounds) => _ShelfRow(
        key: ObjectKey(repo),
        shelf: shelf,
        repo: repo,
        width: bounds.maxWidth,
      ),
    );
  }
}

class _ShelfRow extends ConsumerStatefulWidget {
  const _ShelfRow({
    super.key,
    required this.shelf,
    required this.repo,
    required this.width,
  });
  final SocialMomentState shelf;
  final SocialMomentsRepository repo;
  final double width;

  @override
  ConsumerState<_ShelfRow> createState() => _ShelfRowState();
}

class _ShelfRowState extends ConsumerState<_ShelfRow> {
  // Viewed is local to this shelf. No event about the viewer leaves the device.
  final _seen = <(String, int)>{};
  final _scroll = ScrollController(keepScrollOffset: false);

  @override
  void didUpdateWidget(_ShelfRow oldWidget) {
    super.didUpdateWidget(oldWidget);
    final live = {
      for (final item in widget.shelf.items) (item.id, item.version),
    };
    _seen.removeWhere((key) => !live.contains(key));
  }

  @override
  void dispose() {
    _scroll.dispose();
    super.dispose();
  }

  @override
  Widget build(BuildContext context) {
    final shelf = widget.shelf;
    final colors = GrchatColors.of(context);
    final groups = <String, List<SocialMoment>>{};
    for (final item in shelf.items) {
      if (!item.expired) (groups[item.authorId] ??= []).add(item);
    }
    final entries = groups.values.toList(growable: false);
    final scale = MediaQuery.textScalerOf(context);
    final narrow = widget.width <= 440;
    final radius = narrow ? 20.0 : 24.0;
    final ideal = math.max(87.0, scale.scale(83));
    final tileWidth = narrow
        ? math.min(ideal, math.max(87.0, (widget.width - 16) / 3))
        : ideal;
    final height = narrow
        ? math.max(80.0, 56.0 + scale.scale(18))
        : 72.0 + scale.scale(18);
    final error = shelf.error;
    final extra = error != null || shelf.hasMore || shelf.loading;
    final count = 1 + entries.length + (extra ? 1 : 0);
    final overflow = tileWidth * count + 16 > widget.width + 0.01;
    final scroll = ScrollConfiguration.of(context);
    Widget tile(
      String key,
      String title,
      String hint,
      Widget child,
      VoidCallback tap, {
      bool bright = true,
    }) {
      return Tooltip(
        message: hint,
        child: AtlasInteraction(
          child: InkWell(
            key: ValueKey<String>(key),
            onTap: tap,
            borderRadius: BorderRadius.circular(GrchatRadius.row),
            focusColor: colors.accentMuted,
            child: Column(
              mainAxisAlignment: MainAxisAlignment.center,
              children: [
                AtlasPart(
                  scale: 1.055,
                  ms: 190,
                  press: .955,
                  child: DecoratedBox(
                    decoration: BoxDecoration(
                      shape: BoxShape.circle,
                      border: Border.all(
                        color: bright ? colors.accent : colors.borderSubtle,
                        width: 2,
                      ),
                    ),
                    child: Padding(
                      padding: const EdgeInsets.all(4),
                      child: SizedBox.square(
                        dimension: radius * 2,
                        child: child,
                      ),
                    ),
                  ),
                ),
                const SizedBox(height: 4),
                Flexible(
                  child: FittedBox(
                    fit: BoxFit.scaleDown,
                    child: ConstrainedBox(
                      constraints: BoxConstraints(
                        maxWidth: key == "moments.create"
                            ? double.infinity
                            : tileWidth,
                      ),
                      child: Text(
                        title,
                        maxLines: 1,
                        overflow: TextOverflow.ellipsis,
                        style: TextStyle(
                          color: colors.textPrimary,
                          fontSize: 13,
                          height: 1.25,
                        ),
                      ),
                    ),
                  ),
                ),
              ],
            ),
          ),
        ),
      );
    }

    Widget icon(IconData glyph) => CircleAvatar(
      radius: radius,
      backgroundColor: colors.accentMuted,
      foregroundColor: colors.accent,
      child: Icon(glyph, size: 24),
    );
    return SizedBox(
      key: const ValueKey<String>('moments.strip'),
      height: height,
      child: Material(
        color: Colors.transparent,
        child: Scrollbar(
          controller: _scroll,
          interactive: true,
          thumbVisibility: overflow,
          child: ScrollConfiguration(
            // Mouse drag and Shift+wheel reach later stories. Leave vertical
            // wheel events to the outer feed, including over this strip.
            behavior: scroll.copyWith(
              scrollbars: false,
              dragDevices: {...scroll.dragDevices, ui.PointerDeviceKind.mouse},
            ),
            child: ListView.builder(
              controller: _scroll,
              primary: false,
              scrollDirection: Axis.horizontal,
              padding: EdgeInsets.fromLTRB(8, 0, 8, overflow ? 6 : 0),
              itemCount: count,
              itemExtent: tileWidth,
              itemBuilder: (context, index) {
                if (index == 0) {
                  return tile(
                    'moments.create',
                    narrow && scale.scale(13) > 18 ? 'Создать' : 'Мой статус',
                    'Добавить статус или историю',
                    icon(Icons.add_rounded),
                    () => _editMoment(context, widget.repo),
                  );
                }
                if (index > entries.length) {
                  if (shelf.loading) {
                    return const Center(
                      child: SizedBox.square(
                        dimension: 24,
                        child: CircularProgressIndicator(strokeWidth: 2),
                      ),
                    );
                  }
                  return tile(
                    'moments.more',
                    error == null ? 'Ещё' : 'Повторить',
                    error ?? 'Показать ещё',
                    icon(
                      error == null
                          ? Icons.arrow_forward_rounded
                          : Icons.refresh_rounded,
                    ),
                    () {
                      final control = ref.read(socialMomentsProvider.notifier);
                      if (error == null) {
                        unawaited(control.more());
                      } else {
                        unawaited(control.refresh());
                      }
                    },
                  );
                }
                final items = entries[index - 1];
                final first = items.first;
                final unseen = items.indexWhere(
                  (e) => !_seen.contains((e.id, e.version)),
                );
                final name = first.mine ? 'Вы' : first.nick;
                return tile(
                  'moments.author.${index - 1}',
                  name,
                  '$name · ${unseen < 0 ? "Просмотрено" : "Новые записи"}',
                  Avatar(first.nick, radius: radius),
                  () => _viewMoments(
                    context,
                    widget.repo,
                    items,
                    start: math.max(0, unseen),
                    onViewed: (item) {
                      if (mounted && !_seen.contains((item.id, item.version))) {
                        setState(() => _seen.add((item.id, item.version)));
                      }
                    },
                  ),
                  bright: unseen >= 0,
                );
              },
            ),
          ),
        ),
      ),
    );
  }
}

/// Reads a single permitted status even if that author is outside the first
/// page of the feed. Does not grant access to profile details or the avatar.
class SocialMomentProfileStatus extends ConsumerWidget {
  const SocialMomentProfileStatus({super.key, required this.userId});
  final String userId;

  @override
  Widget build(BuildContext context, WidgetRef ref) {
    if (userId.isEmpty || ref.watch(sessionProvider) == null) {
      return const SizedBox.shrink();
    }
    final repo = ref.watch(socialMomentsRepositoryProvider);
    return _ProfileStatus(
      key: ValueKey((repo, userId)),
      repo: repo,
      userId: userId,
    );
  }
}

class _ProfileStatus extends StatefulWidget {
  const _ProfileStatus({super.key, required this.repo, required this.userId});
  final SocialMomentsRepository repo;
  final String userId;
  @override
  State<_ProfileStatus> createState() => _ProfileStatusState();
}

class _ProfileStatusState extends State<_ProfileStatus> {
  SocialMoment? _item;
  int _revision = 0;
  Timer? _timer;
  late final StreamSubscription<bool> _updates;

  @override
  void initState() {
    super.initState();
    _updates = widget.repo.changes.listen((clear) {
      if (!mounted) return;
      if (clear) {
        _revision++;
        setState(() => _item = null);
      }
      _timer?.cancel();
      _timer = Timer(const Duration(milliseconds: 125), _read);
    });
    unawaited(_read());
  }

  Future<void> _read() async {
    final revision = ++_revision;
    SocialMoment? item;
    try {
      if (!await widget.repo.supported()) {
        if (mounted && revision == _revision && _item != null) {
          setState(() => _item = null);
        }
        return;
      }
      if (!mounted || revision != _revision) return;
      item = await widget.repo.statusFor(widget.userId);
    } catch (_) {
      item = null;
    }
    if (!mounted || revision != _revision) return;
    setState(() => _item = item);
    _timer?.cancel();
    final remaining = item?.remaining;
    const renew = Duration(seconds: 20);
    _timer = Timer(
      remaining != null && remaining < renew ? remaining : renew,
      () {
        if (!mounted) return;
        if (_item?.expired == true) setState(() => _item = null);
        unawaited(_read());
      },
    );
  }

  @override
  void dispose() {
    _timer?.cancel();
    unawaited(_updates.cancel());
    super.dispose();
  }

  @override
  Widget build(BuildContext context) {
    final item = _item;
    if (item == null || item.expired) return const SizedBox.shrink();
    return TextButton.icon(
      key: const ValueKey<String>('moments.profile'),
      style: TextButton.styleFrom(minimumSize: const Size(44, 44)),
      onPressed: () => _viewMoments(context, widget.repo, [item]),
      icon: Icon(
        item.mime == null
            ? Icons.chat_bubble_outline_rounded
            : Icons.photo_outlined,
        size: 18,
      ),
      label: Text(
        item.text.isEmpty ? 'Открыть статус' : item.text,
        maxLines: 2,
        overflow: TextOverflow.ellipsis,
      ),
    );
  }
}

class _MomentDialog extends StatelessWidget {
  const _MomentDialog({required this.target, required this.child});
  final String target;
  final Widget child;
  @override
  Widget build(BuildContext context) {
    final c = GrchatColors.of(context);
    final width = MediaQuery.sizeOf(context).width;
    return Dialog(
      backgroundColor: c.bgSidebar,
      clipBehavior: Clip.antiAlias,
      shape: RoundedRectangleBorder(
        borderRadius: BorderRadius.circular(GrchatRadius.row),
        side: BorderSide(color: c.borderSubtle),
      ),
      insetPadding: const EdgeInsets.all(12),
      constraints: BoxConstraints(
        maxWidth: math.max(464.0, width * .30),
        maxHeight: 620,
      ),
      child: SizedBox(
        key: ValueKey<String>(target),
        width: double.infinity,
        height: double.infinity,
        child: child,
      ),
    );
  }
}

class _MomentButton extends StatelessWidget {
  const _MomentButton(
    this.action,
    this.tooltip,
    this.icon,
    this.onPressed, {
    this.color,
  });
  final String action, tooltip;
  final IconData icon;
  final VoidCallback? onPressed;
  final Color? color;
  @override
  Widget build(BuildContext context) => IconButton(
    key: ValueKey<String>('moments.$action'),
    tooltip: tooltip,
    icon: Icon(icon, size: 22),
    onPressed: onPressed,
    color: color,
    style: IconButton.styleFrom(
      fixedSize: const Size.square(44),
      minimumSize: const Size.square(44),
      visualDensity: VisualDensity.standard,
      tapTargetSize: MaterialTapTargetSize.shrinkWrap,
    ),
  );
}

String _until(SocialMoment item) {
  final at = item.expiresAt.toLocal();
  String pad(int v) => v.toString().padLeft(2, '0');
  return 'до ${pad(at.hour)}:${pad(at.minute)} · ${pad(at.day)}.${pad(at.month)}';
}

String _momentError(Object error) {
  if (error is MomentMediaException) return error.message;
  if (error is UnsupportedError) {
    return 'Просмотр видео на этом устройстве недоступен.';
  }
  if (error is GrchatException) {
    return switch (error.code) {
      'LIMIT_REACHED' || 'QUOTA_EXCEEDED' => 'Закончилось место для временных записей. Удалите старую запись или дождитесь окончания её срока.',
      'CONFLICT' ||
      'VERSION_CONFLICT' => 'Запись уже изменилась. Откройте её заново.',
      'TRANSFER_ACTIVE' => 'Дождитесь окончания передачи.',
      'RATE_LIMITED' ||
      'BUSY' => 'Слишком много запросов. Попробуйте чуть позже.',
      'NOT_FOUND' || 'FORBIDDEN' || 'UNSUPPORTED' => 'Запись уже недоступна.',
      'BAD_REQUEST' || 'INVALID_MEDIA' => 'Проверьте текст и формат файла.',
      _ => 'Не удалось подтвердить действие. Проверьте соединение и список записей.',
    };
  }
  return 'Не удалось подтвердить действие. Проверьте соединение и список записей.';
}
