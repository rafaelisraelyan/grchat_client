import 'package:flutter/material.dart';
import 'package:flutter/services.dart';
import 'package:flutter_riverpod/flutter_riverpod.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:grchat_client/src/app/theme.dart';
import 'package:grchat_client/src/auth/auth_screen.dart';
import 'package:grchat_client/src/auth/welcome_canvas.dart';
import 'package:grchat_client/src/desktop/window.dart' show isDesktop;
import 'package:shared_preferences/shared_preferences.dart';
import 'package:window_manager/window_manager.dart';

Widget _host({bool reduceMotion = false, double scale = 1, bool auth = false}) {
  return ProviderScope(
    child: MaterialApp(
      theme: grchatDark,
      builder: (context, child) => MediaQuery(
        data: MediaQuery.of(context).copyWith(
          disableAnimations: reduceMotion,
          textScaler: TextScaler.linear(scale),
        ),
        child: child!,
      ),
      home: auth ? const AuthScreen() : const Scaffold(body: WelcomeCanvas()),
    ),
  );
}

void main() {
  test('Web 34 progress uses three 7200 ms scenes with a 250 ms crossfade', () {
    expect(WelcomeCanvas.cycleDuration.inMilliseconds, 21600);
    List<double> at(int ms) => [
      for (int i = 0; i < 3; i++)
        WelcomeCanvas.markerWidth((.205 + ms / 21600) % 1, i),
    ];
    expect(at(0), [32, 8, 8]);
    expect(at(6950), [32, 8, 8]);
    expect(at(7075)[0], inExclusiveRange(8, 32));
    expect(at(7075)[1], inExclusiveRange(8, 32));
    expect(at(7200), [8, 32, 8]);
    expect(at(14400), [8, 8, 32]);
    expect(at(21600), [32, 8, 8]);
    for (int ms = 0; ms <= 21600; ms += 25) {
      expect(at(ms).reduce((a, b) => a + b), closeTo(48, .01));
    }
  });

  testWidgets(
    'a focused desktop window starts even before Flutter sends lifecycle',
    (tester) async {
      expect(tester.binding.lifecycleState, isNull);
      const channel = MethodChannel('window_manager');
      final messenger = tester.binding.defaultBinaryMessenger;
      messenger.setMockMethodCallHandler(
        channel,
        (call) async => switch (call.method) {
          'isFocused' => true,
          'isMinimized' => false,
          _ => null,
        },
      );
      try {
        await tester.pumpWidget(_host());
        await tester.pump();
        await tester.pump(const Duration(seconds: 4));
        expect(find.byKey(WelcomeCanvas.voiceKey), findsOneWidget);
      } finally {
        messenger.setMockMethodCallHandler(channel, null);
      }
    },
    skip: !isDesktop,
  );

  testWidgets('connected cues overlap in time but not in space', (
    tester,
  ) async {
    tester.binding.handleAppLifecycleStateChanged(AppLifecycleState.resumed);
    final semantics = tester.ensureSemantics();
    await tester.pumpWidget(_host());
    await tester.pump();
    expect(find.byKey(WelcomeCanvas.conversationKey), findsOneWidget);
    expect(find.byKey(WelcomeCanvas.replyKey), findsOneWidget);
    expect(find.byKey(WelcomeCanvas.postKey), findsOneWidget);
    expect(find.bySemanticsLabel('Покажем кино у маяка?'), findsNothing);
    semantics.dispose();

    final keys = [
      WelcomeCanvas.conversationKey,
      WelcomeCanvas.replyKey,
      WelcomeCanvas.postKey,
      WelcomeCanvas.voiceKey,
      WelcomeCanvas.videoKey,
      WelcomeCanvas.callKey,
      WelcomeCanvas.roomKey,
    ];
    final progress = find.byKey(WelcomeCanvas.progressKey);
    expect(tester.getSize(progress), const Size(60, 8));
    final seen = <Key>{};
    var maximum = 0;
    for (var index = 0; index < 242; index++) {
      final areas = <Rect>[];
      for (final key in keys) {
        final node = find.byKey(key);
        if (node.evaluate().isEmpty) continue;
        seen.add(key);
        final rect = tester.getRect(node);
        final canvas = tester
            .getRect(find.byKey(WelcomeCanvas.canvasKey))
            .inflate(.5);
        expect(
          canvas.contains(rect.topLeft) && canvas.contains(rect.bottomRight),
          isTrue,
        );
        expect(
          areas.any((area) => area.overlaps(rect)),
          isFalse,
          reason: 'Cards overlap at sample $index ($key)',
        );
        areas.add(rect);
      }
      if (areas.length > maximum) maximum = areas.length;
      await tester.pump(const Duration(milliseconds: 100));
    }
    expect(seen, containsAll(keys));
    expect(maximum, greaterThanOrEqualTo(3));
    expect(find.byKey(WelcomeCanvas.postKey), findsOneWidget);
    expect(tester.takeException(), isNull);
  });

  testWidgets('the clock pauses without jumping on window minimize and blur', (
    tester,
  ) async {
    tester.binding.handleAppLifecycleStateChanged(AppLifecycleState.resumed);
    await tester.pumpWidget(_host());
    await tester.pump();
    await tester.pump(const Duration(seconds: 3));
    final window = tester.state(find.byType(WelcomeCanvas)) as WindowListener;
    window.onWindowMinimize();
    window.onWindowBlur();
    await tester.pump(const Duration(seconds: 8));
    expect(find.byKey(WelcomeCanvas.voiceKey), findsOneWidget);
    expect(find.byKey(WelcomeCanvas.callKey), findsNothing);

    window.onWindowRestore();
    await tester.pump(const Duration(seconds: 4));
    expect(find.byKey(WelcomeCanvas.voiceKey), findsOneWidget);
    window.onWindowFocus();
    await tester.pump();
    await tester.pump(const Duration(seconds: 5));
    expect(find.byKey(WelcomeCanvas.callKey), findsOneWidget);

    tester.binding.handleAppLifecycleStateChanged(AppLifecycleState.inactive);
    await tester.pump(const Duration(seconds: 8));
    expect(find.byKey(WelcomeCanvas.callKey), findsOneWidget);
  });

  testWidgets(
    'reduced motion is static and the narrow auth form remains usable',
    (tester) async {
      SharedPreferences.setMockInitialValues({});
      tester.binding.handleAppLifecycleStateChanged(AppLifecycleState.resumed);
      tester.view.physicalSize = const Size(900, 600);
      tester.view.devicePixelRatio = 1;
      addTearDown(tester.view.resetPhysicalSize);
      addTearDown(tester.view.resetDevicePixelRatio);

      await tester.pumpWidget(
        _host(reduceMotion: true, scale: 1.5, auth: true),
      );
      await tester.pumpAndSettle();
      expect(find.byKey(WelcomeCanvas.conversationKey), findsOneWidget);
      final hero = tester.getRect(find.byKey(WelcomeCanvas.canvasKey));
      final form = tester.getRect(find.byKey(AuthScreen.formKey));
      expect(hero.overlaps(form), isFalse);

      await tester.pump(
        WelcomeCanvas.cycleDuration + const Duration(seconds: 4),
      );
      expect(find.byKey(WelcomeCanvas.conversationKey), findsOneWidget);
      expect(find.byKey(WelcomeCanvas.voiceKey), findsNothing);

      tester.view.physicalSize = const Size(560, 600);
      await tester.pumpAndSettle();
      expect(find.byKey(WelcomeCanvas.canvasKey), findsNothing);
      expect(
        find.widgetWithText(FilledButton, 'Войти').hitTestable(),
        findsOneWidget,
      );
      final reset = find.text('Забыл пароль');
      await tester.scrollUntilVisible(
        reset,
        120,
        scrollable: find.byType(Scrollable).first,
      );
      await tester.tap(reset);
      await tester.pumpAndSettle();
      expect(find.text('Восстановление пароля'), findsOneWidget);
      final haveCode = find.text('У меня уже есть код');
      await tester.scrollUntilVisible(
        haveCode,
        120,
        scrollable: find.byType(Scrollable).first,
      );
      await tester.tap(haveCode);
      await tester.pumpAndSettle();
      expect(find.text('Новый пароль'), findsOneWidget);
      expect(tester.takeException(), isNull);
    },
  );
}
