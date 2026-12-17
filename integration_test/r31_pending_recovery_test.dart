import 'dart:async';
import 'dart:io';

import 'package:flutter/material.dart';
import 'package:flutter_riverpod/flutter_riverpod.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:grchat_client/main.dart';
import 'package:grchat_client/src/app/providers.dart';
import 'package:grchat_client/src/auth/auth_repository.dart';
import 'package:grchat_client/src/chat/home_state.dart';
import 'package:grchat_client/src/chat/pending_operations.dart';
import 'package:grchat_client/src/chat/widgets/chat_view.dart';
import 'package:grchat_client/src/media/media_cache_provider.dart';
import 'package:grchat_client/src/media/media_disk_cache.dart';
import 'package:integration_test/integration_test.dart';
import 'package:shared_preferences/shared_preferences.dart';

import '../tool/redesign_demo_data.dart';
import 'redesign_walkthrough_test.dart' show AtlasEvidence;

class _ReceiptPeer extends DemoConnection {
  @override
  String get cacheEndpoint => 'recovery-fixture.invalid:443';

  final receipts = <String, Map<String, dynamic>>{};
  final submitted = <String>[];

  @override
  Future<Map<String, dynamic>> request(
    String type, {
    String? reqId,
    Map<String, dynamic> fields = const {},
  }) async {
    if (type != 'message_send') {
      return super.request(type, reqId: reqId, fields: fields);
    }
    final id = fields['request_id'] as String;
    submitted.add(id);
    final prior = receipts[id];
    if (prior != null) return prior;
    receipts[id] = await super.request(type, reqId: reqId, fields: fields);
    throw TimeoutException('Synthetic transport withheld a confirmed reply');
  }
}

void main() {
  IntegrationTestWidgetsFlutterBinding.ensureInitialized();
  const output = String.fromEnvironment('GRCHAT_R31_PENDING_EVIDENCE');
  const revision = String.fromEnvironment('GRCHAT_R31_PENDING_REVISION');

  testWidgets('Atlas retries the previous receipt while keeping a new draft', (
    tester,
  ) async {
    tester.view.physicalSize = const Size(1280, 720);
    tester.view.devicePixelRatio = 1;
    addTearDown(tester.view.resetPhysicalSize);
    addTearDown(tester.view.resetDevicePixelRatio);
    SharedPreferences.setMockInitialValues({});
    final folder = await Directory.systemTemp.createTemp('grchat-r31-ui-');
    final peer = _ReceiptPeer();
    final container = ProviderContainer(
      overrides: [
        connectionProvider.overrideWithValue(peer),
        pendingOperationsProvider.overrideWithValue(
          PendingOperations.profile(() async => folder),
        ),
        mediaDiskCacheProvider.overrideWithValue(
          MediaDiskCache(root: () async => folder),
        ),
      ],
    );
    addTearDown(() async {
      await tester.pumpWidget(const SizedBox.shrink());
      container.dispose();
      await peer.dispose();
      await folder.delete(recursive: true);
    });
    final boundary = GlobalKey();
    final capture = AtlasEvidence(tester, boundary, output, revision);
    await tester.pumpWidget(
      RepaintBoundary(
        key: boundary,
        child: UncontrolledProviderScope(
          container: container,
          child: const GrchatApp(enableDesktopIntegrations: false),
        ),
      ),
    );
    container
        .read(sessionProvider.notifier)
        .set(
          Session(
            userId: DemoConnection.selfId,
            nick: DemoConnection.selfName,
            token: 'local-demo',
          ),
        );
    await tester.pumpAndSettle();
    final home = container.read(homeStateProvider);
    await container.read(homeStateProvider.notifier).selectDm(home.dms.first);
    await tester.pumpAndSettle();
    final input = find.descendant(
      of: find.byType(ChatView),
      matching: find.byWidgetPredicate(
        (widget) =>
            widget is TextField &&
            widget.decoration?.hintText == 'Написать сообщение…',
      ),
    );
    final pending = find.byKey(const ValueKey('pending.summary'));
    expect(pending, findsNothing);
    await capture.save('pending-before', 'dark');

    await tester.enterText(input, 'Исходное тестовое сообщение');
    await tester.testTextInput.receiveAction(TextInputAction.done);
    for (var i = 0; i < 80 && pending.evaluate().isEmpty; i++) {
      await tester.pump(const Duration(milliseconds: 50));
    }
    expect(pending, findsOneWidget);
    expect(peer.submitted, hasLength(1));
    expect(find.byType(SnackBar), findsNothing);
    await tester.tap(input);
    await tester.enterText(input, 'Новый черновик остаётся в поле');
    await tester.pumpAndSettle();
    expect(
      tester.widget<TextField>(input).controller?.text,
      'Новый черновик остаётся в поле',
    );
    await capture.save('pending-summary', 'dark');

    await tester.tap(find.byKey(const ValueKey('pending.manage')));
    await tester.pumpAndSettle();
    expect(find.byKey(const ValueKey('pending.dialog')), findsOneWidget);
    await capture.save('pending-dialog', 'dark');
    await tester.tap(find.byKey(const ValueKey('pending.retry')));
    for (var i = 0; i < 80 && pending.evaluate().isNotEmpty; i++) {
      await tester.pump(const Duration(milliseconds: 50));
    }
    expect(pending, findsNothing);
    expect(peer.submitted, [peer.submitted.first, peer.submitted.first]);
    expect(peer.receipts, hasLength(1));
    expect(
      tester.widget<TextField>(input).controller?.text,
      'Новый черновик остаётся в поле',
    );
    await tester.pumpAndSettle();
    await capture.save('pending-recovered', 'dark');
  });
}
