part of 'redesign_walkthrough_test.dart';

void _registerWelcomeEvidence() {
  testWidgets('Windows Welcome composition and form stability', (tester) async {
    const path = String.fromEnvironment('GRCHAT_REDESIGN_EVIDENCE');
    const revision = String.fromEnvironment('GRCHAT_REDESIGN_REVISION');
    SharedPreferences.setMockInitialValues({});
    tester.view.physicalSize = const Size(1280, 800);
    tester.view.devicePixelRatio = 1;
    addTearDown(tester.view.resetPhysicalSize);
    addTearDown(tester.view.resetDevicePixelRatio);
    tester.binding.handleAppLifecycleStateChanged(AppLifecycleState.resumed);
    final boundary = GlobalKey();
    final container = ProviderContainer();
    addTearDown(container.dispose);
    final evidence = AtlasEvidence(tester, boundary, path, revision);
    await tester.pumpWidget(
      RepaintBoundary(
        key: boundary,
        child: UncontrolledProviderScope(
          container: container,
          child: const GrchatApp(enableDesktopIntegrations: false),
        ),
      ),
    );
    await tester.pump();
    final form = find.byKey(const ValueKey('auth-form'));
    final formBounds = tester.getRect(form);
    final submit = find.widgetWithText(FilledButton, 'Войти');
    for (final (step, scene) in <(int, String)>[
      (0, 'spatial-auth-1280'),
      (2850, 'welcome-voice'),
      (2690, 'welcome-video'),
      (2190, 'welcome-audio-call'),
      (1280, 'welcome-reaction'),
      (3180, 'welcome-video-call'),
      (2600, 'welcome-room'),
      (4120, 'welcome-near-seam'),
      (530, 'welcome-after-seam'),
    ]) {
      await tester.pump(Duration(milliseconds: step));
      expect(tester.getRect(form), formBounds);
      expect(submit.hitTestable(), findsOneWidget);
      await evidence.save(scene, 'dark');
    }
    final appearance = container.read(appearanceProvider.notifier);
    for (final theme in [GrchatTheme.light, GrchatTheme.blackCherry]) {
      await appearance.select(theme);
      await tester.pump();
      await tester.pump(const Duration(milliseconds: 3200));
      await evidence.save('welcome-${theme.name.toLowerCase()}', theme.id);
    }
    tester.view.physicalSize = const Size(560, 800);
    await tester.pump();
    expect(find.byKey(const ValueKey('welcome-canvas')), findsNothing);
    expect(submit.hitTestable(), findsOneWidget);
    await evidence.save('welcome-narrow', 'dark');
    expect(tester.takeException(), isNull);
  });
}
