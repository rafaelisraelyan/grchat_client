import 'package:flutter/material.dart';

/// Keeps the name of an ordinary control without painting a hover bubble.
extension GrchatIconHints on IconButton {
  Widget get labelOnly =>
      GrchatActionLabel(label: tooltip, mergeControl: true, child: this);
  Widget get shortHint => _ShortHint(child: this);
}

extension GrchatTooltipHints on Tooltip {
  Widget get labelOnly => GrchatActionLabel(
    label: excludeFromSemantics == true
        ? null
        : message ?? richMessage?.toPlainText(),
    mergeControl: child is InkWell || child is IconButton,
    child: this,
  );
  Widget get shortHint => _ShortHint(child: this);
}

extension GrchatMenuHints<T> on PopupMenuButton<T> {
  Widget get labelOnly => Builder(
    builder: (context) => GrchatActionLabel(
      label: tooltip ?? MaterialLocalizations.of(context).showMenuTooltip,
      mergeControl: true,
      child: this,
    ),
  );
}

class GrchatActionLabel extends StatelessWidget {
  const GrchatActionLabel({
    super.key,
    required this.label,
    required this.child,
    this.mergeControl = false,
  });

  final String? label;
  final Widget child;
  final bool mergeControl;

  @override
  Widget build(BuildContext context) {
    final control = Semantics(
      tooltip: label,
      child: TooltipVisibility(visible: false, child: child),
    );
    return mergeControl ? MergeSemantics(child: control) : control;
  }
}

class _ShortHint extends StatelessWidget {
  const _ShortHint({required this.child});

  final Widget child;

  @override
  Widget build(BuildContext context) => TooltipVisibility(
    visible: true,
    child: TooltipTheme(
      data: TooltipTheme.of(context).copyWith(
        waitDuration: const Duration(milliseconds: 650),
        showDuration: const Duration(milliseconds: 1200),
        exitDuration: Duration.zero,
      ),
      child: child,
    ),
  );
}
