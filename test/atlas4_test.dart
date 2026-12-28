import 'package:flutter_riverpod/flutter_riverpod.dart';
import 'package:grchat_client/src/auth/auth_screen.dart';
import 'package:grchat_client/src/settings/settings_screen.dart';
import 'package:flutter/material.dart';
import 'package:flutter/gestures.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:grchat_client/src/app/theme.dart';
import 'package:grchat_client/src/chat/adaptive_workspace.dart';
import 'package:grchat_client/src/chat/widgets/space_creation.dart';
import 'package:grchat_client/src/chat/widgets/channel_feed.dart';

void main() {
  testWidgets('Atlas auth and settings with keyboard, light and dark', (
    t,
  ) async {
    t.view.devicePixelRatio = 1;
    addTearDown(t.view.resetDevicePixelRatio);
    addTearDown(t.view.resetPhysicalSize);
    for (final size in [
      const Size(320, 640),
      const Size(390, 844),
      const Size(820, 1180),
      const Size(1440, 900),
    ]) {
      t.view.physicalSize = size;
      for (final scale in [1.0, 1.3, 2.0]) {
        for (final theme in [grchatLight, grchatDark]) {
          for (final screen in [const AuthScreen(), const SettingsScreen()]) {
            await t.pumpWidget(
              ProviderScope(
                child: MaterialApp(
                  theme: theme,
                  home: MediaQuery(
                    data: MediaQueryData(
                      size: size,
                      textScaler: TextScaler.linear(scale),
                      disableAnimations: true,
                      viewInsets: EdgeInsets.only(
                        bottom: size.width < 500 ? 220 : 0,
                      ),
                    ),
                    child: screen,
                  ),
                ),
              ),
            );
            await t.pumpAndSettle();
            expect(t.takeException(), isNull, reason: '$screen $size $scale');
          }
        }
      }
    }
  });

  test('Atlas pair weights use known dimensions only', () {
    expect(albumWeight(null, 1.3), 100);
    expect(albumWeight(1.3, null), 100);
    expect(albumWeight(.3, 2), 90);
    expect(albumWeight(2, .3), 170);
    expect(albumWeight(1.25, 1), 125);
  });
  testWidgets('Atlas group contacts, manual entry and removal', (t) async {
    String? result;
    await t.pumpWidget(
      MaterialApp(
        theme: grchatDark,
        home: Builder(
          builder: (context) => TextButton(
            onPressed: () async {
              result = await launchAtlas(
                context,
                'all',
                (_) {},
                contacts: const ['lena', 'alex'],
              );
            },
            child: const Text('start'),
          ),
        ),
      ),
    );
    await t.tap(find.text('start'));
    await t.pumpAndSettle();
    await t.ensureVisible(find.text('Создать группу'));
    await t.tap(find.text('Создать группу'));
    await t.pumpAndSettle();
    await t.tap(find.text('lena'));
    await t.pumpAndSettle();
    expect(find.text('@lena'), findsOneWidget);
    await t.tap(find.text('alex'));
    await t.pumpAndSettle();
    t.widget<InputChip>(find.byType(InputChip).last).onDeleted!();
    await t.pumpAndSettle();
    await t.enterText(find.byType(TextField), '@lena, @mira');
    await t.pumpAndSettle();
    await t.tap(find.widgetWithText(FilledButton, 'Создать группу'));
    await t.pumpAndSettle();
    expect(result, 'members:lena,mira');
  });

  test('Atlas album preserves order, including overflow after five', () {
    for (var n = 1; n < 22; n++) {
      final rows = albumRows(n);
      expect([
        for (final row in rows)
          for (var j = 0; j < row.count; j++) row.start + j,
      ], List.generate(n, (i) => i));
    }
    expect(albumRows(5).map((r) => r.count), [2, 1, 2]);
    expect(groupNames(' @alice, @bob;alice '), ['alice', 'bob']);
  });
  testWidgets('Atlas launcher viewport and type matrix', (tester) async {
    tester.view.devicePixelRatio = 1;
    addTearDown(tester.view.resetDevicePixelRatio);
    addTearDown(tester.view.resetPhysicalSize);
    for (final (x, y) in [
      (1920, 1080),
      (1440, 900),
      (1366, 768),
      (1280, 720),
      (1024, 768),
      (1024, 1366),
      (820, 1180),
      (768, 1024),
      (430, 932),
      (390, 844),
      (360, 800),
      (320, 640),
      (360, 740),
      (1280, 800),
      (1024, 720),
    ]) {
      for (final size in [
        Size(x.toDouble(), y.toDouble()),
        Size(y.toDouble(), x.toDouble()),
      ]) {
        for (final scale in [1.0, 1.3, 2.0]) {
          tester.view.physicalSize = size;
          final l = AdaptiveWorkspaceLayout.resolve(
            width: size.width,
            textScale: scale,
            publication: true,
            detailsRequested: false,
          );
          if (size.width == 1440 && scale == 1) {
            expect(l.sidebar, 366);
            expect(l.railExtent, 84);
          }
          if (l.hasSidebar) {
            expect(
              size.width - l.sidebar - l.railExtent - 2 * (l.inset + l.gap),
              greaterThanOrEqualTo(l.readingMinimum),
            );
          }
          await tester.pumpWidget(
            MaterialApp(
              theme: GrchatTheme.deepPetrol.darkTheme,
              home: MediaQuery(
                data: MediaQueryData(
                  size: size,
                  textScaler: TextScaler.linear(scale),
                  disableAnimations: true,
                  viewInsets: EdgeInsets.only(
                    bottom: size.height < 500 ? 120 : 0,
                  ),
                ),
                child: CreateHub(scope: 'all', onQuery: (_) {}),
              ),
            ),
          );
          await tester.pump();
          expect(tester.takeException(), isNull, reason: '$size $scale');
          expect(find.text('Создать сервер'), findsOneWidget);
        }
      }
    }
  });
  testWidgets(
    'hover reversal preserves card bounds and group back keeps query',
    (tester) async {
      await tester.pumpWidget(
        MaterialApp(
          theme: grchatLight,
          home: CreateHub(scope: 'all', onQuery: (_) {}),
        ),
      );
      await tester.pumpAndSettle();
      final card = find.byKey(const ValueKey('launch.dm'));
      final rect = tester.getRect(card);
      final pointer = await tester.createGesture(kind: PointerDeviceKind.mouse);
      await pointer.addPointer(location: Offset.zero);
      for (final ms in [80, 160, 320]) {
        await pointer.moveTo(rect.center);
        await tester.pump();
        await tester.pump(Duration(milliseconds: ms));
        expect(tester.getRect(card), rect);
        await pointer.moveTo(Offset.zero);
        await tester.pump(const Duration(milliseconds: 40));
      }
      await pointer.removePointer();
      await tester.enterText(find.byType(TextField), '@lena');
      await tester.tap(find.text('Создать группу'));
      await tester.pumpAndSettle();
      await tester.tap(find.byTooltip('Назад'));
      await tester.pumpAndSettle();
      expect(find.text('@lena'), findsOneWidget);
    },
  );
}
