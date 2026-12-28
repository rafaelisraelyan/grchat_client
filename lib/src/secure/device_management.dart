import 'package:flutter/material.dart';

import 'device_directory.dart';
import 'device_directory_store.dart';
import 'secure_dm.dart';

/// Public requests and signed directory snapshots travel out of band. No
/// display or routing of signing secrets. Kept off in ordinary builds.
Future<void> showDeviceManagement(
  BuildContext context, {
  required String serverId,
  required String accountId,
}) async {
  if (!experimentalMlsBuild) return;
  await showDialog<void>(
    context: context,
    builder: (_) => DeviceManagementDialog(
      open: () =>
          DeviceDirectoryStore.open(serverId: serverId, accountId: accountId),
    ),
  );
}

class DeviceManagementDialog extends StatefulWidget {
  const DeviceManagementDialog({super.key, required this.open});
  final Future<DeviceDirectoryStore> Function() open;
  @override
  State<DeviceManagementDialog> createState() => _DeviceManagementState();
}

class _DeviceManagementState extends State<DeviceManagementDialog> {
  DeviceDirectoryStore? _store;
  DeviceEnrollment? _request;
  DeviceDirectory? _directory;
  final _wire = TextEditingController();
  final _fingerprint = TextEditingController();
  final _head = TextEditingController();
  bool _busy = false;
  bool _error = false;

  @override
  void initState() {
    super.initState();
    _run(() async {
      _store = await widget.open();
    });
  }

  @override
  void dispose() {
    _wire.dispose();
    _fingerprint.dispose();
    _head.dispose();
    super.dispose();
  }

  Future<void> _run(Future<void> Function() task) async {
    if (_busy) return;
    setState(() {
      _busy = true;
      _error = false;
    });
    try {
      await task();
      if (!mounted) return;
      _wire.clear();
      _fingerprint.clear();
      _head.clear();
      final store = _store!;
      final directory = await store.load();
      final request =
          directory?.active.containsKey(store.localDeviceId) == true ||
              directory?.retired(store.localDeviceId) == true
          ? null
          : await store.request();
      _directory = directory;
      _request = request;
    } catch (_) {
      _error = true;
    } finally {
      if (mounted) {
        setState(() {
          _busy = false;
        });
      }
    }
  }

  Future<bool> _confirm(String title, String detail, String action) async =>
      await showDialog<bool>(
        context: context,
        builder: (ctx) => AlertDialog(
          constraints: const BoxConstraints(maxWidth: 478),
          scrollable: true,
          title: Text(title),
          content: Text(detail),
          actions: [
            TextButton(
              autofocus: true,
              onPressed: () => Navigator.pop(ctx, false),
              child: const Text('Отмена'),
            ),
            FilledButton(
              onPressed: () => Navigator.pop(ctx, true),
              child: Text(action),
            ),
          ],
        ),
      ) ??
      false;

  Widget _public(String label, String value) => Padding(
    padding: const EdgeInsets.only(bottom: 10),
    child: Column(
      crossAxisAlignment: CrossAxisAlignment.start,
      children: [
        Text(label, style: Theme.of(context).textTheme.labelLarge),
        SelectableText(
          value,
          style: const TextStyle(fontFamily: 'Consolas', fontSize: 13),
        ),
      ],
    ),
  );

  Widget _field(String label, TextEditingController input, int limit) =>
      Padding(
        padding: const EdgeInsets.only(top: 10),
        child: TextField(
          controller: input,
          enabled: !_busy,
          minLines: 1,
          maxLines: 3,
          enableSuggestions: false,
          autocorrect: false,
          enableIMEPersonalizedLearning: false,
          maxLength: limit,
          decoration: InputDecoration(labelText: label, counterText: ''),
        ),
      );

  @override
  Widget build(BuildContext context) {
    final store = _store;
    final dir = _directory;
    final first = dir != null && dir.primary.deviceId == store?.localDeviceId;
    final request = _request;
    return AlertDialog(
      scrollable: true,
      title: const Text('Доверенные устройства'),
      content: SizedBox(
        width: 430,
        child: Column(
          crossAxisAlignment: CrossAxisAlignment.stretch,
          mainAxisSize: MainAxisSize.min,
          children: [
            const Text(
              'Исследовательский режим для групп. Каталог обновляется вручную. '
              'Доступ к личным архивам не предоставляется.',
            ),
            const SizedBox(height: 10),
            if (_busy) const LinearProgressIndicator(),
            if (_error)
              Semantics(
                liveRegion: true,
                child: Text(
                  'Не удалось проверить данные. Обновите список, сверьте отпечаток и версию.',
                  style: TextStyle(color: Theme.of(context).colorScheme.error),
                ),
              ),
            if (store != null && !_busy && !_error) ...[
              if (dir != null) ...[
                if (dir.retired(store.localDeviceId))
                  const Text(
                    'Этот компьютер отозван. Вход в группы недоступен.',
                  ),
                Text(
                  'Устройства (${dir.active.length}) · Версия ${dir.revision}',
                ),
                for (final entry in dir.active.values)
                  ExpansionTile(
                    tilePadding: EdgeInsets.zero,
                    title: Text(
                      entry.deviceId == store.localDeviceId
                          ? 'Этот компьютер${first ? ' · основной' : ''}'
                          : entry.deviceId == dir.primary.deviceId
                          ? 'Основное устройство'
                          : 'Устройство ${entry.deviceId.substring(0, entry.deviceId.length.clamp(0, 8))}',
                    ),
                    children: [
                      _public('Идентификатор', entry.deviceId),
                      _public('Отпечаток', entry.fingerprint),
                      if (first && entry.deviceId != store.localDeviceId)
                        TextButton(
                          onPressed: () async {
                            if (await _confirm(
                                  'Отозвать устройство?',
                                  '${entry.deviceId}\nОбновите каталог на других компьютерах. '
                                      'Для исключения из действующей группы требуется смена состава MLS.',
                                  'Отозвать',
                                ) &&
                                mounted) {
                              await _run(() async {
                                await store.revoke(
                                  entry,
                                  expectedHead: dir.head,
                                );
                              });
                            }
                          },
                          child: const Text('Отозвать устройство'),
                        ),
                    ],
                  ),
                if (first)
                  ExpansionTile(
                    tilePadding: EdgeInsets.zero,
                    title: const Text('Передать публичный каталог'),
                    children: [
                      _public(
                        'Отпечаток основного устройства',
                        dir.primary.fingerprint,
                      ),
                      _public('Контрольная сумма версии', dir.head),
                      _public('Каталог с подписями', dir.encoded),
                    ],
                  ),
              ],
              if (request != null && dir == null)
                OutlinedButton(
                  onPressed: () async {
                    if (await _confirm(
                          'Сделать этот компьютер основным?',
                          'Только он сможет подтверждать другие устройства. Если основной компьютер уже есть, загрузите его каталог. '
                              'Пароль не восстанавливает ключи.',
                          'Сделать основным',
                        ) &&
                        mounted) {
                      await _run(() async {
                        await store.makePrimary(request);
                      });
                    }
                  },
                  child: const Text('Назначить основной компьютер'),
                ),
              if (request != null && dir != null)
                ExpansionTile(
                  title: const Text('Запрос на подтверждение'),
                  tilePadding: EdgeInsets.zero,
                  children: [
                    const Text(
                      'Передайте запрос основному компьютеру. После подтверждения снова загрузите каталог.',
                    ),
                    _public('Отпечаток запроса', request.fingerprint),
                    _public('Публичный запрос', request.encoded),
                  ],
                ),
              const Divider(),
              Text(
                first
                    ? 'Добавить устройство'
                    : 'Загрузить каталог основного компьютера',
                style: Theme.of(context).textTheme.titleSmall,
              ),
              const Text(
                'Сверьте все 64 знака лично или по другому доверенному каналу.',
              ),
              _field(
                first ? 'Публичный запрос' : 'Каталог с подписями',
                _wire,
                first ? 4096 : 1048576,
              ),
              _field(
                first ? 'Отпечаток запроса' : 'Отпечаток основного устройства',
                _fingerprint,
                160,
              ),
              if (!first) _field('Контрольная сумма версии', _head, 160),
              const SizedBox(height: 10),
              ListenableBuilder(
                listenable: Listenable.merge([
                  _wire,
                  _fingerprint,
                  if (!first) _head,
                ]),
                builder: (context, child) {
                  final ready =
                      !_busy &&
                      _wire.text.trim().isNotEmpty &&
                      _fingerprint.text.trim().isNotEmpty &&
                      (first || _head.text.trim().isNotEmpty);
                  return FilledButton(
                    onPressed: !ready
                        ? null
                        : () => _run(() async {
                            if (first) {
                              await store.approve(
                                _wire.text.trim(),
                                expectedHead: dir.head,
                                checkedFingerprint: _fingerprint.text,
                              );
                            } else {
                              await store.importDirectory(
                                _wire.text.trim(),
                                expectedHead: dir?.head,
                                checkedFingerprint: _fingerprint.text,
                                checkedHead: _head.text,
                              );
                            }
                          }),
                    child: child,
                  );
                },
                child: Text(
                  first ? 'Сверить и добавить' : 'Сверить и загрузить',
                ),
              ),
            ],
          ],
        ),
      ),
      actions: [
        if (_error && !_busy)
          TextButton(
            onPressed: () => _run(() async {
              _store = await widget.open();
            }),
            child: const Text('Обновить список'),
          ),
        TextButton(
          onPressed: () => Navigator.pop(context),
          child: const Text('Закрыть'),
        ),
      ],
    );
  }
}
