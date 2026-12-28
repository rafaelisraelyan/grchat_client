import 'package:flutter/material.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:grchat_client/src/widgets/action_hints.dart';

/// Finds an action by its accessible description, with or without a bubble.
Finder findActionHint(Pattern description, {bool skipOffstage = true}) {
  return find.byWidgetPredicate((widget) {
    final actual = switch (widget) {
      GrchatActionLabel() => widget.label,
      RawTooltip() => widget.semanticsTooltip,
      _ => null,
    };
    if (actual == null) return false;
    return description is RegExp
        ? description.hasMatch(actual)
        : description == actual;
  }, skipOffstage: skipOffstage);
}
