import 'dart:convert';
import 'dart:io';
import 'dart:ui' as ui;

import 'package:flutter/material.dart';
import 'package:flutter/rendering.dart';
import 'package:flutter_riverpod/flutter_riverpod.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:integration_test/integration_test.dart';
import 'package:grchat_client/src/app/providers.dart';
import 'package:grchat_client/src/app/theme.dart';
import 'package:grchat_client/src/chat/home_state.dart';
import 'package:grchat_client/src/chat/chat_repository.dart';
import 'package:grchat_client/src/chat/discovery_repository.dart';
import 'package:grchat_client/src/chat/post_repository.dart';
import 'package:grchat_client/src/chat/widgets/message_list.dart';
import 'package:grchat_client/src/chat/widgets/message_context.dart';
import 'package:grchat_client/src/chat/widgets/post_engagement.dart';
import 'package:grchat_client/src/chat/widgets/social_home.dart';
import 'package:grchat_client/src/chat/widgets/dialogs.dart';
import 'package:grchat_client/src/settings/account_panel.dart';
import 'package:grchat_client/src/transport/client_request_id.dart';

import 'media_fixture.dart';

import 'package:grchat_client/src/auth/auth_screen.dart';

const root = String.fromEnvironment('GRCHAT_FEATURE_FIXTURE');
void main() {
  IntegrationTestWidgetsFlutterBinding.ensureInitialized();
  testWidgets('Atlas FC on signed Windows socket', (t) async {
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
    final key = GlobalKey();
    Future<void> view(Widget child) async {
      await t.pumpWidget(
        UncontrolledProviderScope(
          container: b,
          child: RepaintBoundary(
            key: key,
            child: MaterialApp(
              debugShowCheckedModeBanner: false,
              theme: GrchatTheme.atlas.darkTheme,
              home: Scaffold(body: SafeArea(child: child)),
            ),
          ),
        ),
      );
      await t.pump(const Duration(milliseconds: 600));
    }

    Future<void> visible(Finder f) async {
      for (int i = 0; i < 80 && f.evaluate().isEmpty; i++) {
        await t.pump(const Duration(milliseconds: 100));
      }
      expect(f, findsWidgets);
    }

    Future<void> snap(String name) async {
      await t.pump(const Duration(milliseconds: 350));
      final box =
          key.currentContext!.findRenderObject()! as RenderRepaintBoundary;
      final image = await box.toImage(pixelRatio: 1);
      try {
        final data = await image.toByteData(format: ui.ImageByteFormat.png);
        await File('$root/$name.png').writeAsBytes(data!.buffer.asUint8List());
        final targets = <String, Map<String, Finder>>{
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
            'profile.panel': find.byType(AccountPanel),
            'profile.save': find.widgetWithText(
              FilledButton,
              'Сохранить профиль',
            ),
          },
          'search': {
            'search.results': find.byType(ListTile),
            'search.input': find.byKey(const ValueKey('search.input')),
          },
          'pins': {
            'pins.dialog': find.descendant(
              of: find.byType(Dialog),
              matching: find.byType(Material),
            ),
            'pins.item': find.byType(ListTile),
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

    await view(SocialHome(onBack: () {}, onPost: (_, _) {}));
    await visible(find.text('Принять'));
    await snap('social');
    await t.tap(find.text('Принять'));
    await visible(find.text('В друзьях'));
    await view(
      MessageList(messages: messages, myId: b.read(sessionProvider)!.userId),
    );
    await visible(find.byType(ReplyPreview));
    await snap('chat');
    await view(
      const Center(
        child: SizedBox(
          width: 560,
          child: SingleChildScrollView(child: AccountPanel()),
        ),
      ),
    );
    await visible(find.text('Сохранить профиль'));
    await snap('profile');
    await Future<void>.delayed(const Duration(seconds: 10));
    await b.read(homeStateProvider.notifier).refreshDms();
    expect(b.read(homeStateProvider).dms.any((item) => item.id == dm), isTrue);
    await view(UniversalSearchPage(recentKeys: const [], onBack: () {}));
    await visible(find.text('Сообщения'));
    await t.tap(find.text('Сообщения'));
    await t.pump(const Duration(milliseconds: 300));
    await t.enterText(find.byKey(const ValueKey('search.input')), 'Привет');
    await t.pump();
    await t.tap(find.text('Найти'));
    await visible(find.text('@Vera_$suffix'));
    await snap('search');
    await Future<void>.delayed(const Duration(seconds: 10));
    final id = (await peer.createChannel(
      name: 'Прогулки',
      type: 'broadcast',
      alias: 'trip$suffix',
    )).channelId;
    final posts = b.read(postRepositoryProvider);
    for (final text in [
      'Маршрут вдоль реки',
      'Фотографии с последней встречи',
    ]) {
      await peer.sendSilentPost(id, text);
      final all = await peer.historyChannel(id);
      await posts.setPin(
        id,
        all.firstWhere((m) => m.text == text).id,
        add: true,
      );
    }
    final all = await peer.historyChannel(id);
    await view(
      Column(
        children: [
          PinnedPostBar(
            channelId: id,
            posts: all,
            onOpen: (_) {},
            onShowList: (_) {},
          ),
        ],
      ),
    );
    await visible(find.text('Закреплено · 2'));
    await t.tap(find.byIcon(Icons.list_rounded));
    await t.pumpAndSettle();
    await snap('pins');
    await t.tap(find.byIcon(Icons.close_rounded).first);
    await t.pumpAndSettle();
    await t.pumpWidget(const SizedBox.shrink());
    b.read(sessionProvider.notifier).set(null);
    await view(const AuthScreen());
    await snap('login');
    await visible(find.text('Нет аккаунта? Зарегистрироваться'));
    await t.ensureVisible(find.text('Нет аккаунта? Зарегистрироваться'));
    await t.pump(const Duration(milliseconds: 450));
    await t.tap(find.text('Нет аккаунта? Зарегистрироваться'));
    await visible(find.text('Зарегистрироваться'));
    await t.ensureVisible(find.text('Зарегистрироваться'));
    await snap('account');
    await t.pumpWidget(const SizedBox());
  });
}
