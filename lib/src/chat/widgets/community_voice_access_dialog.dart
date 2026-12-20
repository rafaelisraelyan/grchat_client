import 'package:flutter/material.dart';
import 'package:flutter_riverpod/flutter_riverpod.dart';

import '../../app/providers.dart';
import '../../auth/auth_repository.dart';
import '../../transport/grchat_connection.dart';
import '../../widgets/toast.dart';
import '../models.dart';

final communityVoiceAccessSupportedProvider = FutureProvider<bool>((ref) async {
  final status = ref.watch(connStatusProvider).value;
  if (ref.watch(sessionProvider) == null ||
      (status != null && status != ConnStatus.connected)) {
    return false;
  }
  final response = await ref.watch(connectionProvider).serverFeatures();
  return response['type'] == 'pong' && response['community_voice_acl_v'] == 1;
});

enum _VoiceLevel {
  inherit('Участники сообщества'),
  mod('Модераторы и администрация'),
  admin('Администрация');

  const _VoiceLevel(this.label);
  final String label;
}

Future<void> showCommunityVoiceAccess(
  BuildContext context, {
  required String communityId,
  required Channel channel,
}) => showDialog<void>(
  context: context,
  builder: (context) =>
      _VoiceAccessDialog(communityId: communityId, channel: channel),
);

class _VoiceAccessDialog extends ConsumerStatefulWidget {
  const _VoiceAccessDialog({required this.communityId, required this.channel});

  final String communityId;
  final Channel channel;

  @override
  ConsumerState<_VoiceAccessDialog> createState() => _VoiceAccessDialogState();
}

class _VoiceAccessDialogState extends ConsumerState<_VoiceAccessDialog> {
  late Future<Map<String, dynamic>> _current = _request();
  _VoiceLevel? _selection;
  bool _saving = false;

  Future<Map<String, dynamic>> _request({_VoiceLevel? set}) async {
    final session = ref.read(sessionProvider);
    if (session == null) throw StateError('Session ended');
    final response = await ref
        .read(connectionProvider)
        .request(
          set == null ? 'community_voice_acl' : 'community_voice_acl_set',
          fields: {
            'session_token': session.token,
            'community_id': widget.communityId,
            'channel_id': widget.channel.id,
            'voice_level': ?set?.name,
          },
        );
    if (response['type'] == 'error') {
      throw GrchatException(
        response['code']?.toString() ?? 'UNKNOWN',
        response,
      );
    }
    return response;
  }

  Future<void> _save(_VoiceLevel selected) async {
    if (_saving) return;
    setState(() => _saving = true);
    try {
      final result = await _request(set: selected);
      if (!mounted) return;
      if (result['eviction_pending'] == true) {
        Toast.warning(context, 'Права обновлены. Отключение ещё выполняется');
      }
      Navigator.pop(context);
    } catch (_) {
      if (mounted) Toast.error(context, 'Не удалось изменить доступ к комнате');
    } finally {
      if (mounted) setState(() => _saving = false);
    }
  }

  @override
  Widget build(BuildContext context) => FutureBuilder<Map<String, dynamic>>(
    future: _current,
    builder: (context, snapshot) {
      final data = snapshot.data;
      final saved = _VoiceLevel.values.asNameMap()[data?['voice_level']];
      final selected = _selection ?? saved;
      final canManage = data?['can_manage'] == true;
      return AlertDialog(
        title: Text('Доступ · ${widget.channel.name}'),
        content: snapshot.hasError
            ? TextButton(
                onPressed: () => setState(() => _current = _request()),
                child: const Text('Повторить загрузку'),
              )
            : selected == null
            ? const Center(
                widthFactor: 1,
                heightFactor: 1,
                child: CircularProgressIndicator(),
              )
            : DropdownButton<_VoiceLevel>(
                isExpanded: true,
                value: selected,
                onChanged: _saving || !canManage
                    ? null
                    : (value) => setState(() => _selection = value),
                items: [
                  for (final level in _VoiceLevel.values)
                    DropdownMenuItem(value: level, child: Text(level.label)),
                ],
              ),
        actions: [
          TextButton(
            onPressed: _saving ? null : () => Navigator.pop(context),
            child: const Text('Закрыть'),
          ),
          FilledButton(
            onPressed:
                _saving || !canManage || selected == null || selected == saved
                ? null
                : () => _save(selected),
            child: const Text('Сохранить'),
          ),
        ],
      );
    },
  );
}
