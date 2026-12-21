import 'package:riverpod/riverpod.dart';

import '../auth/auth_repository.dart';
import '../native_core/native_connection.dart';
import '../transport/grchat_connection.dart';

final connectionProvider = Provider<GrchatConnection>((ref) {
  final c = applicationConnection();
  ref.onDispose(c.dispose);
  return c;
});

final authRepositoryProvider = Provider<AuthRepository>(
  (ref) => AuthRepository(ref.watch(connectionProvider)),
);

class SessionState extends Notifier<Session?> {
  @override
  Session? build() => null;

  void set(Session? s) => state = s;
}

final sessionProvider = NotifierProvider<SessionState, Session?>(
  SessionState.new,
);

final connStatusProvider = StreamProvider<ConnStatus>((ref) {
  return ref.watch(connectionProvider).status;
});
