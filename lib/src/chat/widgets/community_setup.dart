import 'dart:async';
import 'dart:math' as math;
import 'dart:typed_data';
import 'dart:ui' as ui;

import 'package:file_picker/file_picker.dart';
import 'package:flutter/material.dart';
import 'package:flutter_riverpod/flutter_riverpod.dart';

import '../../app/providers.dart';
import '../../app/theme.dart';
import '../../auth/auth_repository.dart';
import '../../search/search_address.dart';
import '../../transport/client_request_id.dart';
import '../../widgets/atlas_motion.dart';
import '../../widgets/avatar.dart';
import '../../widgets/esc_pop.dart';
import '../home_state.dart';
import 'space_creation.dart';

Future<String?> showCommunitySetup(
  BuildContext context, {
  bool joining = false,
}) => showEscDialog<String>(
  context: context,
  builder: (_) => _CommunitySetup(joining),
);

enum _Address { initial, checking, free, taken, invalid, unavailable }

typedef _Room = ({String name, String type, int category});

class _CommunitySetup extends ConsumerStatefulWidget {
  const _CommunitySetup(this.joining);
  final bool joining;

  @override
  ConsumerState<_CommunitySetup> createState() => _CommunitySetupState();
}

class _CommunitySetupState extends ConsumerState<_CommunitySetup> {
  final _name = TextEditingController();
  final _description = TextEditingController();
  final _address = TextEditingController();
  final _invitation = TextEditingController();
  final _categories = <String>[];
  final _rooms = <_Room>[
    (name: 'Общий', type: 'text', category: -1),
    (name: 'Голосовая', type: 'voice', category: -1),
  ];
  late final _account = ref.read(sessionProvider)?.userId;
  Timer? _debounce;
  int _generation = 0;
  int _categoryRevision = 0;
  int _step = 0;
  bool get _joining => widget.joining;
  bool _private = false;
  bool _busy = false;
  bool _pickingAvatar = false;
  String? _requestId;
  String? _error;
  Uint8List? _avatar;
  _Address _availability = _Address.initial;

  @override
  void dispose() {
    _debounce?.cancel();
    _name.dispose();
    _description.dispose();
    _address.dispose();
    _invitation.dispose();
    super.dispose();
  }

  bool get _sameAccount =>
      mounted &&
      _account != null &&
      ref.read(sessionProvider)?.userId == _account;

  String get _alias {
    final parsed = parseSearchAddress(_address.text);
    return parsed?.type == SearchTargetType.server
        ? parsed!.query
        : _address.text.trim();
  }

  void _changedAddress() {
    _debounce?.cancel();
    final generation = ++_generation;
    final alias = _alias;
    final valid = isValidAlias(alias) && isAllowedAlias(alias);
    setState(() {
      _error = null;
      _availability = valid ? _Address.checking : _Address.invalid;
    });
    if (!valid) return;
    _debounce = Timer(const Duration(milliseconds: 350), () async {
      if (!_sameAccount) return;
      _Address result;
      try {
        final response = await ref
            .read(chatRepositoryProvider)
            .checkCommunityAddress(alias);
        result = response.available ? _Address.free : _Address.taken;
      } on GrchatException catch (error) {
        result = switch (error.code) {
          'BAD_ALIAS' || 'ALIAS_RESERVED' => _Address.invalid,
          _ => _Address.unavailable,
        };
      } catch (_) {
        result = _Address.unavailable;
      }
      if (_sameAccount && generation == _generation) {
        setState(() => _availability = result);
      }
    });
  }

  Future<void> _pickAvatar() async {
    if (_pickingAvatar || !_sameAccount) return;
    setState(() {
      _pickingAvatar = true;
      _error = null;
    });
    try {
      final file = await FilePicker.pickFile(
        dialogTitle: 'Аватар сообщества',
        type: FileType.custom,
        allowedExtensions: const ['png', 'jpg', 'jpeg', 'webp'],
      );
      if (file == null || !_sameAccount) return;
      const maxBytes = 8 * 1024 * 1024;
      if (await file.xFile.length() > maxBytes) {
        throw const FormatException('Image too large');
      }
      final incoming = BytesBuilder(copy: false);
      await for (final chunk in file.readAsByteStream()) {
        if (incoming.length + chunk.length > maxBytes) {
          throw const FormatException('Image too large');
        }
        incoming.add(chunk);
      }
      final buffer = await ui.ImmutableBuffer.fromUint8List(
        incoming.takeBytes(),
      );
      try {
        final descriptor = await ui.ImageDescriptor.encoded(buffer);
        try {
          if (descriptor.width * descriptor.height > 16 * 1024 * 1024) {
            throw const FormatException('Image dimensions too large');
          }
          final factor = math.min(
            1.0,
            96 / math.max(descriptor.width, descriptor.height),
          );
          final codec = await descriptor.instantiateCodec(
            targetWidth: math.max(1, (descriptor.width * factor).round()),
            targetHeight: math.max(1, (descriptor.height * factor).round()),
          );
          try {
            final image = (await codec.getNextFrame()).image;
            try {
              final bytes = await image.toByteData(
                format: ui.ImageByteFormat.png,
              );
              if (bytes == null || bytes.lengthInBytes > 65536) {
                throw const FormatException('Avatar too large');
              }
              if (_sameAccount) {
                setState(
                  () => _avatar = bytes.buffer.asUint8List(
                    bytes.offsetInBytes,
                    bytes.lengthInBytes,
                  ),
                );
              }
            } finally {
              image.dispose();
            }
          } finally {
            codec.dispose();
          }
        } finally {
          descriptor.dispose();
        }
      } finally {
        buffer.dispose();
      }
    } catch (_) {
      if (_sameAccount) {
        setState(
          () => _error =
              'Выберите изображение до 8 МБ, не больше 16 мегапикселей.',
        );
      }
    } finally {
      if (mounted) setState(() => _pickingAvatar = false);
    }
  }

  Future<void> _submit() async {
    if (_busy || !_sameAccount) return;
    setState(() {
      _busy = true;
      _error = null;
    });
    final repo = ref.read(chatRepositoryProvider);
    try {
      final String communityId;
      if (_joining) {
        communityId = await repo.joinByInvite(_invitation.text.trim());
      } else {
        _requestId ??= newClientRequestId();
        communityId = await repo.createCommunitySetup(
          requestId: _requestId!,
          name: _name.text.trim(),
          description: _description.text.trim(),
          alias: _alias,
          isPrivate: _private,
          avatar: _avatar,
          categories: _categories.map((name) => name.trim()).toList(),
          rooms: [
            for (final room in _rooms)
              (
                name: room.name.trim(),
                type: room.type,
                category: room.category,
              ),
          ],
        );
      }
      if (mounted && _sameAccount) Navigator.pop(context, communityId);
    } on GrchatException catch (error) {
      if (!_sameAccount) return;
      setState(() {
        if (error.code == 'ALIAS_TAKEN') {
          _requestId = null;
          _step = 1;
          _availability = _Address.taken;
          _error = 'Адрес заняли. Выберите другой адрес.';
        } else {
          _requestId = null;
          _error = switch (error.code) {
            'BAD_AVATAR' =>
              'Сервер отклонил изображение. Выберите другой аватар.',
            'BAD_NAME' =>
              'Проверьте название сообщества, комнат или категорий.',
            'BAD_INVITE' || 'NOT_FOUND' => 'Приглашение недействительно.',
            _ => 'Сервер не подтвердил действие (${error.code}).',
          };
        }
      });
    } catch (_) {
      if (_sameAccount) {
        setState(() {
          _error = 'Подтверждение потеряно. Повторите отправку, чтобы получить результат той же операции.';
        });
      }
    } finally {
      if (mounted) setState(() => _busy = false);
    }
  }

  bool get _valid => switch (_step) {
    0 => _name.text.trim().length >= 2 && !_pickingAvatar,
    1 => _availability == _Address.free,
    2 =>
      _categories.every((name) => name.trim().isNotEmpty) &&
          _rooms.isNotEmpty &&
          _rooms.every((room) => room.name.trim().length >= 2),
    _ => true,
  };

  void _changeStep(int step) => setState(() {
    _step = step;
    _error = null;
  });

  @override
  Widget build(BuildContext context) {
    final current = ref.watch(sessionProvider)?.userId == _account;
    final frozen = _busy || _requestId != null;
    final titles = [
      'О сообществе',
      'Адрес сообщества',
      'Категории и комнаты',
      'Проверьте настройки',
    ];
    final error = _error;
    final colors = GrchatColors.of(context);
    final close = _busy ? null : () => Navigator.pop(context);
    return PopScope(
      canPop: !_busy,
      child: Dialog(
        key: const ValueKey('wizard'),
        insetPadding: const EdgeInsets.all(16),
        backgroundColor: colors.surfaceElevated,
        shape: RoundedRectangleBorder(
          borderRadius: BorderRadius.circular(20),
          side: BorderSide(color: colors.borderSubtle),
        ),
        child: SizedBox(
          width: 640,
          height: _joining ? null : 574,
          child: Column(
            mainAxisSize: MainAxisSize.min,
            crossAxisAlignment: CrossAxisAlignment.stretch,
            children: [
              Padding(
                padding: const EdgeInsets.fromLTRB(14, 14, 12, 10),
                child: Row(
                  children: [
                    if (!_joining && _step > 0 && !frozen)
                      IconButton(
                        tooltip: 'Назад',
                        onPressed: () => _changeStep(_step - 1),
                        icon: const Icon(Icons.arrow_back),
                      )
                    else
                      const SizedBox(width: 10),
                    Expanded(
                      child: Text(
                        _joining ? 'Войти по приглашению' : titles[_step],
                        style: Theme.of(context).textTheme.titleLarge
                            ?.copyWith(fontWeight: FontWeight.w700),
                      ),
                    ),
                    IconButton(
                      tooltip: 'Закрыть',
                      onPressed: close,
                      icon: const Icon(Icons.close),
                    ),
                  ],
                ),
              ),
              if (!_joining)
                Padding(
                  padding: const EdgeInsets.symmetric(horizontal: 24),
                  child: Row(
                    children: [
                      Text(
                        'Шаг ${_step + 1} из 4',
                        style: TextStyle(
                          color: colors.textSecondary,
                          fontSize: 12,
                        ),
                      ),
                      const SizedBox(width: 12),
                      for (var i = 0; i < 4; i++)
                        Expanded(
                          child: Container(
                            height: 4,
                            margin: const EdgeInsets.only(left: 4),
                            decoration: BoxDecoration(
                              borderRadius: BorderRadius.circular(4),
                              color: i <= _step
                                  ? colors.accent
                                  : colors.borderSubtle,
                            ),
                          ),
                        ),
                    ],
                  ),
                ),
              Flexible(
                fit: _joining ? FlexFit.loose : FlexFit.tight,
                child: SingleChildScrollView(
                  key: const ValueKey('wizard.body'),
                  padding: const EdgeInsets.fromLTRB(24, 18, 24, 16),
                  child: Column(
                    key: ValueKey(_step),
                    crossAxisAlignment: CrossAxisAlignment.stretch,
                    mainAxisSize: MainAxisSize.min,
                    children: [
                      if (_joining)
                        SpaceField(
                          'Код приглашения',
                          _invitation,
                          onChanged: (_) => setState(() {}),
                        )
                      else
                        ...switch (_step) {
                          0 => _details(),
                          1 => _addressFields(),
                          2 => _structure(),
                          _ => _summary(),
                        },
                      if (_busy) const LinearProgressIndicator(),
                      if (error != null)
                        Semantics(
                          liveRegion: true,
                          child: Text(
                            error,
                            style: TextStyle(color: colors.danger),
                          ),
                        ),
                    ],
                  ),
                ),
              ),
              Divider(height: 1, color: colors.borderSubtle),
              Padding(
                key: const ValueKey('wizard.footer'),
                padding: const EdgeInsets.symmetric(
                  vertical: 12,
                  horizontal: 20,
                ),
                child: OverflowBar(
                  alignment: MainAxisAlignment.spaceBetween,
                  spacing: 10,
                  children: [
                    TextButton(
                      onPressed: close,
                      child: Text(_requestId != null ? 'Закрыть' : 'Отмена'),
                    ),
                    FilledButton.icon(
                      iconAlignment: IconAlignment.end,
                      onPressed:
                          !current ||
                              _busy ||
                              (_joining
                                  ? _invitation.text.trim().isEmpty
                                  : !_valid)
                          ? null
                          : _joining || _step == 3
                          ? _submit
                          : () => _changeStep(_step + 1),
                      icon: Icon(
                        _step < 3 && !_joining
                            ? Icons.arrow_forward
                            : Icons.check,
                        size: 18,
                      ),
                      label: Text(
                        _joining
                            ? 'Войти'
                            : _step < 3
                            ? 'Далее'
                            : _requestId == null
                            ? 'Создать сообщество'
                            : 'Повторить запрос',
                      ),
                    ),
                  ],
                ),
              ),
            ],
          ),
        ),
      ),
    );
  }

  List<Widget> _details() => [
    Row(
      children: [
        if (_avatar case final bytes?)
          CircleAvatar(radius: 32, foregroundImage: MemoryImage(bytes))
        else
          CircleAvatar(
            radius: 32,
            backgroundColor: GrchatColors.of(context).surfaceSelected,
            child: Icon(
              Icons.add_a_photo_outlined,
              color: GrchatColors.of(context).accent,
            ),
          ),
        const SizedBox(width: 14),
        Expanded(
          child: Column(
            crossAxisAlignment: CrossAxisAlignment.start,
            children: [
              const Text(
                'Аватар сообщества',
                style: TextStyle(fontWeight: FontWeight.w600),
              ),
              Wrap(
                children: [
                  TextButton(
                    onPressed: _pickingAvatar ? null : _pickAvatar,
                    child: Text(
                      _avatar == null ? 'Выбрать изображение' : 'Изменить',
                    ),
                  ),
                  if (_avatar != null)
                    TextButton(
                      onPressed: () => setState(() => _avatar = null),
                      child: const Text('Удалить'),
                    ),
                ],
              ),
            ],
          ),
        ),
      ],
    ),
    const SizedBox(height: 16),
    SpaceField('Название', _name, limit: 64, onChanged: (_) => setState(() {})),
    SpaceField('Описание', _description, limit: 512, lines: 2),
    const Text(
      'Кто может присоединиться?',
      style: TextStyle(fontWeight: FontWeight.w600),
    ),
    const SizedBox(height: 9),
    AccessChoices(
      isPrivate: _private,
      onChanged: (value) => setState(() => _private = value),
    ),
  ];

  List<Widget> _addressFields() => [
    _identity(),
    const SizedBox(height: 24),
    SpaceField(
      'Уникальный адрес',
      _address,
      prefix: 'server/',
      onChanged: (_) => _changedAddress(),
    ),
    if (_availability == _Address.checking) const LinearProgressIndicator(),
    const SizedBox(height: 8),
    Semantics(
      liveRegion: true,
      child: Row(
        children: [
          Icon(
            switch (_availability) {
              _Address.free => Icons.check_circle_outline,
              _Address.taken ||
              _Address.invalid ||
              _Address.unavailable => Icons.error_outline,
              _ => Icons.info_outline,
            },
            size: 20,
            color: switch (_availability) {
              _Address.free => GrchatColors.of(context).success,
              _Address.taken ||
              _Address.invalid ||
              _Address.unavailable => GrchatColors.of(context).danger,
              _ => GrchatColors.of(context).textSecondary,
            },
          ),
          const SizedBox(width: 8),
          Expanded(
            child: Text(switch (_availability) {
              _Address.initial =>
                'От 3 до 24 латинских букв, цифр или знаков подчёркивания.',
              _Address.checking => 'Проверяем адрес на сервере…',
              _Address.free => 'Адрес свободен',
              _Address.taken => 'Адрес занят',
              _Address.invalid => 'Некорректный адрес',
              _Address.unavailable =>
                'Проверка адреса недоступна на этом сервере',
            }),
          ),
        ],
      ),
    ),
    const SizedBox(height: 18),
    if (const bool.fromEnvironment('GRCHAT_ATLAS31_DEMO'))
      Padding(
        padding: const EdgeInsets.only(bottom: 16),
        child: Text(
          'Демонстрация · локальная проверка адреса',
          style: TextStyle(color: GrchatColors.of(context).textSecondary),
        ),
      ),
    if (_availability == _Address.unavailable)
      Align(
        alignment: AlignmentDirectional.centerStart,
        child: TextButton(
          onPressed: _changedAddress,
          child: const Text('Проверить ещё раз'),
        ),
      ),
  ];

  List<Widget> _structure() => [
    const Text('Категории', style: TextStyle(fontWeight: FontWeight.w600)),
    const SizedBox(height: 8),
    for (final (index, category) in _categories.indexed)
      TextFormField(
        key: ValueKey(('category', index, _categoryRevision)),
        initialValue: category,
        maxLength: 64,
        decoration: InputDecoration(
          labelText: 'Категория ${index + 1}',
          suffixIcon: PopupMenuButton<int>(
            popUpAnimationStyle: AtlasMotion.menu(context),
            tooltip: 'Действия категории ${index + 1}',
            onSelected: (destination) => _rearrangeCategory(index, destination),
            itemBuilder: (_) => [
              if (index > 0)
                PopupMenuItem(value: index - 1, child: const Text('Выше')),
              if (index + 1 < _categories.length)
                PopupMenuItem(value: index + 1, child: const Text('Ниже')),
              const PopupMenuItem(value: -1, child: Text('Удалить категорию')),
            ],
          ),
        ),
        onChanged: (name) => setState(() => _categories[index] = name),
      ),
    Align(
      alignment: AlignmentDirectional.centerStart,
      child: TextButton.icon(
        onPressed: _categories.length >= 12
            ? null
            : () => setState(() => _categories.add('')),
        icon: const Icon(Icons.create_new_folder_outlined),
        label: const Text('Добавить категорию'),
      ),
    ),
    const SizedBox(height: 16),
    const Text('Комнаты', style: TextStyle(fontWeight: FontWeight.w600)),
    for (final (index, room) in _rooms.indexed)
      ListTile(
        iconColor: GrchatColors.of(context).accent,
        shape: RoundedRectangleBorder(borderRadius: BorderRadius.circular(12)),
        contentPadding: EdgeInsets.zero,
        leading: Icon(
          room.type == 'voice' ? Icons.volume_up_outlined : Icons.tag,
        ),
        title: Text(room.name, maxLines: 1, overflow: TextOverflow.ellipsis),
        subtitle: Text(
          room.category < 0 ? 'Без категории' : _categories[room.category],
        ),
        onTap: () => _editRoom(index),
        trailing: Row(
          mainAxisSize: MainAxisSize.min,
          children: [
            if (MediaQuery.sizeOf(context).width >= 590) ...[
              IconButton(
                tooltip: 'Выше',
                onPressed: index == 0
                    ? null
                    : () => _moveRoom(index, index - 1),
                icon: const Icon(Icons.arrow_upward, size: 17),
              ),
              IconButton(
                tooltip: 'Ниже',
                onPressed: index + 1 == _rooms.length
                    ? null
                    : () => _moveRoom(index, index + 1),
                icon: const Icon(Icons.arrow_downward, size: 17),
              ),
            ],
            PopupMenuButton<String>(
              popUpAnimationStyle: AtlasMotion.menu(context),
              tooltip: 'Действия комнаты ${room.name}',
              onSelected: (action) {
                if (action == 'edit') {
                  _editRoom(index);
                  return;
                }
                setState(() {
                  final moved = _rooms.removeAt(index);
                  if (action == 'up') _rooms.insert(index - 1, moved);
                  if (action == 'down') _rooms.insert(index + 1, moved);
                });
              },
              itemBuilder: (_) => [
                const PopupMenuItem(
                  value: 'edit',
                  child: Text('Редактировать'),
                ),
                if (index > 0)
                  const PopupMenuItem(value: 'up', child: Text('Выше')),
                if (index + 1 < _rooms.length)
                  const PopupMenuItem(value: 'down', child: Text('Ниже')),
                const PopupMenuItem(value: 'delete', child: Text('Удалить')),
              ],
            ),
          ],
        ),
      ),
    Align(
      alignment: AlignmentDirectional.centerStart,
      child: TextButton.icon(
        onPressed: _rooms.length >= 32 ? null : () => _editRoom(null),
        icon: const Icon(Icons.add),
        label: const Text('Добавить комнату'),
      ),
    ),
  ];

  void _rearrangeCategory(int oldIndex, int destination) {
    setState(() {
      final name = _categories.removeAt(oldIndex);
      if (destination >= 0) _categories.insert(destination, name);
      for (final (index, room) in _rooms.indexed) {
        final category = room.category;
        if (category < 0) continue;
        final int next;
        if (category == oldIndex) {
          next = destination;
        } else {
          final afterRemoval = category > oldIndex ? category - 1 : category;
          next = destination >= 0 && afterRemoval >= destination
              ? afterRemoval + 1
              : afterRemoval;
        }
        _rooms[index] = (name: room.name, type: room.type, category: next);
      }
      _categoryRevision++;
    });
  }

  void _moveRoom(int from, int to) => setState(() {
    final room = _rooms.removeAt(from);
    _rooms.insert(to, room);
  });

  Widget _identity() => Row(
    children: [
      if (_avatar case final bytes?)
        CircleAvatar(radius: 27, foregroundImage: MemoryImage(bytes))
      else
        Avatar(_name.text, radius: 27),
      const SizedBox(width: 14),
      Expanded(
        child: Column(
          crossAxisAlignment: CrossAxisAlignment.start,
          children: [
            Text(
              _name.text,
              style: Theme.of(context).textTheme.titleLarge,
              maxLines: 2,
              overflow: TextOverflow.ellipsis,
            ),
            if (_step == 3)
              Text(
                addressOf(SearchTargetType.server, _alias),
                style: TextStyle(color: GrchatColors.of(context).accent),
              ),
            Text(
              _private ? 'Приватное сообщество' : 'Открытое сообщество',
              style: TextStyle(color: GrchatColors.of(context).textSecondary),
            ),
          ],
        ),
      ),
    ],
  );

  List<Widget> _summary() => [
    _identity(),
    if (_description.text.trim().isNotEmpty)
      Padding(
        padding: const EdgeInsets.only(top: 12),
        child: Text(_description.text),
      ),
    const Divider(height: 32),
    Text(
      'Комнаты · ${_rooms.length}     Категории · ${_categories.length}',
      style: Theme.of(context).textTheme.titleMedium,
    ),
    for (var index = -1; index < _categories.length; index++)
      if (_rooms.any((room) => room.category == index) || index >= 0) ...[
        const SizedBox(height: 8),
        Text(
          index < 0 ? 'Без категории' : _categories[index],
          style: Theme.of(context).textTheme.titleSmall,
        ),
        for (final room in _rooms.where((room) => room.category == index))
          Padding(
            padding: const EdgeInsets.symmetric(vertical: 8),
            child: Row(
              children: [
                Icon(
                  room.type == 'voice' ? Icons.volume_up_outlined : Icons.tag,
                  size: 19,
                  color: GrchatColors.of(context).accent,
                ),
                const SizedBox(width: 10),
                Expanded(child: Text(room.name)),
              ],
            ),
          ),
      ],
  ];

  Future<void> _editRoom(int? index) async {
    var room = index == null
        ? (name: '', type: 'text', category: -1)
        : _rooms[index];
    final updated = await showEscDialog<_Room>(
      context: context,
      builder: (context) => StatefulBuilder(
        builder: (context, update) => AlertDialog(
          scrollable: true,
          title: const Text('Комната'),
          content: SizedBox(
            width: 420,
            child: Column(
              mainAxisSize: MainAxisSize.min,
              children: [
                TextFormField(
                  autofocus: true,
                  initialValue: room.name,
                  maxLength: 32,
                  decoration: const InputDecoration(labelText: 'Название'),
                  onChanged: (name) => update(
                    () => room = (
                      name: name,
                      type: room.type,
                      category: room.category,
                    ),
                  ),
                ),
                DropdownButton<String>(
                  isExpanded: true,
                  value: room.type,
                  items: const [
                    DropdownMenuItem(value: 'text', child: Text('Текстовая')),
                    DropdownMenuItem(value: 'voice', child: Text('Голосовая')),
                  ],
                  onChanged: (type) => update(
                    () => room = (
                      name: room.name,
                      type: type!,
                      category: room.category,
                    ),
                  ),
                ),
                DropdownButton<int>(
                  isExpanded: true,
                  value: room.category,
                  items: [
                    const DropdownMenuItem(
                      value: -1,
                      child: Text('Без категории'),
                    ),
                    for (final (i, category) in _categories.indexed)
                      DropdownMenuItem(
                        value: i,
                        child: Text(
                          category.isEmpty ? 'Категория ${i + 1}' : category,
                          overflow: TextOverflow.ellipsis,
                        ),
                      ),
                  ],
                  onChanged: (category) => update(
                    () => room = (
                      name: room.name,
                      type: room.type,
                      category: category!,
                    ),
                  ),
                ),
              ],
            ),
          ),
          actions: [
            TextButton(
              onPressed: () => Navigator.pop(context),
              child: const Text('Отмена'),
            ),
            FilledButton(
              onPressed: room.name.trim().length < 2
                  ? null
                  : () => Navigator.pop(context, room),
              child: const Text('Сохранить комнату'),
            ),
          ],
        ),
      ),
    );
    if (!_sameAccount || updated == null) return;
    setState(() {
      if (index == null) {
        _rooms.add(updated);
      } else {
        _rooms[index] = updated;
      }
    });
  }
}
