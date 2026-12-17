import 'dart:io';
import 'dart:ui' as ui;

import 'package:flutter/material.dart';
import 'package:flutter/rendering.dart';
import 'package:flutter/services.dart';
import 'package:flutter_secure_storage/flutter_secure_storage.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:grchat_client/src/app/theme.dart';
import 'package:grchat_client/src/secure/device_directory_store.dart';
import 'package:grchat_client/src/secure/device_management.dart';
import 'package:grchat_client/src/secure/secure_dm.dart';
import 'package:integration_test/integration_test.dart';

void main() {
  IntegrationTestWidgetsFlutterBinding.ensureInitialized();
  const output = String.fromEnvironment('GRCHAT_UX_EVIDENCE');
  if (output.isEmpty || !experimentalMlsBuild || !Platform.isWindows) return;
  testWidgets('B03 manual confirmation, cancel and compact directory', (
    t,
  ) async {
    FlutterSecureStorage.setMockInitialValues({});
    final home = await Directory.systemTemp.createTemp('gr321-ux-');
    addTearDown(() => home.delete(recursive: true));
    addTearDown(t.view.resetPhysicalSize);
    addTearDown(t.view.resetDevicePixelRatio);
    t.view.devicePixelRatio = 1;
    t.view.physicalSize = const Size(840, 720);
    final store = await DeviceDirectoryStore.open(
      serverId: 'fixture.invalid',
      accountId: 'fixture',
      testDirectory: home,
    );
    final key = GlobalKey();
    Future<void> render(ThemeData theme, double scale) async {
      await t.pumpWidget(
        RepaintBoundary(
          key: key,
          child: MaterialApp(
            theme: theme,
            themeAnimationDuration: Duration.zero,
            home: MediaQuery(
              data: MediaQueryData(
                size: t.view.physicalSize,
                textScaler: TextScaler.linear(scale),
              ),
              child: Scaffold(
                body: DeviceManagementDialog(open: () async => store),
              ),
            ),
          ),
        ),
      );
      await t.pumpAndSettle();
      expect(t.takeException(), isNull);
    }

    Future<void> capture(String name) async {
      final layer =
          key.currentContext!.findRenderObject()! as RenderRepaintBoundary;
      final image = await layer.toImage();
      try {
        final bytes = await image.toByteData(format: ui.ImageByteFormat.png);
        await Directory(output).create(recursive: true);
        await File('$output/$name.png')
            .writeAsBytes(bytes!.buffer.asUint8List());
      } finally {
        image.dispose();
      }
    }

    Future<void> tap(String label) async {
      final target = find.text(label);
      await t.ensureVisible(target);
      await t.pumpAndSettle();
      expect(target.hitTestable(), findsOneWidget);
      await t.tap(target);
      await t.pumpAndSettle();
    }

    await render(grchatDark, 1);
    expect(await store.load(), isNull);
    bool canSubmit() =>
        t.widget<FilledButton>(find.byType(FilledButton)).onPressed != null;
    expect(canSubmit(), isFalse);
    await capture('new');
    final fields = find.byType(TextField);
    await t.enterText(fields.at(0), 'fixture');
    await t.enterText(fields.at(1), 'fixture');
    await t.enterText(fields.at(2), '   ');
    await t.pump();
    expect(canSubmit(), isFalse);
    await t.enterText(fields.at(2), 'fixture');
    await t.pump();
    expect(canSubmit(), isTrue);
    for (var i = 0; i < 3; i++) {
      await t.enterText(fields.at(i), '');
    }
    await t.pump();
    expect(canSubmit(), isFalse);
    const first = 'Назначить основной компьютер';
    await tap(first);
    expect(find.text('Отмена'), findsOneWidget);
    await capture('confirm');
    await t.sendKeyEvent(LogicalKeyboardKey.enter);
    await t.pumpAndSettle();
    expect(find.text('Отмена'), findsNothing);
    expect(await store.load(), isNull);
    await tap(first);
    await tap('Сделать основным');
    expect((await store.load())!.active.length, 1);
    expect(find.textContaining('Этот компьютер'), findsOneWidget);
    expect(find.text(first), findsNothing);
    expect(find.text('Устройства (1) · Версия 0'), findsOneWidget);
    expect(canSubmit(), isFalse);
    await capture('primary');
    await t.enterText(fields.at(0), 'fixture');
    await t.enterText(fields.at(1), 'fixture');
    await t.pump();
    expect(canSubmit(), isTrue);
    await t.enterText(fields.at(0), '');
    await t.enterText(fields.at(1), '');
    FocusManager.instance.primaryFocus?.unfocus();
    await t.pumpAndSettle();
    expect(canSubmit(), isFalse);
    t.view.physicalSize = const Size(380, 660);
    for (final preset in GrchatTheme.values) {
      final theme = preset == GrchatTheme.light
          ? grchatLight
          : preset.darkTheme;
      await render(theme, 1.5);
      await capture('compact-${preset.name}');
      await t.ensureVisible(find.text('Сверить и добавить'));
      await t.pumpAndSettle();
      expect(find.text('Сверить и добавить').hitTestable(), findsOneWidget);
      await t.ensureVisible(find.textContaining('Доступ к личным архивам'));
      await t.pumpAndSettle();
      expect(t.takeException(), isNull);
      expect((await store.load())!.active.length, 1);
    }
    await t.pumpWidget(const SizedBox.shrink());
  });
}
