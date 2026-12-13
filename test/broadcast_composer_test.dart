import 'package:flutter/material.dart';
import 'package:flutter/services.dart';
import 'package:flutter_riverpod/flutter_riverpod.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:shared_preferences/shared_preferences.dart';

import 'package:grchat_client/src/app/theme.dart';
import 'package:grchat_client/src/chat/home_state.dart';
import 'package:grchat_client/src/chat/models.dart';
import 'package:grchat_client/src/chat/widgets/broadcast_composer.dart';

void main() {
  setUp(() => SharedPreferences.setMockInitialValues({}));

  Widget view(
    String account,
    String channel,
    Future<void> Function(String) send,
  ) => ProviderScope(
    child: MaterialApp(
      theme: grchatDark,
      home: Scaffold(
        body: BroadcastComposer(
          key: ValueKey((account, channel)),
          scope: ChannelScope(
            null,
            Channel(id: channel, name: channel, type: 'broadcast'),
          ),
          accountId: account,
          onPublish: (text, _) => send(text),
        ),
      ),
    ),
  );

  String currentText(WidgetTester tester) =>
      tester.widget<TextField>(find.byType(TextField)).controller!.text;

  testWidgets('PUB-01 plain Enter never sends a publication', (tester) async {
    final sent = <String>[];
    await tester.pumpWidget(
      view('author', 'topic', (text) async => sent.add(text)),
    );
    await tester.pump();
    await tester.enterText(find.byType(TextField), 'Публикация');
    await tester.sendKeyEvent(LogicalKeyboardKey.enter);
    await tester.pumpAndSettle();
    expect(sent, isEmpty);
    expect(currentText(tester), startsWith('Публикация'));
    await tester.pump(const Duration(milliseconds: 400));
  });

  testWidgets('draft restores for the same channel and account', (
    tester,
  ) async {
    Future<void> send(String _) async {}
    await tester.pumpWidget(view('author', 'first', send));
    await tester.pump();
    await tester.enterText(find.byType(TextField), 'Текст черновика');
    await tester.pump(const Duration(milliseconds: 400));
    await tester.pumpWidget(view('author', 'second', send));
    await tester.pumpAndSettle();
    expect(currentText(tester), isEmpty);
    await tester.pumpWidget(view('other', 'first', send));
    await tester.pumpAndSettle();
    expect(currentText(tester), isEmpty);
    await tester.pumpWidget(view('author', 'first', send));
    await tester.pumpAndSettle();
    expect(currentText(tester), 'Текст черновика');
  });

  testWidgets('failed publication retains draft, success clears it', (
    tester,
  ) async {
    var fail = true;
    final sent = <String>[];
    Future<void> send(String text) async {
      if (fail) throw StateError('offline');
      sent.add(text);
    }

    await tester.pumpWidget(view('author', 'topic', send));
    await tester.pump();
    await tester.enterText(find.byType(TextField), 'Публикация');
    await tester.pump();
    await tester.tap(find.text('Опубликовать'));
    await tester.pumpAndSettle();
    expect(sent, isEmpty);
    expect(currentText(tester), 'Публикация');
    expect(sent, isEmpty);

    fail = false;
    await tester.tap(find.text('Опубликовать'));
    await tester.pumpAndSettle();
    expect(sent, ['Публикация']);
    expect(currentText(tester), isEmpty);
    final preferences = await SharedPreferences.getInstance();
    expect(preferences.getString('broadcast.draft.v1.author.topic'), isNull);
  });
}
