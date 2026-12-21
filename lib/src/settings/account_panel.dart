import '../chat/widgets/social_moments_strip.dart';

import 'dart:async';
import 'dart:convert';
import 'dart:typed_data';

import 'package:flutter/material.dart';
import 'package:flutter_riverpod/flutter_riverpod.dart';

import '../app/providers.dart';
import '../app/theme.dart';
import '../auth/auth_repository.dart';

import '../transport/grchat_connection.dart';
import '../widgets/avatar.dart' show Avatar, profileAvatars;
import 'account_photo.dart';

enum _Tab { profile, privacy, devices }

const _privacyFields = {
  'forward_visibility',
  'allow_social',
  'share_activity',
  'show_presence',
};
const _profileFields = {'display_name', 'avatar'};

class AccountPanel extends ConsumerStatefulWidget {
  const AccountPanel({super.key, this.onLogout, this.onResetPassword});

  final VoidCallback? onLogout;
  final VoidCallback? onResetPassword;

  @override
  ConsumerState<AccountPanel> createState() => _AccountPanelState();
}

class _AccountPanelState extends ConsumerState<AccountPanel> {
  final _name = TextEditingController();
  final _peer = TextEditingController();
  String _avatar = '';
  Uint8List? _photo;
  late final Session? _owner;
  bool get _v2 => _owner?.profileV2 == true;
  bool get _current =>
      mounted && identical(ref.read(authRepositoryProvider).session, _owner);
  StreamSubscription<String>? _changes;
  StreamSubscription<ConnStatus>? _connection;
  Timer? _refresh;
  Timer? _expiry;
  _Tab _tab = _Tab.profile;
  final _changed = <String>{};
  bool _photoDirty = false;
  bool get _profileDirty =>
      _photoDirty || _changed.any(_profileFields.contains);
  bool get _privacyDirty => _changed.any(_privacyFields.contains);
  bool _profilePending = false;
  bool _sessionsPending = false;
  String? _nextCursor;
  String? _forwardVisibility;
  bool _social = false;
  bool _activity = false;
  bool _presence = false;
  bool _busy = false;
  bool _quiet = false;
  bool _loaded = false;
  String? _error;
  String? _status;
  List<String> _blocked = const [];
  List<Map<String, dynamic>> _sessions = const [];

  @override
  void initState() {
    super.initState();
    final api = ref.read(authRepositoryProvider);
    _owner = api.session;
    if (_v2) {
      _changes = api.accountEvents.listen((type) {
        _schedule(
          profile: type == 'account_changed',
          sessions: type == 'sessions_changed',
        );
      });
      _connection = api.connectionEvents.listen((state) {
        if (state == ConnStatus.connected) {
          _schedule(profile: true, sessions: true);
        }
      });
      _expiry = Timer.periodic(
        const Duration(minutes: 1),
        (_) => _schedule(profile: true, sessions: true),
      );
    }
    _run(_load);
  }

  void _schedule({bool profile = false, bool sessions = false}) {
    if (!_current) return;
    _profilePending |= profile;
    _sessionsPending |= sessions;
    if (_busy || _refresh != null || (!_profilePending && !_sessionsPending)) {
      return;
    }
    _refresh = Timer(const Duration(milliseconds: 220), () {
      _refresh = null;
      if (!_current || _busy) return;
      final loadProfile = _profilePending;
      final loadDevices = _sessionsPending;
      _profilePending = _sessionsPending = false;
      _run(
        (api) async {
          if (loadProfile) await _loadProfile(api);
          if (loadDevices && _current) await _loadSessions(api);
        },
        null,
        true,
      );
    });
  }

  @override
  void dispose() {
    _changes?.cancel();
    _connection?.cancel();
    _expiry?.cancel();
    _refresh?.cancel();
    _name.dispose();
    _peer.dispose();
    super.dispose();
  }

  Future<void> _run(
    Future<void> Function(AuthRepository) action, [
    String? message,
    bool quiet = false,
  ]) async {
    if (_busy || !_current) return;
    setState(() {
      _busy = true;
      _quiet = quiet;
      if (!quiet) {
        _error = null;
        _status = null;
      }
    });
    try {
      await action(ref.read(authRepositoryProvider));
      if (_current && !quiet && message != null) _status = message;
    } catch (e) {
      if (!mounted) return;
      _error = switch (e is GrchatException ? e.code : '') {
        'NOT_FOUND' || 'BAD_REQUEST' => 'Проверь ник пользователя.',
        'BLOCK_LIMIT' => 'В списке уже 100 пользователей.',
        'NOT_AUTHENTICATED' => 'Войди в аккаунт заново.',
        'BAD_DISPLAY_NAME' => 'Проверь имя и его длину.',
        'BAD_AVATAR' =>
          'Выбери обычное фото PNG, JPEG или WebP до 8 МБ и 16 Мп.',
        _ => 'Не удалось обновить настройки. Повтори попытку.',
      };
    } finally {
      if (mounted) setState(() => _busy = false);
      if (_current) _schedule();
    }
  }

  Future<void> _load(AuthRepository api) async {
    await _loadProfile(api);
    if (_current) await _loadSessions(api);
  }

  Future<Map<String, dynamic>> _loadProfile(AuthRepository api) async {
    final data = await api.accountRequest('account_get');
    if (!_current) return data;
    if (!_changed.contains('display_name') &&
        _name.text != data['display_name']) {
      _name.text = data['display_name'] as String;
    }
    if (!_changed.contains('avatar')) _avatar = data['avatar'] as String;
    if (!_changed.contains('forward_visibility')) {
      final visibility = data['forward_visibility'];
      _forwardVisibility =
          const {'everyone', 'friends', 'nobody'}.contains(visibility)
          ? visibility as String
          : null;
    }
    if (!_changed.contains('allow_social')) {
      _social = data['allow_social'] as bool;
    }
    if (!_changed.contains('share_activity')) {
      _activity = data['share_activity'] as bool;
    }
    if (!_changed.contains('show_presence')) {
      _presence = data['show_presence'] as bool;
    }
    if (!_photoDirty) _photo = decodeAccountPhoto(data['avatar_data']);
    _blocked = List<String>.from(data['blocked'] as List);
    _loaded = true;
    return data;
  }

  Future<void> _loadSessions(AuthRepository api, {bool more = false}) async {
    final items = <String, Map<String, dynamic>>{
      if (more)
        for (final row in _sessions) row['session_id'] as String: row,
    };
    String? cursor = more ? _nextCursor : null;
    final requested = more
        ? _sessions.length + 20
        : _sessions.length.clamp(20, 50000);
    do {
      final data = await api.accountRequest('session_list', {
        if (_v2) 'limit': (requested - items.length).clamp(1, 100),
        'cursor': ?cursor,
      });
      if (!_current) return;
      final before = items.length;
      for (final row in List<Map<String, dynamic>>.from(
        data['sessions'] as List,
      )) {
        items[row['session_id'] as String] = row;
      }
      cursor = data['next_cursor'] as String?;
      if (items.length == before) break;
    } while (!more && cursor != null && items.length < _sessions.length);
    _sessions = items.values.toList();
    _nextCursor = cursor;
  }

  void _upload() => _run((_) async {
    final data = await pickAccountPhoto();
    if (!_current || data == null) return;
    final preview = decodeAccountPhoto(data);
    if (preview == null) throw GrchatException('BAD_AVATAR');
    _photo = preview;
    _photoDirty = true;
  });

  void _edit(String field, VoidCallback action) {
    setState(() {
      _changed.add(field);
      _status = null;
      _error = null;
      action();
    });
  }

  void _save(_Tab tab) => _run(
    (api) async {
      final fields = tab == _Tab.profile ? _profileFields : _privacyFields;
      final changes = _changed.intersection(fields);
      if (changes.isNotEmpty) {
        // account_set replaces all fields. Re-read unrelated values, keeping
        // unsaved drafts in the other tab entirely local.
        final remote = await _loadProfile(api);
        if (!_current) return;
        if (changes.contains('forward_visibility') &&
            remote['forward_visibility'] == null) {
          throw GrchatException('NO_PERMISSION');
        }
        final local = {
          if (changes.contains('forward_visibility'))
            'forward_visibility': _forwardVisibility,
          'display_name': _name.text.trim(),
          'avatar': _avatar,
          'allow_social': _social,
          'share_activity': _activity,
          'show_presence': _presence,
        };
        await api.accountRequest('account_set', {
          for (final field in local.keys)
            field: changes.contains(field) ? local[field] : remote[field],
        });
        if (!_current) return;
        _changed.removeAll(changes);
        if (changes.contains('display_name')) _name.text = _name.text.trim();
      }
      if (tab == _Tab.profile && _photoDirty) {
        final photo = _photo;
        try {
          if (photo == null) {
            await api.accountRequest('avatar_remove');
          } else {
            final response = await api.accountRequest('avatar_set', {
              'avatar_data': base64Encode(photo),
            });
            if (!_current) return;
            final updated = decodeAccountPhoto(response['avatar_data']);
            if (updated == null) throw GrchatException('BAD_AVATAR');
            _photo = updated;
          }
          _photoDirty = false;
        } catch (_) {
          if (_current && changes.isNotEmpty) {
            _status = 'Имя и значок сохранены. Повтори сохранение фото.';
          }
          rethrow;
        }
      }
    },
    tab == _Tab.profile
        ? 'Профиль сохранён'
        : 'Настройки приватности сохранены',
  );

  void _block(String nick, bool value) => _run((api) async {
    await api.accountRequest('account_block', {'nick': nick, 'blocked': value});
    if (!_current) return;
    if (value) _peer.clear();
    final data = await api.accountRequest('account_get');
    if (_current) _blocked = List<String>.from(data['blocked'] as List);
  }, value ? 'Пользователь заблокирован' : 'Блокировка снята');

  void _revoke(String id) => _run((api) async {
    await api.accountRequest('session_revoke', {'session_id': id});
    if (_current) await _loadSessions(api);
  }, 'Сеанс завершён');

  Future<void> _editPhoto() async {
    final colors = GrchatColors.of(context);
    final choice = await showDialog<String>(
      context: context,
      builder: (context) => AlertDialog(
        backgroundColor: colors.surfaceElevated,
        scrollable: true,
        title: const Text('Изменить фото'),
        content: SizedBox(
          width: 372,
          child: Column(
            mainAxisSize: MainAxisSize.min,
            crossAxisAlignment: CrossAxisAlignment.start,
            children: [
              if (_v2) ...[
                TextButton.icon(
                  onPressed: () => Navigator.pop(context, 'upload'),
                  icon: const Icon(Icons.add_photo_alternate_outlined),
                  label: Text(
                    _photo == null ? 'Загрузить фото' : 'Заменить фото',
                  ),
                ),
                if (_photo != null)
                  TextButton.icon(
                    onPressed: () => Navigator.pop(context, 'remove'),
                    icon: const Icon(Icons.delete_outline),
                    label: const Text('Удалить фото'),
                  ),
                const SizedBox(height: 12),
              ],
              Text(
                _photo == null ? 'Выбрать значок' : 'Заменить фото значком',
                style: TextStyle(color: colors.textSecondary),
              ),
              const SizedBox(height: 8),
              Wrap(
                spacing: GrchatSpace.x1,
                runSpacing: GrchatSpace.x1,
                children: [
                  for (final entry in profileAvatars.entries)
                    IconButton(
                      tooltip: entry.value.$2,
                      isSelected: _avatar == entry.key,
                      style: IconButton.styleFrom(
                        minimumSize: const Size.square(48),
                        foregroundColor: _avatar == entry.key
                            ? colors.onAccent
                            : colors.textSecondary,
                        backgroundColor: _avatar == entry.key
                            ? colors.accent
                            : colors.bgSidebar,
                      ),
                      onPressed: () => Navigator.pop(context, entry.key),
                      icon: Icon(entry.value.$1),
                    ),
                ],
              ),
            ],
          ),
        ),
        actions: [
          TextButton(
            onPressed: () => Navigator.pop(context),
            child: const Text('Отмена'),
          ),
        ],
      ),
    );
    if (!_current || choice == null) return;
    if (choice == 'upload') {
      _upload();
      return;
    }
    setState(() {
      if (_photo != null) {
        _photo = null;
        _photoDirty = true;
      }
      if (choice != 'remove') {
        _avatar = choice;
        _changed.add('avatar');
      }
      _status = _error = null;
    });
  }

  Widget _tabs(GrchatColors colors) {
    Widget tab(_Tab value, String title, bool dirty) {
      final selected = value == _tab;
      return Semantics(
        selected: selected,
        button: true,
        inMutuallyExclusiveGroup: true,
        hint: dirty ? 'Есть несохранённые изменения' : null,
        child: Material(
          color: selected ? colors.surfaceSelected : Colors.transparent,
          borderRadius: BorderRadius.circular(9),
          child: InkWell(
            key: ValueKey('account.tab.${value.name}'),
            borderRadius: BorderRadius.circular(9),
            onTap: () {
              if (value == _tab) return;
              FocusScope.of(context).unfocus();
              setState(() {
                _tab = value;
                _status = null;
              });
            },
            child: ConstrainedBox(
              constraints: const BoxConstraints(minHeight: 42),
              child: Row(
                mainAxisAlignment: MainAxisAlignment.center,
                children: [
                  Flexible(
                    child: Text(
                      title,
                      textAlign: TextAlign.center,
                      style: TextStyle(
                        color: selected ? colors.accent : colors.textSecondary,
                        fontSize: 15,
                        fontWeight: selected
                            ? FontWeight.w600
                            : FontWeight.w500,
                      ),
                    ),
                  ),
                  if (dirty) ...[
                    const SizedBox(width: 6),
                    Icon(Icons.circle, size: 6, color: colors.accent),
                  ],
                ],
              ),
            ),
          ),
        ),
      );
    }

    final items = [
      tab(_Tab.profile, 'Профиль', _profileDirty),
      tab(_Tab.privacy, 'Приватность', _privacyDirty),
      tab(_Tab.devices, 'Устройства и безопасность', false),
    ];
    return GrchatSurface(
      color: colors.bgRail,
      radius: 13,
      child: Padding(
        padding: const EdgeInsets.all(5),
        child: LayoutBuilder(
          builder: (context, box) =>
              box.maxWidth < MediaQuery.textScalerOf(context).scale(334)
              ? Column(children: items)
              : Row(
                  children: [
                    Expanded(flex: 3, child: items[0]),
                    Expanded(flex: 4, child: items[1]),
                    Expanded(flex: 6, child: items[2]),
                  ],
                ),
        ),
      ),
    );
  }

  Widget _profile(GrchatColors colors) {
    final nick = _owner!.nick;
    final name = _name.text.trim().isEmpty ? nick : _name.text.trim();
    return LayoutBuilder(
      builder: (context, box) {
        final compact =
            box.maxWidth < MediaQuery.textScalerOf(context).scale(490);
        final size = compact ? 76.0 : 96.0;
        final edit = FilledButton.tonal(
          key: const ValueKey('account.avatar.edit'),
          style: FilledButton.styleFrom(
            backgroundColor: colors.surfaceSelected,
            foregroundColor: colors.textPrimary,
            minimumSize: const Size(140, 44),
            shape: RoundedRectangleBorder(
              borderRadius: BorderRadius.circular(12),
            ),
          ),
          onPressed: _busy ? null : _editPhoto,
          child: const Text('Изменить фото'),
        );
        return GrchatSurface(
          color: colors.surfaceElevated,
          radius: 20,
          child: Padding(
            padding: EdgeInsets.all(compact ? 14 : 22),
            child: Column(
              crossAxisAlignment: CrossAxisAlignment.start,
              children: [
                Row(
                  children: [
                    Semantics(
                      button: true,
                      label: 'Изменить аватар',
                      child: InkWell(
                        customBorder: const CircleBorder(),
                        onTap: _busy ? null : _editPhoto,
                        child: Stack(
                          children: [
                            if (_photo case final bytes?)
                              ClipOval(
                                child: Image.memory(
                                  bytes,
                                  width: size,
                                  height: size,
                                  fit: BoxFit.cover,
                                  semanticLabel: 'Фото профиля',
                                ),
                              )
                            else
                              Avatar(nick, radius: size / 2, preset: _avatar),
                            Positioned(
                              right: 0,
                              bottom: 0,
                              child: DecoratedBox(
                                decoration: BoxDecoration(
                                  color: colors.surfaceSelected,
                                  shape: BoxShape.circle,
                                  border: Border.all(
                                    color: colors.surfaceElevated,
                                    width: 3,
                                  ),
                                ),
                                child: Padding(
                                  padding: const EdgeInsets.all(7),
                                  child: Icon(
                                    Icons.edit_outlined,
                                    color: colors.accent,
                                    size: 17,
                                  ),
                                ),
                              ),
                            ),
                          ],
                        ),
                      ),
                    ),
                    SizedBox(width: compact ? 12 : 22),
                    Expanded(
                      child: Column(
                        crossAxisAlignment: CrossAxisAlignment.start,
                        children: [
                          Text(
                            name,
                            maxLines: 2,
                            overflow: TextOverflow.ellipsis,
                            style: TextStyle(
                              fontWeight: FontWeight.w600,
                              fontSize: compact ? 20 : 26,
                              color: colors.textPrimary,
                            ),
                          ),
                          const SizedBox(height: 4),
                          Text(
                            '@$nick',
                            maxLines: 1,
                            overflow: TextOverflow.ellipsis,
                            style: TextStyle(
                              fontSize: 16,
                              color: colors.textSecondary,
                            ),
                          ),
                        ],
                      ),
                    ),
                    if (!compact) ...[const SizedBox(width: 14), edit],
                  ],
                ),
                if (compact) ...[
                  const SizedBox(height: 12),
                  Center(child: edit),
                ],
              ],
            ),
          ),
        );
      },
    );
  }

  @override
  Widget build(BuildContext context) {
    ref.watch(sessionProvider);
    if (!_current) return const SizedBox.shrink();
    final colors = GrchatColors.of(context);
    final text = Theme.of(context).textTheme;
    final dates = MaterialLocalizations.of(context);
    Widget heading(String title) => Padding(
      padding: const EdgeInsets.only(bottom: 10),
      child: Text(
        title,
        style: const TextStyle(fontSize: 18, fontWeight: FontWeight.w600),
      ),
    );
    Widget group(List<Widget> children) => GrchatSurface(
      color: colors.surfaceElevated,
      radius: 16,
      child: Padding(
        padding: const EdgeInsets.symmetric(horizontal: 16, vertical: 10),
        child: Column(
          crossAxisAlignment: CrossAxisAlignment.stretch,
          children: children,
        ),
      ),
    );
    Widget toggle(
      String field,
      String label,
      bool value,
      ValueChanged<bool> change,
    ) => SwitchListTile.adaptive(
      key: ValueKey('privacy.$field'),
      contentPadding: EdgeInsets.zero,
      title: Text(label, style: const TextStyle(fontSize: 15)),
      value: value,
      onChanged: _busy ? null : (next) => _edit(field, () => change(next)),
    );
    Widget save(_Tab tab, bool dirty) => Padding(
      padding: const EdgeInsets.only(top: 18),
      child: Align(
        alignment: Alignment.centerRight,
        child: FilledButton(
          key: ValueKey('${tab.name}.save'),
          onPressed: _busy || !dirty ? null : () => _save(tab),
          style: FilledButton.styleFrom(
            minimumSize: const Size(162, 46),
            shape: RoundedRectangleBorder(
              borderRadius: BorderRadius.circular(12),
            ),
          ),
          child: const Text('Сохранить'),
        ),
      ),
    );
    Widget device(Map<String, dynamic> session) {
      final current = session['current'] == true;
      final date = DateTime.parse(session['created_at'] as String).toLocal();
      final time = dates.formatTimeOfDay(
        TimeOfDay.fromDateTime(date),
        alwaysUse24HourFormat: true,
      );
      final id = session['session_id'] as String;
      return ListTile(
        contentPadding: EdgeInsets.zero,
        title: Text(
          current
              ? 'Этот сеанс'
              : 'Сеанс · ${id.substring(0, id.length.clamp(0, 6))}',
        ),
        subtitle: Text(
          '${date.day.toString().padLeft(2, '0')}.${date.month.toString().padLeft(2, '0')}.${date.year} · $time',
        ),
        trailing: current
            ? Icon(Icons.check_circle_outline, color: colors.success)
            : IconButton(
                tooltip: 'Завершить сеанс',
                onPressed: _busy ? null : () => _revoke(id),
                icon: Icon(Icons.logout, color: colors.textSecondary),
              ),
      );
    }

    return Padding(
      padding: const EdgeInsets.fromLTRB(4, 18, 4, 16),
      child: Column(
        crossAxisAlignment: CrossAxisAlignment.stretch,
        children: [
          Text(
            'Мой аккаунт',
            style: TextStyle(
              fontSize: 26,
              fontWeight: FontWeight.w600,
              color: colors.textPrimary,
            ),
          ),
          const SizedBox(height: 18),
          _tabs(colors),
          const SizedBox(height: 18),
          if (_busy && !_quiet) const LinearProgressIndicator(),
          if (_error != null) ...[
            Text(_error!, style: TextStyle(color: colors.danger)),
            TextButton(
              onPressed: () => _run(_load),
              child: const Text('Загрузить заново'),
            ),
          ],
          if (_status != null)
            Semantics(
              liveRegion: true,
              child: Text(_status!, style: TextStyle(color: colors.success)),
            ),

          if (_loaded && _tab == _Tab.profile) ...[
            _profile(colors),
            if (ref.watch(sessionProvider)?.userId case final id?)
              SocialMomentProfileStatus(userId: id),
            const SizedBox(height: 22),
            const Text(
              'Отображаемое имя',
              style: TextStyle(fontWeight: FontWeight.w500, fontSize: 15),
            ),
            const SizedBox(height: 8),
            TextField(
              key: const ValueKey('profile.name'),
              controller: _name,
              readOnly: _busy && !_quiet,
              maxLength: 48,
              onChanged: (_) => _edit('display_name', () {}),
              decoration: InputDecoration(
                hintText: 'По умолчанию — ник',
                filled: true,
                fillColor: colors.surfaceElevated,
                counterText: '',
              ),
              onSubmitted: (_) {
                if (_profileDirty) _save(_Tab.profile);
              },
            ),
            const SizedBox(height: 18),
            const Text(
              'Имя пользователя',
              style: TextStyle(fontWeight: FontWeight.w500, fontSize: 15),
            ),
            const SizedBox(height: 8),
            GrchatSurface(
              color: colors.surfaceElevated,
              radius: 12,
              child: Padding(
                padding: const EdgeInsets.symmetric(
                  horizontal: 15,
                  vertical: 13,
                ),
                child: SelectableText(
                  '@${_owner!.nick}',
                  style: TextStyle(fontSize: 16, color: colors.textSecondary),
                ),
              ),
            ),
            save(_Tab.profile, _profileDirty),
          ],
          if (_loaded && _tab == _Tab.privacy) ...[
            heading('Общение и видимость'),
            group([
              toggle(
                'allow_social',
                'Принимать запросы дружбы и приглашения',
                _social,
                (v) => _social = v,
              ),
              toggle(
                'share_activity',
                'Показывать активность друзьям',
                _activity,
                (v) => _activity = v,
              ),
              toggle(
                'show_presence',
                'Показывать статус в сети и время входа',
                _presence,
                (v) => _presence = v,
              ),
              if (_v2)
                Padding(
                  padding: const EdgeInsets.only(top: 8, bottom: 6),
                  child: Text(
                    'Фото профиля видят собеседники в личных чатах без блокировки с обеих сторон.',
                    style: TextStyle(color: colors.textSecondary),
                  ),
                ),
            ]),
            if (_forwardVisibility != null) ...[
              const SizedBox(height: 18),
              heading('Пересылаемые сообщения'),
              group([
                const Text(
                  'Кто видит моё имя и ссылку на профиль при пересылке?',
                  style: TextStyle(fontSize: 15),
                ),
                const SizedBox(height: 10),
                Wrap(
                  spacing: 8,
                  runSpacing: 4,
                  children: [
                    for (final (value, label) in const [
                      ('everyone', 'Все'),
                      ('friends', 'Друзья'),
                      ('nobody', 'Никто'),
                    ])
                      ChoiceChip(
                        key: ValueKey('privacy.forward.$value'),
                        label: Text(
                          label,
                          style: TextStyle(
                            color: _forwardVisibility == value
                                ? colors.accent
                                : colors.textSecondary,
                          ),
                        ),
                        checkmarkColor: colors.accent,
                        visualDensity: VisualDensity.standard,
                        materialTapTargetSize: MaterialTapTargetSize.padded,
                        selected: _forwardVisibility == value,
                        selectedColor: colors.accentMuted,
                        onSelected: _busy
                            ? null
                            : (on) {
                                if (on) {
                                  _edit(
                                    'forward_visibility',
                                    () => _forwardVisibility = value,
                                  );
                                }
                              },
                      ),
                  ],
                ),
                const SizedBox(height: 8),
                if (_forwardVisibility != 'everyone') ...[
                  Text(
                    _forwardVisibility == 'nobody'
                        ? 'Так увидят пересылку все получатели'
                        : 'Так увидят пересылку те, кто не в друзьях',
                    style: TextStyle(color: colors.textSecondary, fontSize: 13),
                  ),
                  const SizedBox(height: 8),
                  Container(
                    key: const ValueKey('privacy.forward.sample'),
                    padding: const EdgeInsets.symmetric(
                      horizontal: 14,
                      vertical: 10,
                    ),
                    decoration: BoxDecoration(
                      color: colors.surface,
                      borderRadius: BorderRadius.circular(14),
                    ),
                    child: Column(
                      mainAxisSize: MainAxisSize.min,
                      crossAxisAlignment: CrossAxisAlignment.start,
                      children: [
                        Text(
                          'Пересланное сообщение',
                          style: TextStyle(
                            color: colors.textSecondary,
                            fontSize: 13,
                          ),
                        ),
                        const SizedBox(height: 4),
                        const Text('Встречаемся у павильона.'),
                      ],
                    ),
                  ),
                  const SizedBox(height: 8),
                  Text(
                    'Без имени и ссылки на профиль. Исходный диалог остаётся закрытым.',
                    style: TextStyle(color: colors.textSecondary),
                  ),
                ],
                Text(
                  'Уже увиденные или сохранённые сведения отозвать нельзя.',
                  style: TextStyle(color: colors.textSecondary, fontSize: 13),
                ),
              ]),
            ],
            save(_Tab.privacy, _privacyDirty),
            const SizedBox(height: 20),
            heading('Блокировки'),
            group([
              Text(
                'Блокировка завершает дружбу, отменяет приглашения и запрещает личные сообщения. Общие группы сохраняются.',
                style: text.bodySmall?.copyWith(color: colors.textSecondary),
              ),
              const SizedBox(height: GrchatSpace.x2),
              TextField(
                controller: _peer,
                readOnly: _busy,
                decoration: InputDecoration(
                  labelText: 'Ник пользователя',
                  suffixIcon: IconButton(
                    tooltip: 'Заблокировать',
                    onPressed: _busy
                        ? null
                        : () => _block(_peer.text.trim(), true),
                    icon: const Icon(Icons.block_outlined),
                  ),
                ),
              ),
              for (final nick in _blocked)
                ListTile(
                  contentPadding: EdgeInsets.zero,
                  title: Text(nick),
                  trailing: IconButton(
                    tooltip: 'Разблокировать',
                    icon: const Icon(Icons.person_add_alt_outlined),
                    onPressed: _busy ? null : () => _block(nick, false),
                  ),
                ),
            ]),
          ],
          if (_loaded && _tab == _Tab.devices) ...[
            heading('Активные сеансы'),
            group([
              for (final row in _sessions.where((s) => s['current'] == true))
                device(row),
              for (final row in _sessions.where((s) => s['current'] != true))
                device(row),
              if (_nextCursor != null)
                TextButton.icon(
                  icon: const Icon(Icons.expand_more),
                  label: const Text('Ещё сеансы'),
                  onPressed: _busy
                      ? null
                      : () => _run((api) => _loadSessions(api, more: true)),
                ),
              TextButton.icon(
                key: const ValueKey('session.refresh'),
                icon: const Icon(Icons.refresh),
                label: const Text('Обновить сеансы'),
                onPressed: _busy ? null : () => _run(_loadSessions),
              ),
            ]),
            const SizedBox(height: 18),
            heading('Защищённые переписки'),
            group([
              Text(
                'Вход в аккаунт не подтверждает доверие устройству. Если диалог поддерживает защищённую переписку, проверить ключи и отозвать доступ можно в самом диалоге.',
                style: TextStyle(color: colors.textSecondary),
              ),
            ]),
            const SizedBox(height: 18),
            Wrap(
              spacing: 12,
              runSpacing: 10,
              children: [
                if (widget.onResetPassword != null)
                  OutlinedButton.icon(
                    onPressed: _busy ? null : widget.onResetPassword,
                    icon: const Icon(Icons.password_outlined),
                    label: const Text('Сбросить пароль'),
                  ),
                if (widget.onLogout != null)
                  TextButton.icon(
                    onPressed: _busy ? null : widget.onLogout,
                    icon: Icon(Icons.logout, color: colors.danger),
                    label: Text(
                      'Выйти',
                      style: TextStyle(color: colors.danger),
                    ),
                  ),
              ],
            ),
          ],
        ],
      ),
    );
  }
}
