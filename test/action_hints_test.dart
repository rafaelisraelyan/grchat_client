import 'dart:ui' show PointerDeviceKind, SemanticsAction;

import 'package:flutter/material.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:grchat_client/src/widgets/action_hints.dart';

import 'find_action_hint.dart';

void main() {
  testWidgets(
    'ordinary controls keep their semantic tooltip without a bubble',
    (tester) async {
      final semantics = tester.ensureSemantics();
      final button = IconButton(
        tooltip: 'Создать канал',
        onPressed: () {},
        icon: const Icon(Icons.add),
      );
      await tester.pumpWidget(
        MaterialApp(
          home: Scaffold(body: Center(child: button.labelOnly)),
        ),
      );
      final mouse = await tester.createGesture(kind: PointerDeviceKind.mouse);
      await mouse.addPointer(
        location: tester.getCenter(find.byIcon(Icons.add)),
      );
      await tester.pump(const Duration(seconds: 2));
      expect(find.text('Создать канал'), findsNothing);
      final action = tester
          .getSemantics(findActionHint('Создать канал'))
          .getSemanticsData();
      expect(action.tooltip, 'Создать канал');
      expect(action.hasAction(SemanticsAction.tap), isTrue);
      await mouse.removePointer();
      semantics.dispose();
    },
  );

  testWidgets('a microphone hint appears after dwell and clears on exit', (
    tester,
  ) async {
    final critical = IconButton(
      tooltip: 'Выключить микрофон',
      onPressed: () {},
      icon: const Icon(Icons.mic),
    );
    await tester.pumpWidget(
      MaterialApp(
        home: Scaffold(body: Center(child: critical.shortHint)),
      ),
    );
    final mouse = await tester.createGesture(kind: PointerDeviceKind.mouse);
    await mouse.addPointer(location: tester.getCenter(find.byIcon(Icons.mic)));
    await tester.pump(const Duration(milliseconds: 350));
    expect(find.text('Выключить микрофон'), findsNothing);
    await tester.pump(const Duration(milliseconds: 350));
    await tester.pump(const Duration(milliseconds: 150));
    expect(find.text('Выключить микрофон'), findsOneWidget);
    await mouse.moveTo(const Offset(15, 15));
    await tester.pumpAndSettle();
    expect(find.text('Выключить микрофон'), findsNothing);
    await mouse.removePointer();
  });
}
