import 'package:grchat_client/src/chat/widgets/history_motion.dart';
import 'package:grchat_client/src/chat/widgets/reaction_motion.dart';
import 'package:grchat_client/src/chat/post_repository.dart';
import 'package:flutter/material.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:grchat_client/src/chat/message_arrivals.dart';
import 'package:grchat_client/src/chat/widgets/message_motion.dart';
import 'package:grchat_client/src/widgets/atlas_motion.dart';

void main() {
  setUp(() {
    TestWidgetsFlutterBinding.ensureInitialized()
        .handleAppLifecycleStateChanged(AppLifecycleState.resumed);
  });
  test('Only live, deduplicated IDs of this selection can fly', () {
    final log = MessageArrivals();
    final initial = log.revision;
    log.confirmed(initial, 'older');
    expect(log.take(visible: true), isEmpty);
    log.reset();
    log.confirmed(initial, 'stale');
    log.inserted('stale');
    expect(log.take(visible: true)['stale']?.local, isFalse);
    log.inserted('hidden');
    expect(log.take(visible: false), isEmpty);
    log.inserted('hidden');
    expect(log.take(visible: true), isEmpty);
    for (int i = 1; i <= 7; i++) {
      final id = 'm$i';
      if (i.isEven) log.confirmed(log.revision, id);
      log.inserted(id);
      log.inserted(id);
    }
    final batch = log.take(visible: true);
    expect(batch.keys, orderedEquals(['m4', 'm5', 'm6', 'm7']));
    expect(batch['m6'], (local: true, index: 2, last: true));
    expect(batch['m4'], (local: true, index: 0, last: false));
    expect(batch['m7'], (local: false, index: 3, last: false));
    expect(log.take(visible: true), isEmpty);
  });
  test('Web keyframes preserve overshoot and ease whole timelines', () {
    const stops = <(double, double)>[(0, .78), (.71, 1.018), (1, 1)];
    expect(AtlasMotion.sample(.71, stops), closeTo(1.018, .00001));
    expect(
      AtlasMotion.sample(AtlasMotion.out.transform(.71), stops),
      lessThan(1.01),
    );
    expect(AtlasMotion.touch.transform(.5), greaterThan(1));
  });
  testWidgets(
    'Send overlay is transient, does not move layout or intercept taps',
    (t) async {
      int pressed = 0;
      final log = MessageArrivals();
      final ids = ['old'];
      Widget screen({bool off = false, String scope = 's'}) => MaterialApp(
        home: MediaQuery(
          data: MediaQueryData(disableAnimations: off),
          child: Scaffold(
            body: MessageMotion(
              scope: scope,
              receipts: log,
              arrivals: log.take(visible: true),
              accent: Colors.teal,
              child: Column(
                mainAxisAlignment: MainAxisAlignment.end,
                crossAxisAlignment: CrossAxisAlignment.end,
                children: [
                  for (final id in ids)
                    ArrivalBubble(
                      id: id,
                      mine: true,
                      key: ValueKey(id),
                      child: SizedBox(
                        width: 280,
                        height: id == 'tall' ? 140 : 56,
                        child: Text(id),
                      ),
                    ),
                  SendMotionSlot(
                    child: IconButton(
                      key: const ValueKey('send'),
                      onPressed: () => pressed++,
                      icon: const Icon(Icons.send),
                    ),
                  ),
                ],
              ),
            ),
          ),
        ),
      );
      void insert(String id, {bool local = true}) {
        log.inserted(id);
        if (local) log.confirmed(log.revision, id);
        ids.add(id);
      }

      final flight = find.byKey(const ValueKey('atlas.flight'));
      await t.pumpWidget(screen());
      insert('tall');
      await t.pumpWidget(screen());
      final bounds = t.getRect(find.byKey(const ValueKey('tall')));
      await t.pump(const Duration(milliseconds: 45));
      expect(flight, findsOneWidget);
      expect(t.getRect(find.byKey(const ValueKey('tall'))), bounds);
      await t.tap(find.byKey(const ValueKey('send')));
      expect(pressed, 1);
      await t.pumpWidget(screen());
      await t.pump(const Duration(milliseconds: 210));
      expect(flight, findsNothing);
      insert('a');
      insert('b');
      await t.pumpWidget(screen());
      await t.pump(const Duration(milliseconds: 40));
      expect(flight, findsOneWidget);
      insert('c');
      await t.pumpWidget(screen());
      await t.pump(const Duration(milliseconds: 40));
      expect(flight, findsOneWidget);
      await t.pumpWidget(screen(off: true));
      expect(flight, findsNothing);
      insert('off');
      await t.pumpWidget(screen(off: true));
      await t.pump(const Duration(milliseconds: 64));
      expect(flight, findsNothing);
      insert('remote', local: false);
      await t.pumpWidget(screen());
      await t.pump(const Duration(milliseconds: 60));
      expect(flight, findsNothing);
      log.confirmed(log.revision, 'remote');
      await t.pump(const Duration(milliseconds: 20));
      expect(flight, findsOneWidget);
      await t.pump(const Duration(milliseconds: 310));
      expect(flight, findsNothing);
      // A repeated ACK cannot restart an already completed animation.
      log.confirmed(log.revision, 'remote');
      await t.pumpWidget(screen());
      await t.pump(const Duration(milliseconds: 20));
      expect(flight, findsNothing);
      insert('stale', local: false);
      await t.pumpWidget(screen());
      await t.pump(const Duration(milliseconds: 170));
      log.confirmed(log.revision, 'stale');
      await t.pump(const Duration(milliseconds: 30));
      expect(flight, findsNothing);
      ids.remove('tall');
      insert('leaving');
      await t.pumpWidget(screen());
      await t.pump(const Duration(milliseconds: 40));
      expect(flight, findsOneWidget);
      t.binding.handleAppLifecycleStateChanged(AppLifecycleState.inactive);
      await t.pump();
      expect(flight, findsNothing);
      insert('inactive');
      await t.pumpWidget(screen());
      await t.pump(const Duration(milliseconds: 40));
      expect(flight, findsNothing);
      t.binding.handleAppLifecycleStateChanged(AppLifecycleState.resumed);
      await t.pump(const Duration(milliseconds: 40));
      expect(flight, findsNothing);
      await t.pumpWidget(screen(scope: 'new'));
      await t.pumpAndSettle();
      expect(t.takeException(), isNull);
    },
  );
  testWidgets(
    'a real transition can start on the same frame the panel becomes visible',
    (t) async {
      final key = GlobalKey();
      Widget screen(bool open, {bool reduced = false}) => MaterialApp(
        home: MediaQuery(
          data: MediaQueryData(disableAnimations: reduced),
          child: TickerMode(
            enabled: open,
            child: AtlasEnter(
              trigger: open,
              onMount: false,
              enabled: open,
              ms: 215,
              offset: const Offset(24, 0),
              boundary: true,
              child: AtlasEnter(
                trigger: open,
                onMount: false,
                ms: 195,
                offset: const Offset(14, 0),
                skipDuringPanel: true,
                child: Text('pane', key: key),
              ),
            ),
          ),
        ),
      );
      final pane = find.text('pane');
      await t.pumpWidget(screen(false));
      final origin = t.getTopLeft(pane);
      final original = key.currentContext;
      await t.pumpWidget(screen(true));
      expect(t.getTopLeft(pane).dx - origin.dx, closeTo(24, .01));
      await t.pump(const Duration(milliseconds: 48));
      expect(t.getTopLeft(pane).dx - origin.dx, inExclusiveRange(0, 24));
      await t.pumpAndSettle();
      expect(t.getTopLeft(pane), origin);
      await t.pumpWidget(screen(false));
      await t.pumpWidget(screen(true, reduced: true));
      expect(t.getTopLeft(pane), origin);
      expect(key.currentContext, same(original));
    },
  );
  testWidgets(
    'Entry keeps a single child and settles when motion is disabled',
    (t) async {
      final key = GlobalKey();
      Widget screen(int version, bool disable) => MaterialApp(
        home: MediaQuery(
          data: MediaQueryData(disableAnimations: disable),
          child: AtlasEnter(
            alpha: 0,
            ms: 200,
            trigger: version,
            offset: const Offset(24, 0),
            child: Text('stable', key: key),
          ),
        ),
      );
      await t.pumpWidget(screen(1, false));
      final original = key.currentContext;
      await t.pump(const Duration(milliseconds: 50));
      expect(t.getTopLeft(find.text('stable')).dx, greaterThan(0));
      await t.pumpWidget(screen(2, false));
      await t.pumpWidget(screen(2, true));
      expect(t.getTopLeft(find.text('stable')).dx, 0);
      expect(key.currentContext, same(original));
      expect(find.text('stable'), findsOneWidget);
    },
  );
  testWidgets(
    'Each supported reaction returns to its chip and cancels on scroll, scope, disable and hide',
    (t) async {
      late BuildContext label;
      final controller = ScrollController();
      addTearDown(controller.dispose);
      Widget screen({bool off = false, String scope = 's'}) => MaterialApp(
        home: MediaQuery(
          data: MediaQueryData(disableAnimations: off),
          child: Scaffold(
            body: ReactionStage(
              scope: scope,
              child: ListView(
                controller: controller,
                children: [
                  Builder(
                    builder: (context) {
                      label = context;
                      return Wrap(
                        children: [
                          for (final r in PostReaction.values)
                            FilterChip(
                              label: ReactionLabel(
                                id: 'id',
                                choice: r,
                                count: 3,
                              ),
                              onSelected: (_) {},
                            ),
                        ],
                      );
                    },
                  ),
                  const SizedBox(height: 1800),
                ],
              ),
            ),
          ),
        ),
      );
      await t.pumpWidget(screen());
      Future<void> trigger(PostReaction r, {bool remove = false}) async {
        ReactionStage.prepare(label, 'id', r, remove: remove)?.call();
        await t.pump(); // measure the committed chip after layout
        await t.pump();
        await t.pump(const Duration(milliseconds: 90));
      }

      for (final r in PostReaction.values) {
        await trigger(r);
        expect(find.text(r.emoji), findsOneWidget);
        await t.pump(const Duration(milliseconds: 310));
        expect(t.takeException(), isNull);
        await t.pump(const Duration(milliseconds: 460));
        expect(find.text(r.emoji), findsNothing);
        expect(find.text('${r.emoji} 3'), findsOneWidget);
      }
      await trigger(PostReaction.love);
      await trigger(PostReaction.fire);
      expect(find.text('❤️'), findsNothing);
      expect(find.text('🔥'), findsOneWidget);
      controller.jumpTo(5);
      await t.pumpAndSettle();
      expect(find.text('🔥'), findsNothing);
      await trigger(PostReaction.fire, remove: true);
      await t.pump(const Duration(milliseconds: 140));
      expect(find.text('🔥'), findsNothing);
      final pending = ReactionStage.prepare(
        label,
        'id',
        PostReaction.fire,
        remove: false,
      )!;
      await t.pumpWidget(screen(scope: 'other'));
      pending();
      await t.pump();
      await t.pump(const Duration(milliseconds: 60));
      expect(find.text('🔥'), findsNothing);
      await trigger(PostReaction.fire);
      await t.pumpWidget(screen(off: true));
      await t.pump();
      expect(find.text('🔥'), findsNothing);
      expect(
        ReactionStage.prepare(label, 'id', PostReaction.like, remove: false),
        isNull,
      );
      await t.pumpWidget(screen());
      await trigger(PostReaction.fire);
      t.binding.handleAppLifecycleStateChanged(AppLifecycleState.inactive);
      await t.pump();
      expect(find.text('🔥'), findsNothing);
      expect(
        ReactionStage.prepare(label, 'id', PostReaction.like, remove: false),
        isNull,
      );
      t.binding.handleAppLifecycleStateChanged(AppLifecycleState.resumed);
      await t.pumpWidget(const SizedBox.shrink());
      expect(t.takeException(), isNull);
    },
  );
  testWidgets(
    'Committed deletion is bounded, releases its cropped image early and never reinstates a row',
    (t) async {
      final key = GlobalKey<HistoryMotionState>();
      final ids = ['one', 'two', 'three', 'four'];
      final scroll = ScrollController();
      addTearDown(scroll.dispose);
      Widget screen({bool off = false, String scope = 's'}) => MaterialApp(
        home: MediaQuery(
          data: MediaQueryData(disableAnimations: off),
          child: Scaffold(
            body: HistoryMotion(
              key: key,
              scope: scope,
              surface: Colors.black,
              accent: Colors.teal,
              ink: Colors.white,
              child: ListView(
                controller: scroll,
                children: [
                  for (final id in ids)
                    HistoryMotionRow(
                      key: ValueKey(id),
                      id: id,
                      child: SizedBox(height: 140, child: Text(id)),
                    ),
                  const SizedBox(height: 1400),
                ],
              ),
            ),
          ),
        ),
      );
      await t.pumpWidget(screen());
      final state = key.currentState!;
      state.removing({'one'});
      expect(state.imageCount, 1);
      t.binding.handleAppLifecycleStateChanged(AppLifecycleState.inactive);
      expect(state.imageCount, 0);
      t.binding.handleAppLifecycleStateChanged(AppLifecycleState.hidden);
      state.removing({'one'});
      expect(state.imageCount, 0);
      expect(state.particleCount, 0);
      t.binding.handleAppLifecycleStateChanged(AppLifecycleState.inactive);
      t.binding.handleAppLifecycleStateChanged(AppLifecycleState.resumed);
      await t.pump();
      expect(state.imageCount, 0);
      state.removing({'not-visible'});
      expect(state.particleCount, 0);
      state.removing({'one', 'two'});
      expect(state.particleCount, inInclusiveRange(1, 4600));
      expect(state.imageCount, 2);
      ids.removeRange(0, 2);
      await t.pumpWidget(screen());
      expect(find.text('two'), findsNothing);
      await t.pump(const Duration(milliseconds: 180));
      expect(state.imageCount, 2);
      await t.pump(const Duration(milliseconds: 240));
      expect(state.imageCount, 0);
      expect(state.particleCount, greaterThan(0));
      await t.pump(const Duration(milliseconds: 550));
      expect(state.particleCount, 0);
      state.removing({'three'});
      expect(state.particleCount, greaterThan(0));
      scroll.jumpTo(80);
      await t.pump();
      expect(state.imageCount, 0);
      expect(state.particleCount, 0);
      state.removing({'four'});
      await t.pumpWidget(screen(scope: 'different'));
      expect(state.particleCount, 0);
      await t.pumpWidget(screen(off: true));
      state.removing({'four'});
      expect(state.particleCount, 0);
      expect(find.text('one'), findsNothing);
      await t.pumpAndSettle();
      expect(t.takeException(), isNull);
    },
  );
}
