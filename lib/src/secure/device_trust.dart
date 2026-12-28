import 'package:flutter/material.dart';

import '../app/theme.dart';
import 'secure_dm.dart';

/// A point-in-time view. Trust is established only inside SecureDm.verifyPeer.
/// A login session or a server registration alone never grants that status.
@immutable
class DeviceBinding {
  const DeviceBinding({
    required this.phase,
    required this.localId,
    required this.localFingerprint,
    required this.peerId,
    required this.peerFingerprint,
    required this.canRevoke,
    required this.epoch,
    required this.pending,
  });

  factory DeviceBinding.fromDm(SecureDm dm) => DeviceBinding(
    phase: dm.phase,
    localId: dm.deviceId,
    localFingerprint: dm.localFingerprint,
    peerId: dm.peerDevice,
    peerFingerprint: dm.phase == SecurePhase.protected
        ? dm.peerFingerprint
        : null,
    canRevoke: dm.canRevoke,
    epoch: dm.epoch,
    pending: dm.pending,
  );

  final SecurePhase phase;
  final String? localId;
  final String? localFingerprint;
  final String? peerId;
  final String? peerFingerprint;
  final bool canRevoke;
  final int epoch;
  final bool pending;

  bool get canRemove =>
      localId != null && (canRevoke || phase == SecurePhase.revoked);

  bool canStillRemove(DeviceBinding current) =>
      canRemove &&
      current.canRemove &&
      phase == current.phase &&
      epoch == current.epoch &&
      localId == current.localId &&
      localFingerprint == current.localFingerprint &&
      peerId == current.peerId &&
      peerFingerprint == current.peerFingerprint &&
      pending == current.pending &&
      canRevoke == current.canRevoke;
}

String? normalizeFingerprint(String input) {
  final normalized = input.replaceAll(RegExp(r'\s+'), '');
  if (!RegExp(r'^[a-fA-F0-9]{64}$').hasMatch(normalized)) return null;
  return normalized.toUpperCase();
}

String _grouped(String value) =>
    value.replaceAllMapped(RegExp('.{8}'), (m) => '${m[0]} ').trim();

/// Embedded in the existing scrollable verification area. No second vault,
/// directory cache or separate account-session lifecycle.
class DeviceTrustPanel extends StatelessWidget {
  const DeviceTrustPanel({
    super.key,
    required this.binding,
    required this.controller,
    required this.busy,
    required this.onVerify,
    required this.onClose,
    required this.onRotate,
  });

  final DeviceBinding binding;
  final TextEditingController controller;
  final bool busy;
  final ValueChanged<String> onVerify;
  final VoidCallback onClose;
  final VoidCallback onRotate;

  @override
  Widget build(BuildContext context) {
    final c = GrchatColors.of(context);
    final phase = binding.phase;
    final protected = phase == SecurePhase.protected;
    final changed = phase == SecurePhase.changed;
    final titleStyle = Theme.of(context).textTheme.titleSmall;
    final secondary = TextStyle(color: c.textSecondary, fontSize: 13);

    Widget heading(IconData icon, String label, String? id) => Row(
      crossAxisAlignment: CrossAxisAlignment.start,
      children: [
        Icon(icon, size: 19, color: changed ? c.warning : c.accent),
        const SizedBox(width: 8),
        Expanded(
          child: Column(
            crossAxisAlignment: CrossAxisAlignment.start,
            children: [
              Text(label, style: titleStyle),
              if (id != null) Text('ID · $id', style: secondary),
            ],
          ),
        ),
      ],
    );

    Widget fingerprint(String text, String key) => Padding(
      padding: const EdgeInsets.only(top: 6),
      child: SelectableText(
        _grouped(text),
        key: ValueKey(key),
        style: TextStyle(
          fontFamily: 'Consolas',
          fontSize: 15,
          color: c.textPrimary,
        ),
      ),
    );

    return Padding(
      padding: const EdgeInsets.symmetric(vertical: 14),
      child: Column(
        crossAxisAlignment: CrossAxisAlignment.stretch,
        children: [
          if (changed)
            Semantics(
              liveRegion: true,
              child: Text(
                'Не подтверждайте смену ключей по сообщению в этом чате. '
                'Свяжитесь с собеседником лично или по другому доверенному каналу.',
                style: TextStyle(color: c.warning),
              ),
            ),
          if (binding.localFingerprint case final local?) ...[
            if (changed) const SizedBox(height: 12),
            heading(
              Icons.computer_outlined,
              'Этот компьютер · ваш отпечаток',
              binding.localId,
            ),
            fingerprint(local, 'secure.fingerprint'),
          ],
          if (phase == SecurePhase.verify || protected) ...[
            Divider(height: 22, color: c.borderSubtle),
            heading(
              protected
                  ? Icons.verified_user_outlined
                  : Icons.person_search_outlined,
              protected
                  ? 'Устройство собеседника проверено'
                  : 'Устройство собеседника · нужна сверка',
              binding.peerId,
            ),
          ],
          if (phase == SecurePhase.verify) ...[
            const SizedBox(height: 6),
            const Text(
              'Обменяйтесь отпечатками лично или по другому доверенному каналу. '
              'Введите все 64 знака, полученные от собеседника.',
            ),
            const SizedBox(height: 10),
            TextField(
              controller: controller,
              minLines: 1,
              maxLines: 3,
              autocorrect: false,
              enableSuggestions: false,
              enableIMEPersonalizedLearning: false,
              decoration: const InputDecoration(
                labelText: 'Отпечаток собеседника',
                hintText: '64 знака, можно с пробелами',
              ),
            ),
            const SizedBox(height: 10),
            ValueListenableBuilder<TextEditingValue>(
              valueListenable: controller,
              builder: (context, value, _) {
                final normalized = normalizeFingerprint(value.text);
                return Column(
                  crossAxisAlignment: CrossAxisAlignment.start,
                  children: [
                    if (value.text.isNotEmpty && normalized == null)
                      Padding(
                        padding: const EdgeInsets.only(bottom: 6),
                        child: Text(
                          'Нужны 64 знака от 0 до 9 и от A до F.',
                          style: TextStyle(color: c.warning),
                        ),
                      ),
                    FilledButton(
                      key: const ValueKey('secure.verify'),
                      style: FilledButton.styleFrom(
                        minimumSize: const Size(0, 44),
                      ),
                      onPressed: busy || normalized == null
                          ? null
                          : () => onVerify(normalized),
                      child: const Text('Сверить и подтвердить'),
                    ),
                  ],
                );
              },
            ),
          ],
          if (protected) ...[
            if (binding.peerFingerprint case final peer?)
              fingerprint(peer, 'secure.peerFingerprint'),
            const SizedBox(height: 10),
            Wrap(
              spacing: 8,
              runSpacing: 8,
              children: [
                TextButton(
                  onPressed: onClose,
                  child: const Text('К сообщениям'),
                ),
                OutlinedButton(
                  onPressed: busy || binding.pending ? null : onRotate,
                  child: const Text('Обновить ключи'),
                ),
              ],
            ),
          ],
          if (phase == SecurePhase.archive)
            TextButton(
              onPressed: onClose,
              child: const Text('Вернуться в архив'),
            ),
          const SizedBox(height: 8),
          Text(
            'В этом чате доступно одно устройство с каждой стороны. '
            'При потере ключей пароль не восстановит историю.',
            style: secondary,
          ),
        ],
      ),
    );
  }
}

Future<bool> confirmDeviceRemoval(
  BuildContext context,
  DeviceBinding binding,
) async {
  if (!binding.canRemove) return false;
  final c = GrchatColors.of(context);
  return await showDialog<bool>(
        context: context,
        builder: (context) => AlertDialog(
          backgroundColor: c.surfaceElevated,
          scrollable: true,
          title: Text(
            binding.canRevoke
                ? 'Отозвать это устройство?'
                : 'Удалить местную историю?',
          ),
          content: Column(
            mainAxisSize: MainAxisSize.min,
            crossAxisAlignment: CrossAxisAlignment.start,
            children: [
              Text(
                'Этот компьютер · ID ${binding.localId}',
                style: TextStyle(color: c.textSecondary),
              ),
              const SizedBox(height: 12),
              if (binding.pending)
                Text(
                  'Есть отправка без подтверждения. Повторить её будет нельзя.',
                  style: TextStyle(color: c.warning),
                ),
              if (binding.canRevoke)
                const Text('Доставка на этот компьютер прекратится.'),
              const Text(
                'Вы потеряете местную историю и ключи этого чата. '
                'Пароль их не вернёт. У собеседника останется его копия.',
              ),
              if (binding.epoch > 0)
                const Text(
                  'Для новой переписки оба участника должны '
                  'отозвать свои регистрации и заново сверить отпечатки.',
                ),
            ],
          ),
          actions: [
            TextButton(
              autofocus: true,
              onPressed: () => Navigator.pop(context, false),
              child: const Text('Отмена'),
            ),
            TextButton(
              key: const ValueKey('secure.confirmRemoval'),
              style: TextButton.styleFrom(foregroundColor: c.danger),
              onPressed: () => Navigator.pop(context, true),
              child: Text(
                binding.canRevoke
                    ? 'Отозвать и удалить'
                    : 'Удалить с компьютера',
              ),
            ),
          ],
        ),
      ) ??
      false;
}
