import 'dart:async';

import 'package:flutter/material.dart';
import 'package:flutter/services.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:grchat_client/src/chat/widgets/history_motion.dart';
import 'package:grchat_client/src/desktop/motion_window.dart';
import 'package:grchat_client/src/desktop/window.dart' show isDesktop;
import 'package:window_manager/window_manager.dart';

void main() {
  testWidgets(
    'native visibility and focus authorize a null first lifecycle only together',
    (t) async {
      expect(t.binding.lifecycleState, isNull);
      const channel = MethodChannel('window_manager');
      final messenger = t.binding.defaultBinaryMessenger;
      var visible = false;
      var minimized = false;
      var focused = true;
      Completer<bool>? pending;
      final key = GlobalKey<HistoryMotionState>();
      messenger.setMockMethodCallHandler(channel, (call) async {
        switch (call.method) {
          case 'isVisible':
            return visible;
          case 'isFocused':
            return pending?.future ?? Future.value(focused);
          case 'isMinimized':
            return minimized;
        }
        throw MissingPluginException();
      });
      addTearDown(() => messenger.setMockMethodCallHandler(channel, null));
      await t.pumpWidget(
        MaterialApp(
          home: MotionWindow(
            child: HistoryMotion(
              key: key,
              scope: 'chat',
              surface: Colors.black,
              ink: Colors.white,
              accent: Colors.blue,
              child: const HistoryMotionRow(id: 'id', child: Text('visible')),
            ),
          ),
        ),
      );
      final window = t.state(find.byType(MotionWindow)) as WindowListener;
      final history = key.currentState!;
      await t.pump();
      expect(MotionWindow.active(history.context), isFalse);
      history.removing({'id'});
      expect(history.imageCount, 0);
      visible = true;
      await t.pump(const Duration(milliseconds: 200));
      await t.pump();
      expect(MotionWindow.active(history.context), isTrue);
      history.removing({'id'});
      expect(history.imageCount, 1);
      window.onWindowBlur();
      expect(history.imageCount, 0);
      expect(history.particleCount, 0);
      focused = false;
      window.onWindowRestore();
      await t.pump();
      expect(MotionWindow.active(history.context), isFalse);
      pending = Completer<bool>();
      window.onWindowFocus();
      await t.pump();
      window.onWindowMinimize();
      pending.complete(true);
      pending = null;
      await t.pump();
      expect(MotionWindow.active(history.context), isFalse);
      focused = true;
      minimized = true;
      window.onWindowFocus();
      await t.pump();
      expect(MotionWindow.active(history.context), isFalse);
      minimized = false;
      window.onWindowRestore();
      await t.pump();
      expect(MotionWindow.active(history.context), isTrue);
      history.removing({'id'});
      expect(history.imageCount, 1);
      window.onWindowClose();
      expect(history.imageCount, 0);
      t.binding.handleAppLifecycleStateChanged(AppLifecycleState.inactive);
      window.onWindowFocus();
      await t.pump();
      expect(MotionWindow.active(history.context), isFalse);
      t.binding.handleAppLifecycleStateChanged(AppLifecycleState.resumed);
      await t.pump();
      expect(MotionWindow.active(history.context), isTrue);
      await t.pumpWidget(const SizedBox.shrink());
      expect(t.takeException(), isNull);
    },
    skip: !isDesktop,
  );
}
