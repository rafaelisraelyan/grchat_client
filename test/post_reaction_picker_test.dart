import 'package:flutter/gestures.dart';
import 'package:flutter/material.dart';
import 'package:flutter/services.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:grchat_client/src/app/theme.dart';
import 'package:grchat_client/src/chat/post_repository.dart';
import 'package:grchat_client/src/chat/widgets/post_reaction_picker.dart';

import 'find_action_hint.dart';

void main() {
  for (final reduced in [false, true]) {
    testWidgets('reaction menu scale respects reduced motion = $reduced', (
      tester,
    ) async {
      tester.binding.platformDispatcher.accessibilityFeaturesTestValue =
          FakeAccessibilityFeatures(disableAnimations: reduced);
      addTearDown(
        tester.binding.platformDispatcher.clearAccessibilityFeaturesTestValue,
      );
      await tester.pumpWidget(
        MaterialApp(
          theme: grchatDark,
          home: Scaffold(
            body: Center(
              child: PostReactionPicker(
                enabled: true,
                selected: null,
                recent: () => const [],
                onSelected: (_) {},
              ),
            ),
          ),
        ),
      );
      final trigger = tester.widget<IconButton>(find.byType(IconButton).first);
      trigger.focusNode!.requestFocus();
      await tester.pump();
      await tester.pump();
      double scale() => tester
          .widget<Transform>(find.byKey(const ValueKey('reaction.menu.scale')))
          .transform
          .entry(0, 0);
      expect(scale(), closeTo(reduced ? 1 : .945, .0001));
      await tester.pump(const Duration(milliseconds: 145));
      expect(scale(), 1);
      await tester.sendKeyEvent(LogicalKeyboardKey.escape);
      await tester.pumpAndSettle();
      expect(find.byKey(const ValueKey('reaction.menu.scale')), findsNothing);
    });
  }
  testWidgets(
    'hover crosses to the picker and wheel expands without scrolling',
    (tester) async {
      final scroll = ScrollController(initialScrollOffset: 70);
      addTearDown(scroll.dispose);
      final selected = <PostReaction>[];
      await tester.pumpWidget(
        MaterialApp(
          theme: grchatDark,
          home: Scaffold(
            body: ListView(
              controller: scroll,
              children: [
                const SizedBox(height: 410),
                Align(
                  alignment: Alignment.centerRight,
                  child: PostReactionPicker(
                    enabled: true,
                    selected: null,
                    recent: () => const [PostReaction.eyes],
                    onSelected: selected.add,
                  ),
                ),
                const SizedBox(height: 500),
              ],
            ),
          ),
        ),
      );
      final mouse = await tester.createGesture(kind: PointerDeviceKind.mouse);
      addTearDown(mouse.removePointer);
      await mouse.addPointer(location: Offset.zero);
      await mouse.moveTo(tester.getCenter(findActionHint('Выбрать реакцию')));
      await tester.pumpAndSettle();
      expect(find.text('👍'), findsOneWidget);
      expect(find.text('Доступные реакции'), findsNothing);

      final option = tester.getCenter(findActionHint('Огонь'));
      await mouse.moveTo(option);
      await tester.pump(const Duration(milliseconds: 350));
      expect(findActionHint('Больше реакций'), findsOneWidget);
      await tester.sendEventToBinding(
        PointerScrollEvent(position: option, scrollDelta: const Offset(0, -60)),
      );
      await tester.pumpAndSettle();
      expect(scroll.offset, 70);
      expect(find.text('Недавние в начале'), findsOneWidget);
      expect(
        tester.getCenter(find.text('👀')).dx,
        lessThan(tester.getCenter(find.text('👍')).dx),
      );
      await tester.tap(findActionHint('Огонь'));
      await tester.pumpAndSettle();
      expect(selected, [PostReaction.fire]);
      expect(find.text('Реакции'), findsNothing);
      expect(tester.takeException(), isNull);
    },
  );

  testWidgets('keyboard expands, searches and closes at a narrow edge', (
    tester,
  ) async {
    await tester.binding.setSurfaceSize(const Size(270, 320));
    addTearDown(() => tester.binding.setSurfaceSize(null));
    await tester.pumpWidget(
      MaterialApp(
        theme: grchatDark,
        home: Scaffold(
          body: Align(
            alignment: Alignment.bottomRight,
            child: PostReactionPicker(
              enabled: true,
              selected: PostReaction.fire,
              recent: () => const [],
              onSelected: (_) {},
            ),
          ),
        ),
      ),
    );
    final trigger = tester.widget<IconButton>(find.byType(IconButton).first);
    trigger.focusNode!.requestFocus();
    await tester.pumpAndSettle();
    expect(findActionHint('Больше реакций'), findsOneWidget);
    await tester.sendKeyEvent(LogicalKeyboardKey.arrowUp);
    await tester.pumpAndSettle();
    final search = find.byType(TextField);
    expect(search, findsOneWidget);
    expect(tester.getTopLeft(search).dx, greaterThan(0));
    expect(tester.getTopRight(search).dx, lessThan(270));
    await tester.enterText(search, 'огонь');
    await tester.pumpAndSettle();
    expect(find.text('🔥'), findsOneWidget);
    expect(find.text('👀'), findsNothing);
    await tester.sendKeyEvent(LogicalKeyboardKey.escape);
    await tester.pumpAndSettle();
    expect(search, findsNothing);
    expect(trigger.focusNode!.hasPrimaryFocus, isTrue);
    expect(tester.takeException(), isNull);
  });
}
