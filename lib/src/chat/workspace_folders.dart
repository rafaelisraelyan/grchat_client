import 'dart:convert';

import 'package:flutter_riverpod/flutter_riverpod.dart';

import '../app/appearance.dart';
import '../transport/client_request_id.dart';
import '../app/providers.dart';
import '../media/media_cache_provider.dart';

typedef WorkspaceFolder = ({
  String id,
  int icon,
  String name,
  List<String> entries,
});

enum SystemCollection {
  all('Все'),
  personal('Личные'),
  servers('Серверы'),
  channels('Каналы');

  const SystemCollection(this.title);
  final String title;
}

typedef WorkspaceFolders = ({
  List<WorkspaceFolder> items,
  int? selected,
  SystemCollection system,
});

extension CollectionScope on WorkspaceFolders {
  WorkspaceFolder? get current => selected == null ? null : items[selected!];
  String get scopeId =>
      current == null ? 'system:${system.name}' : 'folder:${current!.id}';
  String get label => current?.name ?? system.title;
  bool get personal => current == null && system == SystemCollection.personal;
  bool permits(String entry) {
    if (current case final folder?) return folder.entries.contains(entry);
    return switch (system) {
      SystemCollection.all => true,
      SystemCollection.personal => entry.startsWith('d:'),
      SystemCollection.servers => entry.startsWith('server:'),
      SystemCollection.channels => entry.startsWith('channel:'),
    };
  }
}

final workspaceFoldersProvider =
    NotifierProvider<WorkspaceFolderPreferences, WorkspaceFolders>(
      WorkspaceFolderPreferences.new,
    );

class WorkspaceFolderPreferences extends Notifier<WorkspaceFolders> {
  static const _empty = (
    items: <WorkspaceFolder>[],
    selected: null,
    system: SystemCollection.personal,
  );
  String? _key;
  Future<void> _writes = Future.value();

  @override
  WorkspaceFolders build() {
    final userId = ref.watch(
      sessionProvider.select((session) => session?.userId),
    );
    final connection = ref.watch(connectionProvider);
    final identity = userId == null
        ? null
        : mediaCacheAccount(userId, connection);
    _key = identity == null ? null : 'workspace.folders.v1.$identity';
    final preferences = ref.watch(appearancePreferencesProvider);
    final raw = _key == null ? null : preferences?.getString(_key!);
    if (raw == null) return _empty;
    try {
      final data = jsonDecode(raw) as Map<String, dynamic>;
      final items = [
        for (final (index, item) in (data['items'] as List).indexed)
          (
            id: item['id'] as String? ?? 'legacy-$index',
            icon: (item['icon'] as int? ?? 0).clamp(0, 5),
            name: item['name'] as String,
            entries: List<String>.unmodifiable(
              (item['entries'] as List).toSet(),
            ),
          ),
      ];
      final selected = data['selectedId'] is String
          ? items.indexWhere((f) => f.id == data['selectedId'])
          : data['selected'];
      return (
        system:
            SystemCollection.values
                .where((v) => v.name == data['system'])
                .firstOrNull ??
            ((data['personal'] as bool? ?? selected == null)
                ? SystemCollection.personal
                : SystemCollection.all),
        items: List.unmodifiable(items),
        selected: selected is int && selected >= 0 && selected < items.length
            ? selected
            : null,
      );
    } on FormatException {
      return _empty;
    } on TypeError {
      return _empty;
    }
  }

  void select(int? index, {SystemCollection system = SystemCollection.all}) =>
      _update(state.items, index, system: system);
  void include(String id, String entry) {
    final index = state.items.indexWhere((item) => item.id == id);
    if (index < 0) return;
    final items = [...state.items];
    final old = items[index];
    if (old.entries.contains(entry)) return;
    items[index] = (
      id: id,
      icon: old.icon,
      name: old.name,
      entries: List<String>.unmodifiable([...old.entries, entry]),
    );
    _update(items, state.selected, system: state.system);
  }

  void save(int? index, WorkspaceFolder folder) {
    final items = [...state.items];
    if (index == null) {
      items.add((
        id: newClientRequestId(),
        icon: folder.icon,
        name: folder.name,
        entries: folder.entries,
      ));
    } else {
      items[index] = folder;
    }
    _update(items, index ?? items.length - 1);
  }

  void delete(int index) {
    final items = [...state.items]..removeAt(index);
    final active = state.selected;
    _update(
      items,
      active == null || active == index
          ? null
          : active > index
          ? active - 1
          : active,
      system: state.system,
    );
  }

  void move(int index, int offset) {
    final destination = index + offset;
    if (destination < 0 || destination >= state.items.length) return;
    final items = [...state.items];
    final folder = items.removeAt(index);
    items.insert(destination, folder);
    final active = state.selected;
    _update(
      items,
      active == index
          ? destination
          : active == destination
          ? index
          : active,
      system: state.system,
    );
  }

  void _update(
    List<WorkspaceFolder> items,
    int? selected, {
    SystemCollection system = SystemCollection.all,
  }) {
    state = (
      system: system,
      items: List.unmodifiable(items),
      selected: selected,
    );
    final key = _key;
    final prefs = ref.read(appearancePreferencesProvider);
    if (key == null || prefs == null) return;
    final payload = jsonEncode({
      'selected': selected,
      'selectedId': selected == null ? null : items[selected].id,
      'system': system.name,
      'items': [
        for (final folder in items)
          {
            'id': folder.id,
            'icon': folder.icon,
            'name': folder.name,
            'entries': folder.entries,
          },
      ],
    });
    _writes = _writes
        .then((_) async {
          await prefs.setString(key, payload);
        })
        .catchError((Object _) {});
  }
}
