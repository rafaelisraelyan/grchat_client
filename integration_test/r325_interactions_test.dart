import 'package:flutter/material.dart';
import 'package:flutter/services.dart';
import 'package:flutter_riverpod/flutter_riverpod.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:grchat_client/src/app/theme.dart';
import 'package:grchat_client/src/chat/discovery_repository.dart';
import 'package:grchat_client/src/chat/home_state.dart';
import 'package:grchat_client/src/chat/social_publications.dart';
import 'package:grchat_client/src/chat/widgets/album_order.dart';
import 'package:grchat_client/src/chat/widgets/dialogs.dart';
import 'package:grchat_client/src/chat/widgets/post_reaction_picker.dart';
import 'package:grchat_client/src/chat/widgets/publication_preferences.dart';
import 'package:integration_test/integration_test.dart';
import 'package:shared_preferences/shared_preferences.dart';

import '../tool/redesign_demo.dart' show createDemoContainer;
import '../tool/redesign_demo_data.dart';
import 'redesign_walkthrough_test.dart' show AtlasEvidence;

void main() {
  IntegrationTestWidgetsFlutterBinding.ensureInitialized();
  testWidgets('Atlas interactions on a synthetic Windows account', (t) async {
    SharedPreferences.setMockInitialValues({});
    final demo = DemoConnection();
    final scope = await createDemoContainer(demo);
    addTearDown(scope.dispose);
    final home = scope.read(homeStateProvider.notifier);
    await home.init();
    await home.selectDm(
      scope.read(homeStateProvider).dms.firstWhere((d) => d.id == 'lena'),
    );
    final boundary = GlobalKey();
    final capture = AtlasEvidence(
      t,
      boundary,
      const String.fromEnvironment(
        'GRCHAT_INTERACTION_EVIDENCE',
        defaultValue: String.fromEnvironment('GRCHAT_REDESIGN_EVIDENCE'),
      ),
      const String.fromEnvironment('GRCHAT_REDESIGN_REVISION'),
    );
    final enabled = ValueNotifier(true);
    addTearDown(enabled.dispose);
    t.view.devicePixelRatio = 1;
    addTearDown(t.view.resetDevicePixelRatio);
    addTearDown(t.view.resetPhysicalSize);
    Finder keyed(String id) => find.byKey(ValueKey(id));
    Future<void> tap(Finder finder) async {
      await t.ensureVisible(finder);
      await t.pumpAndSettle();
      await t.tap(finder);
      await t.pumpAndSettle();
    }

    for (final compact in [false, true]) {
      final mode = compact ? 'light' : 'dark';
      t.view.physicalSize = compact
          ? const Size(400, 600)
          : const Size(960, 720);
      await t.pumpWidget(
        RepaintBoundary(
          key: boundary,
          child: UncontrolledProviderScope(
            container: scope,
            child: MaterialApp(
              key: ValueKey(mode),
              theme: compact ? grchatLight : grchatDark,
              builder: (context, child) => MediaQuery(
                data: MediaQuery.of(context)
                    .copyWith(textScaler: TextScaler.linear(compact ? 2 : 1)),
                child: child!,
              ),
              home: Scaffold(
                body: Builder(
                  builder: (context) => Stack(
                    children: [
                      Center(
                        child: Column(
                          mainAxisSize: MainAxisSize.min,
                          children: [
                            TextButton(
                              onPressed: () => showAlbumOrder(context, [
                                for (final name in [
                                  'Панорама.jpg',
                                  'Лес.jpg',
                                  'Маршрут.mp4',
                                ])
                                  (name: name, path: null),
                              ], confirm: 'Готово'),
                              child: const Text('Альбом'),
                            ),
                            TextButton(
                              onPressed: () => showForwardCopy(
                                context,
                                scope.read(homeStateProvider).messages.first,
                              ),
                              child: const Text('Переслать'),
                            ),
                            TextButton(
                              onPressed: () =>
                                  showPublicationPreferences(context),
                              child: const Text('Рекомендации'),
                            ),
                          ],
                        ),
                      ),
                      Align(
                        alignment: Alignment.bottomRight,
                        child: ValueListenableBuilder<bool>(
                          valueListenable: enabled,
                          builder: (_, active, _) => PostReactionPicker(
                            enabled: active,
                            selected: null,
                            recent: () => const [],
                            onSelected: (_) {},
                          ),
                        ),
                      ),
                    ],
                  ),
                ),
              ),
            ),
          ),
        ),
      );
      await t.pumpAndSettle();
      await tap(find.text('Альбом'));
      await capture.save('album-$mode', mode);
      await tap(keyed('album.move.0.1'));
      expect(
        t.getTopLeft(keyed('album.row.0')).dy,
        greaterThan(t.getTopLeft(keyed('album.row.1')).dy),
      );
      await tap(keyed('album.apply'));
      await tap(find.byIcon(Icons.add_reaction_outlined));
      await capture.save('quick-$mode', mode);
      await tap(keyed('reaction.more'));
      await capture.save('expanded-$mode', mode);
      enabled.value = false;
      await t.pumpAndSettle();
      expect(keyed('reaction.menu.scale'), findsNothing);
      await capture.save('busy-$mode', mode);
      await t.sendKeyEvent(LogicalKeyboardKey.escape);
      enabled.value = true;
      await t.pumpAndSettle();
      await tap(find.text('Переслать'));
      if (!compact) await tap(keyed('forward.pin.d:team'));
      // Pinning moves the row above the lazy viewport. Scroll back to the
      // saved destinations before centring the row for the capture.
      await t.drag(find.byType(ListView).last, const Offset(0, 600));
      await t.pumpAndSettle();
      final pin = keyed('forward.pin.d:team');
      await Scrollable.ensureVisible(t.element(pin), alignment: .5);
      await t.pumpAndSettle();
      expect(pin.hitTestable(), findsOneWidget);
      await capture.save('forward-$mode', mode);
      await t.sendKeyEvent(LogicalKeyboardKey.escape);
      await t.pumpAndSettle();
      final rank = scope.read(publicationPreferencesProvider.notifier);
      for (final id in ['one', 'two']) {
        rank.hide(
          DiscoveryItem({
            'kind': 'post',
            'nick': 'demo',
            'id': id,
            'channel_id': 'source',
            'created_at': '2026-01-01T10:00:00Z',
          }),
        );
      }
      await tap(find.text('Рекомендации'));
      await tap(keyed('social.preferences.hidden'));
      await t.ensureVisible(keyed('social.preferences.restore.two'));
      await t.pumpAndSettle();
      await capture.save('restore-$mode', mode);
      await tap(keyed('social.preferences.restore.two'));
      expect(keyed('social.preferences.restore.one'), findsOneWidget);
      await tap(keyed('social.preferences.close'));
      expect(t.takeException(), isNull);
    }
    await t.pumpWidget(const SizedBox.shrink());
  });
}
