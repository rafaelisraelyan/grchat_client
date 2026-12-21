import 'dart:async';
import 'dart:math' as math;

import 'package:flutter/foundation.dart';
import 'package:flutter/services.dart';

import '../../app/theme.dart';

/// Insets from the Windows runner. The caption buttons stay owned by DWM.
/// Their width, unlike their absolute position, survives a resize in flight.
typedef CaptionFrame = ({double height, double reserved});
typedef CaptionRegions = ({
  double end,
  double centerStart,
  double centerEnd,
  bool dark,
  int background,
});

const systemFrame = (height: 0.0, reserved: 0.0);
const _channel = MethodChannel('grchat/window');

CaptionFrame? parseCaptionFrame(Object? response) {
  if (response is! Map ||
      response['version'] != 1 ||
      response['active'] is! bool) {
    return null;
  }
  if (response['active'] == false) return systemFrame;
  final height = response['heightDp'];
  final width = response['clientWidthDp'];
  final left = response['controlsLeftDp'];
  final right = response['controlsRightDp'];
  if (height is! num ||
      width is! num ||
      left is! num ||
      right is! num ||
      !height.isFinite ||
      !width.isFinite ||
      !left.isFinite ||
      !right.isFinite ||
      height < 35 ||
      height > 41 ||
      width <= 0 ||
      left < 0 ||
      left >= right ||
      right > width + .5) {
    return null;
  }
  return (height: height.toDouble(), reserved: (width - left).toDouble());
}

/// One controller for the window lifetime, including account changes.
/// Calls are serialized and a synchronous burst only submits the last layout.
class NativeCaption extends ValueNotifier<CaptionFrame> {
  NativeCaption({MethodChannel channel = _channel})
    : _bridge = channel,
      super(systemFrame);

  final MethodChannel _bridge;
  bool _enabled = false;
  bool _stopped = false;
  bool _installed = false;
  int _events = 0;
  CaptionRegions? _pending;
  CaptionRegions? _last;
  Future<void>? _draining;

  Future<void> start() async {
    if (_stopped || _installed) return;
    _installed = true;
    _enabled = true;
    _bridge.setMethodCallHandler(_event);
    await configure((
      end: 0,
      centerStart: 0,
      centerEnd: 0,
      dark: true,
      background: grchatDarkColors.bgApp.toARGB32(),
    ));
  }

  Future<void> _event(MethodCall call) async {
    if (call.method != 'titleBarChanged') throw MissingPluginException();
    if (!_enabled || _stopped) return;
    _events++;
    final frame = parseCaptionFrame(call.arguments);
    if (frame == null) {
      unawaited(stop());
    } else {
      value = frame;
    }
  }

  Map<String, Object> _args(CaptionRegions regions, bool enabled) => {
    'version': 1,
    'enabled': enabled,
    'heightDp': 38.0,
    'dark': regions.dark,
    'captionColor': regions.background | 0xff000000,
    'interactiveStartDp': 0.0,
    'interactiveEndDp': regions.end,
    'centerStartDp': regions.centerStart,
    'centerEndDp': regions.centerEnd,
  };

  Future<void> configure(CaptionRegions next) {
    if (!_enabled || _stopped) return Future.value();
    _pending = next;
    // Publish the in-flight future before invoking the platform. Clear it
    // inside the same async turn that observes an empty queue.
    return _draining ??= Future<void>.microtask(() async {
      try {
        await _drain();
        while (_enabled && !_stopped && _pending != null) {
          await _drain();
        }
      } finally {
        _draining = null;
      }
    });
  }

  Future<void> _drain() async {
    while (_enabled && !_stopped && _pending != null) {
      final next = _pending!;
      _pending = null;
      if (_last == next) continue;
      _last = next;
      final version = _events;
      try {
        final data = await _bridge.invokeMethod<Object?>(
          'configureTitleBar',
          _args(next, true),
        );
        // A newer event can arrive while a channel reply is queued.
        if (_stopped || version != _events) continue;
        final frame = parseCaptionFrame(data);
        if (frame == null) {
          unawaited(stop());
          return;
        }
        value = frame;
      } on MissingPluginException {
        _enabled = false;
        _detach();
      } on PlatformException {
        unawaited(stop());
      }
    }
  }

  void _detach() {
    if (!_installed) return;
    _bridge.setMethodCallHandler(null);
    _installed = false;
    if (!_stopped) value = systemFrame;
  }

  Future<void> stop() async {
    if (_stopped) return;
    _stopped = true;
    _pending = null;
    final regions = _last;
    if (value != systemFrame) value = systemFrame;
    await _draining;
    if (_enabled && regions != null) {
      _enabled = false;
      try {
        await _bridge.invokeMethod<Object?>(
          'configureTitleBar',
          _args(regions, false),
        );
      } on MissingPluginException {
        // Old runner or a window which has already closed.
      } on PlatformException {
        // The native destructor restores the frame on shutdown.
      }
    }
    _detach();
  }

  @override
  void dispose() {
    unawaited(stop());
    super.dispose();
  }
}

/// Reserve the full hover width at rest. The caption must still provide
/// drag space when a status and an available update coexist at 400 dp.
typedef CaptionLayout = ({
  double usable,
  double update,
  double centerStart,
  double centerWidth,
  bool showWordmark,
});

CaptionLayout captionLayout({
  required double width,
  required double reserved,
  required double statusWidth,
  required double updateWidth,
  double indicators = 0,
}) {
  final usable = math.max(0.0, width - reserved);
  final showWordmark = usable >= 450;
  final start = showWordmark ? 132.0 : 44.0;
  final update = updateWidth <= 0 || usable < 84
      ? 0.0
      : usable < 420 || updateWidth > usable * .36
      ? 38.0
      : updateWidth;
  final right = usable - update - indicators - 6;
  final maxStatus = math.max(0.0, right - start - 38);
  final desired = math.min(maxStatus, statusWidth);
  final actual = desired < 36 ? 0.0 : desired;
  // Typically centered across the whole visual frame. Clamp it inwards
  // only when the wordmark or the reserved end would be covered.
  final left = actual == 0
      ? 0.0
      : math.min(right - actual, math.max(start, (width - actual) / 2));
  return (
    usable: usable,
    update: update,
    centerStart: left,
    centerWidth: actual,
    showWordmark: showWordmark,
  );
}
