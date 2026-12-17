import 'dart:convert';
import 'dart:async';
import 'dart:io';
import 'dart:math';
import 'dart:typed_data';
import 'dart:ui' as ui;

import 'package:flutter/material.dart';
import 'package:flutter/rendering.dart';
import 'package:flutter_riverpod/flutter_riverpod.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:flutter_webrtc/flutter_webrtc.dart' as rtc;
import 'package:grchat_client/src/secure/secure_call.dart';
import 'package:grchat_client/src/secure/device_directory_store.dart';
import 'package:grchat_client/src/secure/group_channel.dart';
import 'package:openmls/openmls.dart' show MlsEngine;

import 'r32_secure_transport_test.dart' show gather;
import 'synthetic_rtp.dart';

import 'package:integration_test/integration_test.dart';
import 'package:path_provider_platform_interface/path_provider_platform_interface.dart';
import 'package:grchat_client/src/app/providers.dart';
import 'package:grchat_client/src/app/theme.dart';
import 'package:grchat_client/src/auth/auth_repository.dart';
import 'package:grchat_client/src/chat/home_state.dart';
import 'package:grchat_client/src/chat/chat_repository.dart';
import 'package:grchat_client/src/chat/file_api.dart'
    show MediaTransferCancellation;
import 'package:grchat_client/src/secure/secure_media.dart';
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
    final requestKinds = <String>[];
    final clock = Stopwatch()..start();
    int? searchStart;
    var interrupt = false;
    var cleartext = false;
    SecureRequest relay(ProviderContainer app) {
      final session = app.read(sessionProvider)!;
      return (type, fields) async {
        if (!identical(session, app.read(sessionProvider))) {
          throw GrchatException('NOT_AUTHENTICATED');
        }
        count++;
        requestKinds.add(type);
        final start = searchStart;
        if (start != null) {
          debugPrint(
            'local-search +${clock.elapsedMilliseconds - start}ms request=$type',
          );
        }
        cleartext |=
            [
              marker,
              reply,
              rotated,
              'r32-synthetic.bin',
              'a=fingerprint:',
              'a=candidate:',
            ].any(jsonEncode(fields).contains) ||
            fields.keys.any(
              {'signer', 'db', 'text', 'history', 'draft', 'pin'}.contains,
            );
        final result = await app
            .read(connectionProvider)
            .request(type, fields: {...fields, 'session_token': session.token});
        if (result['type'] == 'error') {
          throw GrchatException(result['code'] as String? ?? 'UNKNOWN');
        }
        if (interrupt &&
            type == 'secure_blob_put' &&
            fields['upload_id'] != null) {
          interrupt = false;
          throw const HttpException('synthetic interruption after receipt');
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
      child: UncontrolledProviderScope(
        container: first,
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
    await profiles.on(
      secondDir,
      () => b.send(reply, reply: b.messages.single, quote: 'в семь'),
    );
    await profiles.on(firstDir, a.sync);
    expect(a.messages.last.text == reply, isTrue);
    expect(a.messages.last.replyTo, a.messages.first.id);
    expect(a.messages.last.quote, 'в семь');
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
        final history = t.state(find.byType(SecureHistory));
        t.binding.handleAppLifecycleStateChanged(AppLifecycleState.inactive);
        await t.pump();
        expect(find.byType(SecureHistory), findsNothing);
        t.binding.handleAppLifecycleStateChanged(AppLifecycleState.resumed);
        await t.pump();
        expect(identical(t.state(find.byType(SecureHistory)), history), isTrue);
        await t.pump(const Duration(milliseconds: 600));
        final query = find.descendant(
          of: find.byType(SecureHistory),
          matching: find.byType(TextField),
        );
        await t.ensureVisible(query);
        final before = count;
        searchStart = clock.elapsedMilliseconds;
        await t.enterText(query, 'десять');
        await t.pump();
        expect(count, before, reason: requestKinds.skip(before).join(','));
        // Diagnostic run only. Intentionally cross the periodic refresh
        // boundary and retain the same strict request assertion below.
        if (const bool.fromEnvironment('GRCHAT_SEARCH_CROSS_TICK')) {
          await t.pump(const Duration(seconds: 9));
        }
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
        expect(count, before, reason: requestKinds.skip(before).join(','));
      } finally {
        searchStart = null;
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
    if (experimentalMlsBuild) {
      var sender = await open(first, firstDir);
      expect(sender.supportsMedia && resumed.supportsMedia, isTrue);
      final senderId = sender.deviceId!;
      SecureMediaTransfer transfer(SecureDm dm) => SecureMediaTransfer(
        request: dm.mediaRequest,
        group: dm.groupId!,
        sender: senderId,
        isCurrent: () => dm.phase == SecurePhase.protected,
        cancel: MediaTransferCancellation(),
      );
      final bytes = List<int>.generate(35000, (i) => i % 251);
      final source = await File('${firstDir.path}/synthetic.bin')
          .writeAsBytes(bytes);
      try {
        await profiles.on(
          firstDir,
          () => transfer(sender).upload(
            [SecureUpload(source, 'r32-synthetic.bin', bytes.length)],
            (manifest, queued) => sender.send(
              'Тестовое вложение',
              media: manifest,
              onQueued: queued,
            ),
          ),
        );
      } finally {
        await source.delete();
      }
      await profiles.on(secondDir, resumed.sync);
      final attachment = SecureAttachment.parse(resumed.messages.last.media!)
          .single;
      final result = await profiles.on(
        secondDir,
        () => transfer(resumed).download(attachment),
      );
      expect(result.length, bytes.length);
      expect(
        List.generate(
          bytes.length,
          (i) => result[i] == bytes[i],
        ).every((ok) => ok),
        isTrue,
      );
      result.fillRange(0, result.length, 0);
      await profiles.on(
        secondDir,
        () => resumed.react(resumed.messages.last, '👍'),
      );
      await profiles.on(firstDir, sender.sync);
      expect(sender.messages.last.peerReaction, '👍');
      await pace();
      expect(sender.supportsStaging, isTrue);
      interrupt = true;
      final buffer = Uint8List.fromList(bytes);
      await profiles.on(firstDir, () async {
        await expectLater(
          sender.sendAlbum(
            files: [SecureUpload.memory(buffer, 'r32-synthetic.bin')],
            caption: 'Повтор после остановки',
            cancel: MediaTransferCancellation(),
          ),
          throwsA(isA<HttpException>()),
        );
      });
      expect(sender.hasStagedUpload, isTrue);
      buffer.fillRange(0, buffer.length, 0);
      await close(sender);
      sender = await open(first, firstDir);
      expect(sender.stagedFiles.single.size, bytes.length);
      await profiles.on(
        firstDir,
        () => sender.sendAlbum(cancel: MediaTransferCancellation()),
      );
      expect(sender.hasStagedUpload, isFalse);
      await profiles.on(secondDir, resumed.sync);
      expect(resumed.messages.last.text, 'Повтор после остановки');
      final retried = SecureAttachment.parse(resumed.messages.last.media!)
          .single;
      final recovered = await profiles.on(
        secondDir,
        () => transfer(resumed).download(retried),
      );
      expect(recovered, orderedEquals(bytes));
      recovered.fillRange(0, recovered.length, 0);
      debugPrint(
        'R321 staged upload: interrupted PUT, vault reopen, single delivery, 35000 bytes verified',
      );
      await pace();
      final pcs = <rtc.RTCPeerConnection>[];
      final connected = <Future<void>>[];
      Future<rtc.RTCPeerConnection> peer() async {
        final pc = await rtc.createPeerConnection({
          'sdpSemantics': 'unified-plan',
          'iceServers': [],
        });
        pcs.add(pc);
        final ready = Completer<void>();
        connected.add(ready.future);
        pc.onConnectionState = (s) {
          if (s == rtc.RTCPeerConnectionState.RTCPeerConnectionStateConnected &&
              !ready.isCompleted) {
            ready.complete();
          }
        };
        return pc;
      }

      final linkA = SecureCallBinding(sender, sender.sendCall, 'A');
      final linkB = SecureCallBinding(resumed, resumed.sendCall, 'B');
      final callId = linkA.newId();
      Future<String> pass(
        SecureCallBinding from,
        SecureCallBinding to,
        Directory src,
        Directory dst,
        String kind,
        String sdp,
      ) async {
        final event = to.dm.callSignals.first.timeout(
          const Duration(seconds: 20),
        );
        await profiles.on(src, () => from.transmit(callId, kind, sdp));
        await profiles.on(dst, to.dm.sync);
        final signal = to.receive(await event);
        expect(
          signal?.id == callId && signal?.kind == kind && signal?.sdp == sdp,
          isTrue,
        );
        return signal!.sdp!;
      }

      const withRtp = bool.fromEnvironment('GRCHAT_R32_SYNTHETIC_RTP');
      final synthetic = withRtp ? SyntheticRtp() : null;
      try {
        final local = await peer();
        final remote = synthetic == null ? await peer() : null;
        for (final kind in [
          rtc.RTCRtpMediaType.RTCRtpMediaTypeAudio,
          rtc.RTCRtpMediaType.RTCRtpMediaTypeVideo,
        ]) {
          await local.addTransceiver(
            kind: kind,
            init: rtc.RTCRtpTransceiverInit(
              direction: withRtp
                  ? rtc.TransceiverDirection.RecvOnly
                  : rtc.TransceiverDirection.SendRecv,
            ),
          );
        }
        final offer = await pass(
          linkA,
          linkB,
          firstDir,
          secondDir,
          'offer',
          await gather(local, await local.createOffer({})),
        );
        final String remoteAnswer;
        if (remote != null) {
          await remote.setRemoteDescription(
            rtc.RTCSessionDescription(offer, 'offer'),
          );
          remoteAnswer = await gather(remote, await remote.createAnswer({}));
        } else {
          remoteAnswer = await synthetic!.answer(offer);
          expect(SecureSignal.supportsSdp(remoteAnswer), isTrue);
        }
        final answer = await pass(
          linkB,
          linkA,
          secondDir,
          firstDir,
          'answer',
          remoteAnswer,
        );
        await local.setRemoteDescription(
          rtc.RTCSessionDescription(answer, 'answer'),
        );
        await Future.wait(connected).timeout(const Duration(seconds: 15));
        await synthetic?.check(local);
      } finally {
        await synthetic?.close();
        for (final pc in pcs) {
          await pc.close();
          await pc.dispose();
        }
      }
      expect(resumed.messages.length, 5);
      await pace();
      await profiles.on(firstDir, () => sender.delete(sender.messages.last));
      await profiles.on(secondDir, resumed.sync);
      expect(resumed.messages.last.deleted, isTrue);
      expect(resumed.messages.last.media, isNull);
      expect((await repo.historyDm(dmId)).isEmpty, isTrue);
      await close(sender);
      await pace();
      final fresh = await Directory('${home.path}/fresh').create();
      final unpaired = await open(first, fresh);
      expect(unpaired.phase, SecurePhase.changed);
      expect(unpaired.deviceId, isNull);
      expect(unpaired.readable, isFalse);
      await close(unpaired);
      await profiles.on(fresh, () async {
        await t.pumpWidget(screen());
        try {
          final transfer = find.text('Перенос текста');
          for (var i = 0; i < 80 && transfer.evaluate().isEmpty; i++) {
            await t.pump(const Duration(milliseconds: 100));
          }
          expect(find.text('Устройства для групп'), findsOneWidget);
          expect(transfer, findsOneWidget);
          expect(find.byType(SecureHistory), findsNothing);
          expect(find.text(marker), findsNothing);
          expect(find.text('Отправить приглашение'), findsNothing);
          await snap('fresh', ['secure.status']);
        } finally {
          await t.pumpWidget(const SizedBox.shrink());
          await t.pump(const Duration(milliseconds: 300));
        }
      });
    }
    await profiles.on(secondDir, resumed.revoke);
    final former = await open(first, firstDir);
    expect(former.phase, SecurePhase.archive);
    expect(former.messages.length, experimentalMlsBuild ? 5 : 3);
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
    // The ordinary channel is empty through revocation. Exercise it separately
    // with an unrelated fixture message, never a copy from the private archive.
    final other = second.read(chatRepositoryProvider);
    expect(await repo.historyDm(dmId), isEmpty);
    await repo.sendDm(dmId, 'Тропа через мост 🗺 до станции');
    final source = (await other.historyDm(dmId)).single;
    await profiles.on(
      secondDir,
      () => other.messageAction(
        'message_send',
        dmId: dmId,
        requestId: newClientRequestId(),
        text: 'Принято',
        origin: source.id,
        quote: 'мост 🗺',
      ),
    );
    final received = (await repo.historyDm(dmId)).last.action;
    expect(received.selectedQuote, isTrue);
    expect(received.quoteText, 'мост 🗺');
    await repo.editMessage(source.id, 'Маршрут обновлён');
    final edited = (await other.historyDm(dmId)).last.action;
    expect(edited.selectedQuote, isFalse);
    expect(edited.quoteText, 'Маршрут обновлён');
    await repo.deleteMessage(source.id);
    expect((await other.historyDm(dmId)).last.action.unavailable, isTrue);
    debugPrint('A03 TLS two profiles: selected, edited, unavailable');
    if (experimentalMlsBuild) {
      final group = await repo.openGroupDm(['Two_$id']);
      final groupHome = await Directory('${home.path}/group').create();
      await profiles.on(groupHome, () async {
        final owner = first.read(sessionProvider)!.userId;
        final participant = second.read(sessionProvider)!.userId;
        final a = await DeviceDirectoryStore.open(
          serverId: endpoint,
          accountId: owner,
        );
        final b = await DeviceDirectoryStore.open(
          serverId: endpoint,
          accountId: participant,
        );
        // Fixture passes checked public snapshots independently of the relay.
        final roster = GroupRoster([
          await a.makePrimary(await a.request()),
          await b.makePrimary(await b.request()),
        ]);
        final engines = <MlsEngine>[];
        Future<GroupChannel> peer(
          DeviceDirectoryStore store,
          ProviderContainer client,
        ) async {
          final random = Random.secure();
          final key = Uint8List.fromList(
            List.generate(32, (_) => random.nextInt(256)),
          );
          try {
            final engine = await MlsEngine.create(
              dbPath: '${groupHome.path}/${store.localDeviceId}.db',
              encryptionKey: key,
            );
            engines.add(engine);
            return GroupChannel(
              engine: engine,
              store: store,
              dmId: group.id,
              owner: owner,
              approved: () => roster,
              request: relay(client),
            );
          } finally {
            key.fillRange(0, key.length, 0);
          }
        }

        Future<String?> latest(GroupChannel client) async =>
            client.receive((await client.page()).single);
        try {
          final left = await peer(a, first);
          final right = await peer(b, second);
          await left.change(
            expectedEpoch: 0,
            packages: [await right.keyPackage()],
          );
          await left.retry();
          await latest(left);
          await right.join(
            (await right.page(invitation: left.groupId)).single,
            expectedGroup: left.groupId!,
            expectedFingerprint: await left.fingerprint(),
            expectedEpoch: 1,
          );
          await right.sendText(marker);
          await right.retry();
          await latest(right);
          expect(await latest(left), marker);
          await left.change(expectedEpoch: 1);
          await latest(left);
          await latest(right);
          expect(right.epoch, 2);
          expect(await right.fingerprint(), await left.fingerprint());
          await left.sendText(reply);
          await latest(left);
          expect(await latest(right), reply);
          expect(await right.page(), isEmpty);
          expect(cleartext, isFalse);
          expect(await repo.historyDm(group.id), isEmpty);
          debugPrint(
            'R321 TLS group: two accounts, duplicate receipt, epochs 1-2, both directions',
          );
        } finally {
          for (final engine in engines) {
            await engine.close();
          }
        }
      });
    }
  }, timeout: const Timeout(Duration(minutes: 6)));
}
