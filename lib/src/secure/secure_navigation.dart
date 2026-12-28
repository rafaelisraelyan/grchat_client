import 'dart:async';

import 'package:flutter_riverpod/flutter_riverpod.dart';

import '../app/providers.dart';
import '../chat/home_state.dart';
import 'secure_dm.dart';
import 'secure_call_hub.dart';

enum SecureEntry {
  incoming('Приглашение в секретный чат'),
  closed('Секретный чат · обмен завершён'),
  waiting('Секретный чат · ожидание'),
  registered('Секретный чат');

  const SecureEntry(this.label);
  final String label;

  static SecureEntry? fromFlags(
    Object? own,
    Object? peer, {
    Object? sealed = false,
  }) {
    if (own is! bool || peer is! bool) return null;
    if (sealed != false) return SecureEntry.closed;
    if (!own) return peer ? incoming : null;
    return peer ? registered : waiting;
  }
}

bool secureAvailable(WidgetRef ref) =>
    experimentalMlsBuild &&
    ref.watch(messageFeaturesProvider).asData?.value.contains('secure_dm_v') ==
        true;

// A route request can arrive before ChatView mounts on a narrow workspace.
// The scope and session dependencies prevent replay in a different conversation.
class SecureDestination extends Notifier<String?> {
  @override
  String? build() {
    ref.watch(sessionProvider);
    ref.watch(homeStateProvider.select((data) => data.scope?.key));
    return null;
  }

  @override
  bool updateShouldNotify(String? previous, String? next) =>
      next != null || previous != next;

  void open(String id) => state = id;
  void clear() => state = null;
}

final secureDestinationProvider = NotifierProvider<SecureDestination, String?>(
  SecureDestination.new,
);

final secureInboxProvider =
    FutureProvider.autoDispose<Map<String, SecureEntry>>((ref) async {
      if (!experimentalMlsBuild) return const {};
      final session = ref.watch(sessionProvider);
      final connection = ref.watch(connectionProvider);
      final flags = ref.watch(messageFeaturesProvider).asData?.value;
      if (session == null || flags?.contains('secure_inbox_v') != true) {
        return const {};
      }
      final generation = connection.socketGeneration;
      // Subscribe before fetching. Never invalidate an in-flight page walk:
      // coalesce every hint in it into one bounded follow-up scan.
      Timer? refresh;
      Timer? wakeup;
      var pages = 0;
      var throttled = false;
      var scanning = true;
      var pending = false;
      void schedule() {
        refresh = Timer(
          // A ten-page directory must not consume ten requests per hint.
          // Count the previous scan and never accelerate a throttled retry.
          throttled
              ? const Duration(seconds: 10)
              : Duration(
                  milliseconds: (750 * pages).clamp(pending ? 750 : 4000, 7500),
                ),
          ref.invalidateSelf,
        );
      }

      final hints = connection.pushes.listen((event) {
        if (!ref.mounted ||
            generation != connection.socketGeneration ||
            event['type'] != 'secure_inbox_changed' ||
            pending) {
          return;
        }
        pending = true;
        // A late hint must never push a pre-existing poll deadline back.
        if (!scanning && !throttled) {
          wakeup = Timer(
            Duration(milliseconds: 750 * pages),
            ref.invalidateSelf,
          );
        }
      });
      ref.onDispose(() {
        refresh?.cancel();
        wakeup?.cancel();
        unawaited(hints.cancel());
      });
      final items = <String, SecureEntry>{};
      final revisions = <String, int>{};
      String? after;
      try {
        for (var page = 0; page < 10; page++) {
          pages++;
          final response = await connection.request(
            'secure_inbox',
            fields: {'session_token': session.token, 'after_dm': ?after},
          );
          throttled = response['code'] == 'RATE_LIMITED';
          if (!ref.mounted ||
              generation != connection.socketGeneration ||
              response['type'] != 'secure_inbox') {
            return const {};
          }
          final previous = after;
          for (final item
              in (response['items'] as List).cast<Map<String, dynamic>>()) {
            final id = item['dm_id'] as String;
            final entry = SecureEntry.fromFlags(
              item['own'],
              item['peer'],
              sealed: item['sealed'],
            );
            if (entry != null) items[id] = entry;
            final latest = item['last_seq'];
            if (entry == SecureEntry.registered &&
                latest is int &&
                latest > 0) {
              revisions[id] = latest;
            }
            after = id;
          }
          if (response['has_more'] != true || previous == after) break;
        }
        if (ref.mounted &&
            flags?.contains('secure_dm_v') == true &&
            ref.read(secureCallHubProvider.exists)) {
          unawaited(ref.read(secureCallHubProvider)?.discover(revisions));
        }
        return items;
      } finally {
        if (ref.mounted) {
          scanning = false;
          schedule();
        }
      }
    });
