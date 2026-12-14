import 'dart:async';

import 'package:flutter/material.dart';
import 'package:flutter/services.dart';
import 'package:flutter_riverpod/flutter_riverpod.dart';

import '../../widgets/action_hints.dart';
import '../../app/theme.dart';
import '../../widgets/esc_pop.dart';
import '../../widgets/toast.dart';
import '../community_admin.dart';
import '../home_state.dart';
import 'community_settings_components.dart';

Future<void> showCommunityInvitations(
  BuildContext context, {
  required String communityId,
  Map<String, String> memberNickById = const {},
  Map<String, String> channelNameById = const {},
}) async {
  await showEscDialog<void>(
    context: context,
    builder: (_) => _CommunityAdminDialog(
      title: 'Приглашения сообщества',
      child: CommunityInvitationsView(
        communityId: communityId,
        members: memberNickById,
        channels: channelNameById,
      ),
    ),
  );
}

Future<void> showCommunityAuditLog(
  BuildContext context, {
  required String communityId,
  Map<String, String> memberNickById = const {},
  Map<String, String> channelNameById = const {},
}) async {
  await showEscDialog<void>(
    context: context,
    builder: (_) => _CommunityAdminDialog(
      title: 'Журнал действий',
      child: CommunityAuditView(
        communityId: communityId,
        members: memberNickById,
        channels: channelNameById,
      ),
    ),
  );
}

class CommunityInvitationsView extends ConsumerWidget {
  const CommunityInvitationsView({
    super.key,
    required this.communityId,
    required this.members,
    required this.channels,
    this.onCreateInvite,
  });

  final String communityId;
  final Map<String, String> members;
  final Map<String, String> channels;
  final Future<void> Function()? onCreateInvite;

  @override
  Widget build(BuildContext context, WidgetRef ref) {
    final provider = communityInvitesProvider(communityId);
    final state = ref.watch(provider);
    final actions = ref.read(provider.notifier);
    return _CommunityAdminList<CommunityInvitation>(
      action: onCreateInvite == null
          ? null
          : FilledButton.icon(
              onPressed: () async {
                await onCreateInvite!();
                if (context.mounted) await actions.reload();
              },
              icon: const Icon(Icons.add, size: 18),
              label: const Text('Создать приглашение'),
            ),
      title: 'Список приглашений',
      icon: Icons.link,
      empty: 'Приглашений пока нет',
      state: state,
      refresh: actions.reload,
      loadOlder: actions.loadOlder,
      row: (invite) => _InvitationRow(
        invite: invite,
        creator: members[invite.creatorId],
        channel: channels[invite.channelId],
        revoking: state.revoking == invite.id,
        canRevoke: state.revoking == null && !state.loading,
        onRevoke: () => _confirmRevoke(context, actions, invite.id),
        onCopy: (code) => _copyAuthorized(context, ref, code),
      ),
    );
  }

  Future<void> _copyAuthorized(
    BuildContext context,
    WidgetRef ref,
    String code,
  ) async {
    final repo = ref.read(chatRepositoryProvider);
    try {
      final communities = await repo.myCommunities();
      if (!context.mounted) return;
      final role = communities
          .where((entry) => entry.id == communityId)
          .firstOrNull
          ?.role;
      if (!const {'owner', 'admin', 'mod'}.contains(role)) {
        unawaited(
          ref.read(homeStateProvider.notifier).refresh().catchError((_) {}),
        );
        Toast.warning(context, 'Доступ к приглашениям закрыт');
        return;
      }
      await Clipboard.setData(ClipboardData(text: code));
      if (context.mounted) Toast.success(context, 'Код приглашения скопирован');
    } catch (_) {
      if (context.mounted) Toast.error(context, 'Не удалось скопировать код');
    }
  }

  Future<void> _confirmRevoke(
    BuildContext context,
    CommunityInviteList actions,
    String inviteId,
  ) async {
    final confirmed = await showEscDialog<bool>(
      context: context,
      builder: (context) => AlertDialog(
        title: const Text('Отозвать приглашение?'),
        content: const Text(
          'По этому коду больше нельзя будет войти в сообщество.',
        ),
        actions: [
          TextButton(
            onPressed: () => Navigator.pop(context, false),
            child: const Text('Отмена'),
          ),
          FilledButton(
            onPressed: () => Navigator.pop(context, true),
            child: const Text('Отозвать'),
          ),
        ],
      ),
    );
    if (confirmed == true && context.mounted) await actions.revoke(inviteId);
  }
}

class _InvitationRow extends StatelessWidget {
  const _InvitationRow({
    required this.invite,
    required this.creator,
    required this.channel,
    required this.revoking,
    required this.canRevoke,
    required this.onRevoke,
    required this.onCopy,
  });

  final CommunityInvitation invite;
  final String? creator;
  final String? channel;
  final bool revoking;
  final bool canRevoke;
  final VoidCallback onRevoke;
  final ValueChanged<String> onCopy;

  @override
  Widget build(BuildContext context) {
    final colors = GrchatColors.of(context);
    final code = invite.isActive ? invite.code : null;
    final status = switch (invite.status) {
      'active' => 'Активно',
      'expired' => 'Истёк срок',
      'exhausted' => 'Лимит исчерпан',
      'revoked' => 'Отозвано',
      _ => 'Неактивно',
    };
    final usage =
        'Использовано ${invite.uses}'
        '${invite.maxUses == null ? '' : ' из ${invite.maxUses}'}';
    final badge = CommunityStatusBadge(
      status,
      tint: invite.isActive ? colors.success : null,
    );
    final actionStyle = IconButton.styleFrom(
      minimumSize: const Size.square(32),
      padding: EdgeInsets.zero,
      tapTargetSize: MaterialTapTargetSize.shrinkWrap,
    );
    final controls = Wrap(
      spacing: 4,
      crossAxisAlignment: WrapCrossAlignment.center,
      children: [
        badge,
        if (code != null && code.isNotEmpty)
          IconButton(
            tooltip: 'Скопировать код',
            style: actionStyle,
            onPressed: revoking ? null : () => onCopy(code),
            icon: const Icon(Icons.copy, size: 16),
          ).labelOnly,
        if (invite.isActive)
          IconButton(
            tooltip: revoking ? 'Отзывается…' : 'Отозвать приглашение',
            style: actionStyle,
            onPressed: canRevoke ? onRevoke : null,
            icon: const Icon(Icons.link_off, size: 18),
          ).labelOnly,
      ],
    );
    final textStyle = Theme.of(context).textTheme.bodySmall
        ?.copyWith(color: colors.textSecondary);
    return Padding(
      padding: const EdgeInsets.symmetric(vertical: 12),
      child: LayoutBuilder(
        builder: (context, constraints) {
          final wide = constraints.maxWidth >= 420;
          return Row(
            crossAxisAlignment: CrossAxisAlignment.start,
            children: [
              if (wide) ...[
                Container(
                  width: 36,
                  height: 36,
                  decoration: BoxDecoration(
                    color: colors.surfaceSelected,
                    borderRadius: BorderRadius.circular(GrchatRadius.control),
                  ),
                  child: Icon(Icons.link, size: 18, color: colors.textPrimary),
                ),
                const SizedBox(width: 10),
              ],
              Expanded(
                child: Column(
                  crossAxisAlignment: CrossAxisAlignment.start,
                  children: [
                    Text(
                      'Приглашение',
                      style: Theme.of(context).textTheme.titleSmall,
                    ),
                    const SizedBox(height: 4),
                    Wrap(
                      spacing: 8,
                      runSpacing: 4,
                      children: [
                        Text(usage, style: textStyle),
                        Text(_when(invite.createdAt), style: textStyle),
                        if (invite.expiresAt case final expires?)
                          Text(
                            'Действует до ${_when(expires)}',
                            style: textStyle,
                          ),
                        if (creator != null)
                          Text('Создал $creator', style: textStyle),
                        if (channel != null)
                          Text('Канал $channel', style: textStyle),
                      ],
                    ),
                    if (!wide) ...[const SizedBox(height: 6), controls],
                  ],
                ),
              ),
              if (wide) ...[const SizedBox(width: 8), controls],
            ],
          );
        },
      ),
    );
  }
}

class CommunityAuditView extends ConsumerWidget {
  const CommunityAuditView({
    super.key,
    required this.communityId,
    required this.members,
    required this.channels,
    this.categories = const {},
    this.roles = const {},
  });

  final String communityId;
  final Map<String, String> members;
  final Map<String, String> channels;
  final Map<String, String> categories;
  final Map<String, String> roles;

  @override
  Widget build(BuildContext context, WidgetRef ref) {
    final provider = communityAuditProvider(communityId);
    final state = ref.watch(provider);
    final actions = ref.read(provider.notifier);
    return _CommunityAdminList<CommunityAuditEvent>(
      title: 'Последние события',
      icon: Icons.history,
      empty: 'В журнале пока нет записей',
      state: state,
      refresh: actions.reload,
      loadOlder: actions.loadOlder,
      row: (event) {
        final actor =
            members[event.actorId] ??
            (event.actorId == null ? 'Система' : 'Участник');
        final channel = channels[event.targetId];
        final relatedChannel = channels[event.relatedId];
        final category = categories[event.targetId];
        final relatedCategory = categories[event.relatedId];
        final role = roles[event.targetId];
        final targetMember = members[event.relatedId];
        final categoryName = category == null
            ? 'категорию с недоступным названием'
            : 'категорию «$category»';
        final roleName = role == null ? 'роль' : 'роль «$role»';
        final person = targetMember == null ? 'участника' : '@$targetMember';
        final destination = event.relatedId == null
            ? 'в список без категории'
            : relatedCategory == null
            ? 'в категорию с недоступным названием'
            : 'в категорию «$relatedCategory»';
        final inviteLocation = relatedChannel == null
            ? ''
            : ' для #$relatedChannel';
        final channelName = channel == null ? 'канал' : '#$channel';
        final (title, description, icon) = switch (event.action) {
          'category_created' => (
            'Категория создана',
            '$actor создал $categoryName.',
            Icons.create_new_folder_outlined,
          ),
          'category_renamed' => (
            'Категория переименована',
            '$actor переименовал $categoryName.',
            Icons.drive_file_rename_outline,
          ),
          'category_deleted' => (
            'Категория удалена',
            '$actor удалил $categoryName.',
            Icons.folder_off_outlined,
          ),
          'category_moved' => (
            'Категория перемещена',
            '$actor переместил $categoryName.',
            Icons.folder_open_outlined,
          ),
          'channel_moved' => (
            'Канал перемещён',
            '$actor переместил $channelName $destination.',
            Icons.drive_file_move_outline,
          ),
          'invite_created' => (
            'Приглашение создано',
            '$actor создал приглашение$inviteLocation.',
            Icons.link,
          ),
          'invite_revoked' => (
            'Приглашение отозвано',
            '$actor отозвал приглашение$inviteLocation.',
            Icons.link_off,
          ),
          'invite_redeemed' => (
            'Вход по приглашению',
            '$actor вступил по приглашению$inviteLocation.',
            Icons.login,
          ),
          'custom_role_created' => (
            'Роль создана',
            '$actor создал $roleName.',
            Icons.shield_outlined,
          ),
          'custom_role_edited' => (
            'Роль изменена',
            '$actor изменил $roleName.',
            Icons.shield_outlined,
          ),
          'custom_role_deleted' => (
            'Роль удалена',
            '$actor удалил $roleName.',
            Icons.shield_outlined,
          ),
          'custom_role_assigned' => (
            'Роль назначена участнику',
            '$actor назначил $roleName для $person.',
            Icons.person_add_alt,
          ),
          'custom_role_unassigned' => (
            'Роль снята с участника',
            '$actor снял $roleName у $person.',
            Icons.person_remove_outlined,
          ),
          _ => ('Другое действие', actor, Icons.history),
        };
        return _AuditRow(
          key: ValueKey(event.id),
          event: event,
          title: title,
          description: description,
          icon: icon,
        );
      },
    );
  }
}

class _AuditRow extends StatelessWidget {
  const _AuditRow({
    super.key,
    required this.event,
    required this.title,
    required this.description,
    required this.icon,
  });

  final CommunityAuditEvent event;
  final String title;
  final String description;
  final IconData icon;

  @override
  Widget build(BuildContext context) {
    final colors = GrchatColors.of(context);
    return Padding(
      padding: const EdgeInsets.symmetric(vertical: 12),
      child: Row(
        crossAxisAlignment: CrossAxisAlignment.start,
        children: [
          Container(
            width: 36,
            height: 36,
            decoration: BoxDecoration(
              color: colors.surfaceSelected,
              borderRadius: BorderRadius.circular(GrchatRadius.control),
            ),
            child: Icon(icon, size: 18, color: colors.textPrimary),
          ),
          const SizedBox(width: 10),
          Expanded(
            child: Column(
              crossAxisAlignment: CrossAxisAlignment.stretch,
              children: [
                Text(title, style: Theme.of(context).textTheme.titleSmall),
                const SizedBox(height: 4),
                Text(
                  description,
                  style: TextStyle(color: colors.textSecondary),
                ),
                const SizedBox(height: 6),
                Text(
                  _when(event.createdAt),
                  style: Theme.of(context).textTheme.bodySmall
                      ?.copyWith(color: colors.textSecondary),
                ),
                ExpansionTile(
                  key: PageStorageKey(event.id),
                  title: Text(
                    'Технические подробности',
                    style: Theme.of(context).textTheme.bodySmall
                        ?.copyWith(color: colors.textSecondary),
                  ),
                  tilePadding: EdgeInsets.zero,
                  childrenPadding: const EdgeInsets.only(bottom: 6),
                  minTileHeight: 34,
                  dense: true,
                  shape: const Border(),
                  expandedCrossAxisAlignment: CrossAxisAlignment.stretch,
                  children: [
                    SelectionArea(
                      child: Column(
                        crossAxisAlignment: CrossAxisAlignment.stretch,
                        children: [
                          Text('Событие ${event.id}'),
                          Text('Действие ${event.action}'),
                          if (event.actorId case final id?) Text('Автор $id'),
                          if (event.targetId case final id?) Text('Объект $id'),
                          if (event.relatedId case final id?)
                            Text('Связано $id'),
                        ],
                      ),
                    ),
                  ],
                ),
              ],
            ),
          ),
        ],
      ),
    );
  }
}

class _CommunityAdminDialog extends StatelessWidget {
  const _CommunityAdminDialog({required this.title, required this.child});

  final String title;
  final Widget child;

  @override
  Widget build(BuildContext context) => Dialog(
    insetPadding: const EdgeInsets.symmetric(horizontal: 18, vertical: 20),
    child: SizedBox(
      width: 580,
      height: 560,
      child: Padding(
        padding: const EdgeInsets.all(14),
        child: Column(
          children: [
            Row(
              children: [
                Expanded(
                  child: Text(
                    title,
                    style: Theme.of(context).textTheme.titleLarge,
                  ),
                ),
                IconButton(
                  tooltip: 'Закрыть',
                  onPressed: () => Navigator.pop(context),
                  icon: const Icon(Icons.close),
                ).labelOnly,
              ],
            ),
            Expanded(child: child),
          ],
        ),
      ),
    ),
  );
}

class _CommunityAdminList<T> extends StatelessWidget {
  const _CommunityAdminList({
    required this.title,
    required this.icon,
    required this.empty,
    required this.state,
    required this.row,
    required this.refresh,
    required this.loadOlder,
    this.action,
  });

  final String title;
  final IconData icon;
  final String empty;
  final CommunityAdminState<T> state;
  final Widget Function(T) row;
  final VoidCallback refresh;
  final VoidCallback loadOlder;
  final Widget? action;

  @override
  Widget build(BuildContext context) {
    final busy = state.loading || state.revoking != null;
    final items = state.items;
    final error = state.error;
    final colors = GrchatColors.of(context);
    return Align(
      alignment: AlignmentDirectional.topStart,
      child: CommunitySettingsCard(
        child: Column(
          mainAxisSize: MainAxisSize.min,
          crossAxisAlignment: CrossAxisAlignment.stretch,
          children: [
            Row(
              children: [
                Expanded(
                  child: Text(
                    title,
                    style: Theme.of(context).textTheme.titleSmall,
                  ),
                ),
                IconButton(
                  tooltip: 'Обновить список',
                  onPressed: busy ? null : refresh,
                  icon: const Icon(Icons.refresh, size: 18),
                ).labelOnly,
              ],
            ),
            Divider(height: 1, color: colors.borderSubtle),
            if (error != null)
              Padding(
                padding: const EdgeInsets.all(8),
                child: Text(error, style: TextStyle(color: colors.danger)),
              ),
            Flexible(
              child: items.isEmpty
                  ? state.loading
                        ? const Align(
                            heightFactor: 1,
                            child: Padding(
                              padding: EdgeInsets.all(20),
                              child: CircularProgressIndicator(),
                            ),
                          )
                        : error == null
                        ? CommunitySettingsEmpty(empty, icon: icon)
                        : Align(
                            heightFactor: 1,
                            child: TextButton(
                              onPressed: refresh,
                              child: const Text('Повторить'),
                            ),
                          )
                  : ListView.separated(
                      primary: false,
                      shrinkWrap: true,
                      itemCount: items.length,
                      separatorBuilder: (_, _) =>
                          Divider(height: 1, color: colors.borderSubtle),
                      itemBuilder: (_, index) => row(items[index]),
                    ),
            ),
            if (state.hasMore)
              Align(
                alignment: AlignmentDirectional.centerStart,
                child: TextButton(
                  onPressed: busy ? null : loadOlder,
                  child: Text(
                    state.loading ? 'Загрузка…' : 'Показать более ранние',
                  ),
                ),
              ),
            if (action case final button?)
              Padding(
                padding: const EdgeInsets.only(top: 12),
                child: Align(
                  alignment: AlignmentDirectional.centerEnd,
                  child: button,
                ),
              ),
          ],
        ),
      ),
    );
  }
}

String _when(String value) {
  final date = DateTime.tryParse(value)?.toLocal();
  if (date == null) return 'Дата неизвестна';
  String pad(int part) => part.toString().padLeft(2, '0');
  return '${pad(date.day)}.${pad(date.month)}.${date.year} ${pad(date.hour)}:${pad(date.minute)}';
}
