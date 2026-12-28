// Optional isolated Flutter raster check. This exercises the widget library,
// not the full Windows client or the GR Design owner-acceptance workflow.
import 'dart:async';
import 'dart:convert';
import 'dart:io';
import 'dart:ui' as ui;

import 'package:flutter/material.dart';
import 'package:flutter/rendering.dart';
import 'package:flutter/services.dart';
import 'package:flutter_riverpod/flutter_riverpod.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:grchat_client/src/app/providers.dart';
import 'package:grchat_client/src/app/theme.dart';
import 'package:grchat_client/src/auth/auth_repository.dart';
import 'package:grchat_client/src/chat/widgets/social_moments_strip.dart';
import 'package:grchat_client/src/transport/grchat_connection.dart';

import '../../tool/redesign_demo_data.dart';

typedef Json = Map<String, dynamic>;

class MomentWire extends DemoConnection {
  final calls = <(String, Json)>[];
  final events = StreamController<ConnStatus>.broadcast(sync: true);
  bool losePublish = false, denyRead = false, loseReply = false;
  Completer<void>? readBarrier;
  int moreAuthors = 0;
  bool removingFriend = false;

  @override
  Stream<Json> get pushes => super.pushes.map((event) {
    // Test the relationship invalidation emitted by social_decide.remove.
    if (removingFriend && event['type'] == 'moments_changed') {
      return <String, dynamic>{'type': 'social_changed', 'privacy': false};
    }
    return event;
  });

  @override
  int get socketGeneration => 1;
  @override
  Stream<ConnStatus> get status => events.stream;
  @override
  Future<Json> request(
    String type, {
    String? reqId,
    Json fields = const {},
  }) async {
    calls.add((type, fields));
    if (type == 'moment_read') {
      await readBarrier?.future;
      if (denyRead) return {'type': 'error', 'code': 'NOT_FOUND'};
    }
    final result = await super.request(type, reqId: reqId, fields: fields);
    if (type == 'moment_page' &&
        moreAuthors > 0 &&
        !fields.containsKey('profile_id')) {
      final items = (result['items'] as List).cast<Json>();
      if (items.isEmpty) return result;
      final sample = items.firstWhere((row) => row['kind'] == 'status');
      return {
        ...result,
        'items': [
          ...items,
          for (var i = 1; i <= moreAuthors; i++)
            {
              ...sample,
              'id': 'test-$i',
              'author_id': 'extra-$i',
              'nick': 'Гость $i',
            },
        ],
      };
    }
    if ((losePublish && type == 'moment_publish') ||
        (loseReply && type == 'moment_reply')) {
      throw TimeoutException('No confirmation');
    }
    return result;
  }

  List<Json> sent(String command) => [
    for (final call in calls)
      if (call.$1 == command) call.$2,
  ];

  @override
  Future<void> dispose() async {
    await events.close();
    await super.dispose();
  }
}

Finder control(String action) =>
    find.byKey(ValueKey<String>('moments.$action'));

Future<void> ready(WidgetTester tester, Finder target) async {
  for (int n = 0; n < 80; n++) {
    await tester.pump(const Duration(milliseconds: 20));
    if (target.evaluate().isNotEmpty) {
      await tester.pump(const Duration(milliseconds: 280));
      return;
    }
    // Real codecs finish outside the test's synthetic clock.
    await tester.runAsync(
      () => Future<void>.delayed(const Duration(milliseconds: 8)),
    );
  }
  expect(target, findsOneWidget);
}

Future<void> tapControl(WidgetTester tester, String action) async {
  final button = control(action);
  // Let a text field's pending caret reveal complete before scrolling a
  // different control into view. A synthetic tap must really hit its target.
  await tester.pump(const Duration(milliseconds: 220));
  await Scrollable.ensureVisible(tester.element(button), alignment: .5);
  await tester.pump();
  expect(button.hitTestable(), findsOneWidget);
  await tester.tap(button);
  await tester.pump();
  await tester.pump(const Duration(milliseconds: 350));
}

class MomentHarness {
  MomentHarness(this.tester);
  final WidgetTester tester;
  final wire = MomentWire();
  final root = GlobalKey();
  late final ProviderContainer scope;
  final image = File('tool/redesign_media/route.png').readAsBytesSync();
  Future<MomentSelection?> Function(bool)? pick;

  Future<void> mount({
    Size size = const Size(1280, 720),
    double scale = 1,
    bool dark = true,
    bool supported = true,
    bool profile = false,
    bool accessible = false,
    double keyboardHeight = 0,
    Widget Function(Widget)? wrap,
    Duration lifetime = const Duration(hours: 23, minutes: 40),
    String? font,
  }) async {
    tester.view.physicalSize = size;
    tester.view.devicePixelRatio = 1;
    addTearDown(tester.view.reset);
    if (supported) wire.enableDemoMoments(image: image, lifetime: lifetime);
    scope = ProviderContainer(
      overrides: [
        connectionProvider.overrideWithValue(wire),
        momentMediaPickerProvider.overrideWithValue(
          (allowed) async => pick?.call(allowed),
        ),
      ],
    );
    scope
        .read(sessionProvider.notifier)
        .set(
          Session(
            userId: DemoConnection.selfId,
            nick: DemoConnection.selfName,
            token: 'synthetic',
          ),
        );
    final theme = dark ? GrchatTheme.defaultTheme.darkTheme : grchatLight;
    final content = Column(
      crossAxisAlignment: CrossAxisAlignment.stretch,
      children: [
        const SocialMomentsStrip(),
        if (profile) const SocialMomentProfileStatus(userId: 'lena'),
      ],
    );
    await tester.pumpWidget(
      UncontrolledProviderScope(
        container: scope,
        child: RepaintBoundary(
          key: root,
          child: MaterialApp(
            debugShowCheckedModeBanner: false,
            theme: font == null
                ? theme
                : theme.copyWith(
                    textTheme: theme.textTheme.apply(fontFamily: font),
                    primaryTextTheme: theme.primaryTextTheme.apply(
                      fontFamily: font,
                    ),
                  ),
            builder: (_, child) => MediaQuery(
              data: MediaQueryData(
                size: size,
                viewInsets: EdgeInsets.only(bottom: keyboardHeight),
                textScaler: TextScaler.linear(scale),
                accessibleNavigation: accessible,
                disableAnimations: accessible,
              ),
              child: child!,
            ),
            home: Scaffold(body: wrap?.call(content) ?? content),
          ),
        ),
      ),
    );
    await tester.pump();
    await tester.pump(const Duration(milliseconds: 280));
    if (supported) await ready(tester, control('author.0'));
  }

  Future<void> close() async {
    await tester.pumpWidget(const SizedBox.shrink());
    scope.dispose();
    await wire.dispose();
    await tester.pump();
  }

  Future<void> openStory() async {
    await tapControl(tester, 'author.0');
    await ready(tester, control('reply'));
    expect(find.byType(RawImage), findsOneWidget);
  }

  Future<void> capture(String label, List<String> controls) async {
    await tester.pump(const Duration(milliseconds: 450));
    await tester.pump();
    final rects = <String, List<double>>{};
    for (final action in controls) {
      final rect = tester.getRect(control(action));
      rects[action] = [rect.left, rect.top, rect.width, rect.height];
    }
    final boundary =
        root.currentContext!.findRenderObject()! as RenderRepaintBoundary;
    await tester.runAsync(() async {
      final image = await boundary.toImage(pixelRatio: 1);
      try {
        final bytes = (await image.toByteData(format: ui.ImageByteFormat.png))!;
        final dir = Directory('build/moment-captures');
        await dir.create(recursive: true);
        await File('${dir.path}/$label.png').writeAsBytes(
          bytes.buffer.asUint8List(bytes.offsetInBytes, bytes.lengthInBytes),
        );
        await File('${dir.path}/$label.json').writeAsString(jsonEncode(rects));
      } finally {
        image.dispose();
      }
    });
  }
}

void main() {
  TestWidgetsFlutterBinding.ensureInitialized();
  const family = 'MomentFixture';
  setUpAll(() async {
    final font = File('C:/Windows/Fonts/segoeui.ttf');
    final bytes = await font.readAsBytes();
    await (FontLoader(
      family,
    )..addFont(Future.value(ByteData.sublistView(bytes)))).load();
    await (FontLoader(
      'MaterialIcons',
    )..addFont(rootBundle.load('fonts/MaterialIcons-Regular.otf'))).load();
  });
  for (final theme in ['light', 'dark']) {
    for (final compact in [true, false]) {
      final name = '$theme-${compact ? "compact" : "wide"}';
      testWidgets('Synthetic panel $name', (tester) async {
        final harness = MomentHarness(tester);
        if (compact) harness.wire.moreAuthors = 12;
        final restore = debugDisableShadows;
        debugDisableShadows = false;
        try {
          await harness.mount(
            size: compact ? const Size(400, 600) : const Size(1280, 720),
            scale: compact ? 2 : 1,
            dark: theme == 'dark',
            font: family,
            accessible: true,
          );
          await harness.capture('$name-strip', [
            'strip',
            'create',
            'author.0',
            if (compact) 'author.1',
          ]);
          await tapControl(tester, 'create');
          await harness.capture('$name-editor', ['editor', 'close', 'publish']);
          await tapControl(tester, 'close');
          await harness.openStory();
          await harness.capture('$name-viewer', ['viewer', 'exit', 'pause']);
        } finally {
          debugDisableShadows = restore;
          await harness.close();
        }
      });
    }
  }
}
