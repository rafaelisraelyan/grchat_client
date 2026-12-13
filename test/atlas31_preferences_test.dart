import 'dart:convert';

import 'package:flutter_riverpod/flutter_riverpod.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:shared_preferences/shared_preferences.dart';

import 'package:grchat_client/src/app/appearance.dart';
import 'package:grchat_client/src/app/providers.dart';
import 'package:grchat_client/src/auth/auth_repository.dart';
import 'package:grchat_client/src/chat/workspace_folders.dart';
import 'package:grchat_client/src/settings/workspace_preferences.dart';

Session _session(String id) => Session(userId: id, nick: id, token: 'fixture');

void main() {
  test('system scopes and mixed folder membership survive rename, reorder and deletion', () async {
    SharedPreferences.setMockInitialValues({});
    final prefs = await SharedPreferences.getInstance();
    ProviderContainer open() {
      final c = ProviderContainer(
        overrides: [appearancePreferencesProvider.overrideWithValue(prefs)],
      );
      c.read(sessionProvider.notifier).set(_session('atlas33'));
      return c;
    }

    final c = open();
    final actions = c.read(workspaceFoldersProvider.notifier);
    const entries = ['d:lena', 'server:studio', 'channel:journal'];
    for (final name in ['Работа', 'Личные']) {
      actions.save(null, (id: '', icon: 2, name: name, entries: entries));
    }
    final a = c.read(workspaceFoldersProvider).scopeId;
    expect(a, startsWith('folder:'));
    actions.move(1, -1);
    expect(c.read(workspaceFoldersProvider).scopeId, a);
    final folder = c.read(workspaceFoldersProvider).current!;
    actions.save(0, (
      id: folder.id,
      icon: 3,
      name: 'Серверы',
      entries: entries.reversed.toList(),
    ));
    expect(c.read(workspaceFoldersProvider).scopeId, a);
    actions.delete(1);
    expect(
      c.read(workspaceFoldersProvider).current!.entries,
      entries.reversed.toList(),
    );
    actions.select(null, system: SystemCollection.channels);
    await pumpEventQueue();
    c.dispose();
    final restarted = open();
    addTearDown(restarted.dispose);
    final state = restarted.read(workspaceFoldersProvider);
    expect(state.scopeId, 'system:channels');
    expect(state.permits('channel:journal'), isTrue);
    expect(state.permits('server:studio'), isFalse);
    expect(state.permits('d:lena'), isFalse);
    expect(state.items.single.id, folder.id);
    expect(SystemCollection.values.map((g) => g.title), [
      'Все',
      'Личные',
      'Серверы',
      'Каналы',
    ]);
  });

  test('legacy folders retain membership, order and stable selection after migration', () async {
    SharedPreferences.setMockInitialValues({});
    final storage = await SharedPreferences.getInstance();
    ProviderContainer open() {
      final app = ProviderContainer(
        overrides: [appearancePreferencesProvider.overrideWithValue(storage)],
      );
      app.read(sessionProvider.notifier).set(_session('migrate'));
      return app;
    }

    final seed = open();
    seed.read(workspaceFoldersProvider.notifier).select(null);
    await pumpEventQueue();
    seed.dispose();
    final key = storage.getKeys().singleWhere(
      (s) => s.startsWith('workspace.folders.'),
    );
    await storage.setString(
      key,
      jsonEncode({
        'selected': 1,
        'items': [
          {
            'name': 'Работа',
            'entries': ['server:1', 'server:1'],
          },
          {
            'name': 'Длинное название коллекции',
            'entries': [for (var i = 0; i < 60; i++) 'channel:$i'],
          },
        ],
      }),
    );
    final app = open();
    final data = app.read(workspaceFoldersProvider);
    expect(data.selected, 1);
    expect(data.items.first.entries, ['server:1']);
    final selectedId = data.items.last.id;
    app.read(workspaceFoldersProvider.notifier).move(1, -1);
    await pumpEventQueue();
    app.dispose();
    final restored = open();
    addTearDown(restored.dispose);
    final after = restored.read(workspaceFoldersProvider);
    expect(after.selected, 0);
    expect(after.items.first.id, selectedId);
    expect(after.items.first.entries.length, 60);
    expect(jsonDecode(storage.getString(key)!)['selectedId'], selectedId);
  });

  test(
    'Atlas folders retain selection and order per account across restart',
    () async {
      SharedPreferences.setMockInitialValues({});
      final preferences = await SharedPreferences.getInstance();
      ProviderContainer open() => ProviderContainer(
        overrides: [
          appearancePreferencesProvider.overrideWithValue(preferences),
        ],
      );
      final initial = open();
      initial.read(sessionProvider.notifier).set(_session('atlas-alice'));
      final folders = initial.read(workspaceFoldersProvider.notifier);
      folders.save(null, (
        id: '',
        icon: 2,
        name: 'Брифинг',
        entries: ['server:expedition'],
      ));
      folders.save(null, (
        id: '',
        icon: 2,
        name: 'Новости',
        entries: ['channel:journal'],
      ));
      folders.move(1, -1);
      await pumpEventQueue();
      initial.dispose();

      final restarted = open();
      addTearDown(restarted.dispose);
      restarted.read(sessionProvider.notifier).set(_session('atlas-bob'));
      expect(restarted.read(workspaceFoldersProvider).items, isEmpty);
      restarted.read(workspaceFoldersProvider.notifier).save(null, (
        id: '',
        icon: 2,
        name: 'Другая папка',
        entries: ['server:lab'],
      ));
      restarted.read(sessionProvider.notifier).set(_session('atlas-alice'));
      final alice = restarted.read(workspaceFoldersProvider);
      expect(alice.items.map((folder) => folder.name), ['Новости', 'Брифинг']);
      expect(alice.selected, 0);
      expect(alice.items.first.icon, 2);
      expect(alice.items.map((f) => f.id).toSet().length, 2);
      final prefs = restarted.read(workspaceFoldersProvider.notifier);
      for (var i = 0; i < 2; i++) {
        prefs.include(alice.items.first.id, 'server:expedition');
      }
      expect(restarted.read(workspaceFoldersProvider).items.first.entries, [
        'channel:journal',
        'server:expedition',
      ]);
      restarted.read(workspaceFoldersProvider.notifier).delete(0);
      expect(restarted.read(workspaceFoldersProvider).items.single.entries, [
        'server:expedition',
      ]);
      expect(restarted.read(workspaceFoldersProvider).selected, isNull);
      await pumpEventQueue();
      restarted.read(sessionProvider.notifier).set(_session('atlas-bob'));
      expect(
        restarted.read(workspaceFoldersProvider).items.single.name,
        'Другая папка',
      );
    },
  );

  test(
    'Discussion placement defaults to dock and restores a workspace choice',
    () async {
      SharedPreferences.setMockInitialValues({});
      final preferences = await SharedPreferences.getInstance();
      final original = ProviderContainer(
        overrides: [
          appearancePreferencesProvider.overrideWithValue(preferences),
        ],
      );
      expect(
        original.read(discussionPlacementProvider),
        DiscussionPlacement.side,
      );
      await original
          .read(discussionPlacementProvider.notifier)
          .select(DiscussionPlacement.workspace);
      original.dispose();
      final restarted = ProviderContainer(
        overrides: [
          appearancePreferencesProvider.overrideWithValue(preferences),
        ],
      );
      addTearDown(restarted.dispose);
      expect(
        restarted.read(discussionPlacementProvider),
        DiscussionPlacement.workspace,
      );
    },
  );
}
