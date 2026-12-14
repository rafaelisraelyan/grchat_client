import 'dart:async';
import 'dart:convert';

import 'package:flutter/material.dart';

import '../app/theme.dart';

import 'package:flutter/services.dart';

import '../chat/widgets/dialogs.dart' show UniversalSearchField;
import 'secure_dm.dart';

/// Open only from a named direct conversation. Never reuses the clear composer.
class SecureDmScreen extends StatelessWidget {
  const SecureDmScreen({
    super.key,
    this.peerLabel,
    this.onExit,
    required this.serverId,
    required this.accountId,
    required this.dmId,
    required this.request,
    this.exchangeEnabled = experimentalMlsBuild,
  });

  final String? peerLabel;
  final VoidCallback? onExit;
  final String serverId;
  final String accountId;
  final String dmId;
  final SecureRequest request;
  final bool exchangeEnabled;

  @override
  Widget build(BuildContext context) =>
      _Session(key: ValueKey((serverId, accountId, dmId)), screen: this);
}

class _Session extends StatefulWidget {
  const _Session({super.key, required this.screen});
  final SecureDmScreen screen;

  @override
  State<_Session> createState() => _SessionState();
}

class _SessionState extends State<_Session> with WidgetsBindingObserver {
  final _input = TextEditingController();
  final _verify = TextEditingController();
  final _query = TextEditingController();
  final _searchFocus = FocusNode(debugLabel: 'Private search');
  final _scroll = ScrollController();
  Timer? _timer;
  SecureDm? _dm;
  bool _busy = false;
  bool _checking = false;
  SecureText? _reply;
  bool _visible = true;
  String? _notice;

  @override
  void initState() {
    super.initState();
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

  Future<void> _open() async {
    if (_busy) return;
    final args = widget.screen;
    setState(() => _busy = true);
    try {
      final dm = await SecureDm.open(
        serverId: args.serverId,
        accountId: args.accountId,
        dmId: args.dmId,
        request: args.request,
        exchangeEnabled: args.exchangeEnabled,
      );
      if (!mounted) {
        await dm.close();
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

  @override
  void dispose() {
    WidgetsBinding.instance.removeObserver(this);
    _timer?.cancel();
    _input.dispose();
    _searchFocus.dispose();
    _query.dispose();
    _verify.dispose();
    _scroll.dispose();
    unawaited(_dm?.close());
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
    _busy = true;
    if (!quiet) setState(() => _notice = null);
    try {
      await task(dm);
    } catch (_) {
      if (mounted) {
        _notice = dm.pending
            ? 'Подтверждения нет. Повторим ту же операцию при синхронизации.'
            : 'Действие не завершено. Обновите состояние переписки.';
      }
    } finally {
      if (mounted) {
        if (dm.phase == SecurePhase.archive ||
            dm.phase == SecurePhase.localArchive ||
            dm.phase == SecurePhase.disabled) {
          _notice = null;
          _checking = false;
        }
        if (!dm.readable) _query.clear();
        if (dm.phase != SecurePhase.protected) _reply = null;
        if (dm.phase == SecurePhase.changed ||
            dm.phase == SecurePhase.revoked ||
            dm.phase == SecurePhase.newDevice) {
          _input.clear();
          _verify.clear();
        }
        setState(() => _busy = false);
        if (atEnd && dm.messages.lastOrNull != before) _toEnd();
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
    if (text.isEmpty || _busy) return;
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
        onQueued: () {
          if (mounted && identical(_reply, reply)) _reply = null;
          if (mounted && _input.text == draft) _input.clear();
        },
      );
    });
    if (mounted) _toEnd();
  }

  Future<void> _confirmRevoke() async {
    final accepted = await showDialog<bool>(
      context: context,
      builder: (context) => AlertDialog(
        title: const Text('Отозвать это устройство?'),
        content: const Text(
          'Вы потеряете доступ к местной истории и ключам этой переписки. '
          'У собеседника сохранится уже доступная история. Для нового обмена ему тоже нужно будет '
          'отозвать своё устройство. Затем вы сможете заново сверить отпечатки.',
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
    if (mounted && accepted == true) {
      _checking = false;
      await _run((dm) => dm.revoke());
    }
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
          title: Text(
            localArchive ? 'Локальный архив' : 'Секретный чат · эксперимент',
            maxLines: 1,
            overflow: TextOverflow.ellipsis,
          ),
          actions: [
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
        body: !_visible
            ? const SizedBox.shrink()
            : SafeArea(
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
                                        padding: EdgeInsets.symmetric(
                                          vertical: 8,
                                        ),
                                        child: Text(
                                          'Последнее действие не подтверждено до закрытия переписки. Повтора не будет.',
                                        ),
                                      ),
                                    if (disabled && dm?.pending == true)
                                      const Padding(
                                        padding: EdgeInsets.symmetric(
                                          vertical: 8,
                                        ),
                                        child: Text(
                                          'Последняя отправка не подтверждена. Пока обмен отключён, повтора не будет.',
                                        ),
                                      ),
                                    if (_notice != null)
                                      Padding(
                                        padding: const EdgeInsets.symmetric(
                                          vertical: 8,
                                        ),
                                        child: Text(
                                          _notice!,
                                          style: TextStyle(color: c.warning),
                                        ),
                                      ),
                                    if (dm != null) ...[
                                      if (phase == SecurePhase.newDevice)
                                        Align(
                                          alignment: Alignment.centerLeft,
                                          child: Padding(
                                            padding: const EdgeInsets.only(
                                              top: 16,
                                            ),
                                            child: FilledButton.icon(
                                              onPressed: _busy
                                                  ? null
                                                  : () => _run(
                                                      (d) => d.register(),
                                                    ),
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
                                      if (dm.localFingerprint != null &&
                                          (verification ||
                                              phase == SecurePhase.waiting ||
                                              phase == SecurePhase.inviting))
                                        _devices(dm, c),
                                      if ((active || archive) && !verification)
                                        SecureHistory(
                                          source: dm,
                                          onReply: !active || _busy
                                              ? null
                                              : (item) {
                                                  setState(() => _reply = item);
                                                  _toEnd();
                                                },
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
                                            label: const Text(
                                              'Отозвать это устройство',
                                            ),
                                          ),
                                        ),
                                      if (active && !verification && inFlow)
                                        _composer(c),
                                    ],
                                  ],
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
    );
  }

  Widget _devices(SecureDm dm, GrchatColors c) => Padding(
    padding: const EdgeInsets.symmetric(vertical: 16),
    child: Column(
      crossAxisAlignment: CrossAxisAlignment.stretch,
      children: [
        Text(
          'Это устройство · ваш отпечаток',
          style: Theme.of(context).textTheme.titleMedium,
        ),
        const SizedBox(height: 8),
        SelectableText(
          dm.localFingerprint!
              .replaceAllMapped(RegExp(r'.{8}'), (m) => '${m[0]} ')
              .trim(),
          key: const ValueKey('secure.fingerprint'),
          style: TextStyle(
            fontFamily: 'Consolas',
            fontSize: 16,
            color: c.accent,
          ),
        ),
        const SizedBox(height: 10),
        const Text(
          'Сравните полные отпечатки лично или по другому доверенному каналу. '
          'Передайте собеседнику свой и получите его отпечаток.',
        ),
        if (dm.phase == SecurePhase.verify) ...[
          const SizedBox(height: 14),
          TextField(
            controller: _verify,
            maxLines: 3,
            minLines: 1,
            autocorrect: false,
            enableSuggestions: false,
            enableIMEPersonalizedLearning: false,
            decoration: const InputDecoration(
              labelText: 'Отпечаток собеседника',
              hintText: '64 символа, можно с пробелами',
            ),
          ),
          const SizedBox(height: 12),
          Align(
            alignment: Alignment.centerLeft,
            child: FilledButton(
              key: const ValueKey('secure.verify'),
              style: FilledButton.styleFrom(minimumSize: const Size(160, 50)),
              onPressed: _busy
                  ? null
                  : () => _run((d) async {
                      final fingerprint = _verify.text;
                      await d.verifyPeer(fingerprint);
                      if (!mounted) return;
                      if (d.phase == SecurePhase.verify) {
                        _notice = 'Отпечатки не совпадают. Повторите проверку.';
                      } else {
                        _checking = false;
                        _verify.clear();
                      }
                    }),
              child: const Text('Сверить и подтвердить'),
            ),
          ),
        ],
        if (dm.phase == SecurePhase.protected) ...[
          const SizedBox(height: 16),
          Text(
            'Подтверждённое устройство собеседника',
            style: Theme.of(context).textTheme.titleMedium,
          ),
          SelectableText(
            dm.peerFingerprint!
                .replaceAllMapped(RegExp(r'.{8}'), (m) => '${m[0]} ')
                .trim(),
            style: TextStyle(fontFamily: 'Consolas', color: c.textSecondary),
          ),
          Wrap(
            spacing: 8,
            runSpacing: 8,
            children: [
              TextButton(
                onPressed: () => setState(() => _checking = false),
                child: const Text('К сообщениям'),
              ),
              OutlinedButton(
                onPressed: _busy ? null : () => _run((d) => d.rotate()),
                child: const Text('Обновить ключи'),
              ),
            ],
          ),
        ],
      ],
    ),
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
                  reply.text,
                  overflow: TextOverflow.ellipsis,
                  maxLines: 1,
                ),
              ),
              IconButton(
                tooltip: 'Отменить ответ',
                onPressed: () => setState(() => _reply = null),
                icon: const Icon(Icons.close_rounded, size: 18),
              ),
            ],
          ),
        Row(
          children: [
            Expanded(
              child: TextField(
                controller: _input,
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
              icon: const Icon(Icons.send_rounded),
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
        'Ключ устройства изменился',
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
    this.revision = 0,
    required this.messages,
    required this.query,
    this.focusNode,
  });
  final FocusNode? focusNode;
  final SecureDm? source;
  final ValueChanged<SecureText>? onReply;
  final int revision;
  final List<SecureText> messages;
  final TextEditingController query;

  @override
  State<SecureHistory> createState() => _SecureHistoryState();
}

class _SecureHistoryState extends State<SecureHistory> {
  int _generation = 0;
  int? _contextPosition;
  int _savedOffset = 0;

  void _showContext(int position) {
    _savedOffset = _offset;
    _contextPosition = position;
    _refresh((position - 3).clamp(0, position), contextView: true);
  }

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
                          if (m.replyTo != null)
                            Padding(
                              padding: const EdgeInsets.only(bottom: 5),
                              child: Text(
                                '↳ ${known[m.replyTo]?.text ?? "Исходное сообщение вне страницы"}',
                                maxLines: 1,
                                overflow: TextOverflow.ellipsis,
                                style: TextStyle(color: c.accent),
                              ),
                            ),
                          Row(
                            mainAxisSize: MainAxisSize.min,
                            children: [
                              Flexible(
                                child: SelectableText(
                                  m.text,
                                  style: TextStyle(color: c.textPrimary),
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
                            ],
                          ),
                        ],
                      )
                    : Row(
                        mainAxisSize: MainAxisSize.min,
                        children: [
                          Flexible(
                            child: SelectableText.rich(
                              _highlight(m.text, q, c),
                              style: TextStyle(color: c.textPrimary),
                            ),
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
      ],
    );
  }
}
