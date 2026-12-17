import 'package:flutter/material.dart';

import '../app/theme.dart';

const _palette = [
  0xFF365F63,
  0xFF376A53,
  0xFF925023,
  0xFF3B5E7B,
  0xFF6B4E78,
  0xFF3E655C,
  0xFF833E51,
  0xFF59665A,
];

const profileAvatars = {
  '': (Icons.person_outline, 'Инициалы'),
  'leaf': (Icons.eco_outlined, 'Лист'),
  'moon': (Icons.dark_mode_outlined, 'Луна'),
  'sun': (Icons.light_mode_outlined, 'Солнце'),
  'wave': (Icons.waves, 'Волны'),
  'star': (Icons.star_outline, 'Звезда'),
  'mountain': (Icons.landscape_outlined, 'Горы'),
};

/// Letter avatar, stable color per nick.
class Avatar extends StatelessWidget {
  const Avatar(this.nick, {super.key, this.radius = 14, this.preset});

  final String? preset;

  final String nick;
  final double radius;

  @override
  Widget build(BuildContext context) {
    final letter = nick.isEmpty ? '?' : nick.characters.first.toUpperCase();
    final image = preset == null || preset!.isEmpty
        ? null
        : profileAvatars[preset];
    return CircleAvatar(
      radius: radius,
      backgroundColor: Color(_palette[nick.hashCode.abs() % _palette.length]),
      child: image != null
          ? Icon(image.$1, size: radius, color: Colors.white)
          : Text(
              letter,
              style: TextStyle(
                fontSize: radius,
                fontWeight: FontWeight.w700,
                color: Colors.white,
              ),
            ),
    );
  }
}

class ServerTile extends StatelessWidget {
  const ServerTile(
    this.letter, {
    super.key,
    this.selected = false,
    this.broadcast = false,
  });

  final String letter;
  final bool selected;
  final bool broadcast;

  @override
  Widget build(BuildContext context) => _RailTile(
    selected: selected,
    child: broadcast
        ? const Icon(Icons.campaign_outlined, size: 22)
        : Text(
            letter,
            style: const TextStyle(fontSize: 17, fontWeight: FontWeight.w700),
          ),
  );
}

class HomeTile extends StatelessWidget {
  const HomeTile({super.key, required this.selected, required this.onTap});

  final bool selected;
  final VoidCallback onTap;

  @override
  Widget build(BuildContext context) => InkWell(
    onTap: onTap,
    borderRadius: BorderRadius.circular(12),
    child: _RailTile(
      selected: selected,
      child: const Icon(Icons.forum_outlined, size: 21),
    ),
  );
}

class _RailTile extends StatelessWidget {
  const _RailTile({required this.selected, required this.child});

  final bool selected;
  final Widget child;

  @override
  Widget build(BuildContext context) {
    final colors = GrchatColors.of(context);
    final foreground = selected ? colors.onAccent : colors.textSecondary;
    return AnimatedContainer(
      width: 44,
      height: 44,
      duration: MediaQuery.disableAnimationsOf(context)
          ? Duration.zero
          : const Duration(milliseconds: 140),
      alignment: Alignment.center,
      decoration: BoxDecoration(
        color: selected ? colors.accent : colors.surface,
        borderRadius: BorderRadius.circular(selected ? 12 : 20),
        border: Border.all(
          color: selected ? colors.accent : colors.borderSubtle,
        ),
      ),
      child: ExcludeSemantics(
        child: IconTheme.merge(
          data: IconThemeData(color: foreground),
          child: DefaultTextStyle.merge(
            style: TextStyle(color: foreground),
            child: child,
          ),
        ),
      ),
    );
  }
}

class RolePill extends StatelessWidget {
  const RolePill(this.role, {super.key});

  final String role;

  @override
  Widget build(BuildContext context) {
    return Container(
      padding: const EdgeInsets.symmetric(horizontal: 7, vertical: 2),
      decoration: BoxDecoration(
        color: Theme.of(context).colorScheme.surfaceContainerHighest
            .withValues(alpha: 0.9),
        borderRadius: BorderRadius.circular(9),
      ),
      child: Text(
        role,
        style: const TextStyle(fontSize: 10, color: Colors.grey),
      ),
    );
  }
}
