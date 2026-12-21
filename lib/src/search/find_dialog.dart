import 'package:flutter/material.dart';
import 'package:flutter/services.dart';

import '../widgets/action_hints.dart';
import '../widgets/avatar.dart';
import '../widgets/toast.dart';
import 'search_address.dart';
import 'search_results.dart';

/// Backend half of the unified find dialog. Separated for tests.
abstract class FindSearchApi {
  Future<ServerHit> findServer(String alias);
  Future<ChannelHit> findChannel(String alias);
  Future<({String userId, String nick})> findUser(String nick);
}

/// Unified GRChat find: Канал / Сервер / Бот / Пользователь.
///
/// The type prefix (`channel/` …) is a non-editable leading token; the user
/// edits only the identifier. Pasting a full `server/CODE` address switches
/// the type automatically. `bot` stays present but inactive until Bot API.
class FindDialog extends StatefulWidget {
  const FindDialog({
    super.key,
    this.initialType = SearchTargetType.channel,
    this.initialQuery = '',
    this.communityOnly = false,
    required this.search,
    required this.onOpenServer,
    required this.onOpenChannel,
    required this.onWriteUser,
    required this.onJoinServer,
    required this.onSubscribeChannel,
  });

  final SearchTargetType initialType;
  final String initialQuery;
  final bool communityOnly;
  final FindSearchApi search;
  final Future<void> Function(ServerHit hit) onOpenServer;
  final Future<void> Function(ChannelHit hit) onOpenChannel;
  final Future<void> Function(String nick) onWriteUser;
  final Future<void> Function(ServerHit hit) onJoinServer;
  final Future<void> Function(ChannelHit hit) onSubscribeChannel;

  @override
  State<FindDialog> createState() => FindDialogState();
}

/// Public for widget tests.
class FindDialogState extends State<FindDialog> {
  late SearchTargetType _type = widget.communityOnly
      ? SearchTargetType.server
      : widget.initialType;
  late final _query = TextEditingController(text: widget.initialQuery);
  bool _loading = false;
  String? _error;
  ServerHit? _server;
  ChannelHit? _channel;
  String? _userNick;
  bool _pasting = false;

  @override
  void dispose() {
    _query.dispose();
    super.dispose();
  }

  String get _placeholder => switch (_type) {
    SearchTargetType.channel => 'Код канала',
    SearchTargetType.server => 'Код сервера',
    SearchTargetType.bot => 'Код бота',
    SearchTargetType.user => 'Никнейм',
  };

  void _setType(SearchTargetType t) {
    if (_type == t) return;
    setState(() {
      _type = t;
      _error = null;
      _server = null;
      _channel = null;
      _userNick = null;
    });
  }

  void _onChanged(String v) {
    if (_pasting) return;
    // Smart paste: a full address switches the type automatically.
    if (v.contains('/')) {
      final p = parseSearchAddress(v);
      if (p != null) {
        if (widget.communityOnly && p.type != SearchTargetType.server) return;
        _pasting = true;
        setState(() {
          _type = p.type;
          _error = null;
          _server = null;
          _channel = null;
          _userNick = null;
        });
        _query.text = p.query;
        _query.selection = TextSelection.collapsed(offset: p.query.length);
        _pasting = false;
      }
    }
  }

  Future<void> _search() async {
    final q = _query.text.trim();
    if (q.isEmpty || _loading) return;
    setState(() {
      _loading = true;
      _error = null;
      _server = null;
      _channel = null;
      _userNick = null;
    });
    try {
      switch (_type) {
        case SearchTargetType.server:
          final hit = await widget.search.findServer(q);
          if (mounted) setState(() => _server = hit);
        case SearchTargetType.channel:
          final hit = await widget.search.findChannel(q);
          if (mounted) setState(() => _channel = hit);
        case SearchTargetType.user:
          final u = await widget.search.findUser(q);
          if (mounted) setState(() => _userNick = u.nick);
        case SearchTargetType.bot:
          if (mounted) setState(() => _error = 'Боты появятся позже.');
      }
    } catch (e) {
      if (mounted) setState(() => _error = searchErrorText(_type, e));
    } finally {
      if (mounted) setState(() => _loading = false);
    }
  }

  Future<void> _act(Future<void> Function() fn) async {
    try {
      await fn();
      if (mounted) Navigator.pop(context);
    } catch (e) {
      if (mounted) {
        setState(() => _error = searchErrorText(_type, e));
      }
    }
  }

  @override
  Widget build(BuildContext context) {
    // Locals for promotion: pattern-ifs don't narrow private fields.
    final server = _server;
    final channel = _channel;
    final userNick = _userNick;
    final colors = Theme.of(context).colorScheme;
    return AlertDialog(
      scrollable: true,
      insetPadding: const EdgeInsets.symmetric(horizontal: 14, vertical: 20),
      title: Text(
        widget.communityOnly ? 'Каталог сообществ' : 'Найти в GRChat',
      ),
      content: SizedBox(
        width: 484,
        child: Column(
          mainAxisSize: MainAxisSize.min,
          children: [
            if (!widget.communityOnly) ...[
              Align(
                alignment: AlignmentDirectional.centerStart,
                child: Wrap(
                  spacing: 6,
                  runSpacing: 4,
                  children: [
                    for (final (type, label) in const [
                      (SearchTargetType.channel, 'Канал'),
                      (SearchTargetType.server, 'Сервер'),
                      (SearchTargetType.bot, 'Бот'),
                      (SearchTargetType.user, 'Пользователь'),
                    ])
                      ChoiceChip(
                        label: Text(label),
                        selected: _type == type,
                        selectedColor: colors.secondaryContainer,
                        showCheckmark: false,
                        onSelected: type == SearchTargetType.bot
                            ? null
                            : (_) => _setType(type),
                      ),
                  ],
                ),
              ),
              const SizedBox(height: 12),
            ],
            if (_type == SearchTargetType.bot)
              const Text(
                'Боты появятся позже.',
                style: TextStyle(color: Colors.grey),
              )
            else
              TextField(
                controller: _query,
                autofocus: true,
                decoration: InputDecoration(
                  prefixIcon: Padding(
                    padding: const EdgeInsets.symmetric(horizontal: 12),
                    child: Center(
                      widthFactor: 1,
                      child: Text(
                        prefixOf(_type),
                        style: TextStyle(color: colors.primary),
                      ),
                    ),
                  ),
                  hintText: _placeholder,
                ),
                onChanged: _onChanged,
                onSubmitted: (_) => _search(),
                textInputAction: TextInputAction.search,
              ),
            if (_loading) ...[
              const SizedBox(height: 12),
              const CircularProgressIndicator(),
            ],
            if (_error != null) ...[
              const SizedBox(height: 8),
              Semantics(
                liveRegion: true,
                child: Container(
                  padding: const EdgeInsets.all(12),
                  decoration: BoxDecoration(
                    borderRadius: BorderRadius.circular(12),
                    color: colors.error.withValues(alpha: .1),
                  ),
                  child: Row(
                    children: [
                      Icon(Icons.error_outline, color: colors.error),
                      const SizedBox(width: 10),
                      Expanded(
                        child: Text(
                          _error!,
                          style: TextStyle(color: colors.onSurface),
                        ),
                      ),
                    ],
                  ),
                ),
              ),
            ],
            if (server != null) ...[
              const SizedBox(height: 8),
              _ResultCard(
                avatarName: server.name,
                title: server.name,
                subtitle:
                    '${server.isPrivate ? 'Приватный сервер' : 'Сервер'}'
                    '${server.membersCount > 0 ? ' · ${server.membersCount} уч.' : ''}',
                actionLabel: resultActionLabel(
                  SearchTargetType.server,
                  joined: server.isMember,
                  isPrivate: server.isPrivate,
                ),
                actionEnabled: server.isMember || !server.isPrivate,
                onAction: () => _act(
                  () => server.isMember
                      ? widget.onOpenServer(server)
                      : widget.onJoinServer(server),
                ),
                onCopy: () {
                  Clipboard.setData(ClipboardData(text: server.address));
                  Toast.success(context, 'Адрес скопирован');
                },
              ),
            ],
            if (channel != null) ...[
              const SizedBox(height: 8),
              _ResultCard(
                avatarName: channel.name,
                title: channel.name,
                subtitle:
                    '${channel.type == 'voice' ? 'Голосовой канал' : 'Канал'}'
                    '${channel.isPrivate ? ' · приватный' : ''}'
                    '${channel.subscribersCount > 0 ? ' · ${channel.subscribersCount} подп.' : ''}',
                actionLabel: resultActionLabel(
                  SearchTargetType.channel,
                  joined: channel.hasAccess,
                  isPrivate: channel.isPrivate,
                ),
                actionEnabled: channel.hasAccess || !channel.isPrivate,
                onAction: () => _act(
                  () => channel.hasAccess
                      ? widget.onOpenChannel(channel)
                      : widget.onSubscribeChannel(channel),
                ),
                onCopy: () {
                  Clipboard.setData(ClipboardData(text: channel.address));
                  Toast.success(context, 'Адрес скопирован');
                },
              ),
            ],
            if (userNick != null) ...[
              const SizedBox(height: 8),
              _ResultCard(
                avatarName: userNick,
                title: userNick,
                subtitle: '@$userNick',
                actionLabel: resultActionLabel(
                  SearchTargetType.user,
                  joined: false,
                  isPrivate: false,
                ),
                actionEnabled: true,
                onAction: () => _act(() => widget.onWriteUser(userNick)),
                onCopy: () {
                  Clipboard.setData(
                    ClipboardData(
                      text: addressOf(SearchTargetType.user, userNick),
                    ),
                  );
                  Toast.success(context, 'Адрес скопирован');
                },
              ),
            ],
          ],
        ),
      ),
      actions: [
        TextButton(
          onPressed: () => Navigator.pop(context),
          child: const Text('Закрыть'),
        ),
        if (_type != SearchTargetType.bot)
          FilledButton(onPressed: _search, child: const Text('Найти')),
      ],
    );
  }
}

class _ResultCard extends StatelessWidget {
  const _ResultCard({
    required this.avatarName,
    required this.title,
    required this.subtitle,
    required this.actionLabel,
    required this.actionEnabled,
    required this.onAction,
    required this.onCopy,
  });

  final String avatarName;
  final String title;
  final String subtitle;
  final String actionLabel;
  final bool actionEnabled;
  final VoidCallback onAction;
  final VoidCallback onCopy;

  @override
  Widget build(BuildContext context) {
    return Container(
      padding: const EdgeInsets.all(10),
      decoration: BoxDecoration(
        border: Border.all(
          color: Theme.of(context).dividerColor.withValues(alpha: 0.5),
        ),
        color: Theme.of(context).colorScheme.surfaceContainerHigh,
        borderRadius: BorderRadius.circular(14),
      ),
      child: Row(
        children: [
          Avatar(avatarName, radius: 18),
          const SizedBox(width: 10),
          Expanded(
            child: Column(
              crossAxisAlignment: CrossAxisAlignment.start,
              mainAxisSize: MainAxisSize.min,
              children: [
                Text(
                  title,
                  maxLines: 1,
                  overflow: TextOverflow.ellipsis,
                  style: const TextStyle(fontWeight: FontWeight.w700),
                ),
                Text(
                  subtitle,
                  maxLines: 1,
                  overflow: TextOverflow.ellipsis,
                  style: TextStyle(
                    fontSize: 13,
                    color: Theme.of(context).colorScheme.onSurfaceVariant,
                  ),
                ),
              ],
            ),
          ),
          IconButton(
            tooltip: 'Копировать адрес',
            icon: const Icon(Icons.copy, size: 18),
            onPressed: onCopy,
          ).labelOnly,
          FilledButton.tonal(
            onPressed: actionEnabled ? onAction : null,
            child: Text(actionLabel),
          ),
        ],
      ),
    );
  }
}
