import 'dart:async';
import 'dart:convert';

import 'package:flutter/material.dart';

import 'secure_call_hub.dart';

import '../app/theme.dart';

import 'package:flutter/services.dart';

import '../chat/widgets/dialogs.dart' show UniversalSearchField;
import 'device_trust.dart';
import 'device_management.dart';
import 'history_transfer_dialog.dart';
import 'secure_dm.dart';
import 'secure_call_actions.dart';
import 'secure_media_widgets.dart';

/// Open only from a named direct conversation. Never reuses the clear composer.
class SecureDmScreen extends StatelessWidget {
  const SecureDmScreen({
    super.key,
    this.peerLabel,
    this.callHub,
    this.onExit,
    this.destinations = const {},
    this.forwardRequest,
    required this.serverId,
    required this.accountId,
    required this.dmId,
    required this.request,
    this.exchangeEnabled = experimentalMlsBuild,
  });

  final String? peerLabel;
  final SecureCallHub? callHub;
  final VoidCallback? onExit;
  final Map<String, String> destinations;
  final SecureRequest? forwardRequest;
  final String serverId;
  final String accountId;
  final String dmId;
  final SecureRequest request;
  final bool exchangeEnabled;

  @override
  Widget build(BuildContext context) => _Session(
    key: ValueKey((serverId, accountId, dmId, callHub)),
    screen: this,
  );
}

class _Session extends StatefulWidget {
  const _Session({super.key, required this.screen});
  final SecureDmScreen screen;

  @override
  State<_Session> createState() => _SessionState();
}

class _SessionState extends State<_Session> with WidgetsBindingObserver {
  final _input = TextEditingController();
  final _composerFocus = FocusNode(debugLabel: 'Secure composer');
  final _tail = GlobalKey();
  final _verify = TextEditingController();
  final _query = TextEditingController();
  final _searchFocus = FocusNode(debugLabel: 'Private search');
  final _scroll = ScrollController();
  Timer? _timer;
  SecureDm? _dm;
  bool _busy = false;
  bool _checking = false;
  SecureText? _reply;
  String? _quote;
  bool _visible = true;
  String? _notice;

  @override
  void initState() {
    super.initState();
    _scroll.addListener(_scheduleRead);
    WidgetsBinding.instance.addObserver(this);
    unawaited(_open());
    if (!widget.screen.exchangeEnabled) return;
    _timer = Timer.periodic(const Duration(seconds: 8), (_) {
      if (_visible &&
          mounted &&
          !_busy &&
          !_checking &&
          ModalRoute.of(context)?.isCurrent == true &&
          _dm != null) {
        unawaited(_run((dm) => dm.sync(), quiet: true));
      }
    });
  }

  bool _readScheduled = false;
  void _scheduleRead() {
    if (_readScheduled || _dm?.unread == 0) return;
    _readScheduled = true;
    WidgetsBinding.instance.addPostFrameCallback((_) async {
      _readScheduled = false;
      final dm = _dm;
      if (!mounted ||
          dm == null ||
          dm.unread == 0 ||
          !dm.readable ||
          !TickerMode.valuesOf(context).enabled ||
          !_visible ||
          _busy ||
          _checking ||
          _query.text.isNotEmpty ||
          ModalRoute.of(context)?.isCurrent != true ||
          _tail.currentContext == null ||
          !_scroll.hasClients ||
          _scroll.position.extentAfter > 2) {
        return;
      }
      try {
        await dm.markRead(dm.revision);
        if (mounted) setState(() {});
      } catch (_) {
        if (mounted) {
          setState(() => _notice = 'Не удалось сохранить позицию чтения.');
        }
      }
    });
  }

  Future<void> _open() async {
    if (_busy) return;
    final args = widget.screen;
    setState(() => _busy = true);
    try {
      final dm =
          await (args.callHub?.acquire(
                args.dmId,
                args.peerLabel ?? 'Собеседник',
              ) ??
              SecureDm.open(
                serverId: args.serverId,
                accountId: args.accountId,
                dmId: args.dmId,
                request: args.request,
                exchangeEnabled: args.exchangeEnabled,
              ));
      if (!mounted) {
        await _release(dm, args.callHub);
        return;
      }
      _dm = dm;
    } catch (_) {
      _dm = null;
    } finally {
      if (mounted) setState(() => _busy = false);
    }
  }

  @override
  void didChangeAppLifecycleState(AppLifecycleState state) {
    if (!mounted) return;
    setState(() => _visible = state == AppLifecycleState.resumed);
    if (_visible && !_busy && _dm != null && widget.screen.exchangeEnabled) {
      unawaited(_run((dm) => dm.sync()));
    }
  }

  Future<void> _release(SecureDm dm, SecureCallHub? hub) async {
    if (hub == null) {
      await dm.close();
    } else {
      hub.release(dm);
    }
  }

  @override
  void dispose() {
    WidgetsBinding.instance.removeObserver(this);
    _timer?.cancel();
    _input.dispose();
    _composerFocus.dispose();
    _searchFocus.dispose();
    _query.dispose();
    _verify.dispose();
    _scroll.dispose();
    if (_dm != null) unawaited(_release(_dm!, widget.screen.callHub));
    super.dispose();
  }

  Future<void> _run(
    Future<void> Function(SecureDm) task, {
    bool quiet = false,
  }) async {
    if (_busy || _dm == null) return;
    final dm = _dm!;
    final before = dm.messages.lastOrNull;
    final atEnd = !_scroll.hasClients || _scroll.position.extentAfter < 48;
    setState(() {
      _busy = true;
      if (!quiet) _notice = null;
    });
    var succeeded = false;
    try {
      await task(dm);
      succeeded = true;
    } catch (_) {
      if (mounted) {
        _notice = dm.pending
            ? 'Подтверждения нет. Повторим ту же операцию при синхронизации.'
            : 'Действие не завершено. Обновите состояние переписки.';
      }
    } finally {
      if (mounted) {
        widget.screen.callHub?.revalidate(dm);
        if (dm.phase == SecurePhase.archive ||
            dm.phase == SecurePhase.localArchive ||
            dm.phase == SecurePhase.disabled) {
          _notice = null;
          _checking = false;
        }
        if (!dm.readable) _query.clear();
        if (dm.phase != SecurePhase.protected) {
          _reply = null;
          _quote = null;
        }
        if (dm.phase == SecurePhase.changed ||
            dm.phase == SecurePhase.revoked ||
            dm.phase == SecurePhase.newDevice) {
          _input.clear();
          _verify.clear();
        }
        setState(() => _busy = false);
        if (succeeded && atEnd && dm.messages.lastOrNull?.id != before?.id) {
          _toEnd();
        }
      }
    }
  }

  void _toEnd() => WidgetsBinding.instance.addPostFrameCallback((_) {
    if (mounted && _scroll.hasClients) {
      _scroll.jumpTo(_scroll.position.maxScrollExtent);
    }
  });

  Future<void> _send() async {
    final draft = _input.text;
    final text = draft.trim();
    if (text.isEmpty) return;
    if (_busy) {
      setState(
        () => _notice =
            'Идёт обмен. Отправьте черновик ещё раз после завершения.',
      );
      return;
    }
    if (utf8.encode(text).length > 4096) {
      setState(
        () => _notice = 'Сообщение слишком длинное. Разделите его на части.',
      );
      return;
    }
    final reply = _reply;
    await _run((dm) async {
      await dm.send(
        text,
        reply: reply,
        quote: _quote,
        onQueued: () {
          if (mounted && identical(_reply, reply)) {
            _reply = null;
            _quote = null;
          }
          if (mounted && _input.text == draft) _input.clear();
        },
      );
    });
    if (mounted && _notice == null) _toEnd();
  }

  void _startReply(SecureText item, [String? quote]) {
    setState(() {
      _reply = item;
      _quote = quote;
    });
    _composerFocus.requestFocus();
    _toEnd();
  }

  Future<void> _forward(SecureText item) async {
    final args = widget.screen;
    final request = args.forwardRequest;
    if (request == null || item.media != null || _busy) return;
    final target = await showDialog<String>(
      context: context,
      builder: (ctx) => SimpleDialog(
        title: const Text('Переслать в секретный чат'),
        children: [
          const Padding(
            padding: EdgeInsets.symmetric(horizontal: 24, vertical: 8),
            child: Text(
              'Отправится отдельная копия текста. Удаление оригинала не удалит копию.',
            ),
          ),
          for (final entry in args.destinations.entries)
            if (entry.key != args.dmId)
              SimpleDialogOption(
                onPressed: () => Navigator.pop(ctx, entry.key),
                child: Text(entry.value),
              ),
          SimpleDialogOption(
            onPressed: () => Navigator.pop(ctx),
            child: const Text('Отмена'),
          ),
        ],
      ),
    );
    if (!mounted ||
        target == null ||
        _busy ||
        widget.screen.accountId != args.accountId ||
        widget.screen.destinations[target] != args.destinations[target]) {
      return;
    }
    await _run((source) async {
      final other =
          await (args.callHub?.acquire(target, args.destinations[target]!) ??
              SecureDm.open(
                serverId: args.serverId,
                accountId: args.accountId,
                dmId: target,
                exchangeEnabled: args.exchangeEnabled,
                request: (type, fields) {
                  if (!mounted || fields['dm_id'] != target) {
                    throw StateError('Destination changed');
                  }
                  return request(type, fields);
                },
              ));
      try {
        if (!mounted || other.phase != SecurePhase.protected || other.pending) {
          _notice = 'Сначала проверьте устройства в выбранном чате.';
          return;
        }
        await source.forwardText(item, other);
        _notice = 'Копия отправлена в выбранный секретный чат.';
      } finally {
        await _release(other, args.callHub);
      }
    });
  }

  Future<void> _action(SecureText item, String action) async {
    if (!mounted || _busy || item.deleted) return;
    if (action == 'forward') return _forward(item);
    if (action == 'edit') {
      var value = item.text;
      final edited = await showDialog<String>(
        context: context,
        builder: (ctx) => AlertDialog(
          title: const Text('Изменить сообщение'),
          content: TextFormField(
            initialValue: value,
            onChanged: (v) => value = v,
            autofocus: true,
            autocorrect: false,
            enableSuggestions: false,
            enableIMEPersonalizedLearning: false,
            maxLines: 5,
          ),
          actions: [
            TextButton(
              onPressed: () => Navigator.pop(ctx),
              child: const Text('Отмена'),
            ),
            FilledButton(
              onPressed: () => Navigator.pop(ctx, value.trim()),
              child: const Text('Сохранить'),
            ),
          ],
        ),
      );
      if (!mounted || edited == null || value.trim() == item.text) return;
      if (edited.isEmpty || utf8.encode(edited).length > 4096) {
        setState(() => _notice = 'Введите текст до 4096 байт.');
        return;
      }
      return _run((dm) => dm.edit(item, edited));
    }
    if (action == 'delete') {
      final confirmed = await showDialog<bool>(
        context: context,
        builder: (ctx) => AlertDialog(
          title: const Text('Удалить сообщение?'),
          content: const Text(
            'Обновлённые клиенты скроют его при синхронизации. Старые версии и сохранённые копии могут оставить текст.',
          ),
          actions: [
            TextButton(
              onPressed: () => Navigator.pop(ctx),
              child: const Text('Отмена'),
            ),
            FilledButton(
              onPressed: () => Navigator.pop(ctx, true),
              child: const Text('Удалить'),
            ),
          ],
        ),
      );
      if (!mounted || confirmed != true) return;
      return _run((dm) => dm.delete(item));
    }
    if (action == 'pin') return _run((dm) => dm.setPinned(item, !item.pinned));
    if (secureReactions.contains(action)) {
      return _run(
        (dm) => dm.react(item, item.myReaction == action ? null : action),
      );
    }
  }

  Future<void> _confirmRevoke() async {
    final dm = _dm;
    if (dm == null || _busy) return;
    final binding = DeviceBinding.fromDm(dm);
    if (!await confirmDeviceRemoval(context, binding) || !mounted) return;
    if (!identical(dm, _dm) ||
        _busy ||
        !binding.canStillRemove(DeviceBinding.fromDm(dm))) {
      setState(
        () => _notice = 'Состояние изменилось. Проверьте устройство ещё раз.',
      );
      return;
    }
    _checking = false;
    await _run((d) => d.revoke());
  }

  @override
  Widget build(BuildContext context) {
    final c = GrchatColors.of(context);
    final dm = _dm;
    final phase = dm?.phase ?? SecurePhase.unsupported;
    final active = phase == SecurePhase.protected;
    final localArchive = phase == SecurePhase.localArchive;
    final archive = localArchive || phase == SecurePhase.archive;
    final disabled = localArchive || phase == SecurePhase.disabled;
    final verification = _checking || phase == SecurePhase.verify;
    if (active && !verification) _scheduleRead();
    void startSearch() {
      if ((active || archive) && !verification) {
        _searchFocus.requestFocus();
        final field = _searchFocus.context;
        if (field != null) Scrollable.ensureVisible(field, alignment: .2);
      }
    }

    return CallbackShortcuts(
      bindings: {
        const SingleActivator(LogicalKeyboardKey.keyK, control: true):
            startSearch,
        const SingleActivator(LogicalKeyboardKey.keyF, control: true):
            startSearch,
      },
      child: Scaffold(
        backgroundColor: c.bgChat,
        appBar: AppBar(
          automaticallyImplyLeading: false,
          leading: widget.screen.onExit == null
              ? null
              : IconButton(
                  tooltip: 'Вернуться к обычной переписке',
                  icon: const Icon(Icons.arrow_back_rounded),
                  onPressed: widget.screen.onExit,
                ),
          backgroundColor: c.bgChat,
          title: Column(
            crossAxisAlignment: CrossAxisAlignment.start,
            children: [
              if (_visible && widget.screen.peerLabel != null)
                Text(
                  widget.screen.peerLabel!,
                  maxLines: 1,
                  overflow: TextOverflow.ellipsis,
                  textScaler: MediaQuery.textScalerOf(context)
                      .clamp(maxScaleFactor: 1.25),
                  style: Theme.of(context).textTheme.titleMedium,
                ),
              Text(
                localArchive
                    ? 'Локальный архив'
                    : 'Секретный чат · эксперимент',
                maxLines: 1,
                overflow: TextOverflow.ellipsis,
                textScaler: MediaQuery.textScalerOf(context)
                    .clamp(maxScaleFactor: 1.25),
                style: Theme.of(context).textTheme.labelMedium,
              ),
            ],
          ),
          actions: [
            if (dm != null && dm.phase == SecurePhase.protected)
              SecureCallActions(
                key: ValueKey((dm, dm.epoch, dm.deviceId, dm.peerDevice)),
                dm: dm,
                peerLabel: widget.screen.peerLabel,
                hub: widget.screen.callHub,
                incoming: dm.callSignals,
                send: dm.sendCall,
              ),
            if (widget.screen.exchangeEnabled || dm == null)
              IconButton(
                tooltip: 'Обновить',
                onPressed: _busy
                    ? null
                    : dm == null
                    ? _open
                    : () => _run((d) => d.sync()),
                icon: const Icon(Icons.refresh_rounded),
              ),
            if (!disabled && dm != null && dm.localFingerprint != null)
              IconButton(
                tooltip: 'Проверка устройств',
                onPressed: _busy
                    ? null
                    : () => setState(() => _checking = !_checking),
                icon: const Icon(Icons.devices_rounded),
              ),
          ],
        ),
        body: Visibility(
          visible: _visible,
          maintainState: true,
          child: SafeArea(
            child: Center(
              child: ConstrainedBox(
                constraints: const BoxConstraints(maxWidth: 760),
                child: LayoutBuilder(
                  builder: (context, box) {
                    final inset = box.maxWidth < 440 ? 12.0 : 24.0;
                    final inFlow =
                        !active ||
                        verification ||
                        box.maxHeight < 360 ||
                        MediaQuery.textScalerOf(context).scale(14) > 22;
                    return Padding(
                      padding: EdgeInsets.fromLTRB(inset, 4, inset, 12),
                      child: Column(
                        children: [
                          Expanded(
                            child: ListView(
                              controller: _scroll,
                              children: [
                                if (dm == null && _busy)
                                  const LinearProgressIndicator()
                                else
                                  SecureStatusPanel(
                                    phase: phase,
                                    peerLabel: widget.screen.peerLabel,
                                    epoch: dm?.epoch ?? 0,
                                  ),
                                if (dm?.unconfirmedAtClose == true)
                                  const Padding(
                                    padding: EdgeInsets.symmetric(vertical: 8),
                                    child: Text(
                                      'Последнее действие не подтверждено до закрытия переписки. Повтора не будет.',
                                    ),
                                  ),
                                if (disabled && dm?.pending == true)
                                  const Padding(
                                    padding: EdgeInsets.symmetric(vertical: 8),
                                    child: Text(
                                      'Последняя отправка не подтверждена. Пока обмен отключён, повтора не будет.',
                                    ),
                                  ),
                                if (dm != null) ...[
                                  if (experimentalMlsBuild &&
                                      widget.screen.exchangeEnabled &&
                                      !disabled &&
                                      (verification ||
                                          phase == SecurePhase.newDevice))
                                    Align(
                                      alignment: Alignment.centerLeft,
                                      child: TextButton.icon(
                                        onPressed: _busy
                                            ? null
                                            : () => showDeviceManagement(
                                                context,
                                                serverId:
                                                    widget.screen.serverId,
                                                accountId:
                                                    widget.screen.accountId,
                                              ),
                                        icon: const Icon(
                                          Icons.devices_other_rounded,
                                          size: 18,
                                        ),
                                        label: const Text(
                                          'Устройства для групп',
                                        ),
                                      ),
                                    ),
                                  if (experimentalMlsBuild &&
                                      widget.screen.exchangeEnabled &&
                                      !disabled &&
                                      (verification ||
                                          phase == SecurePhase.newDevice))
                                    Align(
                                      alignment: Alignment.centerLeft,
                                      child: TextButton.icon(
                                        onPressed: _busy
                                            ? null
                                            : () => showHistoryTransfer(
                                                context,
                                                widget.screen.serverId,
                                                dm,
                                              ),
                                        icon: const Icon(
                                          Icons.swap_horiz_rounded,
                                          size: 18,
                                        ),
                                        label: const Text('Перенос текста'),
                                      ),
                                    ),
                                  if (phase == SecurePhase.newDevice)
                                    Align(
                                      alignment: Alignment.centerLeft,
                                      child: Padding(
                                        padding: const EdgeInsets.only(top: 16),
                                        child: FilledButton.icon(
                                          onPressed: _busy
                                              ? null
                                              : () => _run((d) => d.register()),
                                          icon: const Icon(
                                            Icons.add_moderator_outlined,
                                          ),
                                          label: Text(
                                            dm.peerDevice == null
                                                ? 'Отправить приглашение'
                                                : 'Принять приглашение',
                                          ),
                                        ),
                                      ),
                                    ),
                                  if (phase == SecurePhase.changed ||
                                      dm.localFingerprint != null &&
                                          (verification ||
                                              phase == SecurePhase.waiting ||
                                              phase == SecurePhase.inviting))
                                    _devices(dm, c),
                                  if ((active || archive) && !verification)
                                    SecureHistory(
                                      source: dm,
                                      tail: _tail,
                                      onTailLayout: _scheduleRead,
                                      onReply: !active || _busy
                                          ? null
                                          : _startReply,
                                      onQuote: !active || _busy
                                          ? null
                                          : _startReply,
                                      onAction: !active || _busy
                                          ? null
                                          : _action,
                                      canForward:
                                          widget.screen.forwardRequest !=
                                              null &&
                                          widget.screen.destinations.keys.any(
                                            (id) => id != widget.screen.dmId,
                                          ),
                                      revision: dm.revision,
                                      focusNode: _searchFocus,
                                      messages: dm.messages,
                                      query: _query,
                                    ),
                                  if ((dm.canRevoke &&
                                          ((!active && !archive) ||
                                              verification)) ||
                                      phase == SecurePhase.revoked)
                                    Align(
                                      alignment: Alignment.centerLeft,
                                      child: TextButton.icon(
                                        onPressed: _busy
                                            ? null
                                            : _confirmRevoke,
                                        style: TextButton.styleFrom(
                                          foregroundColor: c.danger,
                                        ),
                                        icon: const Icon(
                                          Icons.remove_moderator_outlined,
                                        ),
                                        label: Text(
                                          dm.canRevoke
                                              ? 'Отозвать это устройство'
                                              : 'Удалить местную историю',
                                        ),
                                      ),
                                    ),
                                  if (active && !verification && inFlow)
                                    _composer(c),
                                ],
                              ],
                            ),
                          ),
                          if (_notice != null)
                            Semantics(
                              liveRegion: true,
                              child: ConstrainedBox(
                                constraints: BoxConstraints(
                                  maxHeight: box.maxHeight * .25,
                                ),
                                child: SingleChildScrollView(
                                  padding: const EdgeInsets.symmetric(
                                    vertical: 6,
                                  ),
                                  child: Text(
                                    _notice!,
                                    style: TextStyle(color: c.warning),
                                  ),
                                ),
                              ),
                            ),
                          if (!inFlow) _composer(c),
                        ],
                      ),
                    );
                  },
                ),
              ),
            ),
          ),
        ),
      ),
    );
  }

  Widget _devices(SecureDm dm, GrchatColors c) => DeviceTrustPanel(
    binding: DeviceBinding.fromDm(dm),
    controller: _verify,
    busy: _busy,
    onVerify: (fingerprint) => _run((d) async {
      await d.verifyPeer(fingerprint);
      if (!mounted) return;
      if (d.phase == SecurePhase.verify) {
        _notice = 'Отпечатки не совпадают. Повторите проверку.';
      } else {
        _checking = false;
        _verify.clear();
      }
    }),
    onClose: () => setState(() => _checking = false),
    onRotate: () => _run((d) => d.rotate()),
  );

  Widget _composer(GrchatColors c) => Container(
    margin: const EdgeInsets.only(top: 10),
    decoration: BoxDecoration(
      color: c.surface,
      borderRadius: BorderRadius.circular(GrchatRadius.composer),
      border: Border.all(color: c.borderSubtle),
    ),
    padding: const EdgeInsets.symmetric(horizontal: 8, vertical: 4),
    child: Column(
      mainAxisSize: MainAxisSize.min,
      children: [
        if (_reply case final reply?)
          Row(
            children: [
              Icon(Icons.reply_rounded, size: 18, color: c.accent),
              const SizedBox(width: 8),
              Expanded(
                child: Text(
                  '${reply.mine ? "Вы" : widget.screen.peerLabel ?? "Собеседник"} · ${_quote ?? reply.text}',
                  overflow: TextOverflow.ellipsis,
                  maxLines: 1,
                ),
              ),
              IconButton(
                tooltip: 'Отменить ответ',
                onPressed: () => setState(() {
                  _reply = null;
                  _quote = null;
                }),
                icon: const Icon(Icons.close_rounded, size: 18),
              ),
            ],
          ),
        Row(
          children: [
            if (_dm case final dm? when dm.supportsMedia)
              SecureMediaButton(
                dm: dm,
                busy: _busy,
                run: (operation) => _run((_) => operation()),
              ),
            Expanded(
              child: TextField(
                controller: _input,
                focusNode: _composerFocus,
                autocorrect: false,
                enableSuggestions: false,
                enableIMEPersonalizedLearning: false,
                enabled: !_busy || _dm?.phase == SecurePhase.protected,
                decoration: const InputDecoration(
                  hintText: 'Защищённое сообщение',
                  border: InputBorder.none,
                ),
                textInputAction: TextInputAction.send,
                onSubmitted: (_) => _send(),
              ),
            ),
            IconButton.filled(
              tooltip: 'Отправить зашифрованное сообщение',
              onPressed: _busy ? null : _send,
              icon: _busy
                  ? const SizedBox.square(
                      dimension: 20,
                      child: CircularProgressIndicator(
                        strokeWidth: 2,
                        semanticsLabel: 'Идёт обмен',
                      ),
                    )
                  : const Icon(Icons.send_rounded),
            ),
          ],
        ),
      ],
    ),
  );
}

class SecureStatusPanel extends StatelessWidget {
  const SecureStatusPanel({
    super.key,
    required this.phase,
    required this.epoch,
    this.peerLabel,
  });
  final SecurePhase phase;
  final int epoch;
  final String? peerLabel;

  @override
  Widget build(BuildContext context) {
    final c = GrchatColors.of(context);
    final active = phase == SecurePhase.protected;
    final (label, detail) = switch (phase) {
      SecurePhase.disabled => (
        'Экспериментальный обмен отключён',
        'На этом компьютере нет сохранённой истории для просмотра.',
      ),
      SecurePhase.unsupported => (
        'Защита недоступна',
        'Проверьте поддержку клиентом и сервером. Если диалог открыт в другом окне, закройте его.',
      ),
      SecurePhase.newDevice => (
        'Отдельная защищённая история',
        'Только для тестовых данных. Обычная история останется отдельно. Сервер видит участников, время и объём обмена. Приглашение подключит этот компьютер. Затем сверьте отпечатки по другому каналу. Доступно одно устройство с каждой стороны. Пароль не восстановит ключи.',
      ),
      SecurePhase.waiting => (
        'Ожидаем второе устройство',
        'Приглашение отправлено. Собеседник сможет принять его в списке личных переписок.',
      ),
      SecurePhase.verify => (
        'Подтвердите устройство',
        'До проверки отпечатка обмен сообщениями приостановлен.',
      ),
      SecurePhase.inviting => (
        'Ждём приглашение',
        'Собеседнику нужно завершить проверку устройства.',
      ),
      SecurePhase.protected => (
        'Ключ собеседника проверен',
        'Сквозное шифрование действует только здесь. Обычная переписка остаётся отдельной.',
      ),
      SecurePhase.archive => (
        'Архив переписки',
        'Собеседник отозвал устройство. Историю можно читать и искать на этом компьютере. Отправка остановлена.',
      ),
      SecurePhase.localArchive => (
        'Только сохранённая история',
        'Экспериментальный обмен отключён. Здесь доступны уже сохранённые сообщения и локальный поиск.',
      ),
      SecurePhase.sealed => (
        'Переписка закрыта',
        'Для нового обмена второй участник должен завершить прежнюю привязку. Пароль не вернёт старые ключи.',
      ),
      SecurePhase.changed => (
        'Ключ или регистрация устройства изменились',
        'Отправка остановлена. Свяжитесь с собеседником по другому каналу и повторно зарегистрируйте устройства.',
      ),
      SecurePhase.revoked => (
        'Устройство отозвано',
        'Текущая сессия закрыта. Для продолжения потребуется новая проверка.',
      ),
      SecurePhase.unreadable => (
        'Не удалось расшифровать',
        'Нарушена целостность сообщения или локального состояния. Обновите переписку.',
      ),
      SecurePhase.disconnected => (
        'Нет подтверждения сервера',
        'Отправка приостановлена до восстановления соединения.',
      ),
    };
    return Semantics(
      liveRegion: true,
      child: Container(
        key: const ValueKey('secure.status'),
        padding: const EdgeInsets.all(GrchatSpace.x4),
        decoration: BoxDecoration(
          borderRadius: BorderRadius.circular(GrchatRadius.modal),
          color: c.surface,
          border: Border.all(color: c.borderSubtle),
        ),
        child: Column(
          crossAxisAlignment: CrossAxisAlignment.start,
          children: [
            Row(
              children: [
                Icon(
                  active ? Icons.lock_outline_rounded : Icons.shield_outlined,
                  color: active ? c.success : c.accent,
                ),
                const SizedBox(width: 10),
                Expanded(
                  child: Text(
                    label,
                    style: Theme.of(context).textTheme.titleMedium,
                  ),
                ),
              ],
            ),
            const SizedBox(height: 8),
            Text(detail, style: TextStyle(color: c.textSecondary)),
            const SizedBox(height: 8),
            if (peerLabel != null)
              Text(
                peerLabel!,
                maxLines: 2,
                overflow: TextOverflow.ellipsis,
                style: Theme.of(context).textTheme.titleSmall
                    ?.copyWith(color: c.accent),
              ),
          ],
        ),
      ),
    );
  }
}

class SecureHistory extends StatefulWidget {
  const SecureHistory({
    super.key,
    this.source,
    this.onReply,
    this.onAction,
    this.tail,
    this.onTailLayout,
    this.onQuote,
    this.canForward = false,
    this.revision = 0,
    required this.messages,
    required this.query,
    this.focusNode,
  });
  final FocusNode? focusNode;
  final SecureDm? source;
  final ValueChanged<SecureText>? onReply;
  final void Function(SecureText, String)? onAction;
  final void Function(SecureText, String)? onQuote;
  final bool canForward;
  final GlobalKey? tail;
  final VoidCallback? onTailLayout;
  final int revision;
  final List<SecureText> messages;
  final TextEditingController query;

  @override
  State<SecureHistory> createState() => _SecureHistoryState();
}

class _SecureHistoryState extends State<SecureHistory> {
  final _anchor = GlobalKey();
  int _generation = 0;
  int? _contextPosition;
  int _savedOffset = 0;

  void _showContext(int position) {
    _savedOffset = _offset;
    _contextPosition = position;
    _refresh((position - 3).clamp(0, position), contextView: true);
    if (!_loading) _reveal();
  }

  void _reveal() {
    WidgetsBinding.instance.addPostFrameCallback((_) {
      final ctx = _anchor.currentContext;
      if (mounted && ctx != null) {
        Scrollable.ensureVisible(
          ctx,
          alignment: .45,
          duration: MediaQuery.disableAnimationsOf(ctx)
              ? Duration.zero
              : const Duration(milliseconds: 220),
        );
      }
    });
  }

  Future<void> _follow(String id) async {
    final ticket = _generation;
    try {
      final index = widget.messages.indexWhere((m) => m.id == id);
      final position = index >= 0
          ? widget.messages.length - 1 - index
          : await widget.source?.positionOf(id);
      if (mounted && ticket == _generation && position != null) {
        setState(() => _showContext(position));
      }
    } catch (_) {
      if (mounted && ticket == _generation) setState(() => _error = true);
    }
  }

  Widget _quoteMenu(SecureText item, EditableTextState state) {
    final value = state.textEditingValue;
    final selection = value.selection;
    if (!selection.isValid || selection.isCollapsed || widget.onQuote == null) {
      return const SizedBox.shrink();
    }
    final fragment = selection.textInside(value.text);
    if (fragment.trim().isEmpty || fragment.length > 1024) {
      return const SizedBox.shrink();
    }
    return AdaptiveTextSelectionToolbar.buttonItems(
      anchors: state.contextMenuAnchors,
      buttonItems: [
        ContextMenuButtonItem(
          label: 'Цитировать',
          onPressed: () {
            state.hideToolbar();
            widget.onQuote?.call(item, fragment);
          },
        ),
      ],
    );
  }

  Widget _selectable(SecureText item, TextSpan span, GrchatColors colors) {
    // Windows doesn't show a selection toolbar automatically after mouse drag.
    return Actions(
      actions: {
        CopySelectionTextIntent: CallbackAction<CopySelectionTextIntent>(
          onInvoke: (_) => null,
        ),
      },
      child: Builder(
        builder: (ctx) => SelectableText.rich(
          span,
          style: TextStyle(color: colors.textPrimary),
          contextMenuBuilder: (_, state) => _quoteMenu(item, state),
          onSelectionChanged: (range, cause) {
            if (widget.onQuote == null ||
                !range.isValid ||
                range.isCollapsed ||
                cause == SelectionChangedCause.longPress) {
              return;
            }
            WidgetsBinding.instance.addPostFrameCallback((_) {
              if (!ctx.mounted) return;
              void visit(Element e) {
                if (e.widget is EditableText && e is StatefulElement) {
                  final state = e.state as EditableTextState;
                  if (state.textEditingValue.selection == range &&
                      state.widget.focusNode.hasFocus) {
                    state.showToolbar();
                  }
                } else {
                  e.visitChildren(visit);
                }
              }

              ctx.visitChildElements(visit);
            });
          },
        ),
      ),
    );
  }

  Widget _options(SecureText item) => PopupMenuButton<String>(
    tooltip: 'Действия с сообщением',
    icon: const Icon(Icons.more_horiz_rounded, size: 19),
    onSelected: (action) => widget.onAction?.call(item, action),
    itemBuilder: (ctx) => [
      PopupMenuItem(
        enabled: false,
        child: Wrap(
          children: [
            for (final emoji in secureReactions)
              IconButton(
                tooltip: item.myReaction == emoji
                    ? 'Убрать реакцию'
                    : 'Реакция $emoji',
                onPressed: () => Navigator.pop(ctx, emoji),
                icon: Text(emoji),
              ),
          ],
        ),
      ),
      PopupMenuItem(
        value: 'pin',
        child: Text(item.pinned ? 'Открепить' : 'Закрепить'),
      ),
      if (item.media == null && widget.canForward)
        const PopupMenuItem(
          value: 'forward',
          child: Text('Переслать в секретный чат'),
        ),
      if (item.mine) ...[
        const PopupMenuItem(value: 'edit', child: Text('Изменить')),
        const PopupMenuItem(value: 'delete', child: Text('Удалить')),
      ],
    ],
  );

  TextSpan _highlight(String value, String query, GrchatColors colors) {
    final hit = RegExp(
      RegExp.escape(query),
      caseSensitive: false,
    ).firstMatch(value);
    if (hit == null) return TextSpan(text: value);
    return TextSpan(
      children: [
        TextSpan(text: value.substring(0, hit.start)),
        TextSpan(
          text: hit.group(0),
          style: TextStyle(
            color: colors.accent,
            fontWeight: FontWeight.w700,
            decoration: TextDecoration.underline,
            decorationColor: colors.accent,
          ),
        ),
        TextSpan(text: value.substring(hit.end)),
      ],
    );
  }

  int _offset = 0;
  PrivateMatches? _result;
  bool _loading = false;
  bool _error = false;

  @override
  void didUpdateWidget(SecureHistory oldWidget) {
    super.didUpdateWidget(oldWidget);
    if (widget.source != oldWidget.source ||
        oldWidget.revision != widget.revision) {
      _refresh(0);
    }
  }

  void _refresh(int offset, {bool contextView = false}) {
    if (!contextView) _contextPosition = null;
    final token = ++_generation;
    final dm = widget.source;
    _result = null;
    _error = false;
    _offset = offset;
    _loading = dm != null && dm.available > dm.messages.length;
    if (!_loading) return;
    bool stale() => !mounted || token != _generation;
    unawaited(
      dm!
          .searchLocal(
            contextView ? '' : widget.query.text,
            offset: offset,
            limit: contextView ? 7 : 48,
            cancelled: stale,
          )
          .then(
            (value) {
              if (stale()) return;
              setState(() {
                _result = value;
                _loading = false;
              });
              if (contextView) _reveal();
            },
            onError: (Object _) {
              if (stale()) return;
              setState(() {
                _error = true;
                _loading = false;
              });
            },
          ),
    );
  }

  @override
  void initState() {
    super.initState();
    _refresh(0);
  }

  @override
  Widget build(BuildContext context) {
    final c = GrchatColors.of(context);
    final q = widget.query.text.trim().toLowerCase();
    final contextView = _contextPosition != null;
    final positions =
        _result?.positions ??
        [
          for (final entry in widget.messages.indexed)
            if (contextView || entry.$2.text.toLowerCase().contains(q))
              widget.messages.length - 1 - entry.$1,
        ];
    final filtered =
        _result?.items ??
        [
          for (final pos in positions)
            widget.messages[widget.messages.length - 1 - pos],
        ];
    final known = {
      for (final item in [...widget.messages, ...filtered])
        if (item.id != null) item.id!: item,
    };
    final count = _result?.matches ?? filtered.length;
    final total = widget.source?.available ?? widget.messages.length;
    final atTail =
        !_loading &&
        !_error &&
        !contextView &&
        q.isEmpty &&
        _offset == 0 &&
        filtered.isNotEmpty &&
        widget.tail != null;
    if (atTail) widget.onTailLayout?.call();
    return Column(
      crossAxisAlignment: CrossAxisAlignment.stretch,
      children: [
        const SizedBox(height: 14),
        KeyedSubtree(
          key: const ValueKey('secure.search'),
          child: UniversalSearchField.local(
            controller: widget.query,
            focusNode: widget.focusNode,
            onChanged: () => setState(() => _refresh(0)),
            suffix: q.isEmpty
                ? null
                : IconButton(
                    tooltip: 'Очистить поиск',
                    icon: const Icon(Icons.close),
                    onPressed: () => setState(() {
                      widget.query.clear();
                      _refresh(0);
                    }),
                  ),
          ),
        ),
        const SizedBox(height: 6),
        Text(
          _error
              ? 'Не удалось прочитать локальный архив. Обновите переписку.'
              : _loading
              ? 'Поиск на этом устройстве…'
              : 'Сообщений на этом устройстве · $total${contextView
                    ? " · контекст"
                    : q.isEmpty
                    ? ""
                    : " · найдено $count"}',
          style: Theme.of(context).textTheme.bodySmall
              ?.copyWith(color: c.textMuted),
        ),
        if (_loading) const LinearProgressIndicator(),
        if (contextView)
          Align(
            alignment: Alignment.centerLeft,
            child: TextButton.icon(
              onPressed: () => setState(() => _refresh(_savedOffset)),
              icon: const Icon(Icons.arrow_back_rounded),
              label: const Text('К результатам поиска'),
            ),
          ),
        if (!contextView && _result != null && count > 48)
          Wrap(
            spacing: 12,
            crossAxisAlignment: WrapCrossAlignment.center,
            children: [
              TextButton(
                onPressed: _offset + 48 < count
                    ? () => setState(() => _refresh(_offset + 48))
                    : null,
                child: const Text('Раньше'),
              ),
              Text('${_offset + 1}–${_offset + filtered.length} от конца'),
              TextButton(
                onPressed: _offset >= 48
                    ? () => setState(() => _refresh(_offset - 48))
                    : null,
                child: const Text('Позже'),
              ),
            ],
          ),
        if (!_loading && !_error && filtered.isEmpty)
          Padding(
            padding: const EdgeInsets.symmetric(vertical: 32),
            child: Text(
              q.isEmpty ? 'Начните защищённую переписку' : 'Совпадений нет',
              textAlign: TextAlign.center,
            ),
          ),
        if (!_loading && !_error)
          for (final (index, m) in filtered.indexed)
            Align(
              key: positions[index] == _contextPosition
                  ? _anchor
                  : ValueKey((m.id, positions[index])),
              alignment: m.mine ? Alignment.centerRight : Alignment.centerLeft,
              child: Container(
                constraints: const BoxConstraints(maxWidth: 540),
                margin: const EdgeInsets.only(top: 8),
                padding: const EdgeInsets.symmetric(
                  horizontal: 14,
                  vertical: 10,
                ),
                decoration: BoxDecoration(
                  color: m.mine ? c.accentMuted : c.surface,
                  border: positions[index] == _contextPosition
                      ? Border.all(color: c.accent)
                      : null,
                  borderRadius: BorderRadius.circular(GrchatRadius.composer),
                ),
                child: q.isEmpty || contextView
                    ? Column(
                        mainAxisSize: MainAxisSize.min,
                        crossAxisAlignment: CrossAxisAlignment.start,
                        children: [
                          if (m.pinned ||
                              m.edited ||
                              !m.mine &&
                                  !m.deleted &&
                                  m.seq > (widget.source?.readThrough ?? m.seq))
                            Text(
                              [
                                if (m.pinned) 'Закреплено',
                                if (m.edited) 'Изменено',
                                if (!m.mine &&
                                    m.seq >
                                        (widget.source?.readThrough ?? m.seq))
                                  'Новое',
                              ].join(' · '),
                              style: Theme.of(context).textTheme.labelSmall
                                  ?.copyWith(color: c.accent),
                            ),
                          if (m.replyTo != null)
                            TextButton(
                              onPressed: () => _follow(m.replyTo!),
                              child: Text(
                                '↳ ${m.preview(known[m.replyTo])}',
                                maxLines: 2,
                                overflow: TextOverflow.ellipsis,
                                style: TextStyle(color: c.accent),
                              ),
                            ),
                          if (m.deleted)
                            Text(
                              'Сообщение удалено',
                              style: TextStyle(color: c.textSecondary),
                            )
                          else
                            Row(
                              mainAxisSize: MainAxisSize.min,
                              children: [
                                Flexible(
                                  child: _selectable(
                                    m,
                                    TextSpan(text: m.text),
                                    c,
                                  ),
                                ),
                                if (m.id != null && widget.onReply != null)
                                  IconButton(
                                    tooltip: 'Ответить в защищённом режиме',
                                    onPressed: () => widget.onReply!(m),
                                    icon: Icon(
                                      Icons.reply_rounded,
                                      size: 17,
                                      color: c.textSecondary,
                                    ),
                                  ),
                                if (m.id != null && widget.onAction != null)
                                  _options(m),
                              ],
                            ),
                          if (!m.deleted && m.media != null)
                            SecureMediaGallery(
                              key: ValueKey(m.id),
                              dm: widget.source,
                              message: m,
                            ),
                          if (m.myReaction != null || m.peerReaction != null)
                            Wrap(
                              spacing: 8,
                              children: [
                                if (m.myReaction != null)
                                  Text('Вы · ${m.myReaction}'),
                                if (m.peerReaction != null)
                                  Text('Собеседник · ${m.peerReaction}'),
                              ],
                            ),
                        ],
                      )
                    : Row(
                        mainAxisSize: MainAxisSize.min,
                        children: [
                          Flexible(
                            child: _selectable(m, _highlight(m.text, q, c), c),
                          ),
                          IconButton(
                            tooltip: 'Показать в переписке',
                            icon: const Icon(Icons.shortcut_rounded, size: 19),
                            onPressed: () =>
                                setState(() => _showContext(positions[index])),
                          ),
                        ],
                      ),
              ),
            ),
        if (atTail) SizedBox(key: widget.tail, height: 1),
      ],
    );
  }
}
