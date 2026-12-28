part of 'redesign_walkthrough_test.dart';

void _registerSpatialTests() {
  const outputRoot = String.fromEnvironment('GRCHAT_REDESIGN_EVIDENCE');
  const atlas31 = bool.fromEnvironment('GRCHAT_ATLAS31_VALIDATION');
  final output = atlas31 ? '$outputRoot/spatial' : outputRoot;
  const revision = String.fromEnvironment('GRCHAT_REDESIGN_REVISION');
  const before = bool.fromEnvironment('GRCHAT_ATLAS2_BEFORE');
  testWidgets('Atlas Windows geometry matrix', (tester) async {
    tester.view.physicalSize = const Size(1280, 800);
    tester.view.devicePixelRatio = 1;
    addTearDown(tester.view.resetPhysicalSize);
    addTearDown(tester.view.resetDevicePixelRatio);
    SharedPreferences.setMockInitialValues({});
    final connection = DemoConnection();
    final cache = await tester.runAsync(
      () => Directory.systemTemp.createTemp('grchat-atlas-spatial-'),
    );
    final container = ProviderContainer(
      overrides: [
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
    final textScale = ValueNotifier<double>(1);
    addTearDown(textScale.dispose);
    await tester.runAsync(connection.seedMedia);
    await tester.pumpWidget(
      RepaintBoundary(
        key: boundary,
        child: UncontrolledProviderScope(
          container: container,
          child: ValueListenableBuilder<double>(
            valueListenable: textScale,
            builder: (context, amount, child) => MediaQuery(
              data: MediaQueryData.fromView(tester.view)
                  .copyWith(textScaler: TextScaler.linear(amount)),
              child: child!,
            ),
            child: const GrchatApp(enableDesktopIntegrations: false),
          ),
        ),
      ),
    );
    await _settle(tester);
    await capture.save('spatial-auth-1280', 'dark');
    if (!before) {
      expect(find.byKey(const ValueKey('welcome-canvas')), findsOneWidget);
      final form = tester.getRect(find.byKey(const ValueKey('auth-form')));
      final hero = tester.getRect(find.byKey(const ValueKey('welcome-canvas')));
      expect(form.left - hero.right, greaterThanOrEqualTo(12));
      await capture.tapAndSave('auth.forgot', 'atlas3-auth-request-1280');
      expect(find.text('Получить код'), findsWidgets);
      await capture.tapAndSave('auth.already-code', 'atlas3-auth-confirm-1280');
      expect(find.text('Сбросить пароль'), findsOneWidget);
      await capture.tapAndSave('auth.back', 'atlas3-auth-return-1280');
      tester.view.physicalSize = const Size(560, 800);
      textScale.value = 1.5;
      await _settle(tester);
      expect(find.byKey(const ValueKey('welcome-canvas')), findsNothing);
      final chooser = findActionHint('Выбрать цветовую тему');
      await tester.ensureVisible(chooser);
      await tester.tap(chooser);
      await _settle(tester);
      expect(find.byType(ThemePicker), findsOneWidget);
      await capture.save('auth-picker-560', 'dark');
      await tester.tap(find.text('Готово'));
      await _settle(tester);
      tester.view.physicalSize = const Size(1280, 800);
      textScale.value = 1;
    }
    final revisions = <String, Object>{};
    final inspector = WidgetInspectorService.instance;
    Future<void> save(String scene, {bool inspect = false}) async {
      final error = tester.takeException();
      if (error != null) {
        revisions[scene] = error.toString();
      }
      await capture.save(scene, 'dark');
      if (inspect && output.isNotEmpty) {
        final group = 'atlas-$scene';
        final json = inspector.getRootWidgetSummaryTree(group);
        // Release the diagnostics group allocated by this capture.
        // ignore: invalid_use_of_protected_member
        inspector.disposeGroup(group);
        Directory(output).createSync(recursive: true);
        File.fromUri(Directory(output).uri.resolve('inspector-$scene.json'))
            .writeAsStringSync(json);
      }
    }

    container
        .read(sessionProvider.notifier)
        .set(
          Session(
            userId: DemoConnection.selfId,
            nick: DemoConnection.selfName,
            token: 'local-demo',
          ),
        );
    await _settle(tester);
    final home = container.read(homeStateProvider);
    final state = container.read(homeStateProvider.notifier);
    await state.selectDm(home.dms.first);
    await _settle(tester);
    if (!before) {
      final composer = find.byType(TextField);
      final input = tester.element(composer);
      final inspector = find.byKey(const ValueKey('workspace-details'));
      expect(inspector, findsNothing);
      await tester.tap(findActionHint('Профиль'));
      await _settle(tester);
      await tester.enterText(composer, 'Atlas 3 · сохранённый черновик');
      final focus = tester.widget<TextField>(composer).focusNode;
      final scope = container.read(homeStateProvider).scope?.key;
      var hidden = false;
      for (final (width, height) in const [
        (1280.0, 800.0),
        (1220.0, 720.0),
        (1219.0, 700.0),
        (760.0, 590.0),
        (759.0, 580.0),
        (680.0, 540.0),
        (1280.0, 760.0),
      ]) {
        tester.view.physicalSize = Size(width, height);
        await _settle(tester);
        hidden = hidden || width < 1000;
        expect(inspector, hidden ? findsNothing : findsOneWidget);
        expect(tester.element(composer), same(input));
        expect(focus?.hasFocus, isTrue);
        expect(container.read(homeStateProvider).scope?.key, scope);
        expect(find.text('Atlas 3 · сохранённый черновик'), findsOneWidget);
        await save('atlas3-dm-${width.toInt()}-${height.toInt()}');
      }
      await tester.enterText(composer, '');
      tester.view.physicalSize = const Size(680, 540);
      await _settle(tester);
      await tester.tap(findActionHint('Профиль'));
      await _settle(tester);
      expect(tester.getSize(inspector).width, 680);
      expect(composer, findsNothing);
      await save('atlas31-inspector-page-680');
      await tester.tap(findActionHint('Назад к переписке'));
      await _settle(tester);
      expect(tester.element(composer), same(input));
    }
    final sizes = before
        ? const [(1280, 1.0, 1.0), (1920, 1.0, 1.0), (560, 1.0, 1.5)]
        : const [
            (560, 1.0, 1.5),
            (680, 1.25, 1.0),
            (760, 2.0, 2.0),
            (1220, 1.0, 1.0),
            (900, 1.0, 1.5),
            (1024, 1.5, 1.0),
            (1280, 1.0, 1.0),
            (1600, 1.25, 1.5),
            (1920, 1.0, 1.0),
          ];
    for (final (width, dpr, scale) in sizes) {
      tester.view.devicePixelRatio = dpr;
      tester.view.physicalSize = Size(width * dpr, 800 * dpr);
      textScale.value = scale;
      await _settle(tester);
      await state.selectDm(home.dms.first);
      await _settle(tester);
      await save('spatial-dm-$width');
      await tester.tap(findActionHint('Настройки приложения'));
      await _settle(tester);
      final appearance = find.byKey(const ValueKey('settings-nav-appearance'));
      if (!before && find.byType(ThemePicker).evaluate().isEmpty) {
        await save('atlas3-settings-index-$width');
        expect(appearance.hitTestable(), findsOneWidget);
        await tester.tap(appearance);
        await _settle(tester);
      }
      await save('spatial-settings-$width', inspect: width == 1280);
      if (!before && (width == 560 || width == 1280)) {
        final open = find.byKey(const ValueKey('theme-editor-open'));
        await tester.ensureVisible(open);
        await _settle(tester);
        expect(open.hitTestable(), findsOneWidget);
        await tester.tap(open);
        await _settle(tester);
        expect(find.byType(ThemeEditor), findsOneWidget);
        await save('theme-editor-$width');
        if (width == 1280) {
          for (final preview in ['publication', 'menu']) {
            final section = find.byKey(ValueKey('theme-preview-$preview'));
            await tester.ensureVisible(section);
            await tester.tap(section);
            await _settle(tester);
            await save('atlas3-theme-preview-$preview');
          }
        }
        Navigator.of(tester.element(find.byType(ThemeEditor))).pop();
        await _settle(tester);
      }
      Navigator.of(tester.element(find.byType(SettingsScreen))).pop();
      await _settle(tester);
      await state.selectStandaloneChannel(home.myChannels.single);
      await _settle(tester);
      await save('spatial-feed-$width', inspect: width == 1920);
      if (!before) {
        final card = tester.getRect(find.byType(PostCard).first);
        final pin = tester.getRect(
          find
              .descendant(
                of: find.byType(PinnedPostBar),
                matching: find.byType(Material),
              )
              .first,
        );
        final composer = tester.getRect(
          find
              .descendant(
                of: find.byType(BroadcastComposer),
                matching: find.byType(GrchatSurface),
              )
              .first,
        );
        expect(card.left, closeTo(pin.left, 1));
        expect(card.left, closeTo(composer.left, 1));
        expect(card.right, closeTo(composer.right, 1));
      }
      await tester.tap(findActionHint('Действия канала'));
      await _settle(tester);
      await save('spatial-menu-$width');
      if (!before) {
        for (final item
            in find
                .byWidgetPredicate((widget) => widget is PopupMenuItem)
                .hitTestable()
                .evaluate()) {
          final box = item.findRenderObject()! as RenderBox;
          final area = box.localToGlobal(Offset.zero) & box.size;
          expect(
            (Offset.zero & Size(width.toDouble(), 800))
                .inflate(.5)
                .contains(area.topLeft),
            isTrue,
          );
          expect(
            (Offset.zero & Size(width.toDouble(), 800))
                .inflate(.5)
                .contains(area.bottomRight),
            isTrue,
          );
        }
      }
      await tester.sendKeyEvent(LogicalKeyboardKey.escape);
      await _settle(tester);
      if (find.text('Комментарии 2').evaluate().isNotEmpty) {
        if (!before && width == 680) {
          await save('atlas3-discussion-before-680');
          await capture.tapAndSave('discussion.open', 'spatial-discussion-680');
          await capture.tapAndSave(
            'discussion.back',
            'atlas3-discussion-return-680',
          );
        } else {
          await tester.tap(find.text('Комментарии 2'));
          await _settle(tester);
          await save('spatial-discussion-$width');
          final close = findActionHint('Закрыть обсуждение');
          await tester.tap(
            close.evaluate().isNotEmpty
                ? close
                : findActionHint('Вернуться к ленте'),
          );
          await _settle(tester);
        }
      }
    }
    if (!before) {
      tester.view.devicePixelRatio = 1;
      tester.view.physicalSize = const Size(560, 640);
      textScale.value = 1.5;
      await _settle(tester);
      final reactions = findActionHint('Выбрать реакцию').first;
      await tester.ensureVisible(reactions);
      await _settle(tester);
      await tester.tap(reactions);
      await _settle(tester);
      final panel = find.byKey(const ValueKey('publication-reaction-panel'));
      expect(panel, findsOneWidget);
      await tester.tap(findActionHint('Больше реакций'));
      await _settle(tester);
      final area = tester.getRect(panel);
      expect(area.left, greaterThanOrEqualTo(7));
      expect(area.right, lessThanOrEqualTo(553));
      expect(area.top, greaterThanOrEqualTo(7));
      expect(area.bottom, lessThanOrEqualTo(633));
      await save('reaction-popup-560');
      await tester.sendKeyEvent(LogicalKeyboardKey.escape);
      await _settle(tester);
      expect(panel, findsNothing);

      final post = find.byType(PostCard).last;
      await tester.ensureVisible(post);
      await _settle(tester);
      final card = tester.getRect(post);
      final pointer = Offset(card.right - 8, math.min(card.bottom - 12, 510));
      final gesture = await tester.createGesture(
        kind: ui.PointerDeviceKind.mouse,
        buttons: kSecondaryMouseButton,
      );
      await gesture.down(pointer);
      await gesture.up();
      await _settle(tester);
      expect(
        find
            .byWidgetPredicate((widget) => widget is PopupMenuItem)
            .hitTestable(),
        findsWidgets,
      );
      await save('publication-edge-menu-560');
      await tester.sendKeyEvent(LogicalKeyboardKey.escape);
      await _settle(tester);

      final broadcast = home.myChannels.single;
      await state.selectStandaloneChannel(
        Channel(
          id: broadcast.id,
          name: 'Полевой журнал северной экспедиции и координации исследовательских групп на побережье',
          type: broadcast.type,
          role: broadcast.role,
          alias: broadcast.alias,
        ),
      );
      await _settle(tester);
      await save('long-russian-title-560');

      tester.view.physicalSize = const Size(680, 800);
      final community = home.communities.first;
      final materials = community.channels.firstWhere(
        (channel) => channel.id == 'materials',
      );
      await state.selectChannel(community, materials);
      await _settle(tester);
      expect(find.byKey(const ValueKey('video-note-circle')), findsOneWidget);
      expect(
        findActionHint('Воспроизвести голосовое сообщение'),
        findsOneWidget,
      );
      await save('media-680-large-text');
      final voice = community.channels.firstWhere(
        (channel) => channel.type == 'voice',
      );
      state.selectVoiceScope(community, voice);
      await _settle(tester);
      await container
          .read(voiceSessionProvider.notifier)
          .join(channelId: voice.id, title: voice.name);
      await _settle(tester);
      await save('voice-680-large-text');
      await container.read(voiceSessionProvider.notifier).leave();
      await state.selectDm(home.dms.first);
      await container
          .read(callStateProvider.notifier)
          .startCall(peerNick: 'Лена', video: false);
      await _settle(tester);
      await save('call-680-large-text');
      await container.read(callStateProvider.notifier).hangup();
      await _settle(tester);

      tester.view.physicalSize = const Size(1280, 800);
      textScale.value = 1;
      final appearance = container.read(appearanceProvider.notifier);
      for (final theme in GrchatTheme.values.where(
        (theme) => theme != GrchatTheme.system,
      )) {
        await appearance.select(theme);
        await _settle(tester);
        await capture.save('theme-${theme.name}', theme.id);
      }
      await appearance.select(GrchatTheme.deepPetrol);
      connection.extendPublicationFixture();
      await state.selectStandaloneChannel(home.myChannels.single);
      await _settle(tester);
      final count = container.read(homeStateProvider).messages.length;
      expect(count, greaterThanOrEqualTo(25));
      for (final width in [560, 1024, 1600]) {
        tester.view.physicalSize = Size(width.toDouble(), 700);
        await _settle(tester);
        final scroll = find
            .descendant(
              of: find.byType(ChatView),
              matching: find.byType(Scrollable),
            )
            .first;
        final position = tester.state<ScrollableState>(scroll).position;
        final seen = <String>{};
        for (var offset = position.minScrollExtent; ; offset += 240) {
          final at = offset.clamp(
            position.minScrollExtent,
            position.maxScrollExtent,
          );
          position.jumpTo(at);
          await tester.pump(const Duration(milliseconds: 16));
          seen.addAll(
            tester
                .widgetList<PostCard>(find.byType(PostCard))
                .map((card) => card.message.id),
          );
          if (at == position.maxScrollExtent) break;
        }
        expect(
          seen.length,
          count,
          reason: 'Rendered all publications at $width dp',
        );
        position.jumpTo(position.maxScrollExtent * .65);
        await _settle(tester);
        await save('atlas3-long-feed-$width');
      }
    }
    if (output.isNotEmpty) {
      final path = Directory(output).absolute..createSync(recursive: true);
      File.fromUri(path.uri.resolve('flutter-errors.json'))
          .writeAsStringSync(jsonEncode(revisions));
    }
    if (!before) expect(revisions, isEmpty);
  });
}
