import 'dart:async';

import 'package:riverpod/riverpod.dart';

import '../../app/file_activity.dart';
import '../../app/providers.dart';
import '../../call/call_state.dart';
import '../../call/group_call.dart';
import '../../media/player/global_player.dart';
import '../../transport/grchat_connection.dart';
import '../../update/update_activity.dart';
import '../../voice/voice_state.dart';

enum ShellProcess {
  none,
  critical,
  offline,
  reconnecting,
  restored,
  call,
  player,
  files,
  notice,
}

enum ShellCall { direct, group, voice }

typedef ShellNotice = ({String message, bool critical});
typedef ShellConversation = ({ShellCall kind, String title, bool ringing});

/// Only process and system feedback belongs here. Social requests are handled
/// by the inbox. Displaying an activity never starts or stops its producer.
typedef ShellActivity = ({
  ShellProcess process,
  String label,
  ShellCall? call,
  bool hasMedia,
  int files,
});

ShellActivity selectShellActivity({
  ConnStatus? connection,
  bool restored = false,
  ShellConversation? conversation,
  bool media = false,
  FileActivityState? files,
  ShellNotice? notice,
}) {
  ShellActivity active(ShellProcess kind, String label) => (
    process: kind,
    label: label,
    call: conversation?.kind,
    hasMedia: media,
    files: files?.visible ?? 0,
  );
  if (connection == ConnStatus.offline) {
    return active(ShellProcess.offline, 'Нет соединения');
  }
  if (connection == ConnStatus.connecting) {
    return active(ShellProcess.reconnecting, 'Переподключение…');
  }
  if (notice?.critical == true) {
    return active(ShellProcess.critical, notice!.message);
  }
  if (restored) {
    return active(ShellProcess.restored, 'Соединение восстановлено');
  }
  if (conversation != null) {
    final status = conversation.ringing
        ? 'Вызов'
        : conversation.kind == ShellCall.voice
        ? 'Голосовая комната'
        : 'Звонок';
    return active(ShellProcess.call, '${conversation.title} · $status');
  }
  if (media) return active(ShellProcess.player, 'Медиаплеер');
  if (files != null && files.visible > 0) {
    final subject = files.visible > 1
        ? 'Передача файлов · ${files.visible}'
        : files.direction == FileDirection.upload
        ? 'Отправка файла'
        : 'Загрузка файла';
    return active(
      ShellProcess.files,
      files.percent == null ? subject : '$subject · ${files.percent}%',
    );
  }
  if (notice != null) return active(ShellProcess.notice, notice.message);
  return active(ShellProcess.none, '');
}

class ShellNotices extends Notifier<ShellNotice?> {
  Timer? _timer;
  @override
  ShellNotice? build() {
    ref.watch(sessionProvider.select((s) => s?.userId));
    ref.onDispose(() => _timer?.cancel());
    return null;
  }

  void show(String message, {bool critical = false}) {
    if (message.trim().isEmpty || (state?.critical == true && !critical)) {
      return;
    }
    _timer?.cancel();
    state = (message: message, critical: critical);
    _timer = Timer(Duration(seconds: critical ? 8 : 4), clear);
  }

  void clear() {
    _timer?.cancel();
    if (ref.mounted) state = null;
  }
}

final shellNoticeProvider = NotifierProvider<ShellNotices, ShellNotice?>(
  ShellNotices.new,
);

class _Recovery extends Notifier<bool> {
  Timer? _timer;
  @override
  bool build() {
    final account = ref.watch(sessionProvider.select((s) => s?.userId));
    ref.onDispose(() => _timer?.cancel());
    if (account == null) return false;
    ref.listen(connStatusProvider.select((s) => s.value), (old, next) {
      if (next == null || next == old) return;
      _timer?.cancel();
      state =
          next == ConnStatus.connected &&
          (old == ConnStatus.offline || old == ConnStatus.connecting);
      if (state) {
        _timer = Timer(const Duration(seconds: 3), () {
          if (ref.mounted) state = false;
        });
      }
    });
    return false;
  }
}

final _recovered = NotifierProvider.autoDispose<_Recovery, bool>(_Recovery.new);

final shellActivityProvider = Provider.autoDispose<ShellActivity>((ref) {
  final notice = ref.watch(shellNoticeProvider);
  final account = ref.watch(sessionProvider.select((s) => s?.userId));
  if (account == null) return selectShellActivity(notice: notice);
  final direct = ref.watch(
    callStateProvider.select(
      (call) => call == null
          ? null
          : (
              kind: ShellCall.direct,
              title: call.peerNick,
              ringing: call.phase == CallPhase.ringing,
            ),
    ),
  );
  final group = ref.watch(
    groupCallProvider.select(
      (call) => call == null
          ? null
          : (
              kind: ShellCall.group,
              title: call.title,
              ringing: call.phase == GroupPhase.ringing,
            ),
    ),
  );
  final voice = ref.watch(
    voiceSessionProvider.select(
      (room) => room == null
          ? null
          : (kind: ShellCall.voice, title: room.title, ringing: false),
    ),
  );
  final media = ref.watch(
    globalPlayerProvider.select(
      (p) => p.current != null || p.queue.isNotEmpty || p.error != null,
    ),
  );
  final files = ref.watch(fileActivityProvider).value ?? windowFiles.current;
  return selectShellActivity(
    connection: ref.watch(connStatusProvider).value,
    restored: ref.watch(_recovered),
    conversation: direct ?? group ?? voice,
    media: media,
    files: files,
    notice: notice,
  );
});
