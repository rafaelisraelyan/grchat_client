import 'package:flutter/material.dart';
import 'package:flutter/services.dart';
import 'package:flutter_riverpod/flutter_riverpod.dart';

import '../../app/providers.dart';
import '../../app/theme.dart';
import '../../search/search_address.dart';
import '../../widgets/attachment_index_views.dart';
import '../../widgets/avatar.dart';
import '../../widgets/toast.dart';
import '../home_state.dart';
import '../models.dart';
import 'dialogs.dart';

/// Right column for a broadcast channel (§14): identity, subscription,
/// full attachments index (newest first), owner management.
/// No fake sections: notifications and link index need backend support.
class ChannelInfoPanel extends ConsumerWidget {
  const ChannelInfoPanel({super.key});

  @override
  Widget build(BuildContext context, WidgetRef ref) {
    final data = ref.watch(homeStateProvider);
    final scope = data.scope;
    if (scope is! ChannelScope || scope.community != null) {
      return const SizedBox.shrink();
    }
    final ch = scope.channel;
    return SizedBox(
      width: 230,
      child: Material(
        color: GrchatColors.of(context).bgSidebar,
        child: AttachmentIndexView(
          key: ValueKey((ref.watch(sessionProvider)?.userId, scope.key)),
          scope: scope,
          header: Column(
            mainAxisSize: MainAxisSize.min,
            children: [
              Center(child: Avatar(ch.name, radius: 30)),
              const SizedBox(height: 8),
              Center(
                child: Text(
                  ch.name,
                  textAlign: TextAlign.center,
                  style: const TextStyle(
                    fontSize: 16,
                    fontWeight: FontWeight.w700,
                  ),
                ),
              ),
              if (ch.alias.isNotEmpty)
                Center(
                  child: InkWell(
                    onTap: () {
                      Clipboard.setData(
                        ClipboardData(
                          text: addressOf(SearchTargetType.channel, ch.alias),
                        ),
                      );
                      Toast.success(context, 'Адрес скопирован');
                    },
                    child: Padding(
                      padding: const EdgeInsets.symmetric(vertical: 4),
                      child: Text(
                        addressOf(SearchTargetType.channel, ch.alias),
                        style: TextStyle(
                          fontSize: 12,
                          color: GrchatColors.of(context).accent,
                        ),
                      ),
                    ),
                  ),
                ),
              Center(
                child: Text(
                  ch.subscribersCount >= 0
                      ? '${ch.subscribersCount} подписчиков'
                      : 'Канал',
                  style: const TextStyle(fontSize: 12, color: Colors.grey),
                ),
              ),
              if (ch.description.isNotEmpty) ...[
                const SizedBox(height: 8),
                Text(ch.description, style: const TextStyle(fontSize: 13)),
              ],
              const SizedBox(height: 12),
              _subscribeButton(context, ref, ch),
              if (ch.role == 'owner') ...[
                const SizedBox(height: 8),
                OutlinedButton(
                  onPressed: () => showChannelGrantDialog(
                    context,
                    ref,
                    ch.id,
                    adminChoice: true,
                  ),
                  child: const Text('Управление каналом'),
                ),
              ],
            ],
          ),
        ),
      ),
    );
  }

  Widget _subscribeButton(BuildContext context, WidgetRef ref, Channel ch) {
    if (ch.role == 'member' || ch.role == 'admin') {
      return OutlinedButton(
        onPressed: () async {
          try {
            await ref.read(chatRepositoryProvider).unsubscribeChannel(ch.alias);
            await ref.read(homeStateProvider.notifier).refresh();
          } catch (e) {
            if (context.mounted) Toast.error(context, '$e');
          }
        },
        child: const Text('Отписаться'),
      );
    }
    if (ch.role.isEmpty && ch.alias.isNotEmpty) {
      return FilledButton(
        onPressed: () async {
          final st = ref.read(homeStateProvider.notifier);
          try {
            await ref.read(chatRepositoryProvider).subscribeChannel(ch.alias);
            await st.refresh();
            final mine = ref
                .read(homeStateProvider)
                .myChannels
                .where((c) => c.alias == ch.alias);
            if (mine.isNotEmpty && context.mounted) {
              await st.selectStandaloneChannel(mine.first);
            }
          } catch (e) {
            if (context.mounted) Toast.error(context, '$e');
          }
        },
        child: const Text('Подписаться'),
      );
    }
    return const SizedBox.shrink();
  }
}
