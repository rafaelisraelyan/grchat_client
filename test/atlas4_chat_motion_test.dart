import 'dart:io';
import 'dart:ui' as ui;

import 'package:flutter/material.dart';
import 'package:flutter/rendering.dart';
import 'package:flutter/services.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:grchat_client/src/app/theme.dart';
import 'package:grchat_client/src/chat/home_state.dart';
import 'package:grchat_client/src/chat/widgets/chat_view.dart';
import 'package:grchat_client/src/chat/widgets/history_motion.dart';
import 'package:shared_preferences/shared_preferences.dart';

import 'profile/atlas4_scene.dart';

void main() {
  setUp(() {
    TestWidgetsFlutterBinding.ensureInitialized()
        .handleAppLifecycleStateChanged(AppLifecycleState.resumed);
  });
  testWidgets('Deleting inside a visible run keeps the other rows and avatar', (
    t,
  ) async {
    t.view.devicePixelRatio = 1;
    t.view.physicalSize = const Size(1280, 900);
    addTearDown(t.view.resetPhysicalSize);
    addTearDown(t.view.resetDevicePixelRatio);
    SharedPreferences.setMockInitialValues({});
    final app = motionContainer();
    addTearDown(app.dispose);
    await t.pumpWidget(
      motionScene(app, boundary: GlobalKey(), theme: grchatDark),
    );
    await t.pumpAndSettle();
    final home = app.read(homeStateProvider.notifier) as MotionInbox;
    home.append('middle', 'Промежуточный текст');
    home.append('last', 'Ещё одно сообщение');
    await t.pumpAndSettle();
    final stage = t.state<HistoryMotionState>(find.byType(HistoryMotion));
    final last = find.byKey(const ValueKey('last'));
    final row = find.ancestor(
      of: last,
      matching: find.byType(HistoryMotionRow),
    );
    final avatar = find.descendant(
      of: row,
      matching: find.byType(HistoryMotionAvatar),
    );
    expect(avatar, findsOneWidget);
    expect(
      find.descendant(of: row, matching: find.byKey(const ValueKey('middle'))),
      findsOneWidget,
    );
    final oldHeight = t.getSize(row).height;
    home.delete('middle');
    await t.pump();
    expect(stage.imageCount, 1);
    expect(find.byKey(const ValueKey('middle')), findsNothing);
    expect(t.getSize(row).height, lessThan(oldHeight));
    for (final ms in [80, 160, 90, 90, 100, 100, 400]) {
      await t.pump(Duration(milliseconds: ms));
      expect(last, findsOneWidget);
      expect(avatar, findsOneWidget);
      expect(t.takeException(), isNull);
    }
    expect(stage.imageCount, 0);
    expect(stage.particleCount, 0);
    expect(t.getBottomLeft(avatar).dy, closeTo(t.getBottomLeft(row).dy, .1));
    await t.pumpWidget(const SizedBox.shrink());
  });

  testWidgets(
    'Real chat tree uses one shot send, confirmed reaction and committed deletion',
    (t) async {
      t.view.devicePixelRatio = 1;
      t.view.physicalSize = const Size(1024, 664);
      addTearDown(t.view.resetPhysicalSize);
      addTearDown(t.view.resetDevicePixelRatio);
      SharedPreferences.setMockInitialValues({});
      final app = motionContainer();
      addTearDown(app.dispose);
      final frame = GlobalKey();
      const capture = String.fromEnvironment('GRCHAT_MOTION_FRAMES');
      final export = capture.isNotEmpty && Platform.isWindows;
      int count = 0;
      if (export) {
        await t.runAsync(() async {
          for (final entry in {
            'Segoe UI': 'C:/Windows/Fonts/segoeui.ttf',
            'Segoe UI Emoji': 'C:/Windows/Fonts/seguiemj.ttf',
          }.entries) {
            final loader = FontLoader(entry.key)
              ..addFont(
                File(entry.value)
                    .readAsBytes()
                    .then((data) => ByteData.sublistView(data)),
              );
            await loader.load();
          }
          await (FontLoader('MaterialIcons')
                ..addFont(rootBundle.load('fonts/MaterialIcons-Regular.otf')))
              .load();
          Directory(capture).createSync(recursive: true);
        });
      }
      final theme = export
          ? grchatDark.copyWith(
              textTheme: grchatDark.textTheme.apply(
                fontFamily: 'Segoe UI',
                fontFamilyFallback: const ['Segoe UI Emoji'],
              ),
            )
          : grchatDark;
      await t.pumpWidget(motionScene(app, boundary: frame, theme: theme));
      await t.pumpAndSettle();
      final home = app.read(homeStateProvider.notifier) as MotionInbox;
      final field = find
          .descendant(
            of: find.byType(ChatView),
            matching: find.byType(TextField),
          )
          .first;
      final flight = find.byKey(const ValueKey('atlas.flight'));
      Future<void> frames(int n) async {
        for (int i = 0; i < n; i++) {
          await t.pump(const Duration(milliseconds: 40));
          if (export) {
            final render =
                frame.currentContext!.findRenderObject()!
                    as RenderRepaintBoundary;
            await t.runAsync(() async {
              final image = await render.toImage();
              try {
                final bytes = (await image.toByteData(
                  format: ui.ImageByteFormat.png,
                ))!;
                File(
                  '$capture/frame${(count++).toString().padLeft(3, "0")}.png',
                ).writeAsBytesSync(bytes.buffer.asUint8List());
              } finally {
                image.dispose();
              }
            });
          }
        }
      }

      await t.enterText(field, 'Беру фотоаппарат!');
      await t.pumpAndSettle();
      await frames(7);
      await t.testTextInput.receiveAction(TextInputAction.send);
      await t.pump();
      await frames(2);
      expect(find.text('Беру фотоаппарат!'), findsOneWidget);
      expect(flight, findsOneWidget);
      await frames(11);
      expect(flight, findsNothing);
      home.refreshRow();
      await t.pump();
      await frames(3);
      expect(flight, findsNothing);
      await t.tap(find.text('🔥 1'));
      await t.pump();
      await t.pump();
      await frames(7);
      expect(find.text('🔥 2'), findsOneWidget);
      expect(find.text('🔥'), findsOneWidget);
      await frames(20);
      expect(find.text('🔥'), findsNothing);
      home.append('incoming', 'Отлично, до встречи!');
      await t.pump();
      await frames(3);
      expect(flight, findsNothing);
      await frames(10);
      home.delete('answer');
      await t.pump();
      final stage = t.state<HistoryMotionState>(find.byType(HistoryMotion));
      expect(stage.particleCount, inInclusiveRange(1, 4600));
      await frames(5);
      // The surviving messages have the same author. Merging their rows
      // now would lose a timestamp and paint the text under the next card.
      expect(
        find.text('В пять у набережной. Успеем увидеть закат.'),
        findsOneWidget,
      );
      expect(find.text('🔥 2'), findsOneWidget);
      await frames(23);
      expect(stage.particleCount, 0);
      expect(find.text('Давай! Встречаемся у маяка?'), findsNothing);
      home.append('remote', 'Синхронизация', synchronized: true);
      await t.pump();
      await t.pump(const Duration(milliseconds: 50));
      expect(flight, findsNothing);
      await t.pumpAndSettle();
      await t.pumpWidget(const SizedBox.shrink());
      expect(t.takeException(), isNull);
    },
  );
}
