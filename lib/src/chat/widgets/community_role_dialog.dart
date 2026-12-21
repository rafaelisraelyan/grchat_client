import 'package:flutter/material.dart';
import 'package:flutter_riverpod/flutter_riverpod.dart';

import '../../app/theme.dart';
import '../../auth/auth_repository.dart';
import '../../widgets/action_hints.dart';
import '../../widgets/atlas_motion.dart';
import '../../widgets/esc_pop.dart';
import '../../widgets/toast.dart';
import '../community_roles.dart';
import '../models.dart';
import 'community_settings_components.dart';

Future<void> showCommunityRoles(
  BuildContext context, {
  required String communityId,
}) async {
  await showEscDialog<void>(
    context: context,
    builder: (context) => Dialog(
      insetPadding: const EdgeInsets.symmetric(horizontal: 18, vertical: 20),
      child: SizedBox(
        width: 540,
        height: 490,
        child: Padding(
          padding: const EdgeInsets.all(14),
          child: Column(
            children: [
              Row(
                children: [
                  Expanded(
                    child: Text(
                      'Роли сообщества',
                      style: Theme.of(context).textTheme.titleLarge,
                    ),
                  ),
                  IconButton(
                    onPressed: () => Navigator.pop(context),
                    tooltip: 'Закрыть',
                    icon: const Icon(Icons.close),
                  ).labelOnly,
                ],
              ),
              Expanded(child: CommunityRolesView(communityId: communityId)),
            ],
          ),
        ),
      ),
    ),
  );
}

class CommunityRolesView extends ConsumerWidget {
  const CommunityRolesView({
    super.key,
    required this.communityId,
    this.onOpenChannels,
  });

  final String communityId;
  final VoidCallback? onOpenChannels;

  @override
  Widget build(BuildContext context, WidgetRef ref) {
    final provider = communityRolesProvider(communityId);
    final state = ref.watch(provider);
    final controller = ref.read(provider.notifier);
    final roles = state.snapshot?.roles ?? const <CommunityRole>[];
    final colors = GrchatColors.of(context);
    return Align(
      alignment: AlignmentDirectional.topStart,
      child: CommunitySettingsCard(
        child: Column(
          mainAxisSize: MainAxisSize.min,
          crossAxisAlignment: CrossAxisAlignment.stretch,
          children: [
            Text(
              'Пользовательские роли',
              style: Theme.of(context).textTheme.titleMedium
                  ?.copyWith(fontWeight: FontWeight.w700),
            ),
            if (state.error case final error?)
              Row(
                children: [
                  Expanded(
                    child: Text(_roleError(error, 'Не удалось загрузить роли')),
                  ),
                  TextButton(
                    onPressed: controller.reload,
                    child: const Text('Повторить'),
                  ),
                ],
              ),
            const SizedBox(height: 8),
            Flexible(
              child: roles.isEmpty
                  ? state.loading ||
                            state.snapshot == null && state.error == null
                        ? const Align(
                            heightFactor: 1,
                            child: CircularProgressIndicator(),
                          )
                        : state.error == null
                        ? const CommunitySettingsEmpty(
                            'Пользовательских ролей пока нет',
                            icon: Icons.shield_outlined,
                          )
                        : const SizedBox.shrink()
                  : ListView.separated(
                      primary: false,
                      shrinkWrap: true,
                      itemCount: roles.length,
                      separatorBuilder: (_, _) =>
                          Divider(height: 1, color: colors.borderSubtle),
                      itemBuilder: (context, index) {
                        final role = roles[index];
                        return ListTile(
                          key: ValueKey(role.id),
                          dense: true,
                          minTileHeight: 62,
                          contentPadding: const EdgeInsets.symmetric(
                            horizontal: 6,
                          ),
                          leading: CircleAvatar(
                            radius: 18,
                            backgroundColor:
                                (_roleColor(role.color) ?? colors.accent)
                                    .withValues(alpha: .15),
                            child: Icon(
                              Icons.shield_outlined,
                              size: 20,
                              color: _roleColor(role.color) ?? colors.accent,
                            ),
                          ),
                          title: Text(role.name),
                          subtitle: Text(
                            'Участники · ${role.memberIds.length}',
                          ),
                          trailing: state.snapshot?.canManage == true
                              ? PopupMenuButton<_RoleAction>(
                                  popUpAnimationStyle: AtlasMotion.menu(
                                    context,
                                  ),
                                  tooltip: 'Действия роли ${role.name}',
                                  icon: const Icon(Icons.more_horiz, size: 18),
                                  enabled: state.canEdit,
                                  onSelected: (action) => _action(
                                    context,
                                    controller,
                                    role,
                                    action,
                                  ),
                                  itemBuilder: (_) => const [
                                    PopupMenuItem(
                                      value: _RoleAction.edit,
                                      child: Text('Изменить'),
                                    ),
                                    PopupMenuItem(
                                      value: _RoleAction.members,
                                      child: Text('Управлять участниками'),
                                    ),
                                    PopupMenuItem(
                                      value: _RoleAction.delete,
                                      child: Text('Удалить роль'),
                                    ),
                                  ],
                                ).labelOnly
                              : null,
                        );
                      },
                    ),
            ),
            if (state.snapshot?.canManage == true)
              Align(
                alignment: AlignmentDirectional.centerEnd,
                child: FilledButton.icon(
                  onPressed: state.canEdit
                      ? () => _edit(context, controller)
                      : null,
                  icon: const Icon(Icons.add, size: 18),
                  label: const Text('Создать роль'),
                ),
              ),
            if (onOpenChannels != null) ...[
              Divider(height: 20, color: colors.borderSubtle),
              Align(
                alignment: AlignmentDirectional.centerStart,
                child: TextButton.icon(
                  style: TextButton.styleFrom(
                    foregroundColor: colors.textSecondary,
                  ),
                  onPressed: onOpenChannels,
                  icon: const Icon(Icons.lock_outline, size: 17),
                  label: const Text('Настроить права в каналах'),
                ),
              ),
            ],
          ],
        ),
      ),
    );
  }

  Future<void> _edit(
    BuildContext context,
    CommunityRoles controller, [
    CommunityRole? role,
  ]) => showEscDialog<void>(
    context: context,
    builder: (_) => _RoleEditForm(
      role: role,
      onSave: (name, color) =>
          controller.save(name: name, color: color, roleId: role?.id),
    ),
  );

  Future<void> _action(
    BuildContext context,
    CommunityRoles controller,
    CommunityRole role,
    _RoleAction action,
  ) async {
    switch (action) {
      case _RoleAction.edit:
        await _edit(context, controller, role);
      case _RoleAction.members:
        await showEscDialog<void>(
          context: context,
          builder: (_) => _RoleMembersDialog(
            communityId: communityId,
            id: role.id,
            roleName: role.name,
          ),
        );
      case _RoleAction.delete:
        final confirmed = await showEscDialog<bool>(
          context: context,
          builder: (context) => AlertDialog(
            title: Text('Удалить роль «${role.name}»?'),
            content: const Text(
              'Роль будет снята с участников и удалена из правил доступа к каналам.',
            ),
            actions: [
              TextButton(
                onPressed: () => Navigator.pop(context, false),
                child: const Text('Отмена'),
              ),
              FilledButton(
                onPressed: () => Navigator.pop(context, true),
                child: const Text('Удалить'),
              ),
            ],
          ),
        );
        if (confirmed == true && context.mounted) {
          try {
            await controller.delete(role.id);
          } catch (error) {
            if (context.mounted) {
              Toast.error(
                context,
                _roleError(error, 'Не удалось удалить роль'),
              );
            }
          }
        }
    }
  }
}

enum _RoleAction { edit, members, delete }

class _RoleEditForm extends StatefulWidget {
  const _RoleEditForm({required this.role, required this.onSave});

  final CommunityRole? role;
  final Future<bool> Function(String name, String? color) onSave;

  @override
  State<_RoleEditForm> createState() => _RoleEditFormState();
}

class _RoleEditFormState extends State<_RoleEditForm> {
  late final _name = TextEditingController(text: widget.role?.name);
  late final _color = TextEditingController(text: widget.role?.color);
  bool _saving = false;
  String? _error;

  bool get _valid {
    final name = _name.text.trim();
    final color = _color.text.trim();
    return name.isNotEmpty &&
        name.length <= 40 &&
        (color.isEmpty || _roleColor(color) != null);
  }

  @override
  void dispose() {
    _name.dispose();
    _color.dispose();
    super.dispose();
  }

  Future<void> _save() async {
    if (_saving || !_valid) return;
    setState(() {
      _saving = true;
      _error = null;
    });
    final color = _color.text.trim().toUpperCase();
    try {
      final saved = await widget.onSave(
        _name.text.trim(),
        color.isEmpty ? null : color,
      );
      if (!mounted) return;
      if (saved) {
        Navigator.pop(context);
      } else {
        setState(
          () => _error = 'Не удалось сохранить роль. Повторите попытку.',
        );
      }
    } catch (error) {
      if (mounted) {
        setState(() => _error = _roleError(error, 'Не удалось сохранить роль'));
      }
    } finally {
      if (mounted) setState(() => _saving = false);
    }
  }

  @override
  Widget build(BuildContext context) => AlertDialog(
    title: Text(widget.role == null ? 'Создать роль' : 'Изменить роль'),
    scrollable: true,
    content: SizedBox(
      width: 320,
      child: Column(
        mainAxisSize: MainAxisSize.min,
        crossAxisAlignment: CrossAxisAlignment.start,
        children: [
          TextField(
            controller: _name,
            maxLength: 40,
            autofocus: true,
            enabled: !_saving,
            decoration: communitySettingsField(context)
                .copyWith(labelText: 'Название роли', counterText: ''),
            onChanged: (_) => setState(() {}),
            onSubmitted: (_) => _save(),
          ),
          const SizedBox(height: 10),
          TextField(
            controller: _color,
            maxLength: 7,
            enabled: !_saving,
            decoration: communitySettingsField(context).copyWith(
              labelText: 'Цвет роли',
              hintText: '#RRGGBB',
              counterText: '',
              prefixIcon: Icon(
                Icons.circle,
                size: 15,
                color:
                    _roleColor(_color.text.trim()) ??
                    GrchatColors.of(context).textMuted,
              ),
              errorText:
                  _color.text.trim().isNotEmpty &&
                      _roleColor(_color.text.trim()) == null
                  ? 'Введите цвет в формате #RRGGBB'
                  : null,
            ),
            onChanged: (_) => setState(() {}),
            onSubmitted: (_) => _save(),
          ),
          if (_error case final error?)
            Padding(
              padding: const EdgeInsets.only(top: 10),
              child: Text(
                error,
                style: TextStyle(color: GrchatColors.of(context).danger),
              ),
            ),
        ],
      ),
    ),
    actions: [
      TextButton(
        onPressed: _saving ? null : () => Navigator.pop(context),
        child: const Text('Отмена'),
      ),
      FilledButton(
        onPressed: _valid && !_saving ? _save : null,
        child: Text(_saving ? 'Сохранение…' : 'Сохранить'),
      ),
    ],
  );
}

class _RoleMembersDialog extends ConsumerStatefulWidget {
  const _RoleMembersDialog({
    required this.communityId,
    required this.id,
    required this.roleName,
  });

  final String communityId;
  final String id;
  final String roleName;

  @override
  ConsumerState<_RoleMembersDialog> createState() => _RoleMembersDialogState();
}

class _RoleMembersDialogState extends ConsumerState<_RoleMembersDialog> {
  final _nick = TextEditingController();
  String? _error;

  @override
  void dispose() {
    _nick.dispose();
    super.dispose();
  }

  Future<void> _assign(
    CommunityRoles controller,
    Member participant, {
    required bool assigned,
  }) async {
    setState(() => _error = null);
    try {
      final saved = await controller.assign(
        roleId: widget.id,
        userId: participant.userId,
        assigned: assigned,
      );
      if (!saved && mounted) {
        setState(() => _error = 'Не удалось обновить роль. Повторите попытку.');
      }
    } catch (error) {
      if (mounted) {
        setState(
          () =>
              _error = _roleError(error, 'Не удалось обновить роль участника'),
        );
      }
    }
  }

  @override
  Widget build(BuildContext context) {
    final provider = communityRolesProvider(widget.communityId);
    final state = ref.watch(provider);
    final role = state.snapshot?.byId(widget.id);
    final controller = ref.read(provider.notifier);
    final membersProvider = communityRoleMembersProvider(widget.communityId);
    final members = ref.watch(membersProvider);
    return AlertDialog(
      title: Text('Участники роли «${role?.name ?? widget.roleName}»'),
      scrollable: true,
      content: SizedBox(
        width: 360,
        child: role == null
            ? const Text('Роль больше недоступна')
            : members.when(
                data: (list) => _memberFields(list, role, state, controller),
                loading: () => const SizedBox(
                  height: 60,
                  child: Center(child: CircularProgressIndicator()),
                ),
                error: (error, _) => Column(
                  mainAxisSize: MainAxisSize.min,
                  children: [
                    Text(_roleError(error, 'Не удалось загрузить участников')),
                    TextButton(
                      onPressed: () => ref.invalidate(membersProvider),
                      child: const Text('Повторить'),
                    ),
                  ],
                ),
              ),
      ),
      actions: [
        TextButton(
          onPressed: state.saving ? null : () => Navigator.pop(context),
          child: const Text('Закрыть'),
        ),
      ],
    );
  }

  Widget _memberFields(
    List<Member> participants,
    CommunityRole role,
    CommunityRolesState state,
    CommunityRoles controller,
  ) {
    final query = _nick.text.trim().toLowerCase();
    final matches = query.isEmpty
        ? participants.where((member) => role.memberIds.contains(member.userId))
        : participants.where(
            (member) => member.nick.toLowerCase().contains(query),
          );
    final matching = query.isEmpty
        ? null
        : participants
              .where((member) => member.nick.toLowerCase() == query)
              .singleOrNull;
    final isAssigned =
        matching != null && role.memberIds.contains(matching.userId);
    return Column(
      mainAxisSize: MainAxisSize.min,
      crossAxisAlignment: CrossAxisAlignment.stretch,
      children: [
        TextField(
          controller: _nick,
          enabled: !state.saving,
          autofocus: true,
          decoration: communitySettingsField(context)
              .copyWith(labelText: 'Ник участника'),
          onChanged: (_) => setState(() => _error = null),
        ),
        if (matching == null)
          for (final member in matches.take(6))
            ListTile(
              dense: true,
              contentPadding: EdgeInsets.zero,
              title: Text(member.nick),
              trailing: role.memberIds.contains(member.userId)
                  ? const Icon(Icons.check, size: 18)
                  : null,
              onTap: () => setState(() => _nick.text = member.nick),
            ),
        if (query.isNotEmpty && matching == null && matches.isEmpty)
          const Padding(
            padding: EdgeInsets.only(top: 8),
            child: Text('Участник с таким ником не найден'),
          ),
        if (matching != null)
          Padding(
            padding: const EdgeInsets.only(top: 10),
            child: FilledButton(
              onPressed: state.canEdit
                  ? () => _assign(controller, matching, assigned: !isAssigned)
                  : null,
              child: Text(isAssigned ? 'Снять роль' : 'Назначить роль'),
            ),
          ),
        if (_error case final error?)
          Padding(
            padding: const EdgeInsets.only(top: 8),
            child: Text(
              error,
              style: TextStyle(color: GrchatColors.of(context).danger),
            ),
          ),
      ],
    );
  }
}

final _hexColor = RegExp(r'^#[a-fA-F0-9]{6}$');

Color? _roleColor(String? value) => value != null && _hexColor.hasMatch(value)
    ? Color(0xFF000000 | int.parse(value.substring(1), radix: 16))
    : null;

String _roleError(Object error, String fallback) {
  if (error is! GrchatException) return fallback;
  return switch (error.code) {
    'NO_PERMISSION' || 'NOT_MEMBER' => 'Недостаточно прав для этого действия',
    'NOT_FOUND' => 'Роль или участник больше недоступны',
    'BAD_NAME' => 'Название должно содержать от 1 до 40 символов',
    'BAD_COLOR' => 'Введите цвет в формате #RRGGBB',
    'DUPLICATE' || 'ROLE_EXISTS' => 'Роль с таким названием уже существует',
    _ => fallback,
  };
}
