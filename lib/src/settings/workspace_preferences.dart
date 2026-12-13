import 'package:flutter_riverpod/flutter_riverpod.dart';

import '../app/appearance.dart';

enum DiscussionPlacement { side, workspace }

final discussionPlacementProvider =
    NotifierProvider<DiscussionPlacementPreference, DiscussionPlacement>(
      DiscussionPlacementPreference.new,
    );

class DiscussionPlacementPreference extends Notifier<DiscussionPlacement> {
  static const storageKey = 'workspace.discussionPlacement';

  @override
  DiscussionPlacement build() =>
      ref.watch(appearancePreferencesProvider)?.getString(storageKey) ==
          DiscussionPlacement.workspace.name
      ? DiscussionPlacement.workspace
      : DiscussionPlacement.side;

  Future<void> select(DiscussionPlacement placement) async {
    state = placement;
    await ref
        .read(appearancePreferencesProvider)
        ?.setString(storageKey, placement.name);
  }
}
