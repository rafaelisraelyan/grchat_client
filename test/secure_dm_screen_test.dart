import 'package:flutter/material.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:grchat_client/src/app/theme.dart';
import 'package:grchat_client/src/secure/secure_dm.dart';
import 'package:grchat_client/src/secure/secure_dm_screen.dart';

void main() {
  testWidgets('Only an established session displays a lock across palettes', (
    t,
  ) async {
    for (final preset in GrchatTheme.values) {
      final theme = preset == GrchatTheme.light
          ? grchatLight
          : preset.darkTheme;
      for (final phase in SecurePhase.values) {
        await t.pumpWidget(
          MaterialApp(
            theme: theme,
            home: Scaffold(
              body: MediaQuery(
                data: const MediaQueryData(textScaler: TextScaler.linear(1.6)),
                child: SingleChildScrollView(
                  child: SizedBox(
                    width: 280,
                    child: SecureStatusPanel(phase: phase, epoch: 1),
                  ),
                ),
              ),
            ),
          ),
        );
        expect(t.takeException(), isNull);
        expect(find.byKey(const ValueKey('secure.status')), findsOneWidget);
        expect(
          find.byIcon(Icons.lock_outline_rounded),
          phase == SecurePhase.protected ? findsOneWidget : findsNothing,
        );
      }
    }
  });

  testWidgets('Private search filters only locally available history', (
    t,
  ) async {
    final query = TextEditingController();
    addTearDown(query.dispose);
    await t.pumpWidget(
      MaterialApp(
        theme: grchatDark,
        home: Scaffold(
          body: SingleChildScrollView(
            child: SecureHistory(
              query: query,
              messages: const [
                SecureText(mine: true, text: 'зима'),
                SecureText(mine: false, text: 'ЛЕТО'),
              ],
            ),
          ),
        ),
      ),
    );
    expect(find.text('зима'), findsOneWidget);
    await t.enterText(find.byType(TextField), 'леТ');
    await t.pump();
    expect(find.text('ЛЕТО'), findsOneWidget);
    expect(find.text('зима'), findsNothing);
    await t.tap(find.byTooltip('Показать в переписке'));
    await t.pump();
    expect(find.text('зима'), findsOneWidget);
    await t.tap(find.text('К результатам поиска'));
    await t.pump();
    expect(query.text, 'леТ');
    expect(find.text('зима'), findsNothing);
    await t.tap(find.byTooltip('Очистить поиск'));
    await t.pump();
    expect(find.text('зима'), findsOneWidget);
  });
}
