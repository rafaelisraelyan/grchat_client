import 'dart:async';

import 'package:riverpod/riverpod.dart';

import '../app/providers.dart';
import '../auth/auth_repository.dart';
import '../transport/client_request_id.dart';
import 'chat_repository.dart';
import 'forward_access.dart';
import 'home_state.dart';
import 'models.dart';

/// A transient intent belongs to this signed-in session and one destination.
/// No message body, file or comment is persisted by this provider.
class ForwardDraft {
  ForwardDraft({
    required List<Message> messages,
    required this.target,
    required this.allowAuthor,
    required this.requestId,
    this.hideAuthor = false,
    this.removeCaption = false,
    this.comment = '',
    this.sending = false,
    this.uncertain = false,
    this.submittedAnonymous,
    this.error,
  }) : messages = List.unmodifiable(messages);

  final List<Message> messages;
  final String target, requestId, comment;
  // Freeze the wire flag while the ACK is ambiguous. A privacy change may
  // redact the presentation, but a different payload must not reuse the ID.
  final bool? submittedAnonymous;
  final bool allowAuthor, hideAuthor, removeCaption, sending, uncertain;
  final String? error;
  bool get locked => sending || uncertain;
  bool get hasCaption => messages.any(
    (m) =>
        m.attachments.isNotEmpty && m.media == null && m.text.trim().isNotEmpty,
  );
  bool get anonymous => !allowAuthor || hideAuthor;

  ForwardDraft copyWith({
    List<Message>? messages,
    String? comment,
    bool? hideAuthor,
    bool? removeCaption,
    bool? sending,
    bool? uncertain,
    bool? allowAuthor,
    String? error,
  }) => ForwardDraft(
    target: target,
    messages: messages ?? this.messages,
    submittedAnonymous:
        (sending ?? this.sending) || (uncertain ?? this.uncertain)
        ? submittedAnonymous ?? anonymous
        : null,
    requestId: requestId,
    allowAuthor: allowAuthor ?? this.allowAuthor,
    hideAuthor: hideAuthor ?? this.hideAuthor,
    removeCaption: removeCaption ?? this.removeCaption,
    comment: comment ?? this.comment,
    sending: sending ?? this.sending,
    uncertain: uncertain ?? this.uncertain,
    error: error,
  );
}

String forwardSummary(Message message, {bool removeCaption = false}) {
  final files = message.attachments.map((a) => a.filename);
  return [
    ...files,
    if (files.isEmpty || !removeCaption) message.text.trim(),
  ].where((s) => s.isNotEmpty).join(' · ');
}

String forwardFailure(Object error, {String? fallback}) => switch (error) {
  GrchatException(code: 'REQUEST_CONFLICT') =>
    'Параметры пересылки изменились. Проверьте уже отправленные сообщения.',
  GrchatException(code: 'VERSION_CONFLICT') =>
    'Сообщение изменилось. Выберите его заново.',
  GrchatException(code: 'RATE_LIMITED') =>
    'Слишком много действий. Повторите чуть позже.',
  GrchatException(code: 'NOT_FOUND' || 'NO_PERMISSION' || 'NOT_MEMBER') =>
    'Сообщение или получатель больше недоступны.',
  GrchatException(code: 'QUOTA_EXCEEDED') =>
    'Не хватает места для копии. Освободите место и повторите.',
  GrchatException(code: 'BAD_MEDIA') =>
    'Сервер не может скопировать это вложение.',
  GrchatException(code: 'DUPLICATE') =>
    'Сообщение уже отправлено. Проверьте переписку.',
  GrchatException(code: 'BAD_REQUEST') =>
    'Проверьте выбранные сообщения и длину комментария.',
  GrchatException(code: 'BAD_TEXT') => 'Проверьте длину комментария.',
  GrchatException(code: 'OPERATION_LIMIT') =>
    'Проверьте незавершённые отправки.',
  _ => fallback ?? 'Не удалось подтвердить отправку. Повтор сохранит тот же номер операции.',
};

final forwardDraftsProvider =
    NotifierProvider<ForwardDrafts, Map<String, ForwardDraft>>(
      ForwardDrafts.new,
    );

class ForwardDrafts extends Notifier<Map<String, ForwardDraft>> {
  @override
  Map<String, ForwardDraft> build() {
    ref.watch(sessionProvider);
    final connection = ref.watch(connectionProvider);
    ref.listen(forwardAccessProvider, (_, _) {
      if (!ref.mounted || state.isEmpty) return;
      // Preserve the frozen operation for a safe retry. Purge any attribution
      // shown in the UI until fresh selection and server validation.
      state = {
        for (final e in state.entries)
          e.key: e.value.copyWith(
            allowAuthor: false,
            error: e.value.error,
            messages: redactForwards(e.value.messages),
          ),
      };
    });
    final events = connection.pushes.listen((event) {
      if (!ref.mounted || state.isEmpty) return;
      final type = event['type'];
      if (type == 'message_deleted' || type == 'message_edited') {
        final id = event['message_id'];
        state = {
          for (final entry in state.entries)
            if (!entry.value.messages.any((m) => m.id == id))
              entry.key: entry.value,
        };
      } else if (const {
        'member_removed',
        'member_banned',
        'community_channel_acl_changed',
        'subscription_removed',
        'role_changed',
      }.contains(type)) {
        state = const {};
      }
    });
    ref.onDispose(events.cancel);
    return const {};
  }

  void begin(ForwardDraft draft) {
    if (state.containsKey(draft.target)) {
      throw StateError('Existing forward draft');
    }
    state = {...state, draft.target: draft};
  }

  void edit(
    ForwardDraft draft, {
    String? comment,
    bool? hideAuthor,
    bool? removeCaption,
  }) {
    final current = state[draft.target];
    if (current == null ||
        current.requestId != draft.requestId ||
        current.locked) {
      return;
    }
    state = {
      ...state,
      draft.target: current.copyWith(
        comment: comment,
        hideAuthor: hideAuthor,
        removeCaption: removeCaption,
      ),
    };
  }

  void cancel(ForwardDraft draft) {
    final current = state[draft.target];
    if (current == null ||
        current.requestId != draft.requestId ||
        current.sending) {
      return;
    }
    state = {...state}..remove(draft.target);
  }

  Future<void> send(String target) async {
    final draft = state[target];
    if (draft == null ||
        draft.sending ||
        ref.read(homeStateProvider).scope?.key != target ||
        ref.read(sessionProvider) == null) {
      return;
    }
    final id = draft.requestId;
    bool current() => ref.mounted && state[target]?.requestId == id;
    state = {...state, target: draft.copyWith(sending: true)};
    try {
      if (ref
              .read(messageFeaturesProvider)
              .asData
              ?.value
              .contains('forward_privacy_v') !=
          true) {
        throw GrchatException('NO_PERMISSION');
      }
      final arrivals = ref.read(homeStateProvider.notifier).arrivals;
      final revision = arrivals.revision;
      await ref
          .read(chatRepositoryProvider)
          .forwardBatch(
            onConfirmed: (id) => arrivals.confirmed(revision, id),
            target: target,
            messages: draft.messages,
            requestId: id,
            hideAuthor: draft.submittedAnonymous ?? draft.anonymous,
            removeCaption: draft.removeCaption && draft.hasCaption,
            comment: draft.comment,
          );
      if (current()) state = {...state}..remove(target);
    } catch (error) {
      if (!current()) return;
      final rejected =
          error is GrchatException &&
          const {
            'RATE_LIMITED',
            'BAD_REQUEST',
            'BAD_TEXT',
            'BAD_MEDIA',
            'DUPLICATE',
            'QUOTA_EXCEEDED',
            'NOT_MEMBER',
            'NO_PERMISSION',
            'VERSION_CONFLICT',
            'NOT_FOUND',
            'OPERATION_LIMIT',
          }.contains(error.code);
      state = {
        ...state,
        target: state[target]!.copyWith(
          sending: false,
          uncertain: draft.uncertain || !rejected,
          error: forwardFailure(error),
        ),
      };
    } finally {
      if (ref.mounted) {
        final id = target.substring(2);
        ref.invalidate(
          pendingMessagesProvider(
            target.startsWith('d:') ? (null, id) : (id, null),
          ),
        );
      }
    }
  }
}

ForwardDraft preparedForward(
  String target,
  List<Message> messages,
  bool allowed,
) => ForwardDraft(
  target: target,
  messages: messages,
  requestId: newClientRequestId(),
  allowAuthor:
      allowed &&
      messages.every((m) => !m.action.forwarded || m.action.origin != null),
);
