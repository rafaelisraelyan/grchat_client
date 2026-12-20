import 'package:window_manager/window_manager.dart';

import 'dart:io';
import 'dart:ui' as ui;
import 'dart:convert';

import 'package:flutter/material.dart';
import 'package:flutter/rendering.dart';
import 'package:flutter/gestures.dart';
import 'package:flutter_riverpod/flutter_riverpod.dart';
import 'package:shared_preferences/shared_preferences.dart';
import 'package:grchat_client/main.dart' show GrchatApp;
import 'package:grchat_client/src/app/appearance.dart';

import 'redesign_demo.dart';
import 'redesign_demo_data.dart';

Future<void> main(List<String> args) async {
  final binding = WidgetsFlutterBinding.ensureInitialized();
  await windowManager.ensureInitialized();
  await windowManager.setSize(const Size(1540, 1040));
  final dir = Directory(args.first)..createSync(recursive: true);
  final key = GlobalKey();
  final size = ValueNotifier(const Size(1440, 900));
  // Isolate synthetic captures from real accounts, as in redesign_demo.
  // ignore: invalid_use_of_visible_for_testing_member
  SharedPreferences.setMockInitialValues({
    if (args.contains('light')) AppearanceState.preferenceKey: 'light',
  });
  final data = DemoConnection();
  await data.seedMedia();
  final container = await createDemoContainer(
    data,
    preferences: await loadAppearancePreferences(),
    welcome: args.contains('login'),
  );
  runApp(
    UncontrolledProviderScope(
      container: container,
      child: ValueListenableBuilder(
        valueListenable: size,
        builder: (context, s, child) => OverflowBox(
          alignment: Alignment.topLeft,
          minWidth: s.width,
          maxWidth: s.width,
          minHeight: s.height,
          maxHeight: s.height,
          child: RepaintBoundary(
            key: key,
            child: MediaQuery(
              data: MediaQuery.of(context).copyWith(size: s),
              child: child!,
            ),
          ),
        ),
        child: const GrchatApp(enableDesktopIntegrations: false),
      ),
    ),
  );
  Future<void> wait(int ms) => Future.delayed(Duration(milliseconds: ms));
  Future<void> snap(String name, {bool graph = true}) async {
    await binding.endOfFrame;
    final root =
        key.currentContext!.findRenderObject()! as RenderRepaintBoundary;
    final image = await root.toImage();
    final bytes = await image.toByteData(format: ui.ImageByteFormat.png);
    File('${dir.path}/$name.png').writeAsBytesSync(bytes!.buffer.asUint8List());
    image.dispose();
    if (graph) {
      File('${dir.path}/$name.tree').writeAsStringSync(root.toStringDeep());
    }
  }

  void click(double x, double y) {
    final p = Offset(x, y);
    binding.handlePointerEvent(PointerDownEvent(position: p, pointer: 1));
    binding.handlePointerEvent(PointerUpEvent(position: p, pointer: 1));
  }

  await wait(2400);
  await snap('home');
  if (args.contains('manage')) {
    click(445, 78);
    await wait(700);
    await snap('serverSettings');
    for (final (name, y) in [
      ('members', 150.0),
      ('roles', 190.0),
      ('access', 230.0),
      ('invites', 270.0),
      ('audit', 310.0),
    ]) {
      click(85, y);
      await wait(650);
      await snap(name, graph: false);
    }
    exit(0);
  }
  if (args.contains('login')) {
    for (final v in [const Size(390, 844), const Size(820, 1180)]) {
      size.value = v;
      await wait(550);
      await snap('login${v.width.toInt()}', graph: false);
    }
    exit(0);
  }
  await wait(300);
  click(48, 105);
  await wait(600);
  await snap('all');
  click(52, args.contains('before') ? 858 : 850);
  await wait(800);
  await snap('create');
  if (args.contains('newServer') || args.contains('newChannel')) {
    click(args.contains('newServer') ? 900 : 540, 550);
    await wait(650);
    await snap('form');
    size.value = const Size(390, 844);
    await wait(600);
    await snap('compact');
    exit(0);
  }
  if (args.contains('extra')) {
    click(895, 340);
    await wait(600);
    await snap('group');
    click(457, 445);
    await wait(450);
    click(457, 500);
    await wait(400);
    await snap('picked');
    exit(0);
  }
  if (args.contains('find')) {
    click(540, 340);
    await wait(700);
    await snap('search');
    size.value = const Size(360, 740);
    await wait(600);
    await snap('search360');
    exit(0);
  }
  if (args.contains('motion')) {
    final timings = <List<int>>[];
    binding.addTimingsCallback((batch) {
      for (final t in batch) {
        timings.add([
          t.buildDuration.inMicroseconds,
          t.rasterDuration.inMicroseconds,
          t.totalSpan.inMicroseconds,
        ]);
      }
    });
    void hover(double x, double y) => binding.handlePointerEvent(
      PointerHoverEvent(
        position: Offset(x, y),
        kind: ui.PointerDeviceKind.mouse,
        device: 9,
      ),
    );
    binding.handlePointerEvent(
      const PointerAddedEvent(kind: ui.PointerDeviceKind.mouse, device: 9),
    );
    for (var i = 0; i < 5; i++) {
      for (final p in [
        const Offset(540, 340),
        const Offset(900, 340),
        const Offset(900, 555),
        const Offset(540, 555),
        const Offset(200, 640),
      ]) {
        hover(p.dx, p.dy);
        await wait(430);
      }
    }
    await wait(1100);
    File('${dir.path}/timings.json').writeAsStringSync(jsonEncode(timings));
    for (int i = 0; i < 100; i++) {
      final p = [
        const Offset(200, 640),
        const Offset(540, 340),
        const Offset(900, 340),
        const Offset(900, 555),
        const Offset(540, 555),
      ][i ~/ 20];
      hover(p.dx, p.dy);
      await wait(28);
      await snap('motion$i', graph: false);
    }
  }
  click(1030, 155);
  await wait(500);
  await snap('closed');
  if (args.contains('stress')) {
    final samples = <int>[];
    for (int i = 0; i < 60; i++) {
      click(214, 157);
      await wait(450);
      click(214, 480);
      await wait(450);
      click(52, 850);
      await wait(600);
      click(1030, 155);
      await wait(550);
      samples.add(ProcessInfo.currentRss);
      if (i % 10 == 9) {
        await snap('cycle${i + 1}', graph: false);
        File('${dir.path}/rss.json').writeAsStringSync(jsonEncode(samples));
      }
    }
    exit(0);
  }
  if (args.contains('tour')) {
    click(214, 157);
    await wait(800);
    await snap('chat');
    if (args.contains('profile')) {
      click(1395, 44);
      await wait(700);
      await snap('profile');
      exit(0);
    }
    click(214, 480);
    await wait(800);
    await snap('channel');
    click(435, 862);
    await wait(800);
    await snap('settings');
    if (args.contains('sections')) {
      for (final (id, y) in [
        ('account', 93),
        ('folders', 188),
        ('notifications', 285),
        ('storage', 329),
        ('system', 379),
        ('about', 426),
      ]) {
        click(205, y.toDouble());
        await wait(480);
        await snap(id, graph: false);
        if (id == 'account') {
          click(720, 164);
          await wait(400);
          await snap('privacy');
          click(1090, 164);
          await wait(400);
          await snap('devices');
        }
      }
    }
  }
  if (args.contains('resize')) {
    for (int i = 0; i <= 60; i++) {
      size.value = Size(1440.0 - 18 * i, 900 - i * 1.5);
      await wait(30);
      await snap('resize$i', graph: false);
    }
  }
  for (final s in [
    const Size(1024, 768),
    const Size(820, 1180),
    const Size(390, 844),
  ]) {
    size.value = s;
    await wait(600);
    await snap('w${s.width.toInt()}');
  }
  exit(0);
}
