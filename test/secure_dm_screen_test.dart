import 'package:flutter/material.dart';
import 'package:flutter/gestures.dart' show PointerDeviceKind;
import 'package:flutter_test/flutter_test.dart';
import 'package:grchat_client/src/app/theme.dart';
import 'package:grchat_client/src/secure/secure_dm.dart';
import 'package:grchat_client/src/secure/secure_dm_screen.dart';

void main() {
  testWidgets('Mouse selection opens a transient secure quote command', (
    t,
  ) async {
    final query = TextEditingController();
    addTearDown(query.dispose);
    String? selected;
    await t.pumpWidget(
      MaterialApp(
        theme: grchatDark,
        home: Scaffold(
          body: SecureHistory(
            query: query,
            messages: const [
              SecureText(id: 'one', mine: true, text: 'original fragment'),
            ],
            onQuote: (item, value) => selected = value,
          ),
        ),
      ),
    );
    expect(find.text('Цитировать'), findsNothing);
    final text = find.byType(SelectableText);
    final mouse = await t.startGesture(
      t.getTopLeft(text) + const Offset(2, 8),
      kind: PointerDeviceKind.mouse,
    );
    await mouse.moveBy(const Offset(80, 0));
    await mouse.up();
    await t.pumpAndSettle();
    expect(find.text('Цитировать'), findsOneWidget);
    await t.tap(find.text('Цитировать'));
    await t.pumpAndSettle();
    expect(selected, isNotNull);
    expect('original fragment'.contains(selected!), isTrue);
    expect(find.text('Цитировать'), findsNothing);
  });

  testWidgets(
    'Secure history exposes scoped actions and tombstones at 280 dp',
    (t) async {
      final query = TextEditingController();
      addTearDown(query.dispose);
      final commands = <String>[];
      await t.pumpWidget(
        MaterialApp(
          theme: grchatDark,
          home: Scaffold(
            body: MediaQuery(
              data: const MediaQueryData(textScaler: TextScaler.linear(1.6)),
              child: SingleChildScrollView(
                child: SizedBox(
                  width: 280,
                  child: SecureHistory(
                    query: query,
                    messages: const [
                      SecureText(
                        id: 'one',
                        mine: true,
                        text: 'Оригинал',
                        pinned: true,
                        edited: true,
                      ),
                      SecureText(
                        id: 'two',
                        mine: false,
                        text: 'Ответ',
                        replyTo: 'one',
                        quote: 'ригин',
                      ),
                      SecureText(
                        id: 'three',
                        mine: false,
                        text: '',
                        deleted: true,
                      ),
                    ],
                    onReply: (_) {},
                    onAction: (message, action) =>
                        commands.add('${message.id}/$action'),
                  ),
                ),
              ),
            ),
          ),
        ),
      );
      expect(t.takeException(), isNull);
      expect(find.text('↳ ригин'), findsOneWidget);
      expect(find.text('Сообщение удалено'), findsOneWidget);
      expect(find.byTooltip('Действия с сообщением'), findsNWidgets(2));
      await t.tap(find.byTooltip('Действия с сообщением').first);
      await t.pumpAndSettle();
      expect(find.text('Изменить'), findsOneWidget);
      expect(find.text('Переслать в секретный чат'), findsNothing);
      expect(find.text('Цитировать'), findsNothing);
      await t.tap(find.text('Открепить'));
      await t.pumpAndSettle();
      await t.tap(find.byTooltip('Действия с сообщением').last);
      await t.pumpAndSettle();
      expect(find.text('Изменить'), findsNothing);
      expect(find.text('Удалить'), findsNothing);
      await t.tap(find.text('🔥'));
      await t.pumpAndSettle();
      expect(commands, ['one/pin', 'two/🔥']);
      expect(t.takeException(), isNull);
    },
  );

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
