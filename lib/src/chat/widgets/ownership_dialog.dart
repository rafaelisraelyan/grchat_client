import 'package:flutter/material.dart';
import 'package:flutter_riverpod/flutter_riverpod.dart';

import '../../app/providers.dart';
import '../../widgets/esc_pop.dart';
import '../../widgets/toast.dart';
import '../home_state.dart';

Future<void> showOwnershipDialog(
  BuildContext context,
  WidgetRef ref, {
  required String title,
  String? channelId,
  String? communityId,
}) async {
  final session = ref.read(sessionProvider);
  if (session == null) return;
  final repository = ref.read(chatRepositoryProvider);
  final channel = channelId != null;
  var nick = '';
  final input = await showEscDialog<String>(
    context: context,
    autofocus: false,
    builder: (ctx) => AlertDialog(
      scrollable: true,
      title: Text('Передать ${channel ? 'канал' : 'сервер'} «$title»'),
      content: TextField(
        autofocus: true,
        maxLength: 64,
        decoration: InputDecoration(
          labelText: channel ? 'Ник подписчика' : 'Ник участника',
        ),
        onChanged: (value) => nick = value,
        onSubmitted: (value) => Navigator.pop(ctx, value),
      ),
      actions: [
        TextButton(
          onPressed: () => Navigator.pop(ctx),
          child: const Text('Отмена'),
        ),
        FilledButton(
          onPressed: () => Navigator.pop(ctx, nick),
          child: const Text('Проверить'),
        ),
      ],
    ),
  );
  final query = input?.trim().replaceFirst(RegExp(r'^@'), '');
  bool active() =>
      context.mounted && identical(session, ref.read(sessionProvider));
  if (query == null || query.isEmpty || !active()) return;
  try {
    final target = await repository.findUser(query);
    if (!context.mounted || !active()) return;
    if (target.userId == session.userId) {
      Toast.error(context, 'Вы уже владелец');
      return;
    }
    final confirmed = await showEscDialog<bool>(
      context: context,
      autofocus: false,
      builder: (ctx) => AlertDialog(
        constraints: const BoxConstraints(maxWidth: 520),
        scrollable: true,
        title: const Text('Подтвердите передачу'),
        content: Text(
          'Новый владелец «$title» — @${target.nick}. Вы станете администратором. Вернуть владение сможет только новый владелец.',
        ),
        actions: [
          TextButton(
            autofocus: true,
            onPressed: () => Navigator.pop(ctx),
            child: const Text('Отмена'),
          ),
          FilledButton(
            onPressed: () => Navigator.pop(ctx, true),
            child: const Text('Передать владение'),
          ),
        ],
      ),
    );
    if (confirmed != true || !active()) return;
    await repository.transferOwnership(
      userId: target.userId,
      channelId: channelId,
      communityId: communityId,
    );
    if (!context.mounted || !active()) return;
    Toast.success(context, 'Владение передано @${target.nick}');
  } catch (_) {
    if (!context.mounted || !active()) return;
    Toast.error(
      context,
      'Передача не подтверждена. Проверьте права и участие получателя.',
    );
  }
  if (active()) {
    await ref
        .read(homeStateProvider.notifier)
        .refreshOwnership(channelId: channelId, communityId: communityId);
  }
}
