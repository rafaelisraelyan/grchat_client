import 'dart:async';

import 'package:flutter/material.dart';

import 'device_directory_store.dart';
import 'history_transfer.dart';
import 'secure_dm.dart';

class HistoryTransferDialog extends StatefulWidget {
  const HistoryTransferDialog({
    super.key,
    required this.open,
    required this.history,
  });
  final Future<HistoryTransfer> Function() open;
  final List<SecureText> Function() history;
  @override
  State<HistoryTransferDialog> createState() => _TransferState();
}

class _TransferState extends State<HistoryTransferDialog>
    with WidgetsBindingObserver {
  final _wire = TextEditingController();
  final _check = TextEditingController();
  HistoryTransfer? _transfer;
  String? _copy, _fingerprint, _error;
  List<SecureText>? _received;
  bool _confirm = false;
  bool _busy = true;
  bool _hidden = false;
  late Future<void> _work;

  @override
  void initState() {
    super.initState();
    WidgetsBinding.instance.addObserver(this);
    _work = _run(() async {
      final transfer = _transfer = await widget.open();
      if (mounted && !transfer.sending) _copy = await transfer.invite();
    });
  }

  Future<void> _run(Future<void> Function() body) async {
    try {
      await body();
    } catch (_) {
      _error = 'Нужны два действующих устройства одного аккаунта и одинаковый проверенный каталог. Сверьте коды и начните заново.';
    } finally {
      if (mounted) setState(() => _busy = false);
    }
  }

  @override
  void didChangeAppLifecycleState(AppLifecycleState state) {
    if (mounted) setState(() => _hidden = state != AppLifecycleState.resumed);
  }

  @override
  void dispose() {
    WidgetsBinding.instance.removeObserver(this);
    _wire.dispose();
    _check.dispose();
    unawaited(
      _work.then((_) async {
        try {
          await _transfer?.close();
        } catch (_) {
          debugPrint('MLS transfer cleanup failed');
        }
      }),
    );
    super.dispose();
  }

  void _apply() {
    if (_busy || !_confirm || _hidden) return;
    final transfer = _transfer!;
    final wire = _wire.text.trim();
    final fingerprint = _check.text.trim().toUpperCase();
    setState(() => _busy = true);
    _work = _run(() async {
      if (transfer.sending) {
        final result = await transfer.seal(
          invitation: wire,
          checkedTarget: fingerprint,
          messages: HistoryTransfer.available(widget.history()),
          authorized: _confirm,
        );
        _copy = result.wire;
        _fingerprint = result.fingerprint;
      } else {
        _received = await transfer.receive(
          wire,
          checkedFingerprint: fingerprint,
        );
        _copy = null;
      }
    });
  }

  @override
  Widget build(BuildContext context) {
    final source = _transfer?.sending == true;
    final count = source
        ? HistoryTransfer.available(widget.history()).length
        : 0;
    return AlertDialog(
      scrollable: true,
      title: const Text('Копия текста'),
      content: SizedBox(
        width: 420,
        child: _hidden
            ? const Text('Содержимое скрыто')
            : Column(
                crossAxisAlignment: CrossAxisAlignment.stretch,
                mainAxisSize: MainAxisSize.min,
                children: [
                  const Text(
                    'Research · Только для двух проверенных устройств. До 20 последних текстов из открытой истории, без файлов. Копия доступна до закрытия окна.',
                  ),
                  const SizedBox(height: 12),
                  if (_busy)
                    const LinearProgressIndicator()
                  else if (_error != null)
                    Text(_error!)
                  else if (_received != null) ...[
                    const Text('Полученная копия · только чтение'),
                    for (final item in _received!)
                      ListTile(
                        contentPadding: EdgeInsets.zero,
                        title: Text(item.mine ? 'Вы' : 'Собеседник'),
                        subtitle: Text(item.text),
                      ),
                  ] else ...[
                    if (_copy != null) ...[
                      Text(
                        source
                            ? 'Передайте зашифрованную копию на второе устройство.'
                            : 'Передайте этот запрос на основное устройство. Оставьте окно открытым.',
                      ),
                      SelectableText(_copy!, maxLines: 3),
                    ],
                    if (_fingerprint != null) ...[
                      const Text(
                        'Отдельно сверьте этот отпечаток на втором устройстве.',
                      ),
                      SelectableText(_fingerprint!),
                    ] else ...[
                      TextField(
                        controller: _wire,
                        autocorrect: false,
                        enableSuggestions: false,
                        maxLines: 2,
                        decoration: InputDecoration(
                          labelText: source
                              ? 'Запрос второго устройства'
                              : 'Зашифрованная копия',
                        ),
                      ),
                      TextField(
                        controller: _check,
                        autocorrect: false,
                        enableSuggestions: false,
                        decoration: InputDecoration(
                          labelText: source
                              ? 'Отпечаток второго устройства'
                              : 'Отпечаток с основного устройства',
                        ),
                      ),
                      CheckboxListTile(
                        contentPadding: EdgeInsets.zero,
                        value: _confirm,
                        title: Text(
                          source
                              ? 'Разрешаю передачу текста из этого чата. Доступно сообщений при открытии окна — $count.'
                              : 'Сверил отпечаток отдельно. Хочу открыть копию.',
                        ),
                        onChanged: (v) => setState(() => _confirm = v == true),
                      ),
                      FilledButton(
                        onPressed: _confirm && (!source || count > 0)
                            ? _apply
                            : null,
                        child: Text(source ? 'Зашифровать' : 'Открыть копию'),
                      ),
                    ],
                  ],
                ],
              ),
      ),
      actions: [
        TextButton(
          onPressed: () => Navigator.pop(context),
          child: const Text('Закрыть'),
        ),
      ],
    );
  }
}

Future<void> showHistoryTransfer(
  BuildContext context,
  String serverId,
  SecureDm dm,
) async {
  if (!experimentalMlsBuild) return;
  final excerpt = HistoryTransfer.available(dm.messages);
  await showDialog<void>(
    context: context,
    builder: (_) => HistoryTransferDialog(
      open: () async => HistoryTransfer.open(
        await DeviceDirectoryStore.open(
          serverId: serverId,
          accountId: dm.accountId,
        ),
        dm.dmId,
      ),
      history: () {
        final now = HistoryTransfer.available(dm.messages);
        if (now.length != excerpt.length ||
            now.indexed.any(
              (e) =>
                  e.$2.mine != excerpt[e.$1].mine ||
                  e.$2.text != excerpt[e.$1].text,
            )) {
          return const [];
        }
        return excerpt;
      },
    ),
  );
}
