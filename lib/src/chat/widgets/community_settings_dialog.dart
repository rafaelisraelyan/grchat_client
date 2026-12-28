import 'dart:async';

import 'package:flutter/material.dart';
import 'package:flutter/services.dart';
import 'package:flutter_riverpod/flutter_riverpod.dart';

import '../../widgets/action_hints.dart';
import '../../app/providers.dart';
import '../../app/theme.dart';
import '../../search/search_address.dart';
import '../../widgets/avatar.dart';
import '../../widgets/esc_pop.dart';
import '../../widgets/toast.dart';
import '../community_admin.dart';
import '../community_channel_access.dart';
import '../community_layout.dart';
import '../community_roles.dart';
import '../community_roster.dart';
import '../home_state.dart';
import '../models.dart';
import 'community_admin_dialogs.dart';
import 'community_avatar.dart';
import 'ownership_dialog.dart';
import 'community_channel_access_dialog.dart';
import 'community_channel_layout.dart';
import 'community_role_dialog.dart';
import 'community_roster_view.dart';
import 'community_settings_components.dart';

Future<void> showCommunitySettings(
  BuildContext context, {
  required Community community,
  Map<String, String> memberNickById = const {},
  WidgetBuilder? membersBuilder,
  FutureOr<void> Function(BuildContext)? onCreateInvite,
  FutureOr<void> Function(BuildContext, Channel)? onEditVoiceAccess,
}) async {
  await Navigator.of(context, rootNavigator: true).push<void>(
    MaterialPageRoute(
      fullscreenDialog: true,
      builder: (_) => EscPop(
        child: _CommunitySettingsPage(
          community: community,
          memberNickById: memberNickById,
          membersBuilder: membersBuilder,
          onCreateInvite: onCreateInvite,
          onEditVoiceAccess: onEditVoiceAccess,
        ),
      ),
    ),
  );
}

enum _SettingsSection {
  general(
    'Сведения',
    Icons.info_outline,
    'Профиль сообщества и его доступность.',
  ),
  members(
    'Участники',
    Icons.people_outline,
    'Поиск по нику и управление составом сообщества.',
  ),
  roles(
    'Роли',
    Icons.shield_outlined,
    'Пользовательские роли для настройки доступа к каналам.',
  ),
  channels(
    'Каналы',
    Icons.tag,
    'Категории, порядок каналов и правила доступа.',
  ),
  invites(
    'Приглашения',
    Icons.link,
    'Коды для вступления и сроки их действия.',
  ),
  audit('Журнал действий', Icons.history, 'История изменений в сообществе.');

  const _SettingsSection(this.label, this.icon, this.description);

  final String label;
  final IconData icon;
  final String description;
}

class _CommunitySettingsPage extends ConsumerStatefulWidget {
  const _CommunitySettingsPage({
    required this.community,
    required this.memberNickById,
    this.membersBuilder,
    this.onCreateInvite,
    this.onEditVoiceAccess,
  });

  final Community community;
  final Map<String, String> memberNickById;
  final WidgetBuilder? membersBuilder;
  final FutureOr<void> Function(BuildContext)? onCreateInvite;
  final FutureOr<void> Function(BuildContext, Channel)? onEditVoiceAccess;

  @override
  ConsumerState<_CommunitySettingsPage> createState() =>
      _CommunitySettingsPageState();
}

class _CommunitySettingsPageState
    extends ConsumerState<_CommunitySettingsPage> {
  var _selected = _SettingsSection.general;
  bool _creatingInvite = false;
  final _storage = PageStorageBucket();

  @override
  Widget build(BuildContext context) {
    final current = ref.watch(
      homeStateProvider.select(
        (data) => data.communities
            .where((community) => community.id == widget.community.id)
            .firstOrNull,
      ),
    );
    if (current == null) {
      return Scaffold(
        body: Center(
          child: Column(
            mainAxisSize: MainAxisSize.min,
            children: [
              const Text('Сообщество больше недоступно'),
              TextButton(
                onPressed: () => Navigator.pop(context),
                child: const Text('Закрыть'),
              ),
            ],
          ),
        ),
      );
    }
    final manager = current.canManage;
    final moderator = current.canModerate;
    final adminSupported =
        moderator && ref.watch(communityAdminSupportedProvider).value == true;
    final rolesSupported =
        manager && ref.watch(communityRolesSupportedProvider).value == true;
    final inviteCallback = widget.onCreateInvite;
    final canCreateInvite =
        moderator &&
        inviteCallback != null &&
        _watchActiveCommunityId(ref) == current.id;
    final sections = [
      _SettingsSection.general,
      if (moderator) _SettingsSection.members,
      if (rolesSupported) _SettingsSection.roles,
      if (manager) _SettingsSection.channels,
      if (adminSupported) _SettingsSection.invites,
      if (adminSupported && manager) _SettingsSection.audit,
    ];
    final selected = sections.contains(_selected) ? _selected : sections.first;
    final colors = GrchatColors.of(context);
    final members = ref.watch(
      homeStateProvider.select(
        (data) => _activeCommunityId(data) == current.id
            ? data.members
            : const <Member>[],
      ),
    );
    final session = ref.watch(sessionProvider);
    final memberNames = {
      ...widget.memberNickById,
      for (final member in members) member.userId: member.nick,
      if (session != null) session.userId: session.nick,
    };
    final channelNames = {
      for (final channel in current.channels) channel.id: channel.name,
    };
    Future<void> createInvite() async {
      if (_creatingInvite || inviteCallback == null) return;
      _creatingInvite = true;
      try {
        await inviteCallback(context);
      } finally {
        _creatingInvite = false;
      }
    }

    final content = switch (selected) {
      _SettingsSection.general => _CommunityGeneralView(
        community: current,
        onCreateInvite: canCreateInvite && !adminSupported
            ? createInvite
            : null,
      ),
      _SettingsSection.members => _CommunityMembersPage(
        communityId: current.id,
        membersBuilder: widget.membersBuilder,
      ),
      _SettingsSection.roles => CommunityRolesView(
        communityId: current.id,
        onOpenChannels:
            ref.watch(communityChannelAclSupportedProvider).value == true
            ? () => setState(() => _selected = _SettingsSection.channels)
            : null,
      ),
      _SettingsSection.channels => _CommunityChannelsPage(
        community: current,
        onEditVoiceAccess: widget.onEditVoiceAccess,
      ),
      _SettingsSection.invites => CommunityInvitationsView(
        communityId: current.id,
        members: memberNames,
        channels: channelNames,
        onCreateInvite: canCreateInvite ? createInvite : null,
      ),
      _SettingsSection.audit => _ResolvedCommunityAudit(
        communityId: current.id,
        members: memberNames,
        channels: channelNames,
        rolesSupported: rolesSupported,
      ),
    };

    return Scaffold(
      backgroundColor: colors.bgChat,
      body: SafeArea(
        child: LayoutBuilder(
          builder: (context, constraints) {
            final wide = constraints.maxWidth >= 680;
            final inset = wide ? GrchatSpace.x6 : GrchatSpace.x3;
            final nav = _SettingsNavigation(
              community: current,
              sections: sections,
              selected: selected,
              wide: wide,
              onSelected: (section) => setState(() => _selected = section),
            );
            final page = Column(
              crossAxisAlignment: CrossAxisAlignment.stretch,
              children: [
                SizedBox(
                  height: 64,
                  child: Padding(
                    padding: EdgeInsetsDirectional.fromSTEB(inset, 0, inset, 0),
                    child: Row(
                      children: [
                        IconButton(
                          tooltip: 'Назад к сообществу',
                          icon: const Icon(Icons.arrow_back, size: 20),
                          onPressed: () => Navigator.pop(context),
                        ).labelOnly,
                        Expanded(
                          child: Text(
                            moderator ? 'Настройки сообщества' : 'О сообществе',
                            maxLines: 1,
                            overflow: TextOverflow.ellipsis,
                            style: Theme.of(context).textTheme.titleMedium
                                ?.copyWith(fontWeight: FontWeight.w700),
                          ),
                        ),
                      ],
                    ),
                  ),
                ),
                const SizedBox(height: 4),
                if (!wide && sections.length > 1) ...[
                  SizedBox(height: 48, child: nav),
                  const SizedBox(height: 4),
                ],
                Expanded(
                  child: Padding(
                    key: const ValueKey('community-settings-content'),
                    padding: EdgeInsets.fromLTRB(inset, inset, inset, 12),
                    child: Align(
                      alignment: AlignmentDirectional.topStart,
                      child: ConstrainedBox(
                        constraints: const BoxConstraints(maxWidth: 900),
                        child: Column(
                          crossAxisAlignment: CrossAxisAlignment.stretch,
                          children: [
                            Semantics(
                              header: true,
                              child: Text(
                                selected.label,
                                style: Theme.of(context).textTheme.headlineSmall
                                    ?.copyWith(fontWeight: FontWeight.w700),
                              ),
                            ),
                            const SizedBox(height: 4),
                            Text(
                              selected.description,
                              style: TextStyle(color: colors.textSecondary),
                            ),
                            SizedBox(height: inset),
                            Expanded(
                              child: PageStorage(
                                bucket: _storage,
                                child: KeyedSubtree(
                                  key: ValueKey(selected),
                                  child: content,
                                ),
                              ),
                            ),
                          ],
                        ),
                      ),
                    ),
                  ),
                ),
              ],
            );
            return wide && sections.length > 1
                ? Row(
                    crossAxisAlignment: CrossAxisAlignment.stretch,
                    children: [
                      ColoredBox(
                        color: colors.bgSidebar,
                        child: Padding(
                          padding: const EdgeInsetsDirectional.only(end: 1),
                          child: SizedBox(width: 224, child: nav),
                        ),
                      ),
                      Expanded(child: page),
                    ],
                  )
                : page;
          },
        ),
      ),
    );
  }
}

class _SettingsNavigation extends StatelessWidget {
  const _SettingsNavigation({
    required this.community,
    required this.sections,
    required this.selected,
    required this.wide,
    required this.onSelected,
  });

  final Community community;
  final List<_SettingsSection> sections;
  final _SettingsSection selected;
  final bool wide;
  final ValueChanged<_SettingsSection> onSelected;

  @override
  Widget build(BuildContext context) {
    final colors = GrchatColors.of(context);
    const key = PageStorageKey('community-settings-navigation');
    return Material(
      color: colors.bgSidebar,
      child: wide
          ? ListView(
              key: key,
              primary: false,
              padding: const EdgeInsets.all(12),
              children: [
                Padding(
                  padding: const EdgeInsets.fromLTRB(8, 12, 8, 8),
                  child: Row(
                    children: [
                      Avatar(community.name, radius: 18),
                      const SizedBox(width: 10),
                      Expanded(
                        child: Text(
                          community.name,
                          overflow: TextOverflow.ellipsis,
                          style: Theme.of(context).textTheme.titleSmall,
                        ),
                      ),
                    ],
                  ),
                ),
                Divider(height: 22, color: colors.borderSubtle),
                for (final section in sections)
                  _SettingsNavigationTile(
                    section: section,
                    selected: selected == section,
                    onTap: () => onSelected(section),
                  ),
              ],
            )
          : SingleChildScrollView(
              key: key,
              scrollDirection: Axis.horizontal,
              padding: const EdgeInsets.symmetric(horizontal: 8),
              child: Row(
                children: [
                  for (final section in sections)
                    Padding(
                      padding: const EdgeInsets.only(right: 4),
                      child: Semantics(
                        selected: selected == section,
                        child: TextButton(
                          style: TextButton.styleFrom(
                            foregroundColor: colors.textPrimary,
                            backgroundColor: selected == section
                                ? colors.surfaceSelected
                                : null,
                          ),
                          onPressed: () => onSelected(section),
                          child: Text(section.label),
                        ),
                      ),
                    ),
                ],
              ),
            ),
    );
  }
}

class _SettingsNavigationTile extends StatelessWidget {
  const _SettingsNavigationTile({
    required this.section,
    required this.selected,
    required this.onTap,
  });

  final _SettingsSection section;
  final bool selected;
  final VoidCallback onTap;

  @override
  Widget build(BuildContext context) {
    final colors = GrchatColors.of(context);
    return ListTile(
      dense: true,
      minTileHeight: 40,
      leading: Icon(section.icon, size: 18),
      title: Text(section.label),
      selected: selected,
      selectedTileColor: colors.surfaceSelected,
      selectedColor: colors.textPrimary,
      iconColor: colors.textSecondary,
      textColor: colors.textSecondary,
      shape: RoundedRectangleBorder(borderRadius: BorderRadius.circular(8)),
      contentPadding: const EdgeInsets.symmetric(horizontal: 10),
      horizontalTitleGap: 8,
      minLeadingWidth: 18,
      onTap: onTap,
    );
  }
}

class _CommunityGeneralView extends ConsumerWidget {
  const _CommunityGeneralView({required this.community, this.onCreateInvite});

  final Community community;
  final VoidCallback? onCreateInvite;

  @override
  Widget build(BuildContext context, WidgetRef ref) {
    final address = community.alias.isEmpty
        ? null
        : addressOf(SearchTargetType.server, community.alias);
    final colors = GrchatColors.of(context);
    final access = community.isPrivate
        ? 'Приватное сообщество'
        : 'Открытое сообщество';
    return ListView(
      key: const PageStorageKey('community-overview'),
      children: [
        CommunitySettingsCard(
          title: 'Профиль сообщества',
          child: Column(
            crossAxisAlignment: CrossAxisAlignment.stretch,
            children: [
              Row(
                children: [
                  CommunityAvatar(community, radius: 28),
                  const SizedBox(width: 12),
                  Expanded(
                    child: Text(
                      community.name,
                      style: Theme.of(context).textTheme.titleLarge,
                    ),
                  ),
                ],
              ),
              if (community.description.isNotEmpty)
                Padding(
                  padding: const EdgeInsets.only(top: 12),
                  child: Text(community.description),
                ),
              Divider(height: 28, color: colors.borderSubtle),
              Text('Адрес', style: TextStyle(color: colors.textSecondary)),
              const SizedBox(height: 6),
              DecoratedBox(
                decoration: BoxDecoration(
                  color: colors.bgSidebar,
                  borderRadius: BorderRadius.circular(GrchatRadius.control),
                  border: Border.all(color: colors.borderSubtle),
                ),
                child: Padding(
                  padding: const EdgeInsetsDirectional.only(start: 12, end: 4),
                  child: Row(
                    children: [
                      Expanded(
                        child: Padding(
                          padding: const EdgeInsets.symmetric(vertical: 12),
                          child: SelectableText(address ?? 'Адрес не задан'),
                        ),
                      ),
                      if (address != null)
                        IconButton(
                          tooltip: 'Копировать адрес',
                          onPressed: () => _copyAddress(context, address),
                          icon: const Icon(Icons.copy, size: 17),
                        ).labelOnly,
                    ],
                  ),
                ),
              ),
            ],
          ),
        ),
        const SizedBox(height: 16),
        CommunitySettingsCard(
          title: 'Доступ',
          child: Row(
            crossAxisAlignment: CrossAxisAlignment.start,
            children: [
              Icon(
                community.isPrivate ? Icons.lock_outline : Icons.public,
                size: 20,
                color: colors.textSecondary,
              ),
              const SizedBox(width: 10),
              Expanded(
                child: Column(
                  crossAxisAlignment: CrossAxisAlignment.start,
                  children: [
                    Text(access, style: Theme.of(context).textTheme.titleSmall),
                    const SizedBox(height: 4),
                    Text(
                      community.isPrivate
                          ? 'Для вступления нужно приглашение.'
                          : 'Сообщество доступно в поиске.',
                      style: TextStyle(color: colors.textSecondary),
                    ),
                    if (onCreateInvite != null) ...[
                      const SizedBox(height: 8),
                      TextButton.icon(
                        onPressed: onCreateInvite,
                        icon: const Icon(Icons.add, size: 18),
                        label: const Text('Создать приглашение'),
                      ),
                    ],
                  ],
                ),
              ),
            ],
          ),
        ),
        if (community.role == 'owner' &&
            ref
                    .watch(messageFeaturesProvider)
                    .value
                    ?.contains('ownership_transfer_v') ==
                true)
          Align(
            alignment: AlignmentDirectional.centerStart,
            child: TextButton.icon(
              icon: const Icon(Icons.manage_accounts_outlined, size: 20),
              label: const Text('Передать владение'),
              onPressed: () => showOwnershipDialog(
                context,
                ref,
                title: community.name,
                communityId: community.id,
              ),
            ),
          ),
      ],
    );
  }

  Future<void> _copyAddress(BuildContext context, String address) async {
    try {
      await Clipboard.setData(ClipboardData(text: address));
      if (context.mounted) Toast.success(context, 'Адрес скопирован');
    } catch (_) {
      if (context.mounted) Toast.error(context, 'Не удалось скопировать адрес');
    }
  }
}

class _CommunityMembersPage extends ConsumerWidget {
  const _CommunityMembersPage({
    required this.communityId,
    required this.membersBuilder,
  });

  final String communityId;
  final WidgetBuilder? membersBuilder;

  @override
  Widget build(BuildContext context, WidgetRef ref) {
    final activeId = _watchActiveCommunityId(ref);
    return ProviderScope(
      overrides: [
        communityRosterProvider(communityId)
            .overrideWith(() => CommunityRoster(communityId)),
      ],
      child: activeId == communityId && membersBuilder != null
          ? SizedBox.expand(child: Builder(builder: membersBuilder!))
          : CommunityRosterView(
              communityId: communityId,
              settings: true,
              memberBuilder: (member) =>
                  CommunitySettingsMemberRow(member: member),
            ),
    );
  }
}

class _CommunityChannelsPage extends ConsumerWidget {
  const _CommunityChannelsPage({
    required this.community,
    this.onEditVoiceAccess,
  });

  final Community community;
  final FutureOr<void> Function(BuildContext, Channel)? onEditVoiceAccess;

  @override
  Widget build(BuildContext context, WidgetRef ref) {
    final current = community;
    final manager = current.canManage;
    final canEditText =
        manager &&
        ref.watch(communityChannelAclSupportedProvider).value == true;
    final colors = GrchatColors.of(context);
    Widget channelRow(Channel channel) {
      final voice = channel.type == 'voice';
      return ListTile(
        dense: true,
        minTileHeight: 56,
        contentPadding: const EdgeInsets.symmetric(horizontal: 8),
        leading: Icon(
          voice ? Icons.volume_up_outlined : Icons.tag,
          color: colors.textSecondary,
          size: 18,
        ),
        title: Text(channel.name, maxLines: 1, overflow: TextOverflow.ellipsis),
        subtitle: Text(voice ? 'Голосовой канал' : 'Текстовый канал'),
        trailing: manager && onEditVoiceAccess != null && voice
            ? IconButton(
                tooltip: 'Права голосового канала',
                icon: const Icon(Icons.lock_outline, size: 18),
                onPressed: () => onEditVoiceAccess!(context, channel),
              ).labelOnly
            : null,
      );
    }

    return Align(
      alignment: AlignmentDirectional.topStart,
      child: CommunitySettingsCard(
        child: Column(
          mainAxisSize: MainAxisSize.min,
          crossAxisAlignment: CrossAxisAlignment.stretch,
          children: [
            Text('Структура', style: Theme.of(context).textTheme.titleSmall),
            const SizedBox(height: 8),
            Flexible(
              child: CommunityChannelLayoutView(
                communityId: current.id,
                channels: current.channels,
                channelBuilder: channelRow,
                management: true,
                onEditChannelAccess: canEditText
                    ? (channel) => showCommunityChannelAccess(
                        context,
                        communityId: current.id,
                        channel: channel,
                      )
                    : null,
                fallback: current.channels.isEmpty
                    ? const CommunitySettingsEmpty(
                        'Каналов пока нет',
                        icon: Icons.tag,
                      )
                    : ListView.builder(
                        shrinkWrap: true,
                        itemCount: current.channels.length,
                        itemBuilder: (_, index) =>
                            channelRow(current.channels[index]),
                      ),
              ),
            ),
          ],
        ),
      ),
    );
  }
}

String? _watchActiveCommunityId(WidgetRef ref) =>
    ref.watch(homeStateProvider.select(_activeCommunityId));

String? _activeCommunityId(HomeData data) {
  final scope = data.scope;
  return scope is ChannelScope ? scope.community?.id : null;
}

class _ResolvedCommunityAudit extends ConsumerWidget {
  const _ResolvedCommunityAudit({
    required this.communityId,
    required this.members,
    required this.channels,
    required this.rolesSupported,
  });

  final String communityId;
  final Map<String, String> members;
  final Map<String, String> channels;
  final bool rolesSupported;

  @override
  Widget build(BuildContext context, WidgetRef ref) {
    final layoutSupported =
        ref.watch(communityLayoutSupportedProvider).value == true;
    final layout = layoutSupported
        ? ref.watch(communityLayoutProvider(communityId)).snapshot
        : null;
    final roles = rolesSupported
        ? ref.watch(communityRolesProvider(communityId)).snapshot
        : null;
    return CommunityAuditView(
      communityId: communityId,
      members: members,
      channels: channels,
      categories: {
        for (final item in layout?.categories ?? const <CommunityCategory>[])
          item.id: item.name,
      },
      roles: {
        for (final role in roles?.roles ?? const <CommunityRole>[])
          role.id: role.name,
      },
    );
  }
}
