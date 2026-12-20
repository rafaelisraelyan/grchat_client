import 'package:riverpod/riverpod.dart';

import '../app/providers.dart';
import '../transport/grchat_connection.dart';
import 'models.dart';

Message redactForward(Message m) =>
    m.action.origin == null ? m : m.withAction(m.action.hideOrigin());

List<Message> redactForwards(List<Message> page) =>
    page.any((m) => m.action.origin != null)
    ? page.map(redactForward).toList(growable: false)
    : page;

/// Invalidates both pending profile lookups and visible profile routes.
final forwardAccessProvider = NotifierProvider<ForwardAccess, int>(
  ForwardAccess.new,
);

class ForwardAccess extends Notifier<int> {
  @override
  int build() {
    final connection = ref.watch(connectionProvider);
    final events = connection.pushes.listen((event) {
      if (ref.mounted &&
          const {
            'account_changed',
            'forward_privacy_changed',
            'social_changed',
            'member_removed',
            'member_banned',
            'community_channel_acl_changed',
            'subscription_removed',
            'role_changed',
            'channel_role_changed',
          }.contains(event['type'])) {
        state++;
      }
    });
    ref.onDispose(events.cancel);
    var generation = connection.socketGeneration;
    final status = connection.status.listen((value) {
      final current = connection.socketGeneration;
      if (ref.mounted &&
          (generation != current || value == ConnStatus.offline)) {
        generation = current;
        state++;
      }
    });
    ref.onDispose(status.cancel);
    return 0;
  }
}
