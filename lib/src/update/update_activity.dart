import 'package:riverpod/riverpod.dart';

import '../app/file_activity.dart';
import '../call/call_state.dart';
import '../call/group_call.dart';
import '../media/media_capture.dart';
import '../voice/voice_state.dart';

enum RestartBlocker {
  conversation('Сначала завершите звонок или выйдите из голосовой комнаты'),
  recording('Завершите запись и отправьте или удалите черновик'),
  preview('Закройте просмотр вложения'),
  transfer('Дождитесь завершения передачи файлов');

  const RestartBlocker(this.hint);
  final String hint;
}

/// The event stream drives labels. Activation checks the synchronous value
/// again so a transfer started during the current frame cannot be missed.
final fileActivityProvider = StreamProvider<FileActivityState>((ref) {
  return windowFiles.changes;
});

RestartBlocker? restartBlocker({
  required bool conversation,
  required MediaCapturePhase capture,
  required bool hasDraft,
  required bool files,
  bool preview = false,
}) {
  if (conversation) return RestartBlocker.conversation;
  if (hasDraft ||
      (capture != MediaCapturePhase.idle &&
          capture != MediaCapturePhase.failed)) {
    return RestartBlocker.recording;
  }
  if (preview) return RestartBlocker.preview;
  if (files) return RestartBlocker.transfer;
  return null;
}

final restartActivityProvider = Provider<RestartBlocker?>((ref) {
  final conversation =
      ref.watch(callStateProvider.select((c) => c != null)) ||
      ref.watch(groupCallProvider.select((c) => c != null)) ||
      ref.watch(voiceSessionProvider.select((v) => v != null));
  final capture = ref.watch(
    mediaCaptureProvider.select(
      (c) => (c.phase, c.draft != null || c.canRestorePrevious),
    ),
  );
  ref.watch(
    fileActivityProvider.select(
      (v) => (v.value?.pending, windowFiles.previewing),
    ),
  );
  return restartBlocker(
    conversation: conversation,
    capture: capture.$1,
    hasDraft: capture.$2,
    files: windowFiles.busy,
    preview: windowFiles.previewing,
  );
});

/// Returning a callback rather than a cached state also covers transitions
/// during the same event-loop turn, before Riverpod has rebuilt listeners.
final restartGuardProvider = Provider<RestartBlocker? Function()>(
  (ref) => () {
    final capture = ref.read(mediaCaptureProvider);
    return restartBlocker(
      conversation:
          ref.read(callStateProvider) != null ||
          ref.read(groupCallProvider) != null ||
          ref.read(voiceSessionProvider) != null,
      capture: capture.phase,
      hasDraft: capture.draft != null || capture.canRestorePrevious,
      files: windowFiles.busy,
      preview: windowFiles.previewing,
    );
  },
);
