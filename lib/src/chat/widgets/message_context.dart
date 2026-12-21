import 'dart:async';

import 'package:flutter/material.dart';
import 'package:flutter_riverpod/flutter_riverpod.dart';

import '../../app/providers.dart';
import '../../app/theme.dart';
import '../../widgets/esc_pop.dart';
import '../../widgets/toast.dart';
import '../chat_repository.dart';
import '../forward_access.dart';
import '../home_state.dart';
import '../models.dart';
import 'message_list.dart';

Future<void> showMessageContext(
  BuildContext context,
  WidgetRef ref, {
  required String messageId,
  String? dmId,
  String? channelId,
  String? readScope,
}) async {
  final session = ref.read(sessionProvider);
  final transport = ref.read(connectionProvider);
  final generation = transport.socketGeneration;
  final access = ref.read(forwardAccessProvider);
  final anchor = GlobalKey();
  try {
    final features = await ref.read(messageFeaturesProvider.future);
    if (!context.mounted || ref.read(sessionProvider) != session) return;
    if (!features.contains('message_reply_v')) throw StateError('context');
    final initial = await ref
        .read(chatRepositoryProvider)
        .messageContext(messageId, dmId: dmId, channelId: channelId);
    if (!context.mounted ||
        ref.read(sessionProvider) != session ||
        transport.socketGeneration != generation) {
      return;
    }
    if (ref.read(forwardAccessProvider) != access) return;
    if (!initial.any((m) => m.id == messageId)) throw StateError('context');
    WidgetsBinding.instance.addPostFrameCallback((_) {
      if (anchor.currentContext case final current?) {
        Scrollable.ensureVisible(current, alignment: .35);
      }
    });
    final snapshot = ValueNotifier<List<Message>?>(initial);
    var latest = initial;
    var ticket = 0;
    final repo = ref.read(chatRepositoryProvider);
    Future<void> check(Map<String, dynamic> event) async {
      final type = event['type'];
      if (type == 'message_edited' || type == 'message_deleted') {
        if (!latest.any(
          (m) =>
              m.id == event['message_id'] ||
              m.action.replyTo == event['message_id'],
        )) {
          return;
        }
      } else if (!const {
        'community_channel_acl_changed',
        'member_removed',
        'member_banned',
        'role_changed',
        'account_changed',
        'forward_privacy_changed',
        'social_changed',
        'channel_role_changed',
        'subscription_removed',
        'recheck',
      }.contains(type)) {
        return;
      }
      if (!context.mounted) return;
      final revision = ref.read(forwardAccessProvider);
      final current = ++ticket;
      if (type != 'recheck') snapshot.value = null;
      try {
        final page = await repo.messageContext(
          messageId,
          dmId: dmId,
          channelId: channelId,
        );
        if (current == ticket &&
            transport.socketGeneration == generation &&
            context.mounted &&
            ref.read(sessionProvider) == session &&
            ref.read(forwardAccessProvider) == revision) {
          latest = page;
          snapshot.value = page;
        }
      } catch (_) {
        if (current == ticket) snapshot.value = const [];
      }
    }

    final sub = transport.pushes.listen(check);
    final timer = features.contains('snapshot_sync_v')
        ? Timer.periodic(
            const Duration(seconds: 41),
            (_) => check({'type': 'recheck'}),
          )
        : null;
    try {
      await showEscDialog<void>(
        context: context,
        builder: (ctx) => ValueListenableBuilder<List<Message>?>(
          valueListenable: snapshot,
          builder: (context, messages, _) => Consumer(
            builder: (context, ref, _) {
              final colors = GrchatColors.of(context);
              ref.watch(connStatusProvider);
              if (ref.watch(sessionProvider) != session ||
                  transport.socketGeneration != generation) {
                WidgetsBinding.instance.addPostFrameCallback((_) {
                  if (ctx.mounted && ModalRoute.of(ctx)?.isCurrent == true) {
                    Navigator.pop(ctx);
                  }
                });
                return const SizedBox.shrink();
              }
              return Dialog(
                backgroundColor: colors.surfaceElevated,
                insetPadding: const EdgeInsets.symmetric(
                  horizontal: 16,
                  vertical: 24,
                ),
                shape: RoundedRectangleBorder(
                  borderRadius: BorderRadius.circular(22),
                ),
                child: ConstrainedBox(
                  constraints: const BoxConstraints(
                    maxWidth: 560,
                    maxHeight: 580,
                  ),
                  child: Column(
                    mainAxisSize: MainAxisSize.min,
                    children: [
                      Padding(
                        padding: const EdgeInsets.fromLTRB(20, 10, 8, 6),
                        child: Row(
                          children: [
                            Expanded(
                              child: Text(
                                'Сообщение в переписке',
                                style: Theme.of(context).textTheme.titleMedium,
                              ),
                            ),
                            IconButton(
                              tooltip: 'Вернуться',
                              onPressed: () => Navigator.pop(ctx),
                              icon: const Icon(Icons.close),
                            ),
                          ],
                        ),
                      ),
                      if (messages == null)
                        const LinearProgressIndicator()
                      else if (messages.isEmpty)
                        const Padding(
                          padding: EdgeInsets.all(24),
                          child: Text('Сообщение недоступно'),
                        )
                      else
                        Flexible(
                          child: SingleChildScrollView(
                            padding: const EdgeInsets.fromLTRB(12, 0, 12, 16),
                            child: Column(
                              crossAxisAlignment: CrossAxisAlignment.stretch,
                              children: [
                                for (final m in messages)
                                  Container(
                                    key: m.id == messageId ? anchor : null,
                                    padding: const EdgeInsets.symmetric(
                                      horizontal: 12,
                                      vertical: 10,
                                    ),
                                    decoration: BoxDecoration(
                                      color: m.id == messageId
                                          ? colors.surfaceSelected
                                          : null,
                                      borderRadius: BorderRadius.circular(12),
                                    ),
                                    child: Column(
                                      crossAxisAlignment:
                                          CrossAxisAlignment.start,
                                      children: [
                                        Text(
                                          m.authorNick,
                                          style: TextStyle(
                                            color: colors.accent,
                                            fontWeight: FontWeight.w600,
                                          ),
                                        ),
                                        if (m.text.isNotEmpty)
                                          SelectableText(m.text),
                                        for (final a in m.attachments)
                                          AttachmentView(
                                            attachment: a,
                                            message: m,
                                          ),
                                      ],
                                    ),
                                  ),
                              ],
                            ),
                          ),
                        ),
                      if (readScope != null &&
                          messages != null &&
                          messages.isNotEmpty)
                        TextButton(
                          onPressed: () async {
                            try {
                              await repo.readCounts([
                                readScope,
                              ], mark: messageId);
                              if (ctx.mounted) Navigator.pop(ctx);
                            } catch (_) {
                              if (ctx.mounted) {
                                Toast.error(
                                  ctx,
                                  'Не удалось отметить прочитанным',
                                );
                              }
                            }
                          },
                          child: const Text('Прочитать до этого сообщения'),
                        ),
                    ],
                  ),
                ),
              );
            },
          ),
        ),
      );
    } finally {
      timer?.cancel();
      ticket++;
      await sub.cancel();
      snapshot.dispose();
    }
  } catch (_) {
    if (context.mounted && ref.read(sessionProvider) == session) {
      Toast.warning(context, 'Сообщение удалено или недоступно.');
    }
  }
}

class ReplyPreview extends ConsumerWidget {
  const ReplyPreview(this.message, {super.key, this.onOpenOriginal});
  final ValueChanged<String>? onOpenOriginal;
  final Message message;

  @override
  Widget build(BuildContext context, WidgetRef ref) {
    final colors = GrchatColors.of(context);
    final id = message.action.replyTo;
    final target = ref.watch(homeStateProvider.select((s) => s.scope));
    final author = message.action.quoteAuthor ?? '';
    final text = message.action.quoteText;
    return Padding(
      padding: const EdgeInsets.only(top: 4, bottom: 3),
      child: Material(
        color: colors.surfaceSelected,
        borderRadius: BorderRadius.circular(10),
        clipBehavior: Clip.antiAlias,
        child: InkWell(
          onTap: id == null || target == null
              ? null
              : onOpenOriginal != null
              ? () => onOpenOriginal!(id)
              : () => showMessageContext(
                  context,
                  ref,
                  messageId: id,
                  channelId: target is ChannelScope ? target.channel.id : null,
                  dmId: target is DmScope ? target.thread.id : null,
                ),
          child: Padding(
            padding: const EdgeInsets.symmetric(vertical: 6, horizontal: 10),
            child: Row(
              children: [
                Icon(
                  message.action.selectedQuote
                      ? Icons.format_quote_rounded
                      : Icons.reply_rounded,
                  size: 17,
                  color: colors.accent,
                ),
                const SizedBox(width: 8),
                Flexible(
                  child: Text.rich(
                    TextSpan(
                      children: [
                        if (id != null)
                          TextSpan(
                            text: '$author  ',
                            style: TextStyle(
                              fontWeight: FontWeight.w600,
                              color: colors.accent,
                            ),
                          ),
                        TextSpan(
                          text: id == null
                              ? 'Сообщение недоступно'
                              : text?.isNotEmpty == true
                              ? text
                              : 'Вложение',
                        ),
                      ],
                    ),
                    style: TextStyle(fontSize: 13, color: colors.textSecondary),
                    maxLines: 2,
                    overflow: TextOverflow.ellipsis,
                  ),
                ),
              ],
            ),
          ),
        ),
      ),
    );
  }
}
