import 'dart:math' as math;

import 'package:flutter/material.dart';

/// Shared typography and hit targets for text rooms, voice rooms and layout
/// editing. Text metrics grow with the platform scaler, not physical pixels.
abstract final class ServerPanelStyle {
  static const heading = TextStyle(
    fontSize: 19,
    fontWeight: FontWeight.w700,
    letterSpacing: -.35,
  );
  static const management = TextStyle(
    fontSize: 13,
    fontWeight: FontWeight.w600,
  );
  static const category = 13.0;
  static const room = 15.0;
  static const participant = 13.0;
  static const roomIcon = 19.0;
  static const micIcon = 15.0;
  static const participantRadius = 11.0;

  static double roomHeight(BuildContext context) =>
      math.max(39.0, MediaQuery.textScalerOf(context).scale(room) * 1.5 + 12);
  static double categoryHeight(BuildContext context) => math.max(
    32.0,
    MediaQuery.textScalerOf(context).scale(category) * 1.5 + 10,
  );
}
