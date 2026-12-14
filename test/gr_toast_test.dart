import 'package:flutter/material.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:grchat_client/src/app/custom_theme.dart';
import 'package:grchat_client/src/app/theme.dart';
import 'package:grchat_client/src/widgets/toast.dart';

const _composer = Key('composer');
const _toast = ValueKey('gr-toast');

Future<BuildContext> _mount(
  WidgetTester tester, {
  ThemeData? theme,
  double width = 460,
  double composerHeight = 80,
  bool anchored = true,
  bool reduced = false,
  bool accessible = false,
  double scale = 1,
}) async {
  await tester.pumpWidget(
    MaterialApp(
      theme: theme ?? GrchatTheme.atlas.darkTheme,
      themeAnimationDuration: Duration.zero,
      builder: (context, child) => MediaQuery(
        data: MediaQuery.of(context).copyWith(
          disableAnimations: reduced,
          accessibleNavigation: accessible,
          textScaler: TextScaler.linear(scale),
        ),
        child: child!,
      ),
      home: Scaffold(
        body: SizedBox(
          width: width,
          child: Column(
            children: [
              if (anchored)
                const Expanded(child: ToastViewport(child: SizedBox.expand()))
              else
                const Spacer(),
              SizedBox(width: width, key: _composer, height: composerHeight),
            ],
          ),
        ),
      ),
    ),
  );
  return tester.element(find.byKey(_composer));
}

void main() {
  testWidgets(
    'QA A05 long critical notice, constrained height, 2.5x and 240dp',
    (t) async {
      final ctx = await _mount(
        t,
        width: 240,
        composerHeight: 430,
        scale: 2.5,
        accessible: true,
      );
      final before = t.getRect(find.byKey(_composer));
      Toast.error(ctx, 'Связь прервана. ' * 14, critical: true);
      await t.pumpAndSettle();
      await t.pump(const Duration(minutes: 3));
      final toast = t.getRect(find.byKey(_toast));
      expect(toast.bottom, lessThan(before.top));
      expect(toast.width, lessThanOrEqualTo(216));
      expect(t.getRect(find.byKey(_composer)), before);
      expect(find.byType(SingleChildScrollView), findsOneWidget);
      expect(t.takeException(), isNull);
      await t.tap(find.byTooltip('Закрыть уведомление'));
      await t.pumpAndSettle();
      expect(find.byKey(_toast), findsNothing);
    },
  );
  testWidgets(
    'Compact toast follows the conversation, does not move composer, expires in 1.8 s',
    (t) async {
      final context = await _mount(t, width: 800);
      final composer = t.getRect(find.byKey(_composer));
      Toast.success(context, 'Текст скопирован');
      await t.pumpAndSettle();
      final rect = t.getRect(find.byKey(_toast));
      expect(rect.width, lessThan(360));
      expect(rect.height, inInclusiveRange(36, 40));
      expect(rect.center.dx, composer.center.dx);
      expect(rect.bottom, composer.top - 12);
      expect(t.getRect(find.byKey(_composer)), composer);
      debugPrint('A05 surface $rect, composer $composer');
      await _mount(t, width: 380, composerHeight: 125);
      final moved = t.getRect(find.byKey(_toast));
      expect(moved.center.dx, 190);
      expect(moved.bottom, 600 - 125 - 12);
      await t.pump(const Duration(milliseconds: 1350));
      expect(find.byKey(_toast), findsOneWidget);
      await t.pump(const Duration(milliseconds: 500));
      await t.pumpAndSettle();
      expect(find.byKey(_toast), findsNothing);
    },
  );
  testWidgets('Atlas roles, wrapping and contrast in each palette at 2x', (
    t,
  ) async {
    for (final theme in [
      for (final value in GrchatTheme.values)
        if (value == GrchatTheme.light) grchatLight else value.darkTheme,
      buildCustomTheme(
        CustomTheme(
          name: 'Тест',
          base: ThemeBase.cherry,
          accent: const Color(0xffaf47f5),
          depth: 38,
        ),
      ),
    ]) {
      final context = await _mount(t, width: 225, scale: 2, theme: theme);
      const text = 'Публикация недоступна. Попробуйте ещё раз позже.';
      Toast.warning(context, text);
      await t.pumpAndSettle();
      final colors = theme.extension<GrchatColors>()!;
      final rect = t.getRect(find.byKey(_toast));
      expect(rect.width, lessThanOrEqualTo(225 - 24));
      expect(rect.height, greaterThan(40));
      expect(
        t.widget<Icon>(find.byIcon(Icons.warning_amber_rounded)).color,
        colors.warning,
      );
      expect(t.widget<Text>(find.text(text)).style!.color, colors.textPrimary);
      final box = t.widget<DecoratedBox>(find.byKey(_toast));
      expect((box.decoration as BoxDecoration).color, colors.surfaceElevated);
      final luminances = [
        colors.textPrimary.computeLuminance(),
        colors.surfaceElevated.computeLuminance(),
      ]..sort();
      expect(
        (luminances.last + .05) / (luminances.first + .05),
        greaterThanOrEqualTo(4.5),
      );
      expect(t.takeException(), isNull);
    }
    await t.pumpWidget(const SizedBox());
  });
  for (final anchored in [true, false]) {
    testWidgets(
      'Replacement, semantics and critical lifetime, anchored=$anchored',
      (t) async {
        final context = await _mount(t, anchored: anchored, reduced: true);
        Toast.show(context, 'Статус');
        await t.pump();
        expect(find.byIcon(Icons.info_outline_rounded), findsOneWidget);
        Toast.success(context, 'Готово');
        await t.pump();
        expect(find.text('Статус'), findsNothing);
        expect(find.byIcon(Icons.check_circle_outline_rounded), findsOneWidget);
        Toast.error(context, 'Сбой', critical: true);
        await t.pump();
        Toast.show(context, 'Другое');
        Toast.error(context, 'Сбой', critical: true);
        Toast.error(context, 'Повторный сбой', critical: true);
        await t.pump(const Duration(minutes: 2));
        expect(find.text('Готово'), findsNothing);
        expect(find.bySemanticsLabel('Ошибка. Сбой'), findsOneWidget);
        expect(find.byIcon(Icons.error_outline_rounded), findsOneWidget);
        await t.tap(find.byTooltip('Закрыть уведомление'));
        await t.pumpAndSettle();
        expect(find.text('Повторный сбой'), findsOneWidget);
        await t.tap(find.byTooltip('Закрыть уведомление'));
        await t.pumpAndSettle();
        expect(find.byKey(_toast), findsNothing);
      },
    );
  }
  testWidgets(
    'Dialog feedback is visible above the barrier and honours the width cap',
    (t) async {
      final context = await _mount(t);
      final dialog = showDialog<void>(
        context: context,
        builder: (context) => const AlertDialog(title: Text('Проверка')),
      );
      await t.pumpAndSettle();
      final prompt = t.element(find.text('Проверка'));
      Toast.error(
        prompt,
        'Не удалось сохранить изменение в настройках сообщества.',
      );
      await t.pumpAndSettle();
      final rect = t.getRect(find.byKey(_toast));
      expect(rect.width, 360);
      expect(rect.center.dx, 400);
      expect(rect.bottom, 588);
      Navigator.pop(prompt);
      await t.pumpAndSettle();
      await dialog;
      expect(find.byKey(_toast), findsNothing);
    },
  );
  testWidgets('Accessible navigation waits for explicit dismissal', (t) async {
    final context = await _mount(t, accessible: true);
    Toast.success(context, 'Скопировано');
    await t.pumpAndSettle();
    await t.pump(const Duration(minutes: 1));
    expect(find.text('Скопировано'), findsOneWidget);
    await t.tap(find.byTooltip('Закрыть уведомление'));
    await t.pumpAndSettle();
    expect(find.byKey(_toast), findsNothing);
  });
  testWidgets('Dismantling a route with a live toast cancels timers', (
    t,
  ) async {
    final context = await _mount(t);
    Toast.warning(context, 'Предупреждение');
    await t.pump();
    await t.pumpWidget(const SizedBox());
    await t.pump(const Duration(seconds: 6));
    expect(t.takeException(), isNull);
  });
}
