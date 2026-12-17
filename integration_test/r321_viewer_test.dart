import 'dart:io';
import 'dart:ui' as ui;

import 'package:flutter/material.dart';
import 'package:flutter/rendering.dart';
import 'package:flutter_riverpod/flutter_riverpod.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:integration_test/integration_test.dart';
import 'package:grchat_client/src/app/theme.dart';
import 'package:grchat_client/src/chat/file_api.dart';
import 'package:grchat_client/src/chat/models.dart';
import 'package:grchat_client/src/chat/widgets/media_viewer.dart';
import 'package:grchat_client/src/media/media_playback.dart';
import 'package:grchat_client/src/secure/secure_media.dart';
import 'package:shared_preferences/shared_preferences.dart';

void main() {
  IntegrationTestWidgetsFlutterBinding.ensureInitialized();
  const root = String.fromEnvironment('GRCHAT_VIEWER_EVIDENCE');
  const media = String.fromEnvironment('GRCHAT_VIEWER_FIXTURES');
  if (root.isEmpty || media.isEmpty) return;
  for (final row in [
    ('route.png', 'image/png', SecureMediaKind.image),
    ('route.mp4', 'video/mp4', SecureMediaKind.video),
    ('route.mp4', 'video/mp4', SecureMediaKind.circle),
    ('radio.m4a', 'audio/mp4', SecureMediaKind.voice),
  ]) {
    testWidgets('B04 synthetic encrypted ${row.$3.name} in Windows Viewer', (
      t,
    ) async {
      SharedPreferences.setMockInitialValues({});
      final file = File('$media/${row.$1}');
      final blocks = <int, String>{};
      SecureMediaTransfer transfer() => SecureMediaTransfer(
        request: (type, fields) async {
          final part = fields['part'] as int;
          if (type == 'secure_blob_put') {
            blocks[part] = fields['payload'] as String;
            return {'type': type, 'part': part};
          }
          if (type == 'secure_blob_get') {
            return {'type': type, 'payload': blocks[part]};
          }
          throw StateError('unexpected transport');
        },
        group: 'synthetic-group',
        sender: 'sender',
        isCurrent: () => true,
        cancel: MediaTransferCancellation(),
      );
      late MediaRecord manifest;
      await transfer().upload(
        [SecureUpload(file, row.$1, await file.length(), kind: row.$3)],
        (record, queued) async {
          manifest = record;
          queued();
        },
      );
      final item = SecureAttachment.parse(manifest).single;
      final data = await transfer().download(item);
      final key = GlobalKey();
      final app = ProviderContainer();
      addTearDown(app.dispose);
      await t.pumpWidget(
        RepaintBoundary(
          key: key,
          child: UncontrolledProviderScope(
            container: app,
            child: MaterialApp(
              theme: grchatDark,
              home: const Scaffold(body: Text('GRChat · Research')),
            ),
          ),
        ),
      );
      await t.pump();
      final modal = showPrivateMediaViewer(
        t.element(find.byType(Scaffold)),
        Attachment(
          fileId: item.id,
          filename: item.name,
          sizeBytes: item.size,
          mime: row.$2,
        ),
        data,
        dmId: 'lab',
        current: () => true,
        renew: () async {},
        circle: row.$3 == SecureMediaKind.circle,
      );
      for (var i = 0; i < 60; i++) {
        await t.pump(const Duration(milliseconds: 100));
        if (row.$3 == SecureMediaKind.image &&
            find.byType(RawImage).evaluate().isNotEmpty) {
          break;
        }
        final phase = app.read(mediaPlaybackProvider).phase;
        if (phase == MediaPlaybackPhase.failed ||
            phase == MediaPlaybackPhase.paused) {
          break;
        }
      }
      await t.pump(const Duration(milliseconds: 350));
      if (row.$3 == SecureMediaKind.image) {
        expect(find.byType(RawImage), findsWidgets);
      } else {
        final state = app.read(mediaPlaybackProvider);
        expect(state.phase, MediaPlaybackPhase.paused);
        final player = app.read(mediaPlaybackProvider.notifier);
        await player.setAttachmentVolume(state.id!, .05);
        expect(app.read(mediaPlaybackProvider).muted, isFalse);
        await player.toggleAttachment(state.id!);
        for (
          var i = 0;
          i < 30 &&
              app.read(mediaPlaybackProvider).position.inMilliseconds < 350;
          i++
        ) {
          await t.pump(const Duration(milliseconds: 100));
        }
        final now = app.read(mediaPlaybackProvider);
        debugPrint(
          'B04 ${row.$3.name} positionMs=${now.position.inMilliseconds} durationMs=${now.duration.inMilliseconds}',
        );
        expect(now.position.inMilliseconds, greaterThan(0));
      }
      expect(find.byKey(const ValueKey('viewer.private')), findsOneWidget);
      Future<void> capture(String name) async {
        final layer =
            key.currentContext!.findRenderObject()! as RenderRepaintBoundary;
        final picture = await layer.toImage();
        try {
          final png = await picture.toByteData(format: ui.ImageByteFormat.png);
          await File('$root/viewer-$name.png')
              .writeAsBytes(png!.buffer.asUint8List());
        } finally {
          picture.dispose();
        }
      }

      await capture(row.$3.name);
      if (row.$3 == SecureMediaKind.circle) {
        await t.tap(find.byKey(const ValueKey('viewer.frameMode')));
        await t.pump(const Duration(milliseconds: 220));
        expect(find.byTooltip('Показать кружок'), findsOneWidget);
        await capture('full');
      }
      final close = find.byKey(const ValueKey('viewer.close'));
      expect(close, findsOneWidget);
      await t.tap(close);
      for (var i = 0; i < 12; i++) {
        await t.pump(const Duration(milliseconds: 100));
      }
      await modal.timeout(const Duration(seconds: 3));
      expect(data.every((b) => b == 0), isTrue);
      await t.pumpWidget(const SizedBox.shrink());
    });
  }
}
