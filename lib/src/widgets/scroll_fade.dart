import 'package:flutter/material.dart';

/// Soften partial rows above fixed actions. Leave enough scroll padding for
/// the last row to move completely above the gradient.
class ScrollFoot extends StatelessWidget {
  const ScrollFoot({super.key, required this.child, required this.color});
  final Widget child;
  final Color color;
  @override
  Widget build(BuildContext context) => Stack(
    fit: StackFit.expand,
    children: [
      child,
      Positioned(
        left: 0,
        right: 0,
        bottom: 0,
        height: 18,
        child: IgnorePointer(
          child: DecoratedBox(
            decoration: BoxDecoration(
              gradient: LinearGradient(
                begin: Alignment.topCenter,
                end: Alignment.bottomCenter,
                colors: [color.withValues(alpha: 0), color],
              ),
            ),
          ),
        ),
      ),
    ],
  );
}
