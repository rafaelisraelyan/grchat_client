import 'dart:typed_data';

import 'package:flutter/material.dart';
import 'package:flutter_riverpod/flutter_riverpod.dart';

import '../../widgets/avatar.dart';
import '../home_state.dart';
import '../models.dart';

final _communityAvatarProvider = FutureProvider.autoDispose
    .family<Uint8List, String>(
      (ref, id) => ref.watch(chatRepositoryProvider).communityAvatar(id),
    );

class CommunityAvatar extends ConsumerWidget {
  const CommunityAvatar(this.community, {super.key, required this.radius});

  final Community community;
  final double radius;

  @override
  Widget build(BuildContext context, WidgetRef ref) {
    final bytes = community.hasAvatar
        ? ref.watch(_communityAvatarProvider(community.id)).value
        : null;
    if (bytes == null) return Avatar(community.name, radius: radius);
    return CircleAvatar(radius: radius, foregroundImage: MemoryImage(bytes));
  }
}
