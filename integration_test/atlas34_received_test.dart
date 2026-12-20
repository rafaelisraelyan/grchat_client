import 'package:grchat_client/src/chat/post_repository.dart';

import 'dart:convert';
import 'dart:io';
import 'dart:math';

import 'package:flutter/material.dart';
import 'package:flutter/gestures.dart';
import 'package:flutter/services.dart';
import 'package:flutter_riverpod/flutter_riverpod.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:shared_preferences/shared_preferences.dart';
import 'package:integration_test/integration_test.dart';
import 'package:grchat_client/src/app/providers.dart';
import 'package:grchat_client/src/app/theme.dart';
import 'package:grchat_client/src/chat/home_state.dart';
import 'package:grchat_client/src/chat/widgets/message_list.dart';
import 'package:grchat_client/src/chat/widgets/forward_composer.dart';
import 'package:grchat_client/src/media/media_playback.dart';

import 'media_fixture.dart';

const _fixtureRoot = String.fromEnvironment('GRCHAT_FEATURE_FIXTURE');
const _assets = String.fromEnvironment('GRCHAT_REDESIGN_DEMO_MEDIA');
void main() {
  IntegrationTestWidgetsFlutterBinding.ensureInitialized();
  testWidgets(
    'received file_offer image and video in Windows gallery',
    (t) async {
      SharedPreferences.setMockInitialValues({});
      final config = jsonDecode(
        await File('$_fixtureRoot/ready.json').readAsString(),
      ) as Map<String, dynamic>;
      final port = config['ports']['A'] as int;
      final suffix = Random.secure().nextInt(0xffffff).toRadixString(16);
      final a = await openMediaFixtureAccount(config, port, 'view_a_$suffix');
      addTearDown(a.dispose);
      final b = await openMediaFixtureAccount(config, port, 'view_b_$suffix');
      addTearDown(b.dispose);
      final dm = await a.read(chatRepositoryProvider).openDm('view_b_$suffix');
      final repo = b.read(chatRepositoryProvider);
      final third = await openMediaFixtureAccount(
        config,
        port,
        'view_c_$suffix',
      );
      addTearDown(third.dispose);
      final dest = await repo.openDm('view_c_$suffix');

      for (final ext in ['png', 'mp4']) {
        final bytes = await File('$_assets/route.$ext').readAsBytes();
        await a
            .read(fileApiProvider)
            .upload(
              channelId: null,
              dmId: dm,
              filename: 'route.$ext',
              mime: ext == 'png' ? 'image/png' : 'video/mp4',
              bytes: bytes,
            );
      }
      final messages = await repo.historyDm(dm);
      expect(messages, hasLength(2));
      final home = b.read(homeStateProvider.notifier);
      await home.init();
      await home.selectDm((await repo.dmList()).firstWhere((d) => d.id == dm));
      final scroll = ScrollController();
      addTearDown(scroll.dispose);
      await t.pumpWidget(
        UncontrolledProviderScope(
          container: b,
          child: MaterialApp(
            theme: GrchatTheme.atlas.darkTheme,
            home: Scaffold(
              body: Consumer(
                builder: (_, ref, _) {
                  final current = ref.watch(homeStateProvider);
                  final scope = current.scope!;
                  return Column(
                    children: [
                      Expanded(
                        child: MessageList(
                          messages: current.messages,
                          myId: b.read(sessionProvider)!.userId,
                          controller: scroll,
                        ),
                      ),
                      ForwardComposerSlot(
                        scope: scope,
                        child: const SizedBox.shrink(),
                      ),
                    ],
                  );
                },
              ),
            ),
          ),
        ),
      );
      Future<void> waitFor(Finder f) async {
        for (var i = 0; i < 100 && f.evaluate().isEmpty; i++) {
          await t.pump(const Duration(milliseconds: 80));
        }
        expect(f, findsOneWidget);
      }

      Finder key(String k) => find.byKey(ValueKey(k));
      final image = messages
          .firstWhere((m) => m.attachments.first.mime.startsWith('image/'))
          .attachments
          .first;
      final photo = key('open.${image.fileId}');
      await waitFor(photo);
      await t.pump(const Duration(milliseconds: 700));
      await t.ensureVisible(photo);
      final pos = scroll.offset;
      await t.pump(const Duration(milliseconds: 200));
      await waitFor(photo.hitTestable());
      await t.tap(photo);
      final frame = find.byType(InteractiveViewer);
      await waitFor(frame);
      await t.pump(const Duration(milliseconds: 400));
      await t.sendEventToBinding(
        PointerScrollEvent(
          position: t.getCenter(frame),
          scrollDelta: const Offset(0, -120),
          kind: PointerDeviceKind.mouse,
        ),
      );
      await t.pump();
      expect(
        t
            .widget<InteractiveViewer>(frame)
            .transformationController!
            .value
            .getMaxScaleOnAxis(),
        greaterThan(1),
      );
      await t.sendKeyEvent(LogicalKeyboardKey.arrowRight);
      await waitFor(key('viewer.play'));
      await t.tap(key('viewer.play'));
      await t.pump(const Duration(milliseconds: 520));
      expect(b.read(mediaPlaybackProvider).phase, MediaPlaybackPhase.playing);
      await t.tap(key('viewer.seek'));
      await t.pump(const Duration(milliseconds: 260));
      expect(
        b.read(mediaPlaybackProvider).position.inMilliseconds,
        greaterThan(950),
      );
      await t.tap(key('viewer.play'));
      await t.pump(const Duration(milliseconds: 170));
      expect(b.read(mediaPlaybackProvider).phase, MediaPlaybackPhase.paused);
      await t.sendKeyEvent(LogicalKeyboardKey.escape);
      await t.pump(const Duration(milliseconds: 400));
      await t.pump();
      for (
        var i = 0;
        i < 16 && key('viewer.close').evaluate().isNotEmpty;
        i++
      ) {
        await t.pump(const Duration(milliseconds: 80));
      }
      expect(key('viewer.close'), findsNothing);
      expect(scroll.offset, closeTo(pos, .5));
      expect(b.read(homeStateProvider).scope?.key, 'd:$dm');
      debugPrint(
        'PASS received image, wheel zoom, video play/seek/pause, return to scroll',
      );
      await t.ensureVisible(photo);
      await t.pump(const Duration(milliseconds: 400));
      await t.tap(photo);
      await waitFor(frame);
      await t.pump(const Duration(milliseconds: 350));
      await t.tap(find.byTooltip('Переслать').last);
      await t.pump(const Duration(milliseconds: 480));
      await waitFor(key('dest.d:$dest'));
      await t.tap(key('dest.d:$dest'));
      await t.pump();
      expect(await repo.historyDm(dest), isEmpty);
      await t.tap(key('forward.confirm'));
      for (
        var i = 0;
        i < 80 && key('forward.confirm').evaluate().isNotEmpty;
        i++
      ) {
        await t.pump(const Duration(milliseconds: 90));
      }
      await waitFor(key('forward.send').hitTestable());
      expect(b.read(homeStateProvider).scope?.key, 'd:$dest');
      expect(await repo.historyDm(dest), isEmpty);
      await t.tap(key('forward.send'));
      for (
        var i = 0;
        i < 80 && key('forward.send').evaluate().isNotEmpty;
        i++
      ) {
        await t.pump(const Duration(milliseconds: 90));
      }
      expect(key('forward.send'), findsNothing);
      final copies = await third.read(chatRepositoryProvider).historyDm(dest);
      expect(copies.single.action.forwarded, isTrue);
      expect(copies.single.action.origin, isNull);
      await expectLater(
        third.read(chatRepositoryProvider).historyDm(dm),
        throwsA(isA<Exception>()),
      );
      await expectLater(
        third.read(fileApiProvider).download(image.fileId),
        throwsA(isA<Exception>()),
      );
      expect(copies.single.authorId, b.read(sessionProvider)!.userId);
      final copy = copies.single.attachments.single;
      expect(copy.fileId, isNot(image.fileId));
      expect(
        await third.read(fileApiProvider).download(copy.fileId),
        await File('$_assets/route.png').readAsBytes(),
      );
      debugPrint(
        'PASS explicit copy to third account, new attachment, identical bytes',
      );
      await t.pumpWidget(const SizedBox.shrink());
      final alias = 'atlas34_$suffix';
      final channel = await a
          .read(chatRepositoryProvider)
          .createChannel(
            name: 'Проверка комментариев',
            type: 'broadcast',
            alias: alias,
          );
      final id = channel.channelId;
      await repo.subscribeChannel(alias);
      await a.read(chatRepositoryProvider).sendChannel(id, 'Встреча у причала');
      final post = (await repo.historyChannel(id)).single;
      final reader = b.read(postRepositoryProvider);
      final author = a.read(postRepositoryProvider);
      for (final choice in [PostReaction.like, PostReaction.fire, null]) {
        final mine = (await reader.react(id, post.id, choice)).posts.single;
        final seen = (await author.state(id, [post.id])).posts.single;
        expect(mine.myReaction, choice);
        expect(seen.myReaction, isNull);
        expect(
          seen.reactions,
          choice == null ? <PostReaction, int>{} : {choice: 1},
        );
      }
      final original = await reader.sendComment(id, post.id, 'Как пройти?');
      final reply = await author.sendComment(
        id,
        post.id,
        'Через парк',
        replyTo: original.id,
      );
      final comments = (await reader.comments(id, post.id)).comments;
      expect(comments.firstWhere((v) => v.id == reply.id).replyTo, original.id);
      debugPrint(
        'PASS two accounts post reaction add/change/remove and comment reply link',
      );
    },
    skip: !Platform.isWindows || _fixtureRoot.isEmpty,
    timeout: const Timeout(Duration(minutes: 2)),
  );
}
