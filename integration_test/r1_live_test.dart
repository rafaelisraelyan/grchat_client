import 'dart:convert';

import 'package:grchat_client/src/auth/auth_repository.dart';
import 'package:grchat_client/src/auth/captcha_dialog.dart';

import 'dart:io';
import 'dart:ui' as ui;

import 'package:flutter/material.dart';
import 'package:flutter/rendering.dart';
import 'package:flutter_riverpod/flutter_riverpod.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:integration_test/integration_test.dart';
import 'package:grchat_client/src/app/providers.dart';
import 'package:grchat_client/main.dart' show GrchatApp;
import 'package:shared_preferences/shared_preferences.dart';

import '../test/find_action_hint.dart';

import 'package:grchat_client/src/chat/home_state.dart';
import 'package:grchat_client/src/chat/chat_repository.dart';
import 'package:grchat_client/src/chat/discovery_repository.dart';

import 'package:grchat_client/src/chat/file_api.dart';
import 'package:grchat_client/src/chat/widgets/attachment_save.dart';
import 'package:grchat_client/src/chat/widgets/message_context.dart';

import 'package:grchat_client/src/chat/widgets/social_home.dart';

import 'package:grchat_client/src/settings/account_panel.dart';
import 'package:grchat_client/src/transport/client_request_id.dart';

import 'media_fixture.dart';

import 'package:grchat_client/src/auth/auth_screen.dart';

const root = String.fromEnvironment('GRCHAT_FEATURE_FIXTURE');
void main() {
  IntegrationTestWidgetsFlutterBinding.ensureInitialized();
  testWidgets('Atlas FC on signed Windows socket', (t) async {
    SharedPreferences.setMockInitialValues({});
    final fixture = jsonDecode(
      await File('$root/ready.json').readAsString(),
    ) as Map<String, dynamic>;
    final port = fixture['ports']['A'] as int;
    final suffix = newClientRequestId().substring(0, 6);
    final a = await openMediaFixtureAccount(fixture, port, 'Vera_$suffix');
    addTearDown(a.dispose);
    final b = await openMediaFixtureAccount(fixture, port, 'Max_$suffix');
    addTearDown(b.dispose);
    final repo = a.read(chatRepositoryProvider),
        peer = b.read(chatRepositoryProvider);
    final dm = await repo.openDm('Max_$suffix');
    await repo.sendDm(dm, 'Привет! Встречаемся в субботу у набережной?');
    final origin = (await peer.historyDm(dm)).single.id;
    await peer.messageAction(
      'message_send',
      requestId: newClientRequestId(),
      dmId: dm,
      origin: origin,
      text: 'Да, в три часа. Захвачу фотоаппарат.',
    );
    await peer.messageAction(
      'message_react',
      requestId: newClientRequestId(),
      dmId: dm,
      origin: origin,
      reaction: 'fire',
    );
    final messages = await peer.messageContext(origin, dmId: dm);
    expect(messages.last.action.replyTo, origin);
    await a
        .read(discoveryRepositoryProvider)
        .send('Max_$suffix', 'friend', null, newClientRequestId());
    final community = await repo.createCommunity(
      'Прогулки по городу',
      alias: 'walk$suffix',
      isPrivate: true,
    );
    await a
        .read(discoveryRepositoryProvider)
        .send(
          'Max_$suffix',
          'community',
          community.communityId,
          newClientRequestId(),
        );
    await peer.ordinaryPins(key: 'd:$dm', messageId: origin);
    final key = GlobalKey();
    await Future<void>.delayed(const Duration(seconds: 11));
    await t.pumpWidget(
      UncontrolledProviderScope(
        container: b,
        child: RepaintBoundary(
          key: key,
          child: const GrchatApp(enableDesktopIntegrations: false),
        ),
      ),
    );
    await t.pump(const Duration(milliseconds: 600));
    Future<void> visible(Finder f) async {
      for (int i = 0; i < 80 && f.evaluate().isEmpty; i++) {
        await t.pump(const Duration(milliseconds: 100));
      }
      expect(f, findsWidgets);
    }

    final clock = Stopwatch()..start();
    var recording = false;
    var seq = 0;
    final times = <int>[];
    Future<void> record() async {
      if (recording || key.currentContext == null) return;
      recording = true;
      final boundary =
          key.currentContext!.findRenderObject()! as RenderRepaintBoundary;
      final image = await boundary.toImage(pixelRatio: 1);
      try {
        times.add(clock.elapsedMilliseconds);
        final data = await image.toByteData(format: ui.ImageByteFormat.png);
        await File('$root/frame-${seq++}.png')
            .writeAsBytes(data!.buffer.asUint8List());
      } finally {
        image.dispose();
        recording = false;
      }
    }

    Future<void> snap(String name) async {
      await t.pump(const Duration(milliseconds: 350));
      await record();
      final box =
          key.currentContext!.findRenderObject()! as RenderRepaintBoundary;
      final image = await box.toImage(pixelRatio: 1);
      try {
        final data = await image.toByteData(format: ui.ImageByteFormat.png);
        await File('$root/$name.png').writeAsBytes(data!.buffer.asUint8List());
        final targets = <String, Map<String, Finder>>{
          'captcha': {
            'captcha.audio': find.byIcon(Icons.volume_up_outlined),
            'captcha.play': find.ancestor(
              of: find.text('Прослушать'),
              matching: find.bySubtype<OutlinedButton>(),
            ),
            'captcha.answer': find.descendant(
              of: find.byType(CaptchaDialog),
              matching: find.byType(TextField),
            ),
          },
          'devices': {
            'session.current': find.text('Этот сеанс'),
            'session.refresh': find.widgetWithText(
              TextButton,
              'Обновить сеансы',
            ),
          },
          'media': {
            'media.save': find.byType(SaveAttachmentButton).last,
            'media.second': find.text('Список.txt'),
            'media.unread': find.byKey(const ValueKey('history.navigator')),
            'media.caption': find.text('Всё для прогулки').last,
          },
          'invites': {
            'invite.accept': find.widgetWithText(FilledButton, 'Принять'),
            'invite.label': find.text('Приглашение на сервер'),
          },
          'accepted': {'friend.confirmed': find.text('В друзьях')},
          'friends': {
            'social.accept': find.widgetWithText(FilledButton, 'Принять'),
            'social.decline': find.widgetWithText(TextButton, 'Отклонить'),
          },
          'notify': {
            'notify.toggle': find.byKey(const ValueKey('notify.toggle')),
          },
          'account': {
            'registration.form': find.byKey(AuthScreen.formKey),
            'registration.submit': find.widgetWithText(
              FilledButton,
              'Зарегистрироваться',
            ),
          },
          'social': {
            'social.feed': find.byType(SocialHome),
            'social.accept': find.widgetWithText(FilledButton, 'Принять'),
          },
          'chat': {
            'message.quote': find.byType(ReplyPreview),
            'message.reaction': find.byType(FilterChip),
          },
          'profile': {
            'profile.panel': find.byType(TextField),
            'avatar.select': find.widgetWithText(TextButton, 'Загрузить фото'),
            'profile.save': find.widgetWithText(
              FilledButton,
              'Сохранить профиль',
            ),
          },
          'search': {
            'search.results': find.byKey(ValueKey(origin)),
            'search.input': find.byKey(const ValueKey('search.input')),
          },
          'pins': {
            'pins.dialog': find.descendant(
              of: find.byType(Dialog),
              matching: find.byType(Material),
            ),
            'pins.item': find.descendant(
              of: find.byType(Dialog),
              matching: find.byKey(ValueKey('pin.row.$origin')),
            ),
            'pins.remove': find.byKey(ValueKey('ordinaryPins.remove.$origin')),
          },
        };
        final nodes = <String, Object>{};
        final hits = <String, bool>{};
        for (final e in (targets[name] ?? <String, Finder>{}).entries) {
          if (e.value.evaluate().isEmpty) continue;
          hits[e.key] = e.value.first.hitTestable().evaluate().isNotEmpty;
          final r = t.getRect(e.value.first);
          nodes[e.key] = {
            'x': r.left,
            'y': r.top,
            'width': r.width,
            'height': r.height,
          };
        }
        await File('$root/$name.bounds').writeAsString(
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

    Future<void> hit(Finder f) async {
      await visible(f);
      await t.ensureVisible(f.first);
      await t.pump(const Duration(milliseconds: 300));
      await record();
      await t.tap(f.first);
      for (int i = 0; i < 5; i++) {
        await t.pump(const Duration(milliseconds: 90));
        await record();
      }
    }

    await snap('workspace');
    await visible(find.byType(ReplyPreview));
    await snap('chat');
    await hit(find.byKey(const ValueKey('ordinaryPins.list')));
    await snap('pins');
    await hit(find.byIcon(Icons.close_rounded));
    await snap('notify');
    await hit(find.byKey(const ValueKey('notify.toggle')));
    await snap('menu');
    await hit(find.textContaining('Эта переписка'));
    await t.pump(const Duration(milliseconds: 500));
    await snap('muted');
    await Future<void>.delayed(const Duration(seconds: 11));
    await a
        .read(fileApiProvider)
        .uploadFiles(
          dmId: dm,
          text: 'Всё для прогулки',
          files: [
            for (final name in ['Маршрут.txt', 'Список.txt'])
              (
                name: name,
                length: 5,
                mime: 'text/plain',
                digest: null,
                open: () => Stream.value(utf8.encode('Hello')),
              ),
          ],
          active: () => true,
        );
    await visible(find.byType(SaveAttachmentButton));
    await t.pump(const Duration(milliseconds: 700));
    await t.ensureVisible(find.byType(SaveAttachmentButton).last);
    await t.pump(const Duration(milliseconds: 400));
    await snap('media');
    await Future<void>.delayed(const Duration(seconds: 11));
    final appSettings = findActionHint('Настройки приложения');
    await hit(
      appSettings.evaluate().isNotEmpty
          ? appSettings
          : findActionHint('Настройки'),
    );
    await hit(find.text('Аккаунт'));
    await visible(find.text('Сохранить профиль'));
    await snap('profile');
    await t.ensureVisible(find.text('Обновить сеансы'));
    await t.pump(const Duration(milliseconds: 350));
    await snap('devices');
    Navigator.of(t.element(find.byType(AccountPanel))).pop();
    await t.pump(const Duration(milliseconds: 500));
    await Future<void>.delayed(const Duration(seconds: 11));
    final list = findActionHint('Открыть навигацию');
    if (list.evaluate().isNotEmpty) await hit(list);
    await hit(find.byKey(const ValueKey('atlas.section.all')));
    await hit(findActionHint('Ваше пространство'));
    await visible(find.text('Принять'));
    await snap('social');
    await visible(find.text('Приглашение на сервер'));
    await t.ensureVisible(find.text('Приглашение на сервер'));
    await snap('invites');
    await hit(find.text('Друзья').last);
    await visible(find.text('Принять'));
    await snap('friends');
    await hit(find.text('Принять'));
    await visible(find.text('В друзьях'));
    await snap('accepted');
    await hit(findActionHint('Поиск'));
    await hit(find.text('Сообщения'));
    await t.enterText(find.byKey(const ValueKey('search.input')), 'Привет');
    await t.pump();
    await hit(find.text('Найти'));
    await visible(find.text('@Vera_$suffix'));
    await snap('search');
    await hit(find.byKey(ValueKey(origin)));
    await snap('context');
    await hit(find.byIcon(Icons.close));
    await snap('return');
    await t.pumpWidget(const SizedBox.shrink());
    b.read(sessionProvider.notifier).set(null);
    await t.pumpWidget(
      UncontrolledProviderScope(
        container: b,
        child: RepaintBoundary(
          key: key,
          child: const GrchatApp(enableDesktopIntegrations: false),
        ),
      ),
    );
    await snap('login');
    await hit(find.text('Нет аккаунта? Зарегистрироваться'));
    await visible(find.text('Зарегистрироваться'));
    await t.ensureVisible(find.text('Зарегистрироваться'));
    await snap('account');
    // Real Java RegistrationGate payloads for both modes. The separate
    // loopback fixture verifies registration, without solving challenges.
    for (final audio in [false, true]) {
      final raw = await File('$root/${audio ? 'audio' : 'image'}.txt')
          .readAsString();
      final pending = showDialog<String>(
        context: t.element(find.byType(AuthScreen)),
        builder: (_) => CaptchaDialog(
          question: CaptchaQuestion(
            payload: raw,
            audio: audio,
            canSwitch: true,
            retry: false,
          ),
        ),
      );
      await t.pump(const Duration(milliseconds: 450));
      await snap(audio ? 'captcha' : 'picture');
      if (!audio) {
        await hit(find.text('Звуковая проверка'));
        expect(await pending, CaptchaQuestion.switchMode);
      } else {
        Navigator.pop(t.element(find.byType(CaptchaDialog)));
        await t.pump(const Duration(milliseconds: 450));
        await pending;
      }
    }
    await hit(find.text('Есть код из письма'));
    await snap('verify');
    await File('$root/times.json').writeAsString(jsonEncode(times));
    await t.pumpWidget(const SizedBox());
  });
}
