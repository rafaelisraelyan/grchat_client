import 'dart:async';
import 'dart:io';

import 'package:flutter/gestures.dart';
import 'package:flutter/material.dart';
import 'package:flutter/services.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:grchat_client/src/app/providers.dart';
import 'package:grchat_client/src/auth/auth_repository.dart';
import 'package:grchat_client/src/chat/social_moments.dart';
import 'package:grchat_client/src/transport/grchat_connection.dart';

import '../tool/redesign_demo_data.dart';
import 'profile/moment_gallery_capture.dart' hide main;

typedef Exercise = Future<void> Function(MomentHarness harness);

void _scenario(
  String description,
  Exercise exercise, {
  bool supported = true,
  bool profile = false,
  bool accessible = true,
  Size size = const Size(1280, 720),
  double scale = 1,
  bool dark = true,
  Duration lifetime = const Duration(hours: 23, minutes: 40),
}) {
  testWidgets(description, (tester) async {
    final h = MomentHarness(tester);
    try {
      await h.mount(
        supported: supported,
        profile: profile,
        size: size,
        scale: scale,
        dark: dark,
        accessible: accessible,
        lifetime: lifetime,
      );
      await exercise(h);
      expect(tester.takeException(), isNull);
    } finally {
      await h.close();
    }
  });
}

void _checkTarget(WidgetTester tester, String action) {
  final rect = tester.getRect(control(action));
  expect(rect.width, greaterThanOrEqualTo(44));
  expect(rect.height, greaterThanOrEqualTo(44));
  expect(rect.left, greaterThanOrEqualTo(0));
  expect(rect.top, greaterThanOrEqualTo(0));
  expect(rect.right, lessThanOrEqualTo(tester.view.physicalSize.width));
  expect(rect.bottom, lessThanOrEqualTo(tester.view.physicalSize.height));
}

void main() {
  for (final scale in [1.0, 2.0]) {
    testWidgets(
      'a narrow shelf in a wide feed keeps mouse scroll and actions reachable x$scale',
      (tester) async {
        final h = MomentHarness(tester);
        h.wire.moreAuthors = 12;
        final feed = ScrollController();
        var clicks = 0;
        try {
          await h.mount(
            scale: scale,
            wrap: (content) => ListView(
              controller: feed,
              children: [
                const SizedBox(height: 52),
                Center(child: SizedBox(width: 372, child: content)),
                TextButton(
                  onPressed: () => clicks++,
                  child: const Text('Открыть пост'),
                ),
                const SizedBox(height: 1300),
              ],
            ),
          );
          final rail = tester.getRect(control('strip'));
          expect(rail.height, scale == 1 ? 80 : 92);
          expect(
            tester.getRect(control('author.1')).right,
            lessThanOrEqualTo(rail.right),
          );
          final row = tester.widget<ListView>(
            find.descendant(
              of: control('strip'),
              matching: find.byType(ListView),
            ),
          );
          final horizontal = row.controller!;
          expect(horizontal.offset, 0);
          final mouse = await tester.createGesture(
            kind: PointerDeviceKind.mouse,
          );
          await mouse.addPointer(location: rail.center);
          await mouse.down(rail.center);
          await mouse.moveBy(const Offset(-35, 0));
          await tester.pump(const Duration(milliseconds: 35));
          await mouse.moveBy(const Offset(-116, 0));
          await tester.pump(const Duration(milliseconds: 300));
          await mouse.up();
          await tester.pumpAndSettle();
          expect(horizontal.offset, greaterThan(80));
          expect(feed.offset, 0);
          expect(control('viewer'), findsNothing);
          final before = horizontal.offset;
          await tester.sendEventToBinding(
            PointerScrollEvent(
              kind: PointerDeviceKind.mouse,
              position: rail.center,
              scrollDelta: const Offset(0, 40),
            ),
          );
          await tester.pumpAndSettle();
          expect(feed.offset, 40);
          expect(horizontal.offset, before);
          await mouse.removePointer();
          expect(find.text('Открыть пост').hitTestable(), findsOneWidget);
          await tester.tap(find.text('Открыть пост'));
          await tester.pump();
          expect(clicks, 1);
          expect(tester.takeException(), isNull);
        } finally {
          await h.close();
          feed.dispose();
        }
      },
    );
  }
  for (final scale in [1.0, 2.0]) {
    testWidgets(
      '400×600 editor and reply remain usable with 224 dp keyboard x$scale',
      (tester) async {
        final h = MomentHarness(tester);
        try {
          await h.mount(
            size: const Size(400, 600),
            scale: scale,
            keyboardHeight: 224,
            accessible: true,
          );
          await tapControl(tester, 'create');
          expect(find.text('Только я · 24 ч'), findsOneWidget);
          await tapControl(tester, 'summary');
          expect(find.text('Видимость').hitTestable(), findsOneWidget);
          await tapControl(tester, 'hours.6');
          expect(find.text('Только я · 6 ч'), findsOneWidget);
          expect(tester.getRect(control('publish')).bottom, lessThan(376));
          await tapControl(tester, 'close');
          await h.openStory();
          await tapControl(tester, 'reply');
          await tester.enterText(control('replyText'), 'Подтверждаю');
          await tapControl(tester, 'send');
          expect(h.wire.sent('moment_reply'), hasLength(1));
          expect(tester.takeException(), isNull);
        } finally {
          await h.close();
        }
      },
    );
  }
  _scenario(
    'no unavailable strip, profile or fallback requests',
    (h) async {
      expect(control('strip'), findsNothing);
      expect(control('profile'), findsNothing);
      expect(
        h.wire.calls.where((entry) => entry.$1.startsWith('moment_')),
        isEmpty,
      );
    },
    supported: false,
    profile: true,
  );

  for (final size in [
    const Size(400, 600),
    const Size(1280, 720),
    const Size(1920, 1080),
  ]) {
    for (final dark in [true, false]) {
      for (final scale in [1.0, 2.0]) {
        _scenario(
          'editor and story controls at $size dark=$dark scale=$scale',
          (h) async {
            final t = h.tester;
            for (final action in ['create', 'author.0']) {
              _checkTarget(t, action);
            }
            await tapControl(t, 'create');
            final fraction = t.getSize(control('editor')).width / size.width;
            expect(fraction, inInclusiveRange(.29, .99));
            for (final action in ['publish', 'close']) {
              _checkTarget(t, action);
            }
            await t.enterText(control('text'), 'Проверка');
            await tapControl(t, 'friends');
            expect(
              find.textContaining('Только текущие друзья'),
              findsOneWidget,
            );
            await tapControl(t, 'hours.6');
            await tapControl(t, 'close');
            expect(h.wire.sent('moment_begin'), isEmpty);
            await h.openStory();
            final viewerFraction =
                t.getSize(control('viewer')).width / size.width;
            expect(viewerFraction, inInclusiveRange(.24, 1));
            for (final action in ['exit', 'pause']) {
              _checkTarget(t, action);
            }
            await tapControl(t, 'reply');
            await ready(t, control('replyText'));
            expect(find.textContaining('останется в чате'), findsOneWidget);
            await t.enterText(control('replyText'), 'Черновик');
            await tapControl(t, 'cancelReply');
            expect(h.wire.sent('moment_reply'), isEmpty);
            await tapControl(t, 'exit');
            expect(find.byType(RawImage), findsNothing);
          },
          size: size,
          dark: dark,
          scale: scale,
        );
      }
    }
  }

  _scenario(
    'publication requires confirmation, defaults private, edit preserves expiry and delete revokes',
    (h) async {
      final t = h.tester;
      await tapControl(t, 'create');
      await t.enterText(control('text'), 'Мой новый проект');
      expect(h.wire.sent('moment_begin'), isEmpty);
      await tapControl(t, 'publish');
      expect(
        h.wire.sent('moment_begin').single,
        containsPair('audience', 'self'),
      );
      expect(h.wire.sent('moment_begin').single, containsPair('hours', 24));
      final repo = h.scope.read(socialMomentsRepositoryProvider);
      final first = (await repo.statusFor(DemoConnection.selfId))!;
      expect(first.text, 'Мой новый проект');
      await ready(t, control('author.1'));
      await tapControl(t, 'author.0');
      await ready(t, control('edit'));
      await tapControl(t, 'edit');
      await ready(t, control('text'));
      await t.enterText(control('text'), 'Изменено');
      await tapControl(t, 'friends');
      await tapControl(t, 'publish');
      final changed = (await repo.statusFor(DemoConnection.selfId))!;
      expect(changed.version, first.version + 1);
      expect(changed.expiresAt, first.expiresAt);
      expect(changed.text, 'Изменено');
      expect(changed.audience, MomentAudience.friends);
      await ready(t, control('author.1'));
      await tapControl(t, 'author.0');
      await ready(t, control('delete'));
      await tapControl(t, 'delete');
      expect(h.wire.sent('moment_delete'), isEmpty);
      await t.tap(find.text('Удалить'));
      await t.pumpAndSettle();
      expect(h.wire.sent('moment_delete'), hasLength(1));
      expect(await repo.statusFor(DemoConnection.selfId), isNull);
    },
  );

  _scenario(
    'no upload without a selected image, cancellation clears the preview in memory',
    (h) async {
      final t = h.tester;
      final copy = Uint8List.fromList(h.image);
      h.pick = (_) async => (bytes: copy, mime: 'image/png');
      await tapControl(t, 'create');
      await tapControl(t, 'story');
      await tapControl(t, 'publish');
      expect(find.text('Добавьте фото или видео.'), findsOneWidget);
      await tapControl(t, 'media');
      await ready(t, find.byType(RawImage));
      expect(h.wire.sent('moment_begin'), isEmpty);
      await tapControl(t, 'close');
      expect(copy.every((b) => b == 0), isTrue);
      expect(find.byType(RawImage), findsNothing);
    },
  );

  _scenario(
    'image preview produces an explicit friend story without exporting metadata',
    (h) async {
      final t = h.tester;
      final picture = File('tool/redesign_media/route.jpg').readAsBytesSync();
      h.pick = (_) async => (bytes: picture, mime: 'image/jpeg');
      await tapControl(t, 'create');
      await tapControl(t, 'story');
      await tapControl(t, 'friends');
      await tapControl(t, 'media');
      await ready(t, find.byType(RawImage));
      await tapControl(t, 'publish');
      await ready(t, control('author.1'));
      final begin = h.wire.sent('moment_begin').single;
      expect(begin['mime'], 'image/png');
      expect(begin['audience'], 'friends');
      expect(begin['kind'], 'story');
      expect(begin.containsKey('name'), isFalse);
      expect(picture.every((b) => b == 0), isTrue);
    },
  );

  _scenario(
    'reject a non-local MP4 before invoking the player, never send its content',
    (h) async {
      final t = h.tester;
      final bytes = Uint8List(48);
      bytes.setRange(4, 8, 'ftyp'.codeUnits);
      h.pick = (_) async => (bytes: bytes, mime: 'video/mp4');
      await tapControl(t, 'create');
      await tapControl(t, 'story');
      await tapControl(t, 'media');
      expect(bytes.every((b) => b == 0), isTrue);
      expect(h.wire.sent('moment_begin'), isEmpty);
      await tapControl(t, 'close');
    },
  );

  _scenario(
    'profile and reply disappear on revocation without sending a draft',
    (h) async {
      final t = h.tester;
      expect(control('profile'), findsOneWidget);
      await h.openStory();
      await tapControl(t, 'reply');
      await t.enterText(control('replyText'), 'Личный черновик');
      h.wire.revokeDemoMoments();
      await t.pump();
      await t.pump(const Duration(milliseconds: 180));
      expect(find.byType(RawImage), findsNothing);
      expect(control('profile'), findsNothing);
      expect(control('send'), findsNothing);
      expect(control('replyText'), findsNothing);
      expect(find.textContaining('Личный черновик'), findsNothing);
      expect(find.textContaining('Северный маршрут'), findsNothing);
      expect(find.textContaining('недоступна'), findsOneWidget);
      expect(h.wire.sent('moment_reply'), isEmpty);
    },
    profile: true,
  );

  _scenario(
    'profile status opens independently and keyboard releases the viewer',
    (h) async {
      final t = h.tester;
      await tapControl(t, 'profile');
      await ready(t, control('exit'));
      expect(find.text('Сегодня работаю над новым проектом'), findsWidgets);
      expect(control('reply'), findsNothing);
      await t.sendKeyEvent(LogicalKeyboardKey.escape);
      await t.pumpAndSettle();
      expect(control('viewer'), findsNothing);
    },
    profile: true,
  );

  _scenario(
    'pause, previous and next, reaction and an explicit text-only reply',
    (h) async {
      final t = h.tester;
      await h.openStory();
      await tapControl(t, 'pause');
      await t.pump(const Duration(seconds: 11));
      expect(control('reply'), findsOneWidget);
      await tapControl(t, 'next');
      await ready(t, control('previous'));
      expect(control('reply'), findsNothing);
      await tapControl(t, 'previous');
      await ready(t, control('reply'));
      await tapControl(t, 'reactions');
      await tapControl(t, 'react.fire');
      expect(h.wire.sent('moment_react').single['reaction'], 'fire');
      await tapControl(t, 'reply');
      await t.enterText(control('replyText'), 'Увидимся!');
      expect(h.wire.sent('moment_reply'), isEmpty);
      await tapControl(t, 'send');
      final message = h.wire.sent('moment_reply').single;
      expect(message['text'], 'Увидимся!');
      expect(
        message.keys,
        unorderedEquals(['id', 'version', 'session_token', 'text']),
      );
      expect(find.text('Личное сообщение отправлено.'), findsOneWidget);
      await tapControl(t, 'exit');
    },
    accessible: false,
  );

  _scenario('lost write acknowledgement cannot replay a status', (h) async {
    h.wire.losePublish = true;
    final t = h.tester;
    await tapControl(t, 'create');
    await t.enterText(control('text'), 'Не повторять');
    await tapControl(t, 'publish');
    await t.pump(const Duration(seconds: 3));
    expect(h.wire.sent('moment_publish'), hasLength(1));
    expect(h.wire.sent('moment_abort'), hasLength(1));
    expect(h.wire.sent('moment_begin'), hasLength(1));
    expect(find.textContaining('Не удалось подтвердить'), findsWidgets);
    expect(
      (await h.scope
              .read(socialMomentsRepositoryProvider)
              .statusFor(DemoConnection.selfId))
          ?.text,
      'Не повторять',
    );
  });

  _scenario('lost reply confirmation cannot silently send a second DM', (
    h,
  ) async {
    h.wire.loseReply = true;
    await h.openStory();
    await tapControl(h.tester, 'reply');
    await h.tester.enterText(control('replyText'), 'Один раз');
    await tapControl(h.tester, 'send');
    await h.tester.pump(const Duration(seconds: 3));
    expect(h.wire.sent('moment_reply'), hasLength(1));
    expect(find.textContaining('Проверьте результат'), findsOneWidget);
  });

  _scenario('denied media has no cached picture and no reply surface', (
    h,
  ) async {
    h.wire.denyRead = true;
    await tapControl(h.tester, 'author.0');
    await ready(h.tester, find.textContaining('недоступна'));
    expect(find.byType(RawImage), findsNothing);
    expect(control('send'), findsNothing);
    expect(control('reply'), findsNothing);
  });

  _scenario(
    'friendship removal hides the picture, status and reply before the next page',
    (h) async {
      final t = h.tester;
      expect(control('profile'), findsOneWidget);
      await h.openStory();
      await tapControl(t, 'reply');
      await t.enterText(control('replyText'), 'Сохранить только мой ввод');
      h.wire.removingFriend = true;
      h.wire.revokeDemoMoments();
      await t.pump();
      expect(find.byType(RawImage), findsNothing);
      expect(control('profile'), findsNothing);
      expect(control('send'), findsNothing);
      expect(find.textContaining('Сохранить только мой ввод'), findsNothing);
      expect(h.wire.sent('moment_reply'), isEmpty);
      await t.pump(const Duration(milliseconds: 300));
      expect(control('author.0'), findsNothing);
      expect(find.textContaining('недоступна'), findsOneWidget);
    },
    profile: true,
  );

  _scenario('revocation while reading cannot attach a late frame', (h) async {
    final wait = Completer<void>();
    h.wire.readBarrier = wait;
    await tapControl(h.tester, 'author.0');
    expect(h.wire.sent('moment_read'), hasLength(1));
    h.wire.revokeDemoMoments();
    wait.complete();
    await h.tester.pump(const Duration(seconds: 1));
    expect(find.byType(RawImage), findsNothing);
    expect(control('reply'), findsNothing);
    expect(find.textContaining('недоступна'), findsOneWidget);
  });

  _scenario('deadline clears a frame before any cleanup job or push', (
    h,
  ) async {
    await h.openStory();
    await h.tester.pump(const Duration(seconds: 4));
    expect(find.byType(RawImage), findsNothing);
    expect(control('reply'), findsNothing);
  }, lifetime: const Duration(seconds: 3));

  _scenario('loss of network hides open personal material immediately', (
    h,
  ) async {
    await h.openStory();
    h.wire.events.add(ConnStatus.offline);
    await h.tester.pump();
    expect(find.byType(RawImage), findsNothing);
    expect(control('reply'), findsNothing);
  });

  for (final logout in [true, false]) {
    _scenario('changing the account hides another session, logout=$logout', (
      h,
    ) async {
      await h.openStory();
      h.scope
          .read(sessionProvider.notifier)
          .set(
            logout
                ? null
                : Session(
                    userId: 'another',
                    nick: 'Другой',
                    token: 'synthetic-2',
                  ),
          );
      await h.tester.pump();
      expect(find.byType(RawImage), findsNothing);
      expect(control('reply'), findsNothing);
      expect(find.textContaining('Северный маршрут'), findsNothing);
    });
  }
}
