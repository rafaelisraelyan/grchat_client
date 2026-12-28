import 'dart:async';

import 'package:flutter/material.dart';
import 'package:flutter_riverpod/flutter_riverpod.dart';

import '../../app/providers.dart';
import '../../app/theme.dart';
import '../../auth/auth_repository.dart';
import '../../widgets/action_hints.dart';
import '../../widgets/esc_pop.dart';
import '../../widgets/toast.dart';
import '../chat_repository.dart';
import '../home_state.dart';
import '../models.dart';
import 'message_context.dart';

typedef OrdinaryPins = ({bool canPin, List<Message> items});
const _empty = (canPin: false, items: <Message>[]);

final ordinaryPinsProvider = FutureProvider.autoDispose
    .family<OrdinaryPins, String>((ref, key) async {
      final session = ref.watch(sessionProvider);
      final connection = ref.watch(connectionProvider);
      final features = ref.watch(messageFeaturesProvider);
      if (session == null ||
          features.isLoading ||
          features.value?.contains('message_pins_v') != true) {
        return _empty;
      }
      final generation = connection.socketGeneration;
      Set<String>? pinned;
      final events = connection.pushes.listen((event) {
        if (!ref.mounted) return;
        final target = event['dm_id'] != null
            ? 'd:${event['dm_id']}'
            : 'c:${event['channel_id']}';
        switch (event['type']) {
          case 'message_pins_changed':
            if (target == key) ref.invalidateSelf();
          case 'message_edited':
          case 'message_deleted':
            if (target == key &&
                (pinned?.contains(event['message_id']) ?? true)) {
              ref.invalidateSelf();
            }
          case 'community_channel_acl_changed':
          case 'role_changed':
          case 'member_banned':
          case 'member_removed':
          case 'member_muted':
          case 'member_unmuted':
          case 'forward_privacy_changed':
          case 'social_changed':
            ref.invalidateSelf();
        }
      });
      ref.onDispose(events.cancel);
      if (features.value?.contains('snapshot_sync_v') == true) {
        final recheck = Timer(const Duration(seconds: 52), () {
          if (ref.mounted) ref.invalidateSelf();
        });
        ref.onDispose(recheck.cancel);
      }
      try {
        final result = await ref
            .watch(chatRepositoryProvider)
            .ordinaryPins(key: key);
        if (!ref.mounted ||
            connection.socketGeneration != generation ||
            result[key.startsWith('d:') ? 'dm_id' : 'channel_id'] !=
                key.substring(2)) {
          return _empty;
        }
        final items = [
          for (final item in (result['pins'] as List).take(20))
            Message.fromJson(item as Map<String, dynamic>),
        ];
        pinned = items.map((item) => item.id).toSet();
        return (canPin: result['can_pin'] == true, items: items);
      } on GrchatException catch (error) {
        if (const {
          'NOT_MEMBER',
          'NOT_FOUND',
          'NO_PERMISSION',
        }.contains(error.code)) {
          return _empty;
        }
        rethrow;
      }
    });

Future<void> changeOrdinaryPin(
  BuildContext context,
  WidgetRef ref,
  String key,
  String messageId,
  bool pinned,
) async {
  final session = ref.read(sessionProvider);
  final connection = ref.read(connectionProvider);
  final generation = connection.socketGeneration;
  if (session == null || ref.read(homeStateProvider).scope?.key != key) return;
  bool current() =>
      context.mounted &&
      ref.read(sessionProvider) == session &&
      connection.socketGeneration == generation &&
      ref.read(homeStateProvider).scope?.key == key;
  try {
    await ref
        .read(chatRepositoryProvider)
        .ordinaryPins(key: key, messageId: messageId, pinned: pinned);
    if (current()) ref.invalidate(ordinaryPinsProvider(key));
  } catch (error) {
    if (!context.mounted || !current()) return;
    ref.invalidate(ordinaryPinsProvider(key));
    Toast.error(context, switch (error) {
      GrchatException(code: 'PIN_LIMIT') =>
        'Уже закреплено 20 сообщений. Снимите одно закрепление.',
      GrchatException(code: 'NOT_FOUND') => 'Сообщение удалено или недоступно.',
      GrchatException(code: 'NOT_MEMBER' || 'NO_PERMISSION') =>
        'Недостаточно прав для закрепления.',
      _ => 'Не удалось сохранить закрепление.',
    });
  }
}

final _cover = FutureProvider.autoDispose.family<void, String>((ref, id) async {
  await ref.read(fileCacheProvider.notifier).fetch(id);
});

class _PinPreview extends ConsumerWidget {
  const _PinPreview(this.message, this.onOpen, {this.count});
  final Message message;
  final VoidCallback onOpen;
  final int? count;

  @override
  Widget build(BuildContext context, WidgetRef ref) {
    final colors = GrchatColors.of(context);
    final attachment = message.attachments.firstOrNull;
    final cover = message.attachments
        .where((a) => a.mime.startsWith('image/'))
        .firstOrNull;
    final thumbnail =
        message.media?.thumbnail?.jpeg ??
        (cover == null
            ? null
            : ref.watch(
                fileCacheProvider.select((cache) => cache[cover.fileId]),
              ));
    if (thumbnail == null &&
        cover != null &&
        cover.sizeBytes <= 5 * 1024 * 1024) {
      ref.watch(_cover(cover.fileId));
    }
    final preview = switch (message.kind) {
      'voice_message' => 'Голосовое сообщение',
      'video_note' => 'Видеосообщение',
      _ => attachment?.filename ?? 'Открыть сообщение',
    };
    final icon = Icon(
      switch (message.kind) {
        'voice_message' => Icons.mic_none_rounded,
        'video_note' => Icons.videocam_outlined,
        _ =>
          attachment == null
              ? Icons.push_pin_outlined
              : Icons.attach_file_rounded,
      },
      size: 20,
      color: colors.accent,
    );
    return InkWell(
      key: ValueKey('pin.row.${message.id}'),
      onTap: onOpen,
      borderRadius: BorderRadius.circular(10),
      child: ConstrainedBox(
        constraints: const BoxConstraints(minHeight: 48),
        child: Padding(
          padding: const EdgeInsets.symmetric(horizontal: 12, vertical: 7),
          child: Row(
            children: [
              if (thumbnail == null)
                icon
              else
                ClipRRect(
                  borderRadius: BorderRadius.circular(6),
                  child: Image.memory(
                    thumbnail,
                    width: 36,
                    height: 36,
                    cacheWidth: 90,
                    fit: BoxFit.cover,
                    errorBuilder: (_, _, _) => icon,
                  ),
                ),
              const SizedBox(width: 10),
              Expanded(
                child: Column(
                  mainAxisSize: MainAxisSize.min,
                  crossAxisAlignment: CrossAxisAlignment.start,
                  children: [
                    Text(
                      count == null
                          ? message.authorNick
                          : 'Закреплено · $count  ${message.authorNick}',
                      maxLines: 1,
                      overflow: TextOverflow.ellipsis,
                      style: TextStyle(
                        color: colors.accent,
                        fontSize: 13,
                        fontWeight: FontWeight.w600,
                      ),
                    ),
                    Text(
                      message.text.trim().isEmpty
                          ? preview
                          : message.text.trim(),
                      maxLines: count == null ? 2 : 1,
                      overflow: TextOverflow.ellipsis,
                      style: TextStyle(color: colors.textPrimary, fontSize: 13),
                    ),
                  ],
                ),
              ),
              if (count == null)
                Icon(
                  Icons.chevron_right_rounded,
                  color: colors.accent,
                  size: 22,
                ),
            ],
          ),
        ),
      ),
    );
  }
}

class OrdinaryPinBar extends ConsumerWidget {
  const OrdinaryPinBar({super.key, required this.scope});
  final Scope scope;

  @override
  Widget build(BuildContext context, WidgetRef ref) {
    final features = ref.watch(messageFeaturesProvider);
    if (features.isLoading ||
        features.value?.contains('message_pins_v') != true) {
      return const SizedBox.shrink();
    }
    final key = scope.key;
    final state = ref.watch(ordinaryPinsProvider(key));
    if (state.hasError) {
      return TextButton.icon(
        onPressed: () => ref.invalidate(ordinaryPinsProvider(key)),
        icon: const Icon(Icons.refresh_rounded, size: 18),
        label: const Text('Повторить загрузку закреплений'),
      );
    }
    final pins = state.asData?.value.items;
    if (pins == null || pins.isEmpty) return const SizedBox.shrink();
    final session = ref.watch(sessionProvider);
    final connection = ref.watch(connectionProvider);
    final generation = connection.socketGeneration;
    void open(String id) {
      if (!context.mounted ||
          ref.read(sessionProvider) != session ||
          ref.read(homeStateProvider).scope?.key != key ||
          connection.socketGeneration != generation) {
        return;
      }
      showMessageContext(
        context,
        ref,
        messageId: id,
        dmId: key.startsWith('d:') ? key.substring(2) : null,
        channelId: key.startsWith('c:') ? key.substring(2) : null,
      );
    }

    Future<void> list() async {
      final chosen = await showEscDialog<String>(
        context: context,
        builder: (ctx) => Consumer(
          builder: (context, ref, _) {
            final current = ref.watch(
              homeStateProvider.select((s) => s.scope?.key),
            );
            ref.watch(connStatusProvider);
            if (ref.watch(sessionProvider) != session ||
                connection.socketGeneration != generation ||
                current != key) {
              WidgetsBinding.instance.addPostFrameCallback((_) {
                if (ctx.mounted && ModalRoute.of(ctx)?.isCurrent == true) {
                  Navigator.pop(ctx);
                }
              });
              return const SizedBox.shrink();
            }
            return _PinList(scopeKey: key);
          },
        ),
      );
      if (chosen != null) open(chosen);
    }

    return Padding(
      padding: const EdgeInsets.fromLTRB(
        GrchatSpace.x5,
        GrchatSpace.x3,
        GrchatSpace.x5,
        0,
      ),
      child: Material(
        color: GrchatColors.of(context).surfaceSelected,
        borderRadius: BorderRadius.circular(10),
        clipBehavior: Clip.antiAlias,
        child: Row(
          children: [
            Expanded(
              child: _PinPreview(
                pins.first,
                () => open(pins.first.id),
                count: pins.length,
              ),
            ),
            IconButton(
              key: const ValueKey('ordinaryPins.list'),
              tooltip: 'Список закреплений',
              onPressed: list,
              icon: Icon(
                Icons.format_list_bulleted_rounded,
                color: GrchatColors.of(context).accent,
                size: 22,
              ),
            ).labelOnly,
          ],
        ),
      ),
    );
  }
}

class _PinList extends ConsumerWidget {
  const _PinList({required this.scopeKey});
  final String scopeKey;
  @override
  Widget build(BuildContext context, WidgetRef ref) {
    final colors = GrchatColors.of(context);
    final state = ref.watch(ordinaryPinsProvider(scopeKey));
    final pins = state.asData?.value.items ?? const <Message>[];
    return Dialog(
      backgroundColor: colors.surfaceElevated,
      insetPadding: const EdgeInsets.symmetric(horizontal: 16, vertical: 24),
      shape: RoundedRectangleBorder(borderRadius: BorderRadius.circular(20)),
      child: ConstrainedBox(
        constraints: const BoxConstraints(maxWidth: 480, maxHeight: 500),
        child: Padding(
          padding: const EdgeInsets.all(12),
          child: Column(
            mainAxisSize: MainAxisSize.min,
            children: [
              Row(
                children: [
                  const SizedBox(width: 12),
                  Expanded(
                    child: Text(
                      'Закрепления · ${pins.length}',
                      style: Theme.of(context).textTheme.titleMedium,
                    ),
                  ),
                  IconButton(
                    tooltip: 'Закрыть',
                    onPressed: () => Navigator.pop(context),
                    icon: const Icon(Icons.close_rounded),
                  ).labelOnly,
                ],
              ),
              if (state.hasError)
                TextButton(
                  onPressed: () =>
                      ref.invalidate(ordinaryPinsProvider(scopeKey)),
                  child: const Text('Повторить загрузку'),
                )
              else if (state.isLoading)
                const LinearProgressIndicator()
              else if (pins.isEmpty)
                const Padding(
                  padding: EdgeInsets.all(20),
                  child: Text('Закреплений больше нет'),
                ),
              Flexible(
                child: ListView.builder(
                  shrinkWrap: true,
                  itemCount: pins.length,
                  itemBuilder: (context, index) {
                    final message = pins[index];
                    return Row(
                      children: [
                        Expanded(
                          child: _PinPreview(
                            message,
                            () => Navigator.pop(context, message.id),
                          ),
                        ),
                        if (state.asData?.value.canPin == true)
                          IconButton(
                            key: ValueKey('ordinaryPins.remove.${message.id}'),
                            tooltip: 'Открепить',
                            onPressed: () => changeOrdinaryPin(
                              context,
                              ref,
                              scopeKey,
                              message.id,
                              false,
                            ),
                            icon: Icon(
                              Icons.remove_circle_outline_rounded,
                              color: colors.textMuted,
                              size: 16,
                            ),
                          ).labelOnly,
                      ],
                    );
                  },
                ),
              ),
            ],
          ),
        ),
      ),
    );
  }
}
