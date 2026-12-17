import 'package:flutter/material.dart';
import 'package:flutter_riverpod/flutter_riverpod.dart';

import '../../widgets/action_hints.dart';
import '../../app/theme.dart';
import '../../auth/auth_repository.dart';
import '../../widgets/avatar.dart';
import '../community_roster.dart';
import '../models.dart';
import 'community_settings_components.dart';

class CommunityRosterView extends ConsumerStatefulWidget {
  const CommunityRosterView({
    super.key,
    required this.communityId,
    required this.memberBuilder,
    this.initialPage,
    this.waitForInitialPage = false,
    this.settings = false,
  });

  final String communityId;
  final Widget Function(Member) memberBuilder;
  final CommunityRosterPage? initialPage;
  final bool waitForInitialPage;
  final bool settings;

  @override
  ConsumerState<CommunityRosterView> createState() =>
      _CommunityRosterViewState();
}

class _CommunityRosterViewState extends ConsumerState<CommunityRosterView> {
  final _query = TextEditingController();

  @override
  void initState() {
    super.initState();
    _adoptAfterBuild();
  }

  @override
  void didUpdateWidget(CommunityRosterView oldWidget) {
    super.didUpdateWidget(oldWidget);
    final changedCommunity = widget.communityId != oldWidget.communityId;
    if (changedCommunity) _query.clear();
    final page = widget.initialPage;
    final previous = oldWidget.initialPage;
    final changedPage = page == null
        ? previous != null
        : !page.sameAs(previous);
    if (changedCommunity ||
        changedPage ||
        widget.waitForInitialPage != oldWidget.waitForInitialPage) {
      _adoptAfterBuild();
    }
  }

  void _adoptAfterBuild() {
    final id = widget.communityId;
    WidgetsBinding.instance.addPostFrameCallback((_) {
      if (!mounted || widget.communityId != id) return;
      ref
          .read(communityRosterProvider(id).notifier)
          .adoptInitialPage(
            widget.initialPage,
            wait: widget.waitForInitialPage,
          );
    });
  }

  @override
  void dispose() {
    _query.dispose();
    super.dispose();
  }

  @override
  Widget build(BuildContext context) {
    final provider = communityRosterProvider(widget.communityId);
    final state = ref.watch(provider);
    final actions = ref.read(provider.notifier);
    final colors = GrchatColors.of(context);
    final decoration = communitySettingsField(context);
    final search = TextField(
      controller: _query,
      maxLength: 100,
      decoration: decoration.copyWith(
        hintText: 'Найти по нику',
        counterText: '',
        prefixIcon: const Icon(Icons.search, size: 18),
        prefixIconColor: colors.textSecondary,
        prefixIconConstraints: const BoxConstraints(minWidth: 40),
        suffixIcon: state.query.isNotEmpty
            ? IconButton(
                tooltip: 'Очистить поиск',
                icon: const Icon(Icons.close, size: 18),
                onPressed: () {
                  _query.clear();
                  actions.updateFilter('', state.role);
                },
              ).labelOnly
            : null,
      ),
      onChanged: (value) => actions.updateFilter(value, state.role),
    );
    final roles = DropdownButtonFormField<String>(
      key: ValueKey((widget.communityId, state.role)),
      initialValue: state.role?.name ?? '',
      isExpanded: true,
      isDense: true,
      decoration: decoration,
      items: [
        const DropdownMenuItem(value: '', child: Text('Все роли')),
        for (final role in CommunityRosterRole.values)
          DropdownMenuItem(value: role.name, child: Text(_roleLabel(role))),
      ],
      onChanged: (value) => actions.updateFilter(
        _query.text,
        value == null || value.isEmpty
            ? null
            : CommunityRosterRole.values.byName(value),
      ),
    );
    final filters = LayoutBuilder(
      builder: (context, constraints) => constraints.maxWidth >= 420
          ? Row(
              crossAxisAlignment: CrossAxisAlignment.start,
              children: [
                Expanded(child: search),
                const SizedBox(width: 8),
                SizedBox(width: 164, child: roles),
              ],
            )
          : Column(children: [search, const SizedBox(height: 8), roles]),
    );
    final body = Column(
      mainAxisSize: MainAxisSize.min,
      crossAxisAlignment: CrossAxisAlignment.stretch,
      children: [
        if (widget.settings) ...[
          Text(
            'Список участников',
            style: Theme.of(context).textTheme.titleSmall,
          ),
          const SizedBox(height: 12),
        ],
        Padding(
          padding: widget.settings
              ? const EdgeInsets.only(bottom: 8)
              : const EdgeInsets.fromLTRB(12, 4, 12, 8),
          child: filters,
        ),
        Flexible(
          child: _RosterRows(
            key: ValueKey((widget.communityId, state.query, state.role)),
            state: state,
            row: widget.memberBuilder,
            loadMore: actions.loadMore,
            reload: actions.reload,
            settings: widget.settings,
          ),
        ),
      ],
    );
    return widget.settings
        ? Align(
            alignment: Alignment.topCenter,
            child: CommunitySettingsCard(child: body),
          )
        : body;
  }
}

class CommunitySettingsMemberRow extends StatelessWidget {
  const CommunitySettingsMemberRow({
    super.key,
    required this.member,
    this.action,
  });

  final Member member;
  final Widget? action;

  @override
  Widget build(BuildContext context) {
    final colors = GrchatColors.of(context);
    final role = CommunityRosterRole.values
        .where((role) => role.name == member.role)
        .firstOrNull;
    final badge = CommunityStatusBadge(
      role == null ? 'Роль неизвестна' : _roleLabel(role, singular: true),
      tint: switch (role) {
        CommunityRosterRole.owner => colors.accentHover,
        CommunityRosterRole.admin => colors.warning,
        CommunityRosterRole.mod => colors.success,
        _ => null,
      },
    );
    return Column(
      mainAxisSize: MainAxisSize.min,
      children: [
        Divider(height: 1, color: colors.borderSubtle),
        SizedBox(
          height: 54,
          child: LayoutBuilder(
            builder: (context, constraints) {
              final compact = constraints.maxWidth < 410;
              return Row(
                children: [
                  Avatar(member.nick, radius: 16),
                  const SizedBox(width: 10),
                  Expanded(
                    child: Column(
                      mainAxisSize: MainAxisSize.min,
                      crossAxisAlignment: CrossAxisAlignment.start,
                      children: [
                        Text(
                          member.nick,
                          maxLines: 1,
                          overflow: TextOverflow.ellipsis,
                          style: Theme.of(context).textTheme.titleSmall,
                        ),
                        if (compact) badge,
                      ],
                    ),
                  ),
                  if (!compact)
                    SizedBox(
                      width: 164,
                      child: Align(
                        alignment: AlignmentDirectional.centerStart,
                        child: badge,
                      ),
                    ),
                  ?action,
                ],
              );
            },
          ),
        ),
      ],
    );
  }
}

class _RosterRows extends StatelessWidget {
  const _RosterRows({
    super.key,
    required this.state,
    required this.row,
    required this.loadMore,
    required this.reload,
    required this.settings,
  });

  final CommunityRosterState state;
  final Widget Function(Member) row;
  final VoidCallback loadMore;
  final VoidCallback reload;
  final bool settings;

  @override
  Widget build(BuildContext context) {
    final members = state.members;
    final error = state.error;
    if (members.isEmpty && error == null) {
      return Align(
        heightFactor: settings ? 1 : null,
        child: state.loading
            ? const SizedBox.square(
                dimension: 24,
                child: CircularProgressIndicator(strokeWidth: 2),
              )
            : CommunitySettingsEmpty(
                state.filtered ? 'Участники не найдены' : 'Участников нет',
                icon: Icons.people_outline,
              ),
      );
    }
    final footer =
        state.nextAfterUserId != null || state.loading || error != null;
    return ListView.builder(
      primary: false,
      shrinkWrap: settings,
      padding: settings
          ? EdgeInsets.zero
          : const EdgeInsets.symmetric(horizontal: 8),
      itemCount: members.length + (footer ? 1 : 0),
      itemBuilder: (context, index) {
        if (index < members.length) {
          final member = members[index];
          return KeyedSubtree(key: ValueKey(member.userId), child: row(member));
        }
        if (error != null) {
          final invalidQuery = state.query.length > 100;
          return Padding(
            padding: const EdgeInsets.all(8),
            child: Column(
              children: [
                Text(
                  invalidQuery
                      ? 'Поисковый запрос слишком длинный'
                      : _rosterError(error),
                  textAlign: TextAlign.center,
                ),
                if (!invalidQuery)
                  TextButton(onPressed: reload, child: const Text('Повторить')),
              ],
            ),
          );
        }
        if (state.loading) {
          return const Center(
            child: Padding(
              padding: EdgeInsets.all(8),
              child: SizedBox.square(
                dimension: 22,
                child: CircularProgressIndicator(strokeWidth: 2),
              ),
            ),
          );
        }
        return Center(
          child: TextButton(
            onPressed: loadMore,
            child: const Text('Показать ещё'),
          ),
        );
      },
    );
  }
}

String _roleLabel(CommunityRosterRole role, {bool singular = false}) =>
    switch (role) {
      CommunityRosterRole.owner => 'Владелец',
      CommunityRosterRole.admin =>
        singular ? 'Администратор' : 'Администраторы',
      CommunityRosterRole.mod => singular ? 'Модератор' : 'Модераторы',
      CommunityRosterRole.member => singular ? 'Участник' : 'Участники',
    };

String _rosterError(Object error) =>
    error is GrchatException &&
        const {'NOT_MEMBER', 'NO_PERMISSION', 'FORBIDDEN'}.contains(error.code)
    ? 'Список участников недоступен'
    : 'Не удалось загрузить список участников';
