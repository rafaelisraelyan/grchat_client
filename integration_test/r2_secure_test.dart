import 'dart:convert';
import 'dart:io';
import 'dart:ui' as ui;

import 'package:flutter/material.dart';
import 'package:flutter/rendering.dart';
import 'package:flutter_riverpod/flutter_riverpod.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:integration_test/integration_test.dart';
import 'package:path_provider_platform_interface/path_provider_platform_interface.dart';
import 'package:grchat_client/src/app/providers.dart';
import 'package:grchat_client/src/app/theme.dart';
import 'package:grchat_client/src/auth/auth_repository.dart';
import 'package:grchat_client/src/chat/home_state.dart';
import 'package:grchat_client/src/secure/secure_dm.dart';
import 'package:grchat_client/src/secure/secure_dm_screen.dart';
import 'package:grchat_client/src/transport/client_request_id.dart';

import 'media_fixture.dart';

import 'package:grchat_client/main.dart' show GrchatApp;
import 'package:shared_preferences/shared_preferences.dart';

const _fixture = String.fromEnvironment('GRCHAT_FEATURE_FIXTURE');

/// Windows uses this path for both the FlutterSecureStorage DPAPI file and
/// the SQLCipher database. Only the test process sees these temporary roots.
class _Profiles extends PathProviderPlatform {
  Directory? current;

  @override
  Future<String?> getApplicationSupportPath() async => current!.path;

  Future<T> on<T>(Directory dir, Future<T> Function() body) async {
    if (current != null) throw StateError('Concurrent profile change');
    current = dir;
    try {
      return await body();
    } finally {
      current = null;
    }
  }
}

void main() {
  IntegrationTestWidgetsFlutterBinding.ensureInitialized();
  testWidgets('R2 signed TLS, isolated Windows DPAPI vaults and MLS 1.0', (
    t,
  ) async {
    if (!Platform.isWindows || _fixture.isEmpty) {
      fail('Windows fixture required');
    }
    SharedPreferences.setMockInitialValues({});
    final fixture = jsonDecode(
      await File('$_fixture/ready.json').readAsString(),
    ) as Map<String, dynamic>;
    final port = fixture['ports']['A'] as int;
    final id = newClientRequestId().substring(0, 6);
    final first = await openMediaFixtureAccount(fixture, port, 'One_$id');
    addTearDown(first.dispose);
    final second = await openMediaFixtureAccount(fixture, port, 'Two_$id');
    addTearDown(second.dispose);
    final repo = first.read(chatRepositoryProvider);
    final dmId = await repo.openDm('Two_$id');
    final endpoint = '127.0.0.1:$port';
    final home = await Directory.systemTemp.createTemp('gr-mls-live-');
    final old = PathProviderPlatform.instance;
    final profiles = _Profiles();
    final opened = <SecureDm>{};
    addTearDown(() async {
      try {
        for (final client in opened) {
          await client.close();
        }
      } finally {
        PathProviderPlatform.instance = old;
        await home.delete(recursive: true);
      }
    });
    final firstDir = await Directory('${home.path}/first').create();
    final secondDir = await Directory('${home.path}/second').create();
    PathProviderPlatform.instance = profiles;

    const marker = 'Встретимся в семь у набережной?';
    const reply = 'Да, я буду у входа в парк.';
    const rotated = 'Увидимся через десять минут!';
    var count = 0;
    var cleartext = false;
    SecureRequest relay(ProviderContainer app) {
      final session = app.read(sessionProvider)!;
      return (type, fields) async {
        if (!identical(session, app.read(sessionProvider))) {
          throw GrchatException('NOT_AUTHENTICATED');
        }
        count++;
        cleartext |=
            [marker, reply, rotated].any(jsonEncode(fields).contains) ||
            fields.keys.any(
              {'signer', 'db', 'text', 'history', 'draft', 'pin'}.contains,
            );
        final result = await app
            .read(connectionProvider)
            .request(type, fields: {...fields, 'session_token': session.token});
        if (result['type'] == 'error') {
          throw GrchatException(result['code'] as String? ?? 'UNKNOWN');
        }
        return result;
      };
    }

    Future<SecureDm> open(ProviderContainer app, Directory dir) async {
      final dm = await profiles.on(
        dir,
        () => SecureDm.open(
          serverId: endpoint,
          accountId: app.read(sessionProvider)!.userId,
          dmId: dmId,
          request: relay(app),
          exchangeEnabled: true,
        ),
      );
      opened.add(dm);
      return dm;
    }

    Future<void> close(SecureDm dm) async {
      await dm.close();
      opened.remove(dm);
    }

    Future<void> pace() => Future<void>.delayed(const Duration(seconds: 11));
    final boundary = GlobalKey();
    Widget screen() => RepaintBoundary(
      key: boundary,
      child: MaterialApp(
        debugShowCheckedModeBanner: false,
        theme: grchatDark,
        home: SecureDmScreen(
          peerLabel: '@Two_$id',
          serverId: endpoint,
          accountId: first.read(sessionProvider)!.userId,
          dmId: dmId,
          request: relay(first),
          exchangeEnabled: true,
        ),
      ),
    );
    Future<void> snap(String name, List<String> keys) async {
      await t.pump(const Duration(milliseconds: 350));
      final box =
          boundary.currentContext!.findRenderObject()! as RenderRepaintBoundary;
      final image = await box.toImage(pixelRatio: 1);
      try {
        final bytes = await image.toByteData(format: ui.ImageByteFormat.png);
        final nodes = <String, Object>{};
        final hits = <String, bool>{};
        for (final k in keys) {
          final target = find.byKey(ValueKey(k));
          expect(target, findsOneWidget);
          final r = t.getRect(target);
          nodes[k] = {
            'x': r.left,
            'y': r.top,
            'width': r.width,
            'height': r.height,
          };
          hits[k] = target.hitTestable().evaluate().isNotEmpty;
        }
        await File('$_fixture/$name.png')
            .writeAsBytes(bytes!.buffer.asUint8List());
        await File('$_fixture/$name.bounds').writeAsString(
          jsonEncode({
            'nodes': nodes,
            'hits': hits,
            'width': image.width,
            'height': image.height,
          }),
        );
      } finally {
        image.dispose();
      }
    }

    await pace();
    final initial = await open(first, firstDir);
    final b = await open(second, secondDir);
    expect(initial.phase, SecurePhase.newDevice);
    expect(b.phase, SecurePhase.newDevice);
    await profiles.on(firstDir, initial.register);
    await profiles.on(secondDir, b.register);
    await profiles.on(firstDir, initial.sync);
    expect(initial.phase, SecurePhase.verify);
    expect(b.phase, SecurePhase.verify);
    for (final dir in [firstDir, secondDir]) {
      expect(
        await File('${dir.path}/flutter_secure_storage.dat').exists(),
        isTrue,
      );
    }
    final firstFingerprint = initial.localFingerprint!;
    await close(initial);
    await pace();
    // Capture only the test device's public fingerprint, before any input.
    // The test runner substitutes the out-of-band fingerprint exchange.
    await profiles.on(firstDir, () async {
      await t.pumpWidget(screen());
      try {
        final verify = find.byKey(const ValueKey('secure.verify'));
        for (var i = 0; i < 80 && verify.evaluate().isEmpty; i++) {
          await t.pump(const Duration(milliseconds: 100));
        }
        await t.ensureVisible(verify);
        await snap('verify', [
          'secure.status',
          'secure.verify',
          'secure.fingerprint',
        ]);
        await t.enterText(find.byType(TextField), b.localFingerprint!);
        await t.pump();
        await t.tap(verify);
        for (var i = 0; i < 80 && verify.evaluate().isNotEmpty; i++) {
          await t.pump(const Duration(milliseconds: 100));
        }
        expect(verify, findsNothing);
        expect(
          find.byType(SecureHistory).evaluate().isNotEmpty ||
              find.text('Ждём приглашение').evaluate().isNotEmpty,
          isTrue,
        );
      } finally {
        await t.pumpWidget(const SizedBox.shrink());
        await t.pump(const Duration(milliseconds: 300));
      }
    });
    await profiles.on(secondDir, () => b.verifyPeer(firstFingerprint));
    final a = await open(first, firstDir);
    expect(a.phase, SecurePhase.protected);
    expect(b.phase, SecurePhase.protected);
    await pace();
    await profiles.on(firstDir, () => a.send(marker));
    await profiles.on(secondDir, b.sync);
    expect(b.messages.single.text == marker, isTrue);
    await profiles.on(secondDir, () => b.send(reply, reply: b.messages.single));
    await profiles.on(firstDir, a.sync);
    expect(a.messages.last.text == reply, isTrue);
    expect(a.messages.last.replyTo, a.messages.first.id);
    expect((await repo.historyDm(dmId)).isEmpty, isTrue);

    await close(b);
    final conn = second.read(connectionProvider);
    final previousSocket = conn.socketGeneration;
    await conn.connect('127.0.0.1', port);
    expect(conn.socketGeneration != previousSocket, isTrue);
    final resumed = await open(second, secondDir);
    expect(resumed.phase, SecurePhase.protected);
    expect(resumed.messages.length, 2);
    await pace();
    await profiles.on(firstDir, a.rotate);
    await profiles.on(secondDir, resumed.sync);
    expect(resumed.epoch, 2);
    await profiles.on(secondDir, () => resumed.send(rotated));
    await profiles.on(firstDir, a.sync);
    expect(a.messages.last.text == rotated, isTrue);
    await close(a);

    await profiles.on(firstDir, () async {
      await t.pumpWidget(screen());
      try {
        for (
          var i = 0;
          i < 80 && find.byType(SecureHistory).evaluate().isEmpty;
          i++
        ) {
          await t.pump(const Duration(milliseconds: 100));
        }
        expect(find.byType(SecureHistory), findsOneWidget);
        await snap('private', ['secure.status', 'secure.search']);
        final query = find.descendant(
          of: find.byType(SecureHistory),
          matching: find.byType(TextField),
        );
        await t.ensureVisible(query);
        final before = count;
        await t.enterText(query, 'десять');
        await t.pump();
        expect(count, before);
        await snap('search', ['secure.status', 'secure.search']);
        expect(find.text(rotated).evaluate().length, 1);
        expect(find.text(marker).evaluate().isEmpty, isTrue);
        await t.tap(find.byTooltip('Показать в переписке'));
        await t.pump();
        expect(find.text(marker), findsOneWidget);
        await snap('context', ['secure.status', 'secure.search']);
        await t.tap(find.text('К результатам поиска'));
        await t.pump();
        expect(find.text(marker), findsNothing);
        expect(count, before);
      } finally {
        await t.pumpWidget(const SizedBox.shrink());
        await t.pump(const Duration(milliseconds: 300));
      }
    });

    await pace();
    await profiles.on(firstDir, () async {
      await t.pumpWidget(
        UncontrolledProviderScope(
          container: first,
          child: RepaintBoundary(
            key: boundary,
            child: const GrchatApp(enableDesktopIntegrations: false),
          ),
        ),
      );
      try {
        await t.pump(const Duration(milliseconds: 800));
        final home = first.read(homeStateProvider.notifier);
        await home.refresh();
        await home.selectDm(
          first.read(homeStateProvider).dms.firstWhere((d) => d.id == dmId),
        );
        final open = find.byKey(const ValueKey('dm.secure'));
        for (var i = 0; i < 80 && open.evaluate().isEmpty; i++) {
          await t.pump(const Duration(milliseconds: 100));
        }
        expect(open, findsOneWidget);
        await snap('ordinary', ['dm.secure']);
        await t.tap(open);
        for (
          var i = 0;
          i < 100 && find.byType(SecureHistory).evaluate().isEmpty;
          i++
        ) {
          await t.pump(const Duration(milliseconds: 100));
        }
        expect(find.byType(SecureHistory), findsOneWidget);
        if (experimentalMlsBuild) {
          expect(
            find.byTooltip('Отправить зашифрованное сообщение'),
            findsOneWidget,
          );
          await snap('workspace', ['secure.status', 'secure.search']);
        } else {
          expect(find.text('Только сохранённая история'), findsOneWidget);
          expect(
            find.byTooltip('Отправить зашифрованное сообщение'),
            findsNothing,
          );
          expect(find.byTooltip('Проверка устройств'), findsNothing);
          expect(find.text(marker), findsOneWidget);
          await snap('local-archive', ['secure.status', 'secure.search']);
        }
        await t.tap(find.byTooltip('Вернуться к обычной переписке'));
        await t.pump(const Duration(milliseconds: 500));
        expect(open, findsOneWidget);
        expect(find.byType(SecureHistory), findsNothing);
        expect(find.text(marker), findsNothing);
      } finally {
        await t.pumpWidget(const SizedBox.shrink());
        await t.pump(const Duration(milliseconds: 500));
      }
    });
    await pace();
    await profiles.on(secondDir, resumed.revoke);
    final former = await open(first, firstDir);
    expect(former.phase, SecurePhase.archive);
    expect(former.messages.length, 3);
    expect(
      (await former.searchLocal('десять')).items.single.text == rotated,
      isTrue,
    );
    await close(former);
    await profiles.on(firstDir, () async {
      await t.pumpWidget(screen());
      try {
        for (
          var i = 0;
          i < 80 && find.byType(SecureHistory).evaluate().isEmpty;
          i++
        ) {
          await t.pump(const Duration(milliseconds: 100));
        }
        expect(find.text('Архив переписки'), findsOneWidget);
        expect(
          find.byTooltip('Отправить зашифрованное сообщение'),
          findsNothing,
        );
        await snap('archive', ['secure.status', 'secure.search']);
      } finally {
        await t.pumpWidget(const SizedBox.shrink());
        await t.pump(const Duration(milliseconds: 300));
      }
    });
    expect(cleartext, isFalse);
  }, timeout: const Timeout(Duration(minutes: 4)));
}
