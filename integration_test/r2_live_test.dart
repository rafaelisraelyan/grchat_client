import 'dart:convert';

import 'package:grchat_client/src/app/appearance.dart';
import 'package:grchat_client/src/app/theme.dart';
import 'package:grchat_client/src/app/custom_theme.dart';
import 'package:window_manager/window_manager.dart';

import 'package:grchat_client/src/auth/auth_repository.dart';
import 'package:grchat_client/src/auth/captcha_dialog.dart';

import 'dart:io';
import 'dart:ui' as ui;

import 'package:flutter/material.dart';
import 'package:flutter/rendering.dart';
import 'package:flutter/services.dart';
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
    await Future<void>.delayed(const Duration(seconds: 11));
    final subscription = await repo.createChannel(
      name: 'Прогулки по городу',
      type: 'broadcast',
      alias: 'atlas$suffix',
    );
    await peer.subscribeChannel(subscription.alias);
    await repo.sendChannel(
      subscription.channelId,
      'В субботу встречаемся на набережной. Смотровая площадка откроется к полудню.',
    );
    await repo.sendChannel(
      subscription.channelId,
      'Наш маршрут на выходные. От старого моста идём через ботанический сад, обратно через тихие дворы.',
    );
    await repo.sendChannel(
      subscription.channelId,
      'Золотой час в парке. Фотопрогулка начнётся в 16 часов, сбор у восточных ворот.',
    );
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
      debugPrint('GRChat Windows capture $name');
      await t.pump(const Duration(milliseconds: 350));
      if (!name.startsWith('size-')) await record();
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
            'session.refresh': find.byKey(const ValueKey('session.refresh')),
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
            'avatar.select': find.byKey(const ValueKey('account.avatar.edit')),
            'profile.save': find.byKey(const ValueKey('profile.save')),
          },
          'viewer': {
            'media.save': find.byType(SaveAttachmentButton).last,
            'media.close': find.byKey(const ValueKey('viewer.close')),
            'media.content': find.byKey(const ValueKey('viewer.frame')),
          },
          'video': {
            'video.play': find.byKey(const ValueKey('viewer.play')),
            'video.seek': find.byKey(const ValueKey('viewer.seek')),
          },
          'privacy': {
            'privacy.save': find.byKey(const ValueKey('privacy.save')),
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
    for (final preset in GrchatTheme.values.where(
      (v) => v != GrchatTheme.system,
    )) {
      await b.read(appearanceProvider.notifier).select(preset);
      await t.pump(const Duration(milliseconds: 500));
      await snap('theme-${preset.name}');
    }
    await b
        .read(customAppearanceProvider.notifier)
        .saveAndApply(
          CustomTheme(
            name: 'Ирис',
            base: ThemeBase.neutral,
            accent: const Color(0xffb7aaff),
            depth: 68,
          ),
        );
    await t.pump(const Duration(milliseconds: 500));
    await snap('theme-custom');
    await b.read(appearanceProvider.notifier).select(GrchatTheme.deepPetrol);
    await Future<void>.delayed(const Duration(seconds: 11));
    final media = Directory(
      const String.fromEnvironment('GRCHAT_REDESIGN_DEMO_MEDIA'),
    );
    final imageFile = File('${media.path}/route.jpg');
    final film = File('${media.path}/route.mp4');
    const five = bool.fromEnvironment('GRCHAT_R3_FIVE');
    final audio = File('${media.path}/radio.m4a');
    final picture = File('$root/scanner.png');
    final document = File('$root/archive.txt');
    final transfer = Stopwatch()..start();
    await a
        .read(fileApiProvider)
        .uploadFiles(
          dmId: dm,
          text: 'У реки',
          paths: [
            imageFile.path,
            film.path,
            five ? document.path : null,
            if (five) ...[audio.path, picture.path],
          ],
          files: [
            (
              name: 'Вечер.jpg',
              length: await imageFile.length(),
              mime: 'image/jpeg',
              digest: null,
              open: () => imageFile.openRead(),
            ),
            (
              name: 'Маршрут.mp4',
              length: await film.length(),
              mime: 'video/mp4',
              digest: null,
              open: () => film.openRead(),
            ),
            (
              name: 'Адрес.txt',
              length: five ? await document.length() : 4,
              mime: 'text/plain',
              digest: null,
              open: () => five
                  ? document.openRead()
                  : Stream.value([84, 101, 115, 116]),
            ),
            if (five) ...[
              (
                name: 'Запись.m4a',
                length: await audio.length(),
                mime: 'audio/mp4',
                digest: null,
                open: () => audio.openRead(),
              ),
              (
                name: 'Проба.png',
                length: await picture.length(),
                mime: 'image/png',
                digest: null,
                open: () => picture.openRead(),
              ),
            ],
          ],
          active: () => true,
        );
    final album = (await peer.historyDm(dm)).last;
    transfer.stop();
    expect(album.attachments.length, five ? 5 : 3);
    if (five) {
      expect(album.attachments.map((i) => i.filename), [
        'Вечер.jpg',
        'Маршрут.mp4',
        'Адрес.txt',
        'Запись.m4a',
        'Проба.png',
      ]);
    }
    await b.read(homeStateProvider.notifier).refresh();
    await b
        .read(homeStateProvider.notifier)
        .selectDm(b.read(homeStateProvider).dms.firstWhere((d) => d.id == dm));
    await t.pump(const Duration(milliseconds: 500));
    await snap('album');
    await hit(find.byIcon(Icons.badge_outlined));
    final photo = find.byKey(
      ValueKey('index.open.${album.attachments.first.fileId}'),
    );
    await visible(photo);
    await t.ensureVisible(photo);
    await t.pump(const Duration(milliseconds: 600));
    final location = t.getTopLeft(photo);
    // The inspector orders pictures as displayed, followed by videos.
    // Album order itself was checked against the five uploaded names above.
    var firstPhoto = true;
    if (five) {
      final lastPhoto = find.byKey(
        ValueKey('index.open.${album.attachments[4].fileId}'),
      );
      await visible(lastPhoto);
      firstPhoto = location.dx < t.getTopLeft(lastPhoto).dx;
    }
    await snap('index');
    final display = Stopwatch()..start();
    await hit(photo);
    await visible(find.byKey(const ValueKey('viewer.close')));
    await t.pump(const Duration(milliseconds: 800));
    expect(
      find.textContaining(five ? (firstPhoto ? '1 из 3' : '2 из 3') : '1 из 2'),
      findsOneWidget,
    );
    if (five) {
      final frame = find.byKey(const ValueKey('viewer.frame'));
      await visible(
        find.descendant(
          of: frame,
          matching: find.byWidgetPredicate(
            (w) => w is RawImage && w.image != null,
          ),
        ),
      );
    }
    display.stop();
    await snap('viewer');
    await hit(find.byKey(const ValueKey('viewer.close')));
    await visible(photo);
    expect((t.getTopLeft(photo) - location).distance, lessThan(1.0));
    await snap('back-to-index');
    await hit(
      find.byKey(ValueKey('index.open.${album.attachments[1].fileId}')),
    );
    await visible(find.byKey(const ValueKey('viewer.close')));
    await t.pump(const Duration(milliseconds: 1200));
    expect(find.textContaining(five ? '3 из 3' : '2 из 2'), findsOneWidget);
    if (five) await visible(find.byKey(const ValueKey('viewer.seek')));
    await snap('video');
    await hit(find.byKey(const ValueKey('viewer.close')));
    if (five) {
      await Future<void>.delayed(const Duration(seconds: 11));
      final entry = find.byKey(
        ValueKey('index.open.${album.attachments[4].fileId}'),
      );
      await visible(entry);
      await t.ensureVisible(entry);
      await t.pump(const Duration(milliseconds: 500));
      await hit(entry);
      await visible(find.byKey(const ValueKey('viewer.close')));
      await visible(
        find.descendant(
          of: find.byKey(const ValueKey('viewer.frame')),
          matching: find.byWidgetPredicate(
            (w) => w is RawImage && w.image != null,
          ),
        ),
      );
      expect(
        find.textContaining(firstPhoto ? '2 из 3' : '1 из 3'),
        findsOneWidget,
      );
      await snap('third');
      final watch = Stopwatch()..start();
      final codec = await ui.instantiateImageCodec(await picture.readAsBytes());
      try {
        final first = await codec.getNextFrame();
        watch.stop();
        expect(first.image.width, 1536);
        first.image.dispose();
      } finally {
        codec.dispose();
      }
      await File('$root/viewer.json').writeAsString(
        jsonEncode({
          'albumBytes': album.attachments.fold<int>(
            0,
            (n, item) => n + item.sizeBytes,
          ),
          'files': 5,
          'verifiedOrder': ['jpg', 'mp4', 'txt', 'm4a', 'png'],
          'uploadThroughHistoryUs': transfer.elapsedMicroseconds,
          'jpegVisibleIncludingPumpsUs': display.elapsedMicroseconds,
          'pngSeparateFirstFrameWithReadUs': watch.elapsedMicroseconds,
          'peakRss': ProcessInfo.maxRss,
        }),
      );
      await hit(find.byKey(const ValueKey('viewer.close')));
    }
    await hit(findActionHint('Закрыть панель'));
    await Future<void>.delayed(const Duration(seconds: 11));
    final appSettings = findActionHint('Настройки приложения');
    await hit(
      appSettings.evaluate().isNotEmpty
          ? appSettings
          : findActionHint('Настройки'),
    );
    await hit(find.text('Аккаунт'));
    await visible(find.byKey(const ValueKey('profile.save')));
    await snap('profile');
    await hit(find.byKey(const ValueKey('account.tab.privacy')));
    await snap('privacy');
    await hit(find.byKey(const ValueKey('account.tab.devices')));
    await visible(find.byKey(const ValueKey('session.refresh')));
    await t.ensureVisible(find.byKey(const ValueKey('session.refresh')));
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
    await hit(find.text('Подписки').last);
    await visible(find.textContaining('Золотой час'));
    await snap('posts');
    await hit(find.text('Всё').last);
    await visible(find.text('Принять'));
    await visible(find.text('Приглашение на сервер'));
    await t.ensureVisible(find.text('Приглашение на сервер'));
    await snap('invites');
    // The filters are lazy children. Return to the top after reading a lower card.
    final feed = Scrollable.of(
      t.element(find.text('Приглашение на сервер').first),
    );
    feed.position.jumpTo(feed.position.minScrollExtent);
    await t.pump(const Duration(milliseconds: 700));
    await visible(find.text('Друзья'));
    await hit(find.widgetWithText(ChoiceChip, 'Друзья'));
    await visible(find.text('Принять'));
    await b.read(homeStateProvider.notifier).checkSnapshots();
    await t.pump(const Duration(milliseconds: 450));
    expect(find.text('Запрос дружбы'), findsOneWidget);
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
    await t.sendKeyEvent(LogicalKeyboardKey.escape);
    await t.pump(const Duration(milliseconds: 450));
    await Future<void>.delayed(const Duration(seconds: 11));
    await windowManager.ensureInitialized();
    final initialSize = await windowManager.getSize();
    for (final size in [
      const Size(860, 650),
      const Size(1440, 840),
      initialSize,
    ]) {
      await windowManager.setSize(size);
      await t.pump(const Duration(milliseconds: 600));
      if (size != initialSize) await snap('size-${size.width.toInt()}');
    }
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
