import 'package:flutter/material.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:grchat_client/src/app/theme.dart';
import 'package:grchat_client/src/secure/device_trust.dart';
import 'package:grchat_client/src/secure/secure_dm.dart';

DeviceBinding _binding(
  SecurePhase phase, {
  String own = 'this-device',
  bool pending = false,
  bool canRevoke = true,
  int epoch = 1,
}) => DeviceBinding(
  phase: phase,
  localId: own,
  localFingerprint: 'A' * 64,
  peerId: 'other-device',
  peerFingerprint: 'B' * 64,
  canRevoke: canRevoke,
  pending: pending,
  epoch: epoch,
);

void main() {
  test('full ASCII fingerprints only', () {
    expect(normalizeFingerprint(('aB12cd34\n' * 8)), 'AB12CD34' * 8);
    for (final value in [
      '',
      ' ',
      'a' * 63,
      'c' * 65,
      '${'A' * 63}А',
      '${'a' * 63}g',
    ]) {
      expect(normalizeFingerprint(value), isNull);
    }
  });

  test('removal binds to the displayed registration and pending state', () {
    final old = _binding(SecurePhase.protected);
    expect(old.canStillRemove(_binding(SecurePhase.protected)), isTrue);
    for (final current in [
      _binding(SecurePhase.protected, own: 'other-device'),
      _binding(SecurePhase.protected, pending: true),
      _binding(SecurePhase.protected, canRevoke: false),
      _binding(SecurePhase.protected, epoch: 2),
      _binding(SecurePhase.changed),
      _binding(SecurePhase.revoked),
    ]) {
      expect(old.canStillRemove(current), isFalse);
    }
  });

  for (final light in [false, true]) {
    testWidgets(
      'verification on narrow workspace with large text, light=$light',
      (tester) async {
        tester.view.physicalSize = const Size(360, 800);
        tester.view.devicePixelRatio = 1;
        addTearDown(tester.view.resetPhysicalSize);
        addTearDown(tester.view.resetDevicePixelRatio);
        final controller = TextEditingController();
        addTearDown(controller.dispose);
        String? verified;
        var rotations = 0;
        Future<void> show(SecurePhase phase, {bool busy = false}) =>
            tester.pumpWidget(
              MaterialApp(
                theme: light ? grchatLight : grchatDark,
                home: MediaQuery(
                  data: const MediaQueryData(
                    textScaler: TextScaler.linear(1.5),
                  ),
                  child: Scaffold(
                    body: SingleChildScrollView(
                      padding: const EdgeInsets.symmetric(horizontal: 12),
                      child: DeviceTrustPanel(
                        binding: _binding(phase),
                        controller: controller,
                        busy: busy,
                        onVerify: (value) => verified = value,
                        onClose: () {},
                        onRotate: () => rotations++,
                      ),
                    ),
                  ),
                ),
              ),
            );
        final peer = find.byKey(const ValueKey('secure.peerFingerprint'));
        final verify = find.byKey(const ValueKey('secure.verify'));
        final rotate = find.text('Обновить ключи');
        await show(SecurePhase.verify);
        expect(peer, findsNothing);
        expect(rotate, findsNothing);
        expect(tester.widget<FilledButton>(verify).onPressed, isNull);
        await tester.enterText(find.byType(TextField), 'c' * 63);
        await tester.pump();
        expect(tester.widget<FilledButton>(verify).onPressed, isNull);
        await tester.enterText(find.byType(TextField), 'b' * 64);
        await tester.pump();
        expect(verified, isNull);
        await tester.ensureVisible(verify);
        await tester.pumpAndSettle();
        await tester.tap(verify);
        expect(verified, 'B' * 64);
        await show(SecurePhase.verify, busy: true);
        expect(tester.widget<FilledButton>(verify).onPressed, isNull);
        await show(SecurePhase.changed);
        expect(find.textContaining('Не подтверждайте'), findsOneWidget);
        expect(peer, findsNothing);
        expect(verify, findsNothing);
        expect(rotate, findsNothing);
        await show(SecurePhase.protected);
        expect(peer, findsOneWidget);
        expect(verify, findsNothing);
        await tester.ensureVisible(rotate);
        await tester.pumpAndSettle();
        await tester.tap(rotate);
        expect(rotations, 1);
        expect(tester.takeException(), isNull);
      },
    );
  }

  testWidgets('Atlas verification keeps a draft across all workspaces', (
    tester,
  ) async {
    tester.view.devicePixelRatio = 1;
    addTearDown(tester.view.resetDevicePixelRatio);
    addTearDown(tester.view.resetPhysicalSize);
    final input = TextEditingController();
    addTearDown(input.dispose);
    final action = find.byKey(const ValueKey('secure.verify'));
    final submissions = <String>[];
    for (final theme in [grchatDark, grchatLight]) {
      for (final scale in [1.0, 1.25, 1.5]) {
        input.clear();
        for (final size in const [
          Size(380, 660),
          Size(629, 720),
          Size(840, 720),
          Size(1280, 720),
          Size(1920, 1080),
        ]) {
          tester.view.physicalSize = size;
          await tester.pumpWidget(
            MaterialApp(
              theme: theme,
              themeAnimationDuration: Duration.zero,
              home: MediaQuery(
                data: MediaQueryData(
                  size: size,
                  textScaler: TextScaler.linear(scale),
                ),
                child: Scaffold(
                  body: SingleChildScrollView(
                    padding: const EdgeInsets.symmetric(horizontal: 12),
                    child: DeviceTrustPanel(
                      binding: _binding(
                        SecurePhase.verify,
                        own: '11111111-2222-3333-4444-555555555555',
                      ),
                      controller: input,
                      busy: false,
                      onVerify: submissions.add,
                      onClose: () {},
                      onRotate: () {},
                    ),
                  ),
                ),
              ),
            ),
          );
          if (size.width == 380) {
            expect(tester.widget<FilledButton>(action).onPressed, isNull);
            final field = find.byType(TextField);
            await tester.ensureVisible(field);
            await tester.pumpAndSettle();
            await tester.enterText(field, 'b' * 64);
            await tester.pump();
          }
          expect(input.text, 'b' * 64);
          await tester.ensureVisible(action);
          await tester.pumpAndSettle();
          expect(action.hitTestable(), findsOneWidget);
          expect(
            tester.getRect(action).bottom,
            lessThanOrEqualTo(size.height + 0.1),
          );
          await tester.tap(action);
          expect(submissions.last, 'B' * 64);
          expect(tester.takeException(), isNull);
        }
      }
    }
    expect(submissions, hasLength(30));
  });

  testWidgets('revoke identifies this device and requires deliberate consent', (
    tester,
  ) async {
    bool? decision;
    await tester.pumpWidget(
      MaterialApp(
        theme: grchatDark,
        home: Scaffold(
          body: Builder(
            builder: (context) => TextButton(
              onPressed: () async {
                decision = await confirmDeviceRemoval(
                  context,
                  _binding(SecurePhase.protected, pending: true),
                );
              },
              child: const Text('Проверить'),
            ),
          ),
        ),
      ),
    );
    for (final yes in [false, true]) {
      await tester.tap(find.text('Проверить'));
      await tester.pumpAndSettle();
      expect(find.textContaining('this-device'), findsOneWidget);
      expect(find.textContaining('без подтверждения'), findsOneWidget);
      expect(find.textContaining('Пароль их не вернёт'), findsOneWidget);
      await tester.tap(find.text(yes ? 'Отозвать и удалить' : 'Отмена'));
      await tester.pumpAndSettle();
      expect(decision, yes);
    }
  });
}
