import 'package:flutter/material.dart';
import 'package:flutter_riverpod/flutter_riverpod.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:grchat_client/src/app/providers.dart';
import 'package:grchat_client/src/app/theme.dart';
import 'package:grchat_client/src/auth/auth_repository.dart';
import 'package:grchat_client/src/chat/discovery_repository.dart';
import 'package:grchat_client/src/chat/social_publications.dart';
import 'package:grchat_client/src/chat/widgets/publication_preferences.dart';
import 'package:grchat_client/src/transport/grchat_connection.dart';

Finder _key(String name) =>
    find.byKey(ValueKey<String>('social.preferences.$name'));

Future<void> _tap(WidgetTester tester, String name) async {
  final target = _key(name);
  await tester.ensureVisible(target);
  await tester.pumpAndSettle();
  await tester.tap(target);
  await tester.pumpAndSettle();
}

Session _session(String token) =>
    Session(userId: 'one', nick: 'one', token: token);

Future<ProviderContainer> _open(
  WidgetTester tester, {
  bool compact = false,
}) async {
  await tester.binding.setSurfaceSize(
    compact ? const Size(320, 600) : const Size(1920, 1080),
  );
  addTearDown(() => tester.binding.setSurfaceSize(null));
  final connection = GrchatConnection();
  final scope = ProviderContainer(
    overrides: [connectionProvider.overrideWithValue(connection)],
  );
  addTearDown(connection.dispose);
  addTearDown(scope.dispose);
  scope.read(sessionProvider.notifier).set(_session('first'));
  await tester.pumpWidget(
    UncontrolledProviderScope(
      container: scope,
      child: MaterialApp(
        theme: compact ? GrchatTheme.defaultTheme.darkTheme : grchatLight,
        builder: (context, child) => MediaQuery(
          data: MediaQuery.of(context)
              .copyWith(textScaler: TextScaler.linear(compact ? 2 : 1)),
          child: child!,
        ),
        home: Scaffold(
          body: Builder(
            builder: (context) => TextButton(
              onPressed: () => showPublicationPreferences(context),
              child: const Text('Open'),
            ),
          ),
        ),
      ),
    ),
  );
  await tester.tap(find.text('Open'));
  await tester.pumpAndSettle();
  return scope;
}

void main() {
  for (final compact in [true, false]) {
    testWidgets('restore only one hidden publication compact=$compact', (
      t,
    ) async {
      final scope = await _open(t, compact: compact);
      final rank = scope.read(publicationPreferencesProvider.notifier);
      DiscoveryItem post(String id) => DiscoveryItem({
        'id': id,
        'kind': 'post',
        'nick': 'private author',
        'snippet': 'private text',
        'channel_id': 'source',
        'created_at': '2026-01-01T00:00:00Z',
      });
      rank.configure(const PublicationPreferences(visits: true));
      rank.hide(post('one'));
      rank.hide(post('two'));
      await t.pumpAndSettle();
      await _tap(t, 'hidden');
      expect(find.textContaining('private'), findsNothing);
      expect(
        find.byTooltip('Вернуть публикацию №1 в рекомендации'),
        findsOneWidget,
      );
      expect(
        find.byTooltip('Вернуть публикацию №2 в рекомендации'),
        findsOneWidget,
      );
      expect(
        t.getSize(_key('restore.one')).shortestSide,
        greaterThanOrEqualTo(44),
      );
      await _tap(t, 'restore.one');
      expect(rank.isHidden(post('one')), isFalse);
      expect(rank.isHidden(post('two')), isTrue);
      expect(scope.read(publicationPreferencesProvider).visits, isTrue);
      await _tap(t, 'restore.two');
      expect(_key('hidden'), findsNothing);
      expect(t.takeException(), isNull);
    });

    testWidgets('explicit choices, hide and reset compact=$compact', (
      tester,
    ) async {
      final scope = await _open(tester, compact: compact);
      final rank = scope.read(publicationPreferencesProvider.notifier);
      final item = DiscoveryItem({
        'id': 'post',
        'kind': 'post',
        'channel_id': 'source',
        'nick': 'author',
        'snippet': 'Publication',
        'created_at': '2026-01-01T00:00:00Z',
      });
      rank.hide(item);
      PublicationPreferences prefs() =>
          scope.read(publicationPreferencesProvider);
      expect(
        tester.getSize(_key('panel')).width / (compact ? 320 : 1920),
        inInclusiveRange(.27, .85),
      );
      for (final name in ['close', 'reset']) {
        final size = tester.getSize(_key(name));
        expect(size.height, greaterThanOrEqualTo(44));
        expect(size.width, greaterThanOrEqualTo(44));
      }
      await _tap(tester, 'visits');
      expect(prefs().visits, isFalse);
      await _tap(tester, 'cancel');
      expect(prefs().visits, isFalse);
      await _tap(tester, 'visits');
      await _tap(tester, 'confirm');
      expect(prefs().visits, isTrue);
      await _tap(tester, 'feedback');
      expect(prefs().feedback, isFalse);
      await _tap(tester, 'confirm');
      expect(prefs().feedback, isTrue);
      await _tap(tester, 'friends');
      await _tap(tester, 'seen');
      expect(prefs().friendActivity, isFalse);
      expect(prefs().downrankSeen, isFalse);
      await _tap(tester, 'visits');
      await _tap(tester, 'feedback');
      expect(prefs().feedback || prefs().visits, isFalse);
      await _tap(tester, 'reset');
      expect(rank.isHidden(item), isTrue);
      await _tap(tester, 'confirm');
      expect(rank.isHidden(item), isFalse);
      expect(prefs().downrankSeen && prefs().friendActivity, isTrue);
      await _tap(tester, 'close');
      expect(_key('panel'), findsNothing);
      expect(tester.takeException(), isNull);
    });
  }

  testWidgets('pending opt-in cannot survive replacement of the same account', (
    tester,
  ) async {
    final scope = await _open(tester);
    await _tap(tester, 'visits');
    final stale = tester.widget<FilledButton>(_key('confirm')).onPressed!;
    scope.read(sessionProvider.notifier).set(_session('second'));
    stale();
    await tester.pumpAndSettle();
    expect(_key('panel'), findsNothing);
    expect(scope.read(publicationPreferencesProvider).visits, isFalse);
    expect(tester.takeException(), isNull);
  });
}
