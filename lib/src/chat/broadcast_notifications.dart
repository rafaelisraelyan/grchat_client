import 'package:flutter_riverpod/flutter_riverpod.dart';
import 'package:shared_preferences/shared_preferences.dart';

typedef BroadcastNotificationScope = ({String account, String channel});

String _key(BroadcastNotificationScope scope) =>
    'broadcast.mute.v1.${scope.account}.${scope.channel}';

Future<bool> broadcastNotificationsMuted(
  BroadcastNotificationScope scope,
) async {
  final preferences = await SharedPreferences.getInstance();
  return preferences.getBool(_key(scope)) ?? false;
}

Future<void> setBroadcastNotificationsMuted(
  BroadcastNotificationScope scope,
  bool muted,
) async {
  final preferences = await SharedPreferences.getInstance();
  await preferences.setBool(_key(scope), muted);
}

final broadcastNotificationsMutedProvider = FutureProvider.autoDispose
    .family<bool, BroadcastNotificationScope>(
      (ref, scope) => broadcastNotificationsMuted(scope),
    );
