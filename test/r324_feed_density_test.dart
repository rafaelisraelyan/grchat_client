import 'package:flutter/material.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:grchat_client/src/app/providers.dart';
import 'package:grchat_client/src/auth/auth_repository.dart';
import 'package:grchat_client/src/chat/feed_density.dart';
import 'package:grchat_client/src/chat/widgets/publication_viewport.dart';
import 'package:grchat_client/src/transport/grchat_connection.dart';
import 'package:riverpod/riverpod.dart';
import 'package:shared_preferences/shared_preferences.dart';

class _Peer extends GrchatConnection {
  _Peer(this.server);
  final String server;
  @override
  String get cacheEndpoint => server;
}

void _select(ProviderContainer app, String id) => app
    .read(sessionProvider.notifier)
    .set(Session(userId: id, nick: 'Local', token: ''));

ProviderContainer _app(String server, String user) {
  final app = ProviderContainer(
    overrides: [connectionProvider.overrideWithValue(_Peer(server))],
  );
  addTearDown(app.dispose);
  _select(app, user);
  app.read(feedDensityProvider);
  return app;
}

void main() {
  TestWidgetsFlutterBinding.ensureInitialized();
  setUp(() => SharedPreferences.setMockInitialValues({}));

  test(
    'density persists per endpoint and account without storing a post',
    () async {
      final app = _app('work', 'local');
      expect(app.read(feedDensityProvider).density, FeedDensity.expanded);
      final prefs = await SharedPreferences.getInstance();
      final actions = app.read(feedDensityProvider.notifier);
      await Future.wait([actions.toggle(), actions.toggle(), actions.toggle()]);
      final first = densityPreferenceKey('work', 'local');
      expect(prefs.getKeys(), {first});
      expect(first, isNot(contains('local')));
      expect(prefs.getString(first), 'compact');
      final work = _app('work', 'local'), other = _app('other', 'local');
      await Future<void>.delayed(Duration.zero);
      expect(work.read(feedDensityProvider).density, FeedDensity.compact);
      expect(other.read(feedDensityProvider).density, FeedDensity.expanded);
      _select(app, 'another');
      await Future<void>.delayed(Duration.zero);
      expect(app.read(feedDensityProvider).density, FeedDensity.expanded);
      expect(
        densityPreferenceKey('a|b', 'c'),
        isNot(densityPreferenceKey('a', 'b|c')),
      );
    },
  );

  test(
    'a late read or write cannot erase a new choice after account change',
    () async {
      final app = _app('work', 'one');
      final action = app.read(feedDensityProvider.notifier);
      final first = action.toggle();
      _select(app, 'two');
      app.read(feedDensityProvider);
      final second = action.toggle();
      _select(app, 'three');
      app.read(feedDensityProvider);
      await Future.wait([first, second]);
      await Future<void>.delayed(Duration.zero);
      expect(app.read(feedDensityProvider), (
        density: FeedDensity.expanded,
        saving: false,
        saved: true,
      ));
      final prefs = await SharedPreferences.getInstance();
      expect(prefs.getString(densityPreferenceKey('work', 'one')), 'compact');
      expect(prefs.getString(densityPreferenceKey('work', 'two')), 'compact');
      expect(prefs.containsKey(densityPreferenceKey('work', 'three')), isFalse);
    },
  );

  testWidgets(
    'a lazy viewport keeps its post and pixel inset across both presentations',
    (t) async {
      t.view.devicePixelRatio = 1;
      t.view.physicalSize = const Size(440, 600);
      addTearDown(t.view.resetPhysicalSize);
      addTearDown(t.view.resetDevicePixelRatio);
      var ids = List.generate(2000, (i) => 'post $i');
      var density = FeedDensity.expanded;
      var builds = 0;
      late StateSetter update;
      await t.pumpWidget(
        MaterialApp(
          home: Scaffold(
            body: StatefulBuilder(
              builder: (context, set) {
                update = set;
                return PublicationViewport(
                  ids: ids,
                  density: density,
                  header: const SizedBox(height: 100, child: Text('Статусы')),
                  footer: const SizedBox(height: 80),
                  buildPost: (context, id) {
                    builds++;
                    return SizedBox(
                      height: density == FeedDensity.expanded ? 300 : 100,
                      child: Text(id, key: ValueKey(id)),
                    );
                  },
                );
              },
            ),
          ),
        ),
      );
      Future<void> flip() async {
        update(() => density = density.alternate);
        await t.pumpAndSettle();
        expect(t.takeException(), isNull);
      }

      Finder item(int i) => find.byKey(ValueKey('post $i'));
      double y(int i) => t.getTopLeft(item(i)).dy;
      expect(y(0), 100);
      await flip();
      expect(y(0), 100);
      await flip();
      ScrollPosition position() =>
          t.state<ScrollableState>(find.byType(Scrollable)).position;
      position().jumpTo(100 + 75 * 300 + 26);
      await t.pumpAndSettle();
      expect(y(75), closeTo(-26, .01));
      await flip();
      expect(y(75), closeTo(-26, .01));
      expect(y(76), closeTo(74, .01));
      await flip();
      expect(y(75), closeTo(-26, .01));
      expect(y(76), closeTo(274, .01));
      position().jumpTo(270);
      await t.pumpAndSettle();
      await flip();
      expect(y(75), greaterThan(-100));
      expect(y(75), lessThanOrEqualTo(0));
      expect(builds, lessThan(180));
      update(() => ids = List.of(ids)..remove('post 75'));
      await t.pumpAndSettle();
      expect(item(75), findsNothing);
      expect(item(76), findsOneWidget);
      expect(t.takeException(), isNull);
      position().jumpTo(position().minScrollExtent);
      await t.pumpAndSettle();
      expect(y(0), closeTo(100, .01));
    },
  );
}
