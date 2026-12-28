import 'package:grchat_client/src/chat/workspace_folders.dart';

import 'dart:async';
import 'dart:convert';
import 'dart:io';
import 'dart:ui' as ui;
import 'dart:math' as math;

import 'package:crypto/crypto.dart';
import 'package:flutter/material.dart';
import 'package:flutter/gestures.dart' show kSecondaryMouseButton;
import 'package:flutter/rendering.dart';
import 'package:flutter/services.dart';
import 'package:flutter_riverpod/flutter_riverpod.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:integration_test/integration_test.dart';
import 'package:shared_preferences/shared_preferences.dart';

import 'package:grchat_client/main.dart' show GrchatApp;
import 'package:grchat_client/src/app/appearance.dart';
import 'package:grchat_client/src/app/file_activity.dart';
import 'package:grchat_client/src/desktop/shell/native_caption.dart';
import 'package:grchat_client/src/desktop/shell/shell_activity.dart';
import 'package:grchat_client/src/media/player/global_player.dart';
import 'package:grchat_client/src/transport/grchat_connection.dart';
import 'package:grchat_client/src/update/update_service.dart';
import 'package:grchat_client/src/app/providers.dart';
import 'package:grchat_client/src/app/theme.dart';
import 'package:grchat_client/src/auth/auth_repository.dart';
import 'package:grchat_client/src/call/call_state.dart';
import 'package:grchat_client/src/chat/home_state.dart';
import 'package:grchat_client/src/chat/models.dart';
import 'package:grchat_client/src/chat/widgets/chat_view.dart';
import 'package:grchat_client/src/chat/widgets/message_list.dart';
import 'package:grchat_client/src/chat/widgets/dialogs.dart'
    show showForwardCopy;
import 'package:grchat_client/src/chat/widgets/channel_feed.dart';
import 'package:grchat_client/src/chat/widgets/broadcast_composer.dart';
import 'package:grchat_client/src/chat/widgets/post_engagement.dart';
import 'package:grchat_client/src/chat/widgets/community_rail.dart';
import 'package:grchat_client/src/chat/widgets/context_sidebar.dart';
import 'package:grchat_client/src/chat/widgets/sidebar_avatar.dart';
import 'package:grchat_client/src/chat/widgets/sidebar_resize_handle.dart';
import 'package:grchat_client/src/chat/sidebar_preferences.dart';
import 'package:grchat_client/src/chat/widgets/post_comments.dart';
import 'package:grchat_client/src/settings/settings_screen.dart';
import 'package:grchat_client/src/settings/theme_picker.dart';
import 'package:grchat_client/src/settings/theme_editor.dart';
import 'package:grchat_client/src/media/media_cache_provider.dart';
import 'package:grchat_client/src/media/media_disk_cache.dart';
import 'package:grchat_client/src/media/media_playback.dart';
import 'package:grchat_client/src/voice/voice_state.dart';
import 'package:grchat_client/src/widgets/toast.dart';

import '../tool/redesign_demo.dart' show DemoCalls, DemoVoice;
import '../tool/redesign_demo_data.dart';

import '../test/find_action_hint.dart';

part 'atlas_spatial_capture.dart';
part 'welcome_evidence.dart';
part 'r324_shell_capture.dart';

// Exercise the real capability-gated routes without granting any authority
// to the offline Demo or sending a transfer request.
class _AtlasReviewConnection extends DemoConnection {
  @override
  Future<Map<String, dynamic>> request(
    String type, {
    String? reqId,
    Map<String, dynamic> fields = const {},
  }) async {
    if (type == 'ownership_transfer') throw StateError('Unexpected transfer');
    final response = await super.request(type, reqId: reqId, fields: fields);
    if (const bool.fromEnvironment('GRCHAT_ATLAS325') &&
        type == 'history' &&
        fields['dm_id'] == 'team' &&
        fields['before_id'] == null) {
      // A real list and its real reading anchor, with deterministic data.
      return {
        ...response,
        'messages': [
          for (var i = 1; i <= 32; i++)
            {
              'message_id': 'h$i',
              'author_id': i.isOdd ? 'anton' : 'sasha',
              'author_nick': i.isOdd ? 'Антон' : 'Саша',
              'text': i.isOdd
                  ? 'Остановка $i. Проверили маршрут по старой карте. '
                        'От поворота у павильона до смотровой площадки идти минут пятнадцать.'
                  : 'Точка $i на карте отмечена. Сверим с журналом.',
              'dm_id': 'team',
              'kind': 'text',
              'created_at': DateTime.utc(2026, 12, 8, 9, i).toIso8601String(),
            },
          ...response['messages'] as List,
        ],
      };
    }
    return type == 'ping'
        ? {...response, 'ownership_transfer_v': 1, 'caption_side_v': 1}
        : response;
  }
}

Finder _createConversationButton() {
  final horizontal = find.byKey(const ValueKey('atlas.section.create'));
  if (horizontal.evaluate().isNotEmpty) {
    return find.descendant(of: horizontal, matching: find.byType(InkWell));
  }
  return findActionHint('Начать общение');
}

void main() {
  IntegrationTestWidgetsFlutterBinding.ensureInitialized();
  if (const bool.fromEnvironment('GRCHAT_WELCOME2_SPATIAL')) {
    _registerWelcomeEvidence();
    return;
  }
  if (const bool.fromEnvironment('GRCHAT_ATLAS2_SPATIAL')) {
    _registerSpatialTests();
    return;
  }
  const atlas31 = bool.fromEnvironment('GRCHAT_ATLAS31_VALIDATION');
  if (atlas31) _registerSpatialTests();
  const outputRoot = String.fromEnvironment('GRCHAT_REDESIGN_EVIDENCE');
  final output = atlas31 ? '$outputRoot/journey' : outputRoot;
  const revision = String.fromEnvironment('GRCHAT_REDESIGN_REVISION');
  const baseline = bool.fromEnvironment('GRCHAT_REDESIGN_BASELINE');
  const benchmark = bool.fromEnvironment('GRCHAT_ATLAS_BENCHMARK');

  testWidgets('Windows walkthrough of the same synthetic workspace', (
    tester,
  ) async {
    tester.view.physicalSize = const Size(1280, 720);
    tester.view.devicePixelRatio = 1;
    addTearDown(tester.view.resetPhysicalSize);
    addTearDown(tester.view.resetDevicePixelRatio);

    SharedPreferences.setMockInitialValues({});
    final connection = const bool.fromEnvironment('GRCHAT_ATLAS4')
        ? _AtlasReviewConnection()
        : DemoConnection();
    final cache = await tester.runAsync(
      () => Directory.systemTemp.createTemp('grchat-redesign-evidence-'),
    );
    const shell = bool.fromEnvironment('GRCHAT_ATLAS_SHELL');
    final caption = shell
        ? (NativeCaption()..value = (height: 38.0, reserved: 146.0))
        : null;
    final link = StreamController<ConnStatus>.broadcast();
    addTearDown(link.close);
    final container = ProviderContainer(
      overrides: [
        if (shell) ...[
          updateCenterProvider.overrideWith(_ShellUpdates.new),
          updateChannelProvider.overrideWith(
            (_) async => UpdateChannel.release,
          ),
          globalPlayerProvider.overrideWith(_ShellPlayer.new),
          connStatusProvider.overrideWith((_) => link.stream),
        ],
        mediaDiskCacheProvider.overrideWithValue(
          MediaDiskCache(root: () async => cache!),
        ),
        connectionProvider.overrideWithValue(connection),
        callStateProvider.overrideWith(DemoCalls.new),
        voiceSessionProvider.overrideWith(DemoVoice.new),
      ],
    );
    addTearDown(() async {
      await tester.pumpWidget(const SizedBox.shrink());
      container.dispose();
      await connection.dispose();
    });
    final boundary = GlobalKey();
    final capture = AtlasEvidence(tester, boundary, output, revision);
    await tester.runAsync(connection.seedMedia);
    await tester.pumpWidget(
      RepaintBoundary(
        key: boundary,
        child: UncontrolledProviderScope(
          container: container,
          child: GrchatApp(enableDesktopIntegrations: false, caption: caption),
        ),
      ),
    );
    await _settle(tester);
    await capture.save('auth', 'dark');

    container
        .read(sessionProvider.notifier)
        .set(
          const bool.fromEnvironment('GRCHAT_ATLAS324')
              ? await container
                    .read(authRepositoryProvider)
                    .login(login: 'demo', password: 'atlas')
              : Session(
                  userId: DemoConnection.selfId,
                  nick: DemoConnection.selfName,
                  token: 'local-demo',
                ),
        );
    await _settle(tester);
    final state = container.read(homeStateProvider.notifier);
    final home = container.read(homeStateProvider);
    expect(home.communities, hasLength(2));
    expect(find.text('Экспедиция'), findsWidgets);
    await capture.save('community', 'dark');
    if (shell) {
      await _shellMatrix(tester, capture, container, home, link);
      return;
    }
    if (const bool.fromEnvironment('GRCHAT_ATLAS325')) {
      await _workspaceMatrix(tester, capture, container, home);
      return;
    }
    if (const bool.fromEnvironment('GRCHAT_ATLAS4')) {
      tester.view.physicalSize = const Size(1440, 900);
      await _settle(tester);
      await capture.save('server4', 'dark');
      await tester.tap(
        find.descendant(
          of: find.byType(CommunityRail),
          matching: find.text('Все'),
        ),
      );
      await _settle(tester);
      await capture.save('collection4', 'dark');
      await tester.tap(_createConversationButton());
      await _settle(tester);
      expect(find.text('Начать общение'), findsOneWidget);
      await capture.save('launcher4', 'dark');
      await tester.tap(find.text('Создать группу'));
      await _settle(tester);
      final members = find.byKey(const ValueKey('members'));
      Finder inside(Finder target) =>
          find.descendant(of: members, matching: target);
      expect(inside(find.byType(TextField)), findsOneWidget);
      await tester.tap(inside(find.text('Лена')));
      await _settle(tester);
      await tester.tap(inside(find.text('Антон')));
      await _settle(tester);
      expect(inside(find.byType(InputChip)), findsNWidgets(2));
      expect(
        tester
            .widget<FilledButton>(inside(find.byType(FilledButton)))
            .onPressed,
        isNotNull,
      );
      await capture.save('members4', 'dark');
      await tester.tap(find.byTooltip('Назад'));
      await _settle(tester);
      tester.view.physicalSize = const Size(390, 844);
      await _settle(tester);
      await capture.save('mobile4', 'dark');
      await tester.tap(find.byTooltip('Закрыть').last);
      await _settle(tester);
      expect(find.text('Начать общение'), findsNothing);
      tester.view.physicalSize = const Size(1440, 900);
      await _settle(tester);
      await state.selectStandaloneChannel(home.myChannels.single);
      await _settle(tester);
      final post = find.byType(PostCard).first;
      expect(tester.getSize(post).width, inInclusiveRange(610, 715));
      await capture.save('channel323', 'dark');
      await tester.tap(findActionHint('Действия канала'));
      await _settle(tester);
      await tester.tap(find.text('Передать владение'));
      await _settle(tester);
      await tester.enterText(
        find.descendant(
          of: find.byType(AlertDialog),
          matching: find.byType(TextField),
        ),
        'Лена',
      );
      await tester.tap(find.text('Проверить'));
      await _settle(tester);
      expect(find.textContaining('@Лена'), findsOneWidget);
      await capture.save('transfer323', 'dark');
      await tester.tap(find.text('Отмена'));
      await _settle(tester);
      final media = find
          .byWidgetPredicate(
            (w) => w is PostCard && w.message.attachments.isNotEmpty,
          )
          .first;
      await tester.ensureVisible(media);
      await _settle(tester);
      await tester.tapAt(
        tester.getTopLeft(media) + const Offset(24, 22),
        buttons: kSecondaryMouseButton,
      );
      await _settle(tester);
      await tester.tap(find.text('Редактировать'));
      await _settle(tester);
      expect(find.text('Расположение подписи'), findsOneWidget);
      await capture.save('caption323', 'dark');
      await tester.tap(find.text('Отмена'));
      await _settle(tester);
      expect(tester.takeException(), isNull);
      return;
    }
    if (const bool.fromEnvironment('GRCHAT_R32_INTERACTIONS')) {
      if (const bool.fromEnvironment('GRCHAT_R32_RECORD')) {
        await _recordWorkspace(
          capture,
          () => _r32Interactions(tester, capture, container),
        );
      } else {
        await _r32Interactions(tester, capture, container);
      }
      return;
    }
    if (const bool.fromEnvironment('GRCHAT_ATLAS34')) {
      await _atlas34(tester, capture, container, home);
      return;
    }
    if (const bool.fromEnvironment('GRCHAT_ATLAS33')) {
      await _atlas33(tester, capture, container, home);
      return;
    }
    if (!baseline) {
      final mouse = await tester.createGesture(
        kind: ui.PointerDeviceKind.mouse,
      );
      await mouse.addPointer(
        location: tester.getCenter(find.text('Подготовка')),
      );
      await _settle(tester);
      final add = findActionHint('Создать канал в категории Подготовка');
      expect(add, findsNothing);
      await capture.save('atlas31-community-browse-hover', 'dark');
      await tester.tap(find.text('Управление каналами'));
      await _settle(tester);
      expect(add, findsOneWidget);
      await mouse.moveTo(tester.getCenter(add));
      await tester.pump(const Duration(milliseconds: 900));
      expect(find.text('Создать канал в категории Подготовка'), findsNothing);
      await capture.save('atlas3-community-hover', 'dark');
      await mouse.removePointer();
      await tester.tap(find.text('Завершить'));
      await _settle(tester);
      if (atlas31) {
        await tester.tap(findActionHint('Участники'));
        await _settle(tester);
        final panel = find.byKey(const ValueKey('workspace-details'));
        expect(panel, findsOneWidget);
        await capture.save('atlas31-members-docked', 'dark');
        tester.view.physicalSize = const Size(680, 720);
        await _settle(tester);
        expect(panel, findsNothing);
        await capture.save('atlas31-members-hidden-680', 'dark');
        await tester.tap(findActionHint('Участники'));
        await _settle(tester);
        expect(tester.getSize(panel).width, 680);
        await capture.save('atlas31-members-page', 'dark');
        await tester.tap(findActionHint('Назад к переписке'));
        await _settle(tester);
        tester.view.physicalSize = const Size(1280, 720);
        await _settle(tester);
        expect(panel, findsNothing);

        await capture.save('collections', 'dark');
        await tester.tap(
          find.byWidgetPredicate(
            (w) => w is Tooltip && w.message == 'Папки навигации',
          ),
        );
        await _settle(tester);

        await tester.tap(find.text('Новая папка'));
        await _settle(tester);
        final folderField = find
            .descendant(
              of: find.byType(AlertDialog).last,
              matching: find.byType(TextField),
            )
            .first;
        await tester.enterText(folderField, 'Экспедиция и новости');
        await tester.ensureVisible(find.text('Канал · Полевой журнал'));
        await tester.tap(find.text('Канал · Полевой журнал'));
        await _settle(tester);
        await capture.save('atlas31-folders-edit', 'dark');
        await tester.tap(find.text('Сохранить'));
        await _settle(tester);
        Navigator.of(tester.element(find.byType(SettingsScreen))).pop();
        await _settle(tester);
        await tester.tap(
          find.descendant(
            of: find.byType(CommunityRail),
            matching: find.text('Все'),
          ),
        );
        await _settle(tester);
        await capture.save('spaces', 'dark');
        await capture.tapAndSave('collections.open', 'selected-folder');
        await tester.tap(
          find.descendant(
            of: find.byType(CommunityRail),
            matching: find.text('Все'),
          ),
        );
        await _settle(tester);
        await tester.tap(_createConversationButton());
        await _settle(tester);
        await capture.save('hub', 'dark');
        await tester.tap(find.text('Создать канал'));
        await _settle(tester);
        await capture.save('setup-channel', 'dark');
        await tester.tap(find.text('Отмена'));
        await _settle(tester);
        await tester.tap(_createConversationButton());
        await _settle(tester);
        tester.view.physicalSize = const Size(560, 690);
        await _settle(tester);
        await capture.save('hub-compact', 'dark');
        tester.view.physicalSize = const Size(1280, 720);
        await _settle(tester);
        await capture.save('hub-ready', 'dark');
        await capture.tapAndSave('hub.create', 'atlas31-setup-details');
        final wizardInput = find.descendant(
          of: find.byKey(const ValueKey('wizard')),
          matching: find.byType(TextField),
        );
        await tester.enterText(wizardInput.first, 'Студия Атлас');
        await _settle(tester);
        await tester.tap(find.text('Далее'));
        await _settle(tester);
        expect(find.text('Адрес сообщества'), findsOneWidget);
        await tester.enterText(wizardInput.first, 'atlas31studio');
        await _settle(tester);
        expect(find.text('Адрес свободен'), findsOneWidget);
        await capture.save('atlas31-setup-address-local', 'dark');
        await capture.tapAndSave('wizard.forward', 'atlas31-setup-rooms');
        await capture.tapAndSave('wizard.forward', 'atlas31-setup-summary');
        await tester.tap(find.text('Отмена'));
        await _settle(tester);
      }
    }

    await state.selectDm(home.dms.first);
    await _settle(tester);
    expect(
      find.text(
        'Нашла старую карту берега. Смотри, тропа указана ещё до строительства причала.',
      ),
      findsOneWidget,
    );
    await capture.save('dm', 'dark');

    final appearance = container.read(appearanceProvider.notifier);
    if (!baseline) {
      final selectedScope = container.read(homeStateProvider).scope?.key;
      final marker = find.descendant(
        of: find.byType(ChatView),
        matching: find.text('Договорились. Встречаемся там же, у павильона.'),
      );
      final baselineBounds = tester.getRect(marker);
      for (final theme in GrchatTheme.values.where(
        (theme) => theme != GrchatTheme.system,
      )) {
        await appearance.select(theme);
        await _settle(tester);
        expect(tester.getRect(marker), baselineBounds, reason: theme.id);
        expect(
          container.read(homeStateProvider).scope?.key,
          selectedScope,
          reason: theme.id,
        );
        await capture.save('dm-${theme.name}', theme.id);
      }
      await appearance.select(GrchatTheme.defaultTheme);
      await _settle(tester);
    }
    final input = find.byType(TextField).first;
    await tester.enterText(input, 'Отложенный черновик');
    await state.selectDm(home.dms[1]);
    await _settle(tester);
    await state.selectDm(home.dms.first);
    await _settle(tester);
    expect(find.text('Отложенный черновик'), findsOneWidget);
    final beforePalette = tester.widget<TextField>(input).controller;
    await appearance.select(GrchatTheme.blackCherry);
    await _settle(tester);
    expect(tester.widget<TextField>(input).controller, same(beforePalette));
    expect(beforePalette!.text, 'Отложенный черновик');
    await tester.enterText(input, '');
    await appearance.select(GrchatTheme.defaultTheme);
    await _settle(tester);

    if (!baseline) {
      tester.view.physicalSize = const Size(560, 690);
      await _settle(tester);
      await capture.save('dm-compact', 'dark');
      await tester.tap(findActionHint('Открыть навигацию'));
      await _settle(tester);
      expect(find.byType(Drawer), findsNothing);
      expect(find.byType(CommunityRail), findsOneWidget);
      await capture.save('navigation-compact', 'dark');
      await tester.tap(find.byKey(const ValueKey('atlas.section.servers')));
      await _settle(tester);
      expect(find.byType(ContextSidebar), findsOneWidget);
      await capture.save('atlas4-mobile-spaces', 'dark');
      await tester.tap(find.byKey(const ValueKey('atlas.section.personal')));
      await _settle(tester);
      await tester.tap(
        find.text(home.dms[1].title(DemoConnection.selfId)).first,
      );
      await _settle(tester);
      expect(find.byType(CommunityRail), findsNothing);
      await state.selectDm(home.dms.first);
      await _settle(tester);
      await tester.tap(findActionHint('Профиль'));
      await _settle(tester);
      await capture.save('profile-compact', 'dark');
      expect(findActionHint('Назад к переписке').hitTestable(), findsOneWidget);
      await tester.tap(findActionHint('Назад к переписке'));
      await _settle(tester);
      expect(findActionHint('Назад к переписке').hitTestable(), findsNothing);
      tester.view.physicalSize = const Size(1280, 720);
      await _settle(tester);
    }

    final mainNavigator = Navigator.of(tester.element(find.byType(ChatView)));
    for (final access in ['Настройки приложения', 'Настройки']) {
      await tester.tap(findActionHint(access));
      await _settle(tester);
      expect(find.byType(ThemePicker), findsOneWidget);
      await tester.tap(find.byKey(const ValueKey('theme-black-cherry')));
      await _settle(tester);
      expect(container.read(appearanceProvider), GrchatTheme.blackCherry);
      expect(
        Theme.brightnessOf(tester.element(find.byType(ThemePicker))),
        Brightness.dark,
      );
      await tester.tap(find.byKey(const ValueKey('theme-light')));
      await _settle(tester);
      expect(
        Theme.brightnessOf(tester.element(find.byType(ThemePicker))),
        Brightness.light,
      );
      await tester.tap(find.byKey(const ValueKey('theme-deep-petrol')));
      await _settle(tester);
      if (access == 'Настройки приложения') {
        await capture.save('settings', 'dark');
      }
      mainNavigator.pop();
      await _settle(tester);
      expect(find.byType(ThemePicker), findsNothing);
    }

    final broadcast = home.myChannels.single;
    await state.selectStandaloneChannel(broadcast);
    await _settle(tester);
    expect(find.text('Полевой журнал'), findsWidgets);
    await capture.save('feed', 'dark');
    if (!baseline) {
      final marker = find.byType(PostCard).last;
      final baselineBounds = tester.getRect(marker);
      for (final theme in GrchatTheme.values.where(
        (theme) => theme != GrchatTheme.system,
      )) {
        await appearance.select(theme);
        await _settle(tester);
        expect(tester.getRect(marker), baselineBounds, reason: theme.id);
        await capture.save('feed-${theme.name}', theme.id);
      }
      await appearance.select(GrchatTheme.defaultTheme);
      await _settle(tester);
      await tester.tap(findActionHint('Поиск').first);
      await _settle(tester);
      expect(find.text('Поиск и переход'), findsOneWidget);
      expect(find.text('Люди'), findsOneWidget);
      await capture.save('search', 'dark');
      expect(find.text('Управление папками'), findsNothing);
      expect(find.text('Все'), findsOneWidget);
      await capture.tapAndSave('navigation.cancel', 'atlas3-search-cancel');
      expect(find.text('Поиск и переход'), findsNothing);
      expect(container.read(homeStateProvider).scope?.key, 'c:${broadcast.id}');
      await tester.tap(find.text('Ctrl + K'));
      await _settle(tester);
      expect(find.text('Поиск и переход'), findsOneWidget);
      expect(find.text('Мои места'), findsOneWidget);
      await capture.save('atlas3-search-places', 'dark');
      final dialog = find.byKey(const ValueKey('search.palette'));
      final placeList = find.descendant(
        of: dialog,
        matching: find.byType(ListView),
      );
      final listController = tester.widget<ListView>(placeList).controller!;
      final input = find.descendant(
        of: dialog,
        matching: find.byType(TextField),
      );
      final inputBounds = tester.getRect(input);
      expect(listController.position.maxScrollExtent, greaterThan(0));
      listController.jumpTo(
        math.min(100.0, listController.position.maxScrollExtent),
      );
      await _settle(tester);
      expect(tester.getRect(input), inputBounds);
      await capture.save('atlas3-search-places-scrolled', 'dark');
      await tester.tap(find.text('Отмена'));
      await _settle(tester);
      final composer = find.descendant(
        of: find.byType(BroadcastComposer),
        matching: find.byType(TextField),
      );
      const sample = 'План выхода остаётся в черновике';
      await tester.enterText(composer, sample);
      await _settle(tester);
      await capture.save('atlas3-publication-draft', 'dark');
      await capture.tapAndSave(
        'publication.actions',
        'atlas31-publication-actions',
      );
      await capture.tapAndSave(
        'publication.preview',
        'atlas3-publication-preview',
      );
      expect(find.text('Канал: # ${broadcast.name}'), findsOneWidget);
      await capture.tapAndSave('publication.back', 'atlas3-publication-return');
      expect(tester.widget<TextField>(composer).controller?.text, sample);
      await tester.enterText(composer, '');
      await _settle(tester);
      if (benchmark) {
        await _measureScroll(tester, capture);
      }
    }
    final comments = find.text('Комментарии 2');
    expect(comments, findsOneWidget);
    await tester.tap(comments);
    await _settle(tester);
    expect(find.byType(PostDiscussionPane), findsOneWidget);
    await capture.save('discussion', 'dark');
    if (!baseline) {
      tester.view.physicalSize = const Size(560, 690);
      await _settle(tester);
      await capture.save('discussion-compact', 'dark');
      tester.view.physicalSize = const Size(1280, 720);
      await _settle(tester);
    }
    await tester.tap(findActionHint('Закрыть обсуждение'));
    await _settle(tester);
    expect(find.byType(PostDiscussionPane), findsNothing);
    if (atlas31) {
      final pin = find.descendant(
        of: find.byType(PinnedPostBar),
        matching: find.text('Закреплено'),
      );
      await capture.save('atlas31-pin-before', 'dark');
      await tester.tap(pin);
      await tester.pump();
      await tester.pump(const Duration(milliseconds: 110));
      expect(find.byType(AlertDialog), findsNothing);
      expect(
        tester
            .widgetList<PostCard>(find.byType(PostCard))
            .any((post) => post.highlighted && post.message.id == 'post1'),
        isTrue,
      );
      await capture.save('atlas31-pin-original', 'dark');
      await tester.tap(findActionHint('Список закреплений'));
      await _settle(tester);
      expect(find.byType(AlertDialog), findsOneWidget);
      await capture.save('atlas31-pin-list', 'dark');
      await tester.tap(
        find.descendant(
          of: find.byType(AlertDialog),
          matching: find.text('Закрыть'),
        ),
      );
      await _settle(tester);
    }

    final community = home.communities.first;
    final materials = community.channels.firstWhere(
      (channel) => channel.id == 'materials',
    );
    await state.selectChannel(community, materials);
    await _settle(tester);
    final playVoice = findActionHint('Воспроизвести голосовое сообщение');
    expect(playVoice, findsOneWidget);
    expect(find.byKey(const ValueKey('video-note-circle')), findsOneWidget);
    await capture.save('media', 'dark');
    if (!baseline) {
      final player = container.read(mediaPlaybackProvider.notifier);
      final messages = container.read(homeStateProvider).messages;
      for (final message in messages) {
        await tester.runAsync(() => player.toggle(message));
        await tester.pump();
        final playback = container.read(mediaPlaybackProvider);
        expect(
          playback.phase,
          MediaPlaybackPhase.playing,
          reason: message.text,
        );
        await tester.runAsync(player.pause);
        if (message.media?.kind == MediaMessageKind.video) {
          await tester.pump();
          expect(find.byKey(const ValueKey('timeline.ring')), findsOneWidget);
          await capture.save('atlas3-video-seek', 'dark');
        }
      }
      await tester.runAsync(player.stop);
    }

    final voice = community.channels.firstWhere(
      (channel) => channel.type == 'voice',
    );
    await tester.tap(
      find
          .textContaining(RegExp('^${RegExp.escape(voice.name)}(?: ·|\$)'))
          .first,
    );
    await _settle(tester);
    expect(container.read(voiceSessionProvider), isNull);
    expect(find.text('Микрофон выключен при входе'), findsOneWidget);
    await capture.save('voice', 'dark');
    final room = container.read(voiceSessionProvider.notifier);
    await capture.tapAndSave('voice.join', 'voice-room');
    expect(container.read(voiceSessionProvider)?.muted, isTrue);
    await room.leave();
    await _settle(tester);

    await tester.tap(find.byKey(ValueKey(('community-heading', community.id))));
    await _settle(tester);
    await capture.save('community-settings', 'dark');
    for (final section in {'Участники': 'members', 'Роли': 'roles'}.entries) {
      final item = find.text(section.key).first;
      await tester.tap(item);
      await _settle(tester);
      await capture.save('community-${section.value}', 'dark');
    }
    await tester.tap(findActionHint('Назад к сообществу'));
    await _settle(tester);

    await state.selectDm(home.dms.first);
    await _settle(tester);
    await container
        .read(callStateProvider.notifier)
        .startCall(peerNick: 'Лена', video: true);
    await _settle(tester);
    await capture.save('video-call', 'dark');
    final calls = container.read(callStateProvider.notifier);
    await calls.hangup();
    await _settle(tester);
    await calls.startCall(peerNick: 'Лена', video: false);
    await _settle(tester);
    await capture.save('audio-call', 'dark');
    await calls.hangup();
    await _settle(tester);
    expect(tester.takeException(), isNull);
  });
}

// Capture the Flutter layer exclusively. PrintWindow can return blank frames
// for the embedded Windows surface. Record elapsed times, with no interpolation.
Future<void> _recordWorkspace(
  AtlasEvidence capture,
  Future<void> Function() run,
) async {
  final dir = Directory('${capture.output}/recording')..createSync();
  final layer =
      capture.boundary.currentContext!.findRenderObject()!
          as RenderRepaintBoundary;
  final clock = Stopwatch()..start();
  final times = <int>[];
  Future<void>? pending;
  Future<void> frame() async {
    final time = clock.elapsedMilliseconds;
    final image = await layer.toImage();
    try {
      final data = await image.toByteData(format: ui.ImageByteFormat.png);
      await File('${dir.path}/f${times.length}.png')
          .writeAsBytes(data!.buffer.asUint8List());
      times.add(time);
    } finally {
      image.dispose();
    }
  }

  final timer = Timer.periodic(const Duration(milliseconds: 75), (_) {
    if (pending == null && layer.attached && !layer.debugNeedsPaint) {
      pending = frame().whenComplete(() => pending = null);
    }
  });
  try {
    await run();
  } finally {
    timer.cancel();
    await pending;
    final index = StringBuffer('ffconcat version 1.0\n');
    for (var i = 0; i < times.length; i++) {
      final next = i + 1 == times.length
          ? clock.elapsedMilliseconds
          : times[i + 1];
      index.writeln('file f$i.png');
      index.writeln('duration ${(next - times[i]) / 1000}');
    }
    await File('${dir.path}/timing.ffconcat').writeAsString(index.toString());
  }
  expect(times.length, greaterThan(20));
}

Future<void> _r32Interactions(
  WidgetTester tester,
  AtlasEvidence capture,
  ProviderContainer container,
) async {
  Finder key(String id) => find.byKey(ValueKey(id));
  Future<void> save(String name) async {
    await tester.pump(const Duration(milliseconds: 100));
    if (name.startsWith('video-') && name != 'video-idle') {
      expect(
        container.read(mediaPlaybackProvider).phase,
        MediaPlaybackPhase.playing,
        reason: '$name lifecycle=${WidgetsBinding.instance.lifecycleState}',
      );
      expect(
        find.descendant(
          of: key('video-note-circle'),
          matching: find.byIcon(Icons.play_arrow),
        ),
        findsNothing,
      );
    }
    await capture.save('r32-$name', 'dark');
  }

  final nav = key('history.navigator');
  if (nav.hitTestable().evaluate().isNotEmpty) {
    await tester.tap(nav);
    await tester.pump(const Duration(milliseconds: 260));
    await save('unread');
  }
  final content = find.descendant(
    of: key('camp1'),
    matching: find.byType(SelectableText),
  );
  expect(content, findsOneWidget);
  final start = tester.getTopLeft(content) + const Offset(2, 8);
  final mouse = await tester.createGesture(kind: ui.PointerDeviceKind.mouse);
  await mouse.addPointer(location: Offset.zero);
  await mouse.moveTo(start);
  await _settle(tester);
  await save('hover');
  await mouse.down(start);
  await mouse.moveBy(const Offset(170, 0));
  await mouse.up();
  await _settle(tester);
  await save('selection');
  await capture.tapAndSave('selection.quote', 'r32-quote');
  await mouse.moveTo(Offset.zero);
  await tester.sendKeyEvent(LogicalKeyboardKey.escape);
  await _settle(tester);
  Toast.success(tester.element(content), 'Текст скопирован');
  await tester.pump();
  await tester.pump(const Duration(milliseconds: 260));
  expect(key('gr-toast'), findsOneWidget);
  await save('toast');
  await tester.pump(const Duration(seconds: 3));
  final community = container.read(homeStateProvider).communities.first;
  final materials = community.channels.firstWhere(
    (channel) => channel.id == 'materials',
  );
  await container
      .read(homeStateProvider.notifier)
      .selectChannel(community, materials);
  await _settle(tester);
  final circle = key('video-note-circle');
  expect(circle, findsOneWidget);
  await save('video-idle');
  final player = container.read(mediaPlaybackProvider.notifier);
  try {
    await capture.tapAndSave('timeline.center', 'r32-video-play');
    expect(
      container.read(mediaPlaybackProvider).phase,
      MediaPlaybackPhase.playing,
    );
    expect(
      find.descendant(of: circle, matching: find.byIcon(Icons.play_arrow)),
      findsNothing,
    );
    await mouse.moveTo(tester.getCenter(circle));
    await tester.pump();
    await tester.pump(const Duration(milliseconds: 210));
    await save('video-seek');
    await mouse.moveTo(Offset.zero);
    await tester.pump();
    await tester.pump(const Duration(milliseconds: 230));
    await save('video-return');
  } finally {
    await tester.runAsync(player.stop);
    await mouse.removePointer();
  }
}

Future<void> _settle(WidgetTester tester) async {
  for (var index = 0; index < 8; index++) {
    await tester.pump(const Duration(milliseconds: 100));
  }
}

Future<void> _measureScroll(WidgetTester tester, AtlasEvidence capture) async {
  final before = tester.view.physicalSize;
  final results = <Map<String, Object>>[];
  final output = Directory(capture.output).absolute;
  final layer =
      capture.boundary.currentContext!.findRenderObject()!
          as RenderRepaintBoundary;
  tester.view.physicalSize = const Size(1280, 400);
  await _settle(tester);
  final mainScroll = find
      .descendant(of: find.byType(ChatView), matching: find.byType(Scrollable))
      .first;
  final position = tester.state<ScrollableState>(mainScroll).position;
  expect(position.maxScrollExtent, greaterThan(40));

  void invalidateShadows(RenderObject object) {
    if (object is RenderPhysicalShape || object is RenderPhysicalModel) {
      object.markNeedsPaint();
    }
    object.visitChildren(invalidateShadows);
  }

  try {
    for (final (pass, enabled) in [false, true, true, false].indexed) {
      debugDisableShadows = !enabled;
      invalidateShadows(layer);
      await tester.pump();
      final times = <int>[];
      for (var index = 0; index < 18; index++) {
        final fraction = (1 + math.sin(index / 3)) / 2;
        position.jumpTo(fraction * position.maxScrollExtent);
        await tester.pump(const Duration(milliseconds: 16));
        final elapsed = await tester.runAsync(() async {
          final timer = Stopwatch()..start();
          final image = await layer.toImage(pixelRatio: 1);
          timer.stop();
          if (index == 3 && pass < 2) {
            final bytes = (await image.toByteData(
              format: ui.ImageByteFormat.png,
            ))!;
            File.fromUri(output.uri.resolve('benchmark-shadows-$enabled.png'))
                .writeAsBytesSync(bytes.buffer.asUint8List());
          }
          image.dispose();
          return timer.elapsedMicroseconds;
        });
        if (index >= 4) times.add(elapsed!);
      }
      times.sort();
      results.add({
        'shadows': enabled,
        'samples': times.length,
        'snapshot_p50_us': times[times.length ~/ 2],
        'snapshot_p95_us': times[((times.length - 1) * .95).round()],
        'samples_us': times,
      });
    }
  } finally {
    debugDisableShadows = false;
    invalidateShadows(layer);
    position.jumpTo(0);
    tester.view.physicalSize = before;
    await _settle(tester);
  }
  await tester.runAsync(() async {
    await File.fromUri(output.uri.resolve('shadow-timings.json'))
        .writeAsString(const JsonEncoder.withIndent('  ').convert(results));
  });
}

class AtlasEvidence {
  AtlasEvidence(this.tester, this.boundary, this.output, this.revision);

  final WidgetTester tester;
  final GlobalKey boundary;
  final String output;
  final String revision;
  final _manifest = <String, String>{};

  Future<void> tapAndSave(String target, String scene) async {
    final control = _flowControls()[target]!;
    expect(control.hitTestable(), findsOneWidget);
    final previous = _manifest.values.lastOrNull;
    await tester.tap(control);
    await _settle(tester);
    await save(scene, 'dark', tapTarget: target, previous: previous);
  }

  static Map<String, Finder> _flowControls() => {
    for (final entry in {
      'rail.all': 'Все',
      'rail.dms': 'Личные',
      'rail.servers': 'Серверы',
      'rail.channels': 'Каналы',
      'rail.custom': 'Экспедиция и новости',
    }.entries)
      entry.key: find.ancestor(
        of: find.descendant(
          of: find.byType(CommunityRail),
          matching: find.text(entry.value),
        ),
        matching: find.byType(InkWell),
      ),
    'more.open': find.byKey(const ValueKey('reaction.more')),
    'open.photo': find.byKey(const ValueKey('open.sketch')),
    'selection.quote': find.byKey(const ValueKey('selection.quote')),
    'more.message': find.descendant(
      of: find.byKey(const ValueKey('dm1')),
      matching: find.byKey(const ValueKey('actions.more')),
    ),
    'forward.open': find.ancestor(
      of: find.text('Переслать'),
      matching: find.byWidgetPredicate((w) => w is PopupMenuItem),
    ),
    'reply.choose': find.ancestor(
      of: find.text('Ответить'),
      matching: find.byWidgetPredicate((w) => w is PopupMenuItem),
    ),
    'ring.toggle': find.byKey(const ValueKey('timeline.center')),
    'timeline.center': find.byKey(const ValueKey('timeline.center')),
    'folders.action': find.byWidgetPredicate(
      (w) => w is Tooltip && w.message == 'Папки навигации',
    ),
    'editor.action': find.byKey(const ValueKey('folders.new')),
    'editor.save': find.widgetWithText(FilledButton, 'Сохранить'),
    'social.open': find.byWidgetPredicate(
      (w) => w is IconButton && w.tooltip == 'Ваше пространство',
    ),
    'social.back': find.byWidgetPredicate(
      (w) => w is IconButton && w.tooltip == 'Вернуться к переписке',
    ),
    'scope.clear': find.byWidgetPredicate(
      (w) => w is IconButton && w.tooltip == 'Очистить поиск',
    ),
    'hub.create': find.ancestor(
      of: find.text('Создать сервер'),
      matching: find.byType(InkWell),
    ),
    'wizard.forward': find.ancestor(
      of: find.text('Далее'),
      matching: find.byWidgetPredicate((w) => w is FilledButton),
    ),
    'collections.open': find.ancestor(
      of: find.text('Экспедиция и новости'),
      matching: find.byType(InkWell),
    ),
    'capture.pause': find.byWidgetPredicate(
      (w) => w is IconButton && w.tooltip == 'Поставить запись на паузу',
    ),
    'capture.resume': find.byWidgetPredicate(
      (w) => w is IconButton && w.tooltip == 'Продолжить запись',
    ),
    'capture.cancel': find.byWidgetPredicate(
      (w) => w is IconButton && w.tooltip == 'Отменить запись',
    ),
    'auth.submit': find.byKey(const ValueKey('registration.submit')),
    'auth.theme': find.byWidgetPredicate(
      (w) => w is IconButton && w.tooltip == 'Выбрать цветовую тему',
    ),
    'auth.connection': find.byKey(const ValueKey('auth.connection')),
    'auth.forgot': find.widgetWithText(TextButton, 'Забыл пароль'),
    'auth.already-code': find.widgetWithText(TextButton, 'У меня уже есть код'),
    'auth.back': find.widgetWithText(TextButton, 'Назад ко входу'),
    'discussion.open': find.ancestor(
      of: find.text('Комментарии 2'),
      matching: find.byWidgetPredicate((widget) => widget is TextButton),
    ),
    'discussion.back': find.byWidgetPredicate(
      (widget) => widget is IconButton && widget.tooltip == 'Вернуться к ленте',
    ),
    'navigation.cancel': find.byWidgetPredicate(
      (widget) => widget is IconButton && widget.tooltip == 'Назад к переписке',
    ),
    'publication.actions': find.byWidgetPredicate(
      (widget) =>
          widget is PopupMenuButton && widget.tooltip == 'Действия публикации',
    ),
    'publication.preview': find.ancestor(
      of: find.text('Предпросмотр'),
      matching: find.byWidgetPredicate((widget) => widget is PopupMenuItem),
    ),
    'publication.back': find.widgetWithText(
      TextButton,
      'Вернуться к черновику',
    ),
    'voice.join': find.ancestor(
      of: find.text('Подключиться'),
      matching: find.byWidgetPredicate((widget) => widget is FilledButton),
    ),
  };

  Future<void> save(
    String scene,
    String theme, {
    String? tapTarget,
    String? previous,
  }) async {
    if (output.isEmpty || revision.isEmpty) return;
    final layer =
        boundary.currentContext!.findRenderObject()! as RenderRepaintBoundary;
    final size = layer.size;
    final viewport = Offset.zero & size;
    final dpr = tester.view.devicePixelRatio;
    final nodes = <Map<String, Object?>>[
      {
        'id': 'app.viewport',
        'kind': 'window',
        'label': 'GRChat',
        'visible': true,
        'bounds_logical': _rect(viewport),
      },
      ..._regions(tester, viewport),
    ];

    await tester.runAsync(() async {
      final path = Directory(output).absolute..createSync(recursive: true);
      final image = await layer.toImage(pixelRatio: dpr);
      final width = image.width;
      final height = image.height;
      final bytes = (await image.toByteData(format: ui.ImageByteFormat.png))!
          .buffer
          .asUint8List();
      image.dispose();
      File.fromUri(path.uri.resolve('$scene.png')).writeAsBytesSync(bytes);
      final graph = {
        'schema_version': '0.2',
        'id': 'grchat.${scene.toLowerCase()}',
        'project': 'grchat',
        'scenario': 'workspace',
        'state': scene.toLowerCase(),
        'evidence_kind': 'runtime',
        'build': revision,
        'platform': Platform.operatingSystem,
        'theme': theme,
        'dpi_scale': dpr,
        'viewport_logical': _rect(viewport),
        'viewport_physical': _rect(
          Rect.fromLTWH(0, 0, width.toDouble(), height.toDouble()),
        ),
        'capture': {
          'path': '$scene.png',
          'sha256': sha256.convert(bytes).toString(),
          'width': width,
          'height': height,
          'origin_logical': {'x': 0, 'y': 0},
          'method': 'flutter-repaint-boundary',
        },
        'provenance': {
          'producer': 'gr-design-flutter-frame-capture',
          'source_revision':
              const String.fromEnvironment(
                'GRCHAT_REDESIGN_SOURCE_SHA256',
                defaultValue: '',
              ).isEmpty
              ? revision
              : const String.fromEnvironment('GRCHAT_REDESIGN_SOURCE_SHA256'),
          'run_id': revision.substring(0, 12),
          'frame': _manifest.length + 1,
          'profile': 'windows-debug-flutter-integration-1x-ru',
        },
        'nodes': nodes,
        if (tapTarget != null && previous != null)
          'interaction': {
            'action': 'tap',
            'target': tapTarget,
            'previous_snapshot_sha256': previous,
          },
        'edges': [
          for (final node in nodes.skip(1))
            {'from': 'app.viewport', 'to': node['id'], 'kind': 'contains'},
        ],
      };
      final raw = utf8.encode(jsonEncode(graph));
      final filename = '$scene.json';
      File.fromUri(path.uri.resolve(filename)).writeAsBytesSync(raw);
      _manifest[filename] = sha256.convert(raw).toString();
      File.fromUri(path.uri.resolve('capture-manifest.json')).writeAsStringSync(
        jsonEncode({
          'schema_version': '1',
          'run_id': revision.substring(0, 12),
          'snapshots': _manifest,
        }),
      );
    });
  }

  static Iterable<Map<String, Object?>> _regions(
    WidgetTester tester,
    Rect viewport,
  ) sync* {
    final firstTheme = find.byKey(const ValueKey('theme-deep-petrol'));
    final menuItems = find
        .byWidgetPredicate((widget) => widget is PopupMenuItem)
        .hitTestable();
    final regions = {
      for (final id in [
        'album.apply',
        'album.move.0.1',
        'album.move.1.-1',
        'reaction.menu.scale',
        'forward.pin.d:team',
        'social.preferences.restore.two',
      ])
        id: find.byKey(ValueKey(id)),
      for (final id in ['actions.bar', 'actions.more'])
        id: find.descendant(
          of: find.byKey(const ValueKey('dm1')),
          matching: find.byKey(ValueKey(id)),
        ),
      for (final id in ['dm', 'group', 'channel', 'server'])
        'launch.$id': find.byKey(ValueKey('launch.$id')),
      'action.server': find.text('Создать сервер'),
      'action.channel': find.text('Создать канал'),
      'action.add': _createConversationButton(),
      'sidebar.resize': find.byType(SidebarResizeHandle),
      'sidebar.ink': find.byKey(const ValueKey('atlas.resize.indicator')),
      'sidebar.avatar.name': find.byKey(const ValueKey('sidebar.avatar.name')),
      'action.cancel': find.byWidgetPredicate(
        (w) => w is IconButton && w.tooltip == 'Отменить запись',
      ),
      'video.circle': find.byKey(const ValueKey('video.circle')),
      'search.title': find.text('Поиск и переход'),
      'search.filter': find.text('Мои места'),
      'collection.header': find.byKey(const ValueKey('collection.title')),
      'wizard.title': find.text('О сообществе'),
      'action.next': find.text('Далее'),
      for (final id in [
        'shell.caption',
        'shell.update',
        'shell.status',
        'shell.media.play',
        'shell.media.queue',
        'player.toggle',
        'player.close',
        'player.seek',
        'player.volume',
        'player.add',
        'updater.download',
        'updater.install',
        'updater.hint',
        'folders.system',
        'folders.new',
        'folder.name',
        'folder.filter',
        'timeline.ring',
        'timeline.center',
        'gr-toast',
        'history.navigator',
        'video-note-circle',
        'actions.reply',

        'forward.search',
        'dest.saved',
        'saved.filter.all',
        'saved.filter.media',
        'privacy.forward.sample',
        'forward.confirm',
        'forward.preview',
        'forward.send',
        'forward.settings',
        'forward.author',
        'forward.caption',
        'forward.apply',
        'forward.file.sketch',
        'forward.comment',
        'forward.cancel',
        'saved.open',
        'saved.search',
        'privacy.forward.nobody',
        'privacy.forward.friends',
        'privacy.forward.everyone',
        'viewer.frame',
        'viewer.close',
        'quote.body',
        'quote.cancel',
        'reaction.more',
        'folder.save',
        'folder.back',
        'viewer.open',
        'scope.field',
        'scope.results',
        'social.header',
        'social.feed',
        'social.center.panel',
        'social.center.close',
        'social.center.history',
        'social.center.bell',
        'social.center.badge',
        'social.preferences.panel',
        'social.preferences.close',
        'social.preferences.reset',
        'social.density',
        'moments.editor',
        'moments.close',
        'moments.publish',
        'moments.pause',
        'moments.exit',
        'moments.viewer',
        'moments.strip',

        'hub.server',
        'hub.channel',
        'wizard.body',
        'wizard.footer',
        'search.input',
        'search.results',
        'collections.list',
        'video.controls',
        'pending.summary',
        'pending.manage',
        'pending.dialog',
        'pending.retry',
      ])
        id: find.byKey(ValueKey(id)),
      'auth.form': find.byKey(const ValueKey('auth-form')),
      'welcome.canvas': find.byKey(const ValueKey('welcome-canvas')),
      for (final cue in [
        'conversation',
        'reply',
        'post',
        'voice',
        'video',
        'call',
        'room',
      ])
        'welcome.$cue': find.byKey(ValueKey('welcome-$cue')),
      'theme.editor.preview': find.byKey(
        const ValueKey('theme-editor-preview'),
      ),
      'reaction.panel': find.byKey(
        const ValueKey('publication-reaction-panel'),
      ),
      if (menuItems.evaluate().isNotEmpty) 'popup.primary': menuItems.first,
      'appearance.card': firstTheme,
      'appearance.card.next': find.byKey(const ValueKey('theme-black-jade')),
      'appearance.preview': find.descendant(
        of: firstTheme,
        matching: find.byType(ClipRRect),
      ),
      'appearance.label': find.descendant(
        of: firstTheme,
        matching: find.text('Deep Petrol'),
      ),
      'feed.post': find.byType(PostCard).first,
      'feed.column': find.byKey(const ValueKey('channel-editorial-column')),
      'feed.pinned': find
          .descendant(
            of: find.byType(PinnedPostBar),
            matching: find.byType(Material),
          )
          .first,
      'feed.composer': find
          .descendant(
            of: find.byType(BroadcastComposer),
            matching: find.byType(GrchatSurface),
          )
          .first,
      'feed.viewport': find
          .descendant(
            of: find.byType(ChatView),
            matching: find.byType(Scrollbar),
          )
          .first,
      'navigation.settings.toolbar': findActionHint('Настройки приложения'),
      'chat.header': find.byKey(const ValueKey('chat.header')),
      'chat.back': find.byKey(const ValueKey('chat.back')),
      'chat.more': find.byKey(const ValueKey('chat.more')),
      'chat.editor': find.byKey(const ValueKey('chat.editor')),
      'social.more': find.byKey(const ValueKey('social.more')),
      'navigation.settings.account': findActionHint('Настройки'),
      'appearance.picker': find.byType(ThemePicker),
      'message.position': find.descendant(
        of: find.byType(ChatView),
        matching: find.text('Договорились. Встречаемся там же, у павильона.'),
      ),
      'chat.canvas': find.byType(ChatView),
      'navigation.rail': find.byType(CommunityRail),
      'discussion.pane': find.byType(PostDiscussionPane),
      'voice.muted': findActionHint('Включить микрофон').hitTestable(),
      'settings.page': find.byType(SettingsScreen),
      'action.attach': findActionHint('Прикрепить файл'),
    };
    for (final entry in regions.entries) {
      if (entry.key.startsWith('feed.') &&
          find.byType(PostCard).evaluate().isEmpty) {
        continue;
      }
      if (entry.value.evaluate().length != 1) continue;
      final bounds = tester.getRect(entry.value);
      final render = entry.value.evaluate().single.findRenderObject();
      final button =
          const {
            'album.apply',
            'album.move.0.1',
            'album.move.1.-1',
            'forward.pin.d:team',
            'social.preferences.restore.two',
            'chat.back',
            'chat.more',
            'social.more',
            'social.density',
            'social.center.bell',
            'social.center.history',
            'social.preferences.reset',
            'moments.publish',
            'moments.exit',
            'moments.pause',
            'shell.update',
            'shell.media.play',
            'shell.media.queue',
            'player.toggle',
            'player.seek',
            'player.volume',
            'player.add',
            'updater.download',
            'updater.install',
            'saved.open',
            'saved.search',
            'dest.saved',
            'forward.preview',
            'forward.send',
            'forward.apply',
            'forward.author',
            'forward.caption',
            'forward.comment',
            'forward.search',
          }.contains(entry.key) ||
          entry.key.startsWith('saved.filter.') ||
          entry.key.startsWith('privacy.forward.') &&
              entry.key != 'privacy.forward.sample' ||
          entry.key == 'folders.new' ||
          entry.key == 'sidebar.resize' ||
          entry.key.endsWith('.more') ||
          entry.key.endsWith('.save') ||
          entry.key.endsWith('.close') ||
          entry.key.endsWith('.center') ||
          entry.key.endsWith('.cancel') ||
          entry.key.endsWith('.confirm') ||
          entry.key.startsWith('appearance.card') ||
          entry.key.startsWith('action.') ||
          entry.key == 'pending.manage' ||
          entry.key == 'pending.retry' ||
          entry.key.startsWith('navigation.settings.');
      yield {
        'id': entry.key,
        if (button) 'hit_bounds_logical': _rect(bounds),
        if (button) 'interactive': true,
        if (button)
          'states': {
            'hit_testable': entry.value.hitTestable().evaluate().isNotEmpty,
            if (entry.key == 'timeline.center')
              'enabled': find
                  .descendant(
                    of: entry.value,
                    matching: find.byWidgetPredicate(
                      (w) => w is GestureDetector && w.onTap != null,
                    ),
                  )
                  .evaluate()
                  .isNotEmpty,
          },
        if (render is RenderParagraph)
          'text_overflow': render.didExceedMaxLines,
        'kind': 'widget',
        'label': entry.key,
        'visible': bounds.overlaps(viewport),
        'bounds_logical': _rect(bounds),
      };
    }
    for (final entry in _flowControls().entries) {
      if (entry.key == 'timeline.center') continue; // Already in regions.
      if (entry.value.evaluate().length != 1) continue;
      final widget = tester.widget(entry.value);
      final enabled = switch (widget) {
        InkWell(:final onTap) => onTap != null,
        ButtonStyleButton(:final onPressed) => onPressed != null,
        IconButton(:final onPressed) => onPressed != null,
        PopupMenuButton(:final enabled) => enabled,
        PopupMenuItem(:final enabled) => enabled,
        Tooltip() =>
          find
              .descendant(of: entry.value, matching: find.byType(IconButton))
              .evaluate()
              .any(
                (element) => (element.widget as IconButton).onPressed != null,
              ),
        _ => false,
      };
      final bounds = tester.getRect(entry.value);
      yield {
        'id': entry.key,
        'interactive': true,
        'kind': 'widget',
        'label': entry.key,
        'visible': bounds.overlaps(viewport),
        'bounds_logical': _rect(bounds),
        'hit_bounds_logical': _rect(bounds),
        'states': {
          'enabled': enabled,
          'hit_testable': entry.value.hitTestable().evaluate().isNotEmpty,
        },
      };
    }
  }

  static Map<String, double> _rect(Rect rect) => {
    'x': rect.left,
    'y': rect.top,
    'width': rect.width,
    'height': rect.height,
  };
}

Future<void> _workspaceMatrix(
  WidgetTester t,
  AtlasEvidence cap,
  ProviderContainer container,
  HomeData data,
) async {
  final state = container.read(homeStateProvider.notifier);
  final appearance = container.read(appearanceProvider.notifier);
  addTearDown(t.platformDispatcher.clearTextScaleFactorTestValue);
  Future<void> size(
    double width,
    double height,
    String name, {
    double scale = 1,
    bool light = false,
  }) async {
    t.platformDispatcher.textScaleFactorTestValue = scale;
    t.view.devicePixelRatio = scale;
    t.view.physicalSize = Size(width * scale, height * scale);
    await _settle(t);
    expect(t.takeException(), isNull);
    await cap.save(name, light ? 'light' : 'dark');
  }

  await size(1440, 900, 'server4');
  final room = container.read(homeStateProvider).scope?.key;
  final revision = state.selectionRevision;
  final server = container.read(homeStateProvider).activeCommunityId;
  expect(server, isNotNull);
  await size(900, 720, 'tablet-rooms');
  final create = _createConversationButton();
  expect(create.hitTestable(), findsOneWidget);
  expect(t.widget<InkWell>(create).onTap, isNotNull);
  await t.tap(create);
  await _settle(t);
  expect(find.byKey(const ValueKey('choices')), findsOneWidget);
  expect(find.byKey(const ValueKey('launch.texts')), findsOneWidget);
  expect(find.text('Создать на сервере'), findsOneWidget);
  await cap.save('tablet-create-room', 'dark');
  await t.sendKeyEvent(LogicalKeyboardKey.escape);
  await _settle(t);
  expect(find.byKey(const ValueKey('choices')), findsNothing);
  expect(container.read(homeStateProvider).activeCommunityId, server);
  expect(state.selectionRevision, revision);
  expect(find.byType(ContextSidebar), findsOneWidget);
  expect(find.byType(Drawer), findsNothing);
  expect(find.text('Разделы'), findsNothing);
  expect(find.byType(CommunityRail), findsOneWidget);
  expect(
    t.getBottomLeft(find.byType(CommunityRail)).dy,
    closeTo(t.getTopLeft(find.byType(UserPanel)).dy, 1),
  );
  await cap.tapAndSave('rail.servers', 'tablet-servers');
  expect(container.read(homeStateProvider).activeCommunityId, isNull);
  expect(container.read(homeStateProvider).scope?.key, room);
  expect(state.selectionRevision, revision);
  final name = data.communities.firstWhere((s) => s.id == server).name;
  await t.tap(
    find.descendant(of: find.byType(ContextSidebar), matching: find.text(name)),
  );
  await _settle(t);
  expect(container.read(homeStateProvider).activeCommunityId, server);
  expect(state.selectionRevision, revision);
  await size(768, 600, 'tablet-min');
  for (final scale in [1.0, 1.5, 2.0]) {
    await size(900, 600, 'tablet-font-${(scale * 100).round()}', scale: scale);
    for (final tab in ['all', 'personal', 'servers', 'channels', 'create']) {
      final tile = find.byKey(ValueKey('atlas.section.$tab'));
      expect(tile.hitTestable(), findsOneWidget, reason: tab);
      final title = find.descendant(of: tile, matching: find.byType(Text)).last;
      final paragraph = t.renderObject<RenderParagraph>(title);
      expect(paragraph.didExceedMaxLines, isFalse, reason: '$tab at $scale');
      expect(t.getSize(tile).shortestSide, greaterThanOrEqualTo(48));
    }
    expect(_createConversationButton().hitTestable(), findsOneWidget);
  }
  await size(1280, 720, 'desktop-rooms');
  await state.selectDm(data.dms.firstWhere((dm) => dm.id == 'lena'));
  await _settle(t);
  await size(1280, 720, 'dm');
  final field = find
      .descendant(of: find.byType(ChatView), matching: find.byType(TextField))
      .first;
  const draft = 'Черновик у причала';
  await t.enterText(field, draft);
  final editor = t.widget<TextField>(field).controller;
  final dmRevision = state.selectionRevision;
  void checkDraft() {
    expect(container.read(homeStateProvider).scope?.key, 'd:lena');
    expect(state.selectionRevision, dmRevision);
    expect(t.widget<TextField>(field).controller, same(editor));
    expect(editor?.text, draft);
  }

  await size(900, 720, 'tablet-dm');
  await cap.tapAndSave('rail.all', 'tablet-all');
  checkDraft();
  await cap.tapAndSave('rail.channels', 'tablet-channels');
  checkDraft();
  await cap.tapAndSave('rail.dms', 'tablet-personal');
  checkDraft();
  await size(400, 600, 'mobile-chat');
  await t.tap(findActionHint('Открыть навигацию'));
  await _settle(t);
  expect(find.byType(ChatView), findsNothing);
  expect(find.byType(CommunityRail), findsOneWidget);
  expect(find.byType(Drawer), findsNothing);
  expect(
    t.getBottomLeft(find.byType(UserPanel)).dy,
    closeTo(t.getTopLeft(find.byType(CommunityRail)).dy, 1),
  );
  await cap.save('mobile-list', 'dark');
  final lena = find.byKey(const ValueKey('dm.row.lena'));
  await t.ensureVisible(lena);
  await t.tap(lena);
  await _settle(t);
  expect(find.byType(CommunityRail), findsNothing);
  checkDraft();
  await size(1024, 720, 'desktop-min');
  await size(1280, 800, 'desktop-scaled', scale: 1.5);
  await appearance.select(GrchatTheme.light);
  await size(1440, 900, 'desktop-light', light: true);
  await size(920, 720, 'tablet-light', light: true);
  await appearance.select(GrchatTheme.defaultTheme);
  await size(1440, 900, 'desktop-return');
  final handle = find.byType(SidebarResizeHandle);
  final pointer = await t.createGesture(kind: ui.PointerDeviceKind.mouse);
  await pointer.addPointer(location: Offset.zero);
  await pointer.moveTo(t.getCenter(handle));
  await _settle(t);
  final indicator = find.byKey(const ValueKey('atlas.resize.indicator'));
  expect(t.getSize(indicator).height, greaterThan(800));
  expect(
    t.widget<AnimatedContainer>(indicator).decoration,
    isA<BoxDecoration>().having(
      (v) => v.color,
      'paint',
      isNot(Colors.transparent),
    ),
  );
  await cap.save('sidebar-hover', 'dark');
  await pointer.moveTo(Offset.zero);
  final before = t.getSize(find.byType(ChatView)).width;
  await t.drag(handle, const Offset(-255, 0));
  await _settle(t);
  expect(container.read(sidebarPreferencesProvider).compact, isTrue);
  expect(find.byType(SidebarAvatar), findsWidgets);
  expect(t.getSize(find.byType(ChatView)).width, greaterThan(before + 175));
  expect(
    t.widget<AnimatedContainer>(indicator).decoration,
    isA<BoxDecoration>().having((v) => v.color, 'paint', Colors.transparent),
  );
  await cap.save('sidebar-compact', 'dark');
  checkDraft();
  await pointer.moveTo(t.getCenter(lena));
  await t.pump(const Duration(milliseconds: 500));
  await _settle(t);
  final tooltip = find.byKey(const ValueKey('sidebar.avatar.name'));
  expect(tooltip, findsOneWidget);
  expect(t.getTopLeft(tooltip).dx, greaterThan(t.getTopRight(lena).dx));
  expect(t.getCenter(tooltip).dy, closeTo(t.getCenter(lena).dy, 1));
  await cap.save('sidebar-name', 'dark');
  await pointer.removePointer();
  await cap.tapAndSave('rail.servers', 'servers-compact');
  await t.tap(find.byType(SidebarAvatar).first);
  await _settle(t);
  expect(
    t.getSize(find.byType(ContextSidebar)).width,
    greaterThanOrEqualTo(240),
  );
  expect(container.read(sidebarPreferencesProvider).compact, isTrue);
  checkDraft();
  await cap.save('sidebar-tree', 'dark');
  await cap.tapAndSave('rail.dms', 'sidebar-restored');
  expect(find.byType(SidebarAvatar), findsWidgets);
  checkDraft();
  await t.drag(handle, const Offset(284, 0));
  await _settle(t);
  await cap.save('sidebar-expanded', 'dark');
  expect(container.read(sidebarPreferencesProvider).compact, isFalse);
  expect(
    t.getSize(find.byType(ContextSidebar)).width,
    inInclusiveRange(337, 375),
  );
  checkDraft();
  expect(container.read(homeStateProvider).scope?.key, 'd:lena');
  expect(t.widget<TextField>(field).controller?.text, draft);

  await state.selectDm(data.dms.firstWhere((dm) => dm.id == 'team'));
  await _settle(t);
  final timeline = find.byType(MessageList);
  final list = t.state<MessageListState>(timeline);
  final scroller = t.widget<MessageList>(timeline).controller!;
  expect(scroller.position.maxScrollExtent, greaterThan(600));
  scroller.jumpTo(scroller.position.maxScrollExtent * .42);
  await _settle(t);
  final reading = list.visibleAnchor(scroller.position)!;
  final readingRevision = state.selectionRevision;
  final currentSection = container.read(workspaceFoldersProvider).scopeId;
  void checkReading() {
    expect(t.state<MessageListState>(timeline), same(list));
    expect(state.selectionRevision, readingRevision);
    expect(container.read(homeStateProvider).scope?.key, 'd:team');
    expect(container.read(workspaceFoldersProvider).scopeId, currentSection);
    final after = list.visibleAnchor(scroller.position)!;
    expect(after.messageId, reading.messageId);
    expect(after.leading, closeTo(reading.leading, 1));
  }

  await cap.save('reading-desktop', 'dark');
  await size(900, 720, 'reading-tablet');
  checkReading();
  await size(400, 600, 'reading-phone');
  checkReading();
  await size(1440, 900, 'reading-return');
  checkReading();
  final calls = container.read(callStateProvider.notifier);
  await calls.startCall(peerNick: 'Лена', video: false);
  calls.toggleMute();
  await _settle(t);
  final call = container.read(callStateProvider)!;
  expect(call.muted, isTrue);
  for (final width in [900.0, 400.0, 1280.0]) {
    t.view.physicalSize = Size(width, 600);
    await _settle(t);
    expect(container.read(callStateProvider), same(call));
    expect(t.takeException(), isNull);
  }
  await calls.hangup();
  await _settle(t);
  checkReading();
  final voice = container.read(voiceSessionProvider.notifier);
  await voice.join(channelId: 'navigation-voice', title: 'Экспедиция');
  await _settle(t);
  final active = container.read(voiceSessionProvider)!;
  for (final width in [900.0, 400.0, 1280.0]) {
    t.view.physicalSize = Size(width, 600);
    await _settle(t);
    expect(container.read(voiceSessionProvider), same(active));
    expect(t.takeException(), isNull);
  }
  await voice.leave();
  await _settle(t);
  checkReading();
}

Future<void> _atlas33(
  WidgetTester t,
  AtlasEvidence cap,
  ProviderContainer container,
  HomeData data,
) async {
  final state = container.read(homeStateProvider.notifier);
  Future<void> save(String name) async {
    await _settle(t);
    await cap.save(name, 'dark');
  }

  Finder field(String name) => find.byKey(ValueKey(name));
  await state.selectDm(data.dms.first);
  await save('spatial');
  final input = find
      .descendant(of: find.byType(ChatView), matching: find.byType(TextField))
      .first;
  await t.enterText(input, 'Черновик у причала');
  await cap.tapAndSave('rail.servers', 'servers');
  await cap.tapAndSave('rail.channels', 'channels');
  await cap.tapAndSave('rail.dms', 'personal');
  await t.enterText(field('scope.input'), 'Лен');
  await save('scope');
  t.view.physicalSize = const Size(680, 720);
  await save('scope-compact');
  t.view.physicalSize = const Size(1280, 720);
  await _settle(t);
  expect(t.widget<TextField>(field('scope.input')).controller!.text, 'Лен');
  await save('scope-resumed');
  await cap.tapAndSave('scope.clear', 'restored');
  await cap.tapAndSave('folders.action', 'manager');
  await cap.tapAndSave('editor.action', 'empty-editor');
  await t.enterText(field('folder.name'), 'Экспедиция и новости');
  await t.tap(find.byTooltip('Работа'));
  await _settle(t);
  await t.tap(find.text('Личные · Лена'));
  await _settle(t);
  await t.enterText(field('folder.filter'), 'журнал');
  await _settle(t);
  await t.ensureVisible(find.text('Канал · Полевой журнал'));
  await t.tap(find.text('Канал · Полевой журнал'));
  await t.enterText(field('folder.filter'), '');
  await _settle(t);
  await _settle(t);
  await t.ensureVisible(field('folder.name'));
  await save('editor');
  await cap.tapAndSave('editor.save', 'saved');
  Navigator.of(t.element(find.byType(SettingsScreen))).pop();
  await save('collections');
  await cap.tapAndSave('rail.all', 'browse-all');
  expect(find.text('Черновик у причала'), findsOneWidget);
  await cap.tapAndSave('social.open', 'home');
  await cap.tapAndSave('social.back', 'return');
  expect(find.text('Черновик у причала'), findsOneWidget);
  await cap.tapAndSave('rail.custom', 'custom');
  await t.enterText(field('scope.input'), 'поле');
  await save('custom-search');
  await t.sendKeyEvent(LogicalKeyboardKey.escape);
  await _settle(t);
  expect(t.widget<TextField>(field('scope.input')).controller!.text, isEmpty);
  await t.sendKeyDownEvent(LogicalKeyboardKey.controlLeft);
  await t.sendKeyEvent(LogicalKeyboardKey.keyK);
  await t.sendKeyUpEvent(LogicalKeyboardKey.controlLeft);
  await _settle(t);
  expect(find.text('Поиск и переход'), findsOneWidget);
  await save('palette');
  await t.tap(find.text('Отмена'));
  await _settle(t);
  await t.tap(findActionHint('Поиск'));
  await save('global');
  await t.tap(findActionHint('Назад к переписке'));
  await _settle(t);
  await cap.tapAndSave('rail.all', 'browse-again');
  await cap.tapAndSave('social.open', 'home-again');
  final appearance = container.read(appearanceProvider.notifier);
  for (final theme in GrchatTheme.values.where(
    (v) => v != GrchatTheme.system,
  )) {
    await appearance.select(theme);
    await _settle(t);
    await cap.save('theme-${theme.name}', theme.id);
  }
  await appearance.select(GrchatTheme.defaultTheme);
  for (final w in [
    1920,
    1600,
    1280,
    1024,
    900,
    760,
    680,
    560,
    680,
    760,
    900,
    1024,
    1280,
  ]) {
    t.view.physicalSize = Size(w.toDouble(), 720);
    await save('resize-$w');
    expect(field('social.header'), findsOneWidget);
  }
  t.view.devicePixelRatio = 1.5;
  t.view.physicalSize = const Size(1920, 1080);
  await save('dpi150');
  t.view.devicePixelRatio = 1;
  t.view.physicalSize = const Size(1280, 720);
  t.platformDispatcher.textScaleFactorTestValue = 2;
  await save('scale200');
  t.platformDispatcher.clearTextScaleFactorTestValue();
  await _settle(t);
  await t.tap(find.text('Читать публикацию').first);
  await save('original');
  expect(find.byType(AlertDialog), findsOneWidget);
  await t.tap(find.text('Закрыть').last);
  await _settle(t);
  final folders = container.read(workspaceFoldersProvider.notifier);
  for (var i = 1; i <= 60; i++) {
    folders.save(null, (
      id: '',
      icon: i % 6,
      name: 'Проект северной экспедиции №$i',
      entries: ['d:lena', 'server:studio'],
    ));
  }
  await save('long-folders');
  final list = find
      .descendant(
        of: find.byType(CommunityRail),
        matching: find.byType(ListView),
      )
      .first;
  await t.drag(list, const Offset(0, -1500));
  await save('long-scroll');
  expect(
    find
        .descendant(of: find.byType(CommunityRail), matching: find.text('Все'))
        .hitTestable(),
    findsOneWidget,
  );
}

Future<void> _atlas34(
  WidgetTester t,
  AtlasEvidence cap,
  ProviderContainer container,
  HomeData data,
) async {
  final state = container.read(homeStateProvider.notifier);
  const before = String.fromEnvironment('GRCHAT_ATLAS34_STAGE') == 'initial';
  const matrix = String.fromEnvironment('GRCHAT_ATLAS34_STAGE') == 'matrix';
  Future<void> resize(String scene) async {
    if (!matrix) return;
    for (final width in [
      if (const bool.fromEnvironment('GRCHAT_ATLAS324')) 400,
      560,
      680,
      900,
      1024,
      1280,
      1600,
      1920,
      1280,
    ]) {
      t.view.physicalSize = Size(width.toDouble(), width < 900 ? 600 : 720);
      await _settle(t);
      if (width == 400 || width == 560 || width == 1024 || width == 1920) {
        await cap.save('$scene-$width', 'dark');
      }
    }
    if (scene == 'forward' || scene == 'preview') {
      t.view.physicalSize = const Size(400, 600);
      t.platformDispatcher.textScaleFactorTestValue = 2;
      t.view.viewInsets = const FakeViewPadding(bottom: 280);
      try {
        await _settle(t);
        final error = t.takeException();
        if (error != null) {
          for (final box in t.allRenderObjects.whereType<RenderFlex>()) {
            if (!box.hasSize || box.direction != Axis.vertical) continue;
            final last = box.lastChild;
            if (last == null || !last.hasSize) continue;
            final offset = (last.parentData! as FlexParentData).offset;
            if (offset.dy + last.size.height > box.size.height + 0.1) {
              debugPrint(
                'Overflow in $scene ${box.constraints} ${box.debugCreator}',
              );
            }
          }
        }
        expect(error, isNull);
        if (scene == 'preview') {
          final author = find.byKey(const ValueKey('forward.author'));
          await t.ensureVisible(author);
          await _settle(t);
          expect(author.hitTestable(), findsOneWidget);
          expect(
            find.byKey(const ValueKey('forward.apply')).hitTestable(),
            findsOneWidget,
          );
        }
        await cap.save('$scene-keyboard', 'dark');
      } finally {
        t.view.resetViewInsets();
        t.platformDispatcher.clearTextScaleFactorTestValue();
      }
    }
    t.view.devicePixelRatio = 1.5;
    t.view.physicalSize = const Size(1536, 1080);
    t.platformDispatcher.textScaleFactorTestValue = 1.5;
    await _settle(t);
    await cap.save('$scene-scaled', 'dark');
    t.platformDispatcher.clearTextScaleFactorTestValue();
    t.view.devicePixelRatio = 1;
    t.view.physicalSize = const Size(1280, 720);
    await _settle(t);
  }

  Future<void> save(String name) async {
    await _settle(t);
    await cap.save(name, 'dark');
    if (const {
      'forward',
      'draft',
      'preview',
      'notes',
      'privacy',
      'context',
      'clip',
      'editor',
      'timeline',
      'quote',
    }.contains(name)) {
      await resize(name);
    }
  }

  Finder field(String name) => find.byKey(ValueKey(name));
  await state.selectDm(data.dms.first);
  await save('dm');
  if (!before) {
    await t.drag(field('open.sketch'), const Offset(0, 480));
    await _settle(t);
  }
  final mouse = await t.createGesture(kind: ui.PointerDeviceKind.mouse);
  await mouse.addPointer(location: Offset.zero);
  await mouse.moveTo(t.getCenter(field('dm1')));
  await save('actions');
  if (!before) {
    await cap.tapAndSave('more.message', 'message-menu');
    await cap.tapAndSave('forward.open', 'destinations');
    await t.tap(field('dest.d:team'));
    await save('forward');
    if (const bool.fromEnvironment('GRCHAT_ATLAS324')) {
      final repo = container.read(chatRepositoryProvider);
      final previous = await repo.historyDm('team');
      await t.tap(field('forward.confirm'));
      await save('draft');
      expect(container.read(homeStateProvider).scope?.key, 'd:team');
      expect((await repo.historyDm('team')).length, previous.length);
      expect(field('forward.send'), findsOneWidget);
      await t.tap(field('forward.preview'));
      await save('preview');
      await t.tap(field('forward.apply'));
      await _settle(t);
      await t.enterText(
        field('forward.comment'),
        'Посмотрите маршрут до встречи',
      );
      await save('comment');
      await t.tap(field('forward.send'));
      await save('confirmed');
      final sent = await repo.historyDm('team');
      expect(sent, hasLength(previous.length + 2));
      expect(sent[sent.length - 2].action.forwarded, isTrue);
      expect(sent.last.text, 'Посмотрите маршрут до встречи');
      await state.selectDm(data.dms.firstWhere((d) => d.id == 'lena'));
      await _settle(t);
      final media = container
          .read(homeStateProvider)
          .messages
          .firstWhere((m) => m.id == 'dm3');
      final selection = showForwardCopy(
        t.element(find.byType(ChatView).last),
        media,
      );
      await _settle(t);
      await t.tap(field('dest.saved'));
      await _settle(t);
      await t.tap(field('forward.confirm'));
      await _settle(t);
      await selection;
      await t.tap(field('forward.preview'));
      await save('media-preview');
      expect(field('forward.file.sketch'), findsOneWidget);
      await t.tap(field('forward.caption'));
      await t.tap(field('forward.author'));
      await _settle(t);
      await t.tap(field('forward.apply'));
      await _settle(t);
      expect(await repo.historyDm('saved'), isEmpty);
      await t.tap(field('forward.send'));
      await _settle(t);
      final photo = (await repo.historyDm('saved')).single;
      expect(photo.text, isEmpty);
      expect(photo.action.origin, isNull);
      expect(photo.attachments.single.fileId, isNot('sketch'));
      await state.selectDm(data.dms.firstWhere((d) => d.id == 'lena'));
      await _settle(t);
      await t.tap(field('saved.open'));
      await save('shelf');
      expect(container.read(homeStateProvider).scope?.title, 'Избранное');
      await repo.sendDm('saved', 'Подготовить отчёт по маршруту');
      await save('notes');
      await t.tap(findActionHint('Настройки').first);
      await _settle(t);
      await t.tap(find.text('Аккаунт').first);
      await _settle(t);
      await t.tap(field('account.tab.privacy'));
      await _settle(t);
      await t.ensureVisible(field('privacy.forward.nobody'));
      await save('privacy');
      expect(t.takeException(), isNull);
      return;
    }
    await t.sendKeyEvent(LogicalKeyboardKey.escape);
    await _settle(t);
    await mouse.moveTo(t.getCenter(field('dm1')));
    await t.tapAt(t.getCenter(field('dm1')), buttons: kSecondaryMouseButton);
    await save('context');
    await t.tap(find.text('Копировать текст'));
    await _settle(t);
    await t.ensureVisible(field('open.sketch'));
    await save('gallery');
    await cap.tapAndSave('open.photo', 'viewer');
    await resize('viewer');
    await t.sendKeyEvent(LogicalKeyboardKey.arrowRight);
    for (var i = 0; i < 60 && field('viewer.play').evaluate().isEmpty; i++) {
      await t.pump(const Duration(milliseconds: 90));
    }
    await save('clip');
    await t.tap(field('viewer.play'));
    await _settle(t);
    await t.tap(field('viewer.seek'));
    await save('playing');
    await t.sendKeyEvent(LogicalKeyboardKey.escape);
    await save('closed');
  }

  await mouse.removePointer();
  await cap.tapAndSave('folders.action', 'manager');
  await cap.tapAndSave('editor.action', 'empty-editor');
  await t.enterText(field('folder.name'), 'Экспедиция и новости');
  await t.tap(find.byTooltip('Работа'));
  await _settle(t);
  await t.tap(find.text('Личные · Лена'));
  await save('editor');
  if (!before) {
    for (final w in [560, 680, 900, 1024, 1280, 1600, 1920, 1280]) {
      t.view.physicalSize = Size(w.toDouble(), w < 900 ? 630 : 720);
      await save('edit-$w');
      expect(find.text('Экспедиция и новости'), findsOneWidget);
    }
  }

  await cap.tapAndSave('editor.save', 'saved');
  Navigator.of(t.element(find.byType(SettingsScreen))).pop();
  await save('back');
  final community = data.communities.first;
  await state.selectChannel(
    community,
    community.channels.firstWhere((v) => v.id == 'materials'),
  );
  await save('media');
  final player = container.read(mediaPlaybackProvider.notifier);
  final note = container
      .read(homeStateProvider)
      .messages
      .firstWhere((m) => m.media?.kind == MediaMessageKind.video);
  await t.runAsync(() => player.toggle(note));
  await t.pump();
  await t.runAsync(player.pause);
  await t.runAsync(
    () => player.seek(note.id, const Duration(milliseconds: 1120)),
  );
  await save('timeline');
  if (before) expect(find.byType(Slider), findsWidgets);
  if (!before) {
    final ring = field('timeline.ring');
    final rect = t.getRect(ring);
    final center = rect.center;
    Offset point(double a) =>
        center + Offset(math.sin(a), -math.cos(a)) * (rect.width / 2 - 10);
    await t.tapAt(point(math.pi));
    await save('scrub');
    expect(
      container.read(mediaPlaybackProvider).phase,
      MediaPlaybackPhase.paused,
    );
    await cap.tapAndSave('ring.toggle', 'playing-note');
    await t.tapAt(point(math.pi / 2));
    await t.pump();
    expect(
      container.read(mediaPlaybackProvider).phase,
      MediaPlaybackPhase.playing,
    );
    await t.runAsync(player.pause);
    await _settle(t);
    final gesture = await t.startGesture(point(.2));
    for (var i = 0; i < (matrix ? 3 : 46); i++) {
      await gesture.moveTo(point(.2 + i * .125));
      await t.pump(const Duration(milliseconds: 16));
      await cap.save('arc-$i', 'dark');
    }
    await gesture.up();
    await save('dragged');
  }

  await t.runAsync(player.stop);
  await state.selectStandaloneChannel(data.myChannels.single);
  await save('feed');
  if (!before) {
    final hover = await t.createGesture(kind: ui.PointerDeviceKind.mouse);
    await hover.addPointer(location: Offset.zero);
    await hover.moveTo(t.getCenter(findActionHint('Выбрать реакцию').first));
    await save('reactions');
    await cap.tapAndSave('more.open', 'expanded');
    await resize('expanded');
    await hover.removePointer();
    await t.tapAt(const Offset(310, 10));
    await _settle(t);
  }

  await cap.tapAndSave('discussion.open', 'discussion');
  if (!before) {
    await t.tap(findActionHint('Действия с комментарием').first);
    await save('reply-menu');
    await cap.tapAndSave('reply.choose', 'quote');
    await resize('quote');
  }
}
