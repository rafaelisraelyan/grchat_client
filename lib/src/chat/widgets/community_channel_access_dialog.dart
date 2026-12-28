import 'package:flutter/foundation.dart' show setEquals;
import 'package:flutter/material.dart';
import 'package:flutter_riverpod/flutter_riverpod.dart';

import '../../app/theme.dart';
import '../../auth/auth_repository.dart';
import '../../widgets/esc_pop.dart';
import '../community_channel_access.dart';
import '../community_roles.dart';
import '../models.dart';
import 'community_settings_components.dart';

Future<void> showCommunityChannelAccess(
  BuildContext context, {
  required String communityId,
  required Channel channel,
}) async {
  if (channel.type != 'text') return;
  await showEscDialog<void>(
    context: context,
    builder: (_) => _ChannelAccessDialog(
      id: (communityId: communityId, channelId: channel.id),
      name: channel.name,
    ),
  );
}

class _ChannelAccessDialog extends ConsumerStatefulWidget {
  const _ChannelAccessDialog({required this.id, required this.name});

  final CommunityChannelAccessKey id;
  final String name;

  @override
  ConsumerState<_ChannelAccessDialog> createState() =>
      _ChannelAccessDialogState();
}

class _ChannelAccessDialogState extends ConsumerState<_ChannelAccessDialog> {
  CommunityChannelReadLevel? _read;
  CommunityChannelWriteLevel? _write;
  Set<String>? _readRoleIds;
  bool _saving = false;
  String? _error;

  Future<void> _save(
    CommunityChannelReadLevel read,
    CommunityChannelWriteLevel write,
    Set<String> readRoleIds,
  ) async {
    setState(() {
      _saving = true;
      _error = null;
    });
    try {
      await ref
          .read(communityChannelAccessRepositoryProvider)
          .set(widget.id, read: read, write: write, readRoleIds: readRoleIds);
      if (mounted) {
        ref.invalidate(communityChannelAccessProvider(widget.id));
        Navigator.pop(context);
      }
    } catch (error) {
      if (mounted) {
        if (error is GrchatException &&
            const {
              'NO_PERMISSION',
              'NOT_MEMBER',
              'NOT_FOUND',
            }.contains(error.code)) {
          ref.invalidate(communityChannelAccessProvider(widget.id));
        }
        if (error is GrchatException &&
            read == CommunityChannelReadLevel.roles &&
            error.code == 'BAD_REQUEST') {
          ref
              .read(communityRolesProvider(widget.id.communityId).notifier)
              .reload();
        }
        setState(() {
          _error = _accessError(error, 'Не удалось сохранить права доступа');
        });
      }
    } finally {
      if (mounted) setState(() => _saving = false);
    }
  }

  @override
  Widget build(BuildContext context) {
    final provider = communityChannelAccessProvider(widget.id);
    final result = ref.watch(provider);
    final access = result.value;
    final read = _read ?? access?.readLevel;
    final write = _write ?? access?.writeLevel;
    final rolesSupported =
        access?.canManage == true &&
        ref.watch(communityRolesSupportedProvider).value == true;
    final byRole = read == CommunityChannelReadLevel.roles;
    final roleProvider = communityRolesProvider(widget.id.communityId);
    final roleState = rolesSupported && byRole ? ref.watch(roleProvider) : null;
    final roles = roleState?.snapshot?.roles;
    final proposedRoles =
        _readRoleIds ?? access?.readRoleIds ?? const <String>{};
    final selectedRoles = roles == null
        ? proposedRoles
        : proposedRoles.intersection(roles.map((role) => role.id).toSet());
    final canEdit =
        access?.canManage == true &&
        !_saving &&
        !result.isLoading &&
        !result.hasError;
    final changed =
        access != null &&
        (read != access.readLevel ||
            write != access.writeLevel ||
            (byRole && !setEquals(selectedRoles, access.readRoleIds)));
    final validRoleRule =
        !byRole ||
        (roles != null &&
            roleState?.error == null &&
            roleState?.loading == false &&
            selectedRoles.length <= 100);
    final colors = GrchatColors.of(context);
    return AlertDialog(
      title: Text('Права доступа #${widget.name}'),
      scrollable: true,
      content: ConstrainedBox(
        constraints: const BoxConstraints(maxWidth: 360),
        child: SizedBox(
          width: 360,
          child: result.when(
            data: (access) => Column(
              mainAxisSize: MainAxisSize.min,
              crossAxisAlignment: CrossAxisAlignment.start,
              children: [
                DropdownButtonFormField<CommunityChannelReadLevel>(
                  key: ValueKey(('channel-read', read)),
                  initialValue: read,
                  isExpanded: true,
                  decoration: communitySettingsField(context)
                      .copyWith(labelText: 'Кто видит канал'),
                  items: [
                    for (final level in CommunityChannelReadLevel.values)
                      if (level != CommunityChannelReadLevel.roles ||
                          rolesSupported ||
                          level == read)
                        DropdownMenuItem(
                          value: level,
                          child: Text(
                            _readLabel(level),
                            overflow: TextOverflow.ellipsis,
                          ),
                        ),
                  ],
                  onChanged: canEdit
                      ? (next) => setState(() => _read = next)
                      : null,
                ),
                if (byRole && rolesSupported)
                  _AllowedRoles(
                    state: roleState!,
                    enabled: canEdit,
                    selected: selectedRoles,
                    reload: ref.read(roleProvider.notifier).reload,
                    onChanged: (id, selected) => setState(() {
                      final next = {...selectedRoles};
                      if (selected) {
                        next.add(id);
                      } else {
                        next.remove(id);
                      }
                      _readRoleIds = next;
                    }),
                  ),
                const SizedBox(height: 12),
                DropdownButtonFormField<CommunityChannelWriteLevel>(
                  key: ValueKey(('channel-write', write)),
                  initialValue: write,
                  isExpanded: true,
                  decoration: communitySettingsField(context)
                      .copyWith(labelText: 'Кто может писать'),
                  items: [
                    for (final level in CommunityChannelWriteLevel.values)
                      DropdownMenuItem(
                        value: level,
                        child: Text(
                          _writeLabel(level),
                          overflow: TextOverflow.ellipsis,
                        ),
                      ),
                  ],
                  onChanged: canEdit
                      ? (next) => setState(() => _write = next)
                      : null,
                ),
                if (!access.canWrite)
                  Padding(
                    padding: const EdgeInsets.only(top: 10),
                    child: Text(
                      'Ваш доступ ограничен чтением',
                      style: TextStyle(color: colors.textMuted),
                    ),
                  ),
                if (_error case final error?)
                  Padding(
                    padding: const EdgeInsets.only(top: 10),
                    child: Text(error, style: TextStyle(color: colors.danger)),
                  ),
              ],
            ),
            error: (error, _) =>
                Text(_accessError(error, 'Не удалось загрузить права доступа')),
            loading: () => const SizedBox(
              height: 75,
              child: Center(child: CircularProgressIndicator()),
            ),
          ),
        ),
      ),
      actions: [
        TextButton(
          onPressed: _saving ? null : () => Navigator.pop(context),
          child: const Text('Закрыть'),
        ),
        if (result.hasError)
          TextButton(
            onPressed: _saving ? null : () => ref.invalidate(provider),
            child: const Text('Повторить'),
          ),
        if (access?.canManage == true)
          FilledButton(
            onPressed: canEdit && changed && validRoleRule
                ? () => _save(read!, write!, selectedRoles)
                : null,
            child: Text(_saving ? 'Сохранение…' : 'Сохранить'),
          ),
      ],
    );
  }
}

class _AllowedRoles extends StatelessWidget {
  const _AllowedRoles({
    required this.state,
    required this.enabled,
    required this.selected,
    required this.reload,
    required this.onChanged,
  });

  final CommunityRolesState state;
  final bool enabled;
  final Set<String> selected;
  final VoidCallback reload;
  final void Function(String, bool) onChanged;

  @override
  Widget build(BuildContext context) {
    final roles = state.snapshot?.roles;
    if (state.error != null) {
      return TextButton(
        onPressed: reload,
        child: const Text('Повторить загрузку ролей'),
      );
    }
    if (roles == null) {
      return const Padding(
        padding: EdgeInsets.symmetric(vertical: 10),
        child: LinearProgressIndicator(),
      );
    }
    return Column(
      mainAxisSize: MainAxisSize.min,
      crossAxisAlignment: CrossAxisAlignment.stretch,
      children: [
        if (roles.isNotEmpty)
          SizedBox(
            height: (roles.length * 48.0).clamp(0, 176),
            child: ListView.builder(
              primary: false,
              itemExtent: 48,
              itemCount: roles.length,
              itemBuilder: (_, index) {
                final role = roles[index];
                final checked = selected.contains(role.id);
                return CheckboxListTile(
                  dense: true,
                  contentPadding: EdgeInsets.zero,
                  title: Text(
                    role.name,
                    maxLines: 1,
                    overflow: TextOverflow.ellipsis,
                  ),
                  value: checked,
                  onChanged:
                      enabled &&
                          !state.loading &&
                          (checked || selected.length < 100)
                      ? (value) => onChanged(role.id, value == true)
                      : null,
                );
              },
            ),
          ),
        if (selected.isEmpty)
          Padding(
            padding: const EdgeInsets.symmetric(vertical: 8),
            child: Text(
              'Без выбранных ролей канал видят только владелец и администраторы.',
              style: Theme.of(context).textTheme.bodySmall,
            ),
          ),
      ],
    );
  }
}

String _readLabel(CommunityChannelReadLevel level) => switch (level) {
  CommunityChannelReadLevel.inherit => 'По правилам сообщества',
  CommunityChannelReadLevel.mod => 'Модераторы и администраторы',
  CommunityChannelReadLevel.admin => 'Администраторы',
  CommunityChannelReadLevel.roles => 'Участники выбранных ролей',
};

String _writeLabel(CommunityChannelWriteLevel level) => switch (level) {
  CommunityChannelWriteLevel.inherit => 'По правилам сообщества',
  CommunityChannelWriteLevel.readOnly => 'Только администраторы',
};

String _accessError(Object error, String fallback) {
  if (error is! GrchatException) return fallback;
  return switch (error.code) {
    'NO_PERMISSION' || 'NOT_MEMBER' => 'Недостаточно прав для этого действия',
    'NOT_FOUND' => 'Канал больше недоступен',
    'BAD_REQUEST' => 'Сервер отклонил выбранные права',
    _ => fallback,
  };
}
