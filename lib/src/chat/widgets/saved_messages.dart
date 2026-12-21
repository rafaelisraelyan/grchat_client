import '../publication_source.dart';

import 'package:flutter/material.dart';
import 'package:flutter_riverpod/flutter_riverpod.dart';

import '../../app/providers.dart';
import '../../app/theme.dart';
import '../../transport/client_request_id.dart';
import '../../widgets/toast.dart';
import '../chat_repository.dart';
import '../forward_access.dart';
import '../forward_draft.dart';
import '../home_state.dart';
import '../models.dart';
import 'message_list.dart';
import 'music_actions.dart';

bool isSavedScope(Scope? scope) => scope is DmScope && scope.thread.isSaved;

class SavedButton extends ConsumerStatefulWidget {
  const SavedButton({super.key, this.onReveal});
  final VoidCallback? onReveal;
  @override
  ConsumerState<SavedButton> createState() => _SavedButtonState();
}

class _SavedButtonState extends ConsumerState<SavedButton> {
  bool _opening = false;
  Future<void> _open() async {
    if (_opening) return;
    final session = ref.read(sessionProvider);
    final repo = ref.read(chatRepositoryProvider);
    final home = ref.read(homeStateProvider.notifier);
    if (isSavedScope(ref.read(homeStateProvider).scope) &&
        widget.onReveal != null) {
      widget.onReveal!();
      return;
    }
    final selection = home.selectionRevision;
    setState(() => _opening = true);
    try {
      final thread = await repo.openSaved();
      if (!mounted ||
          ref.read(sessionProvider) != session ||
          ref.read(chatRepositoryProvider) != repo ||
          home.selectionRevision != selection) {
        return;
      }
      final opened = home.selectDm(thread);
      if (mounted) widget.onReveal?.call();
      await opened;
    } catch (_) {
      if (mounted && ref.read(sessionProvider) == session) {
        Toast.error(context, 'Не удалось открыть «Избранное».');
      }
    } finally {
      if (mounted) setState(() => _opening = false);
    }
  }

  @override
  Widget build(BuildContext context) {
    if (ref
            .watch(messageFeaturesProvider)
            .asData
            ?.value
            .contains('saved_messages_v') !=
        true) {
      return const SizedBox.shrink();
    }
    final active = ref.watch(
      homeStateProvider.select(
        (h) => h.scope is DmScope && (h.scope as DmScope).thread.isSaved,
      ),
    );
    return IconButton(
      key: const ValueKey('saved.open'),
      tooltip: 'Избранное',
      style: IconButton.styleFrom(minimumSize: const Size.square(44)),
      onPressed: _opening ? null : _open,
      icon: Icon(
        active ? Icons.bookmark_rounded : Icons.bookmark_border_rounded,
        size: 21,
        color: active ? GrchatColors.of(context).accent : null,
      ),
    );
  }
}

// Owned by one session and connection. Cover the whole selection and
// preview interval in addition to the repository's durable request lease.
final _savingProvider = Provider<Set<String>>((ref) {
  ref.watch(sessionProvider);
  ref.watch(connectionProvider);
  return <String>{};
});

/// Explicit "В избранное" uses only the authenticated message reference.
/// It cannot copy bytes, a decryption result or a local metadata snapshot.
Future<void> saveMessage(
  BuildContext context,
  WidgetRef ref,
  Message m, {
  PublicationSource? publication,
  VoidCallback? onSaved,
}) async {
  final session = ref.read(sessionProvider);
  final repo = ref.read(chatRepositoryProvider);
  final connection = ref.read(connectionProvider);
  final generation = connection.socketGeneration;
  final source = ref.read(homeStateProvider).scope?.key;
  if (session == null ||
      m.isCall ||
      (source == null && publication == null) ||
      m.id.isEmpty) {
    return;
  }
  if (publication != null &&
      (!identical(publication.post, m) || !publication.valid)) {
    return;
  }
  final access = ref.read(forwardAccessProvider);
  final inProgress = ref.read(_savingProvider);
  if (!inProgress.add(m.id)) return;
  bool current() =>
      context.mounted &&
      ref.read(sessionProvider) == session &&
      ref.read(chatRepositoryProvider) == repo &&
      generation == connection.socketGeneration &&
      access == ref.read(forwardAccessProvider) &&
      publication?.valid != false &&
      ref.read(homeStateProvider).scope?.key == source;
  try {
    final saved = await repo.openSaved();
    if (!current()) return;
    final target = 'd:${saved.id}';
    if (source == target && publication == null) return;
    final allowed = await repo.previewForward(target, [m]);
    if (!current()) return;
    await repo.forwardBatch(
      target: target,
      messages: [m],
      requestId: newClientRequestId(),
      hideAuthor: !allowed,
      removeCaption: false,
      comment: '',
      directSave: true,
    );
    if (context.mounted && current()) {
      onSaved?.call();
      Toast.success(context, 'Сохранено в «Избранном»');
    }
  } catch (error) {
    if (context.mounted && current()) {
      Toast.error(
        context,
        forwardFailure(
          error,
          fallback: 'Не удалось подтвердить сохранение. Проверьте «Избранное».',
        ),
      );
    }
  } finally {
    inProgress.remove(m.id);
  }
}

enum SavedCategory {
  all('Все'),
  media('Медиа'),
  files('Файлы'),
  audio('Аудио'),
  links('Ссылки');

  const SavedCategory(this.label);
  final String label;
}

bool savedMatches(Message message, SavedCategory category, String query) {
  bool isMedia(Attachment a) =>
      a.mime.startsWith('image/') || a.mime.startsWith('video/');
  bool isAudio(Attachment a) => a.mime.startsWith('audio/');
  final matches = switch (category) {
    SavedCategory.all => true,
    SavedCategory.media => message.attachments.any(isMedia),
    SavedCategory.audio => message.attachments.any(isAudio),
    SavedCategory.files => message.attachments.any(
      (a) => !isMedia(a) && !isAudio(a),
    ),
    SavedCategory.links => RegExp(
      r'https?://',
      caseSensitive: false,
    ).hasMatch(message.text),
  };
  final term = query.trim().toLowerCase();
  return matches &&
      (term.isEmpty ||
          message.text.toLowerCase().contains(term) ||
          message.attachments.any(
            (a) => a.filename.toLowerCase().contains(term),
          ));
}

class SavedHistory extends ConsumerStatefulWidget {
  const SavedHistory({super.key, required this.data, required this.history});
  final HomeData data;
  final Widget history;
  @override
  ConsumerState<SavedHistory> createState() => _SavedHistoryState();
}

class _SavedHistoryState extends ConsumerState<SavedHistory> {
  SavedCategory _category = SavedCategory.all;
  String _query = '';
  @override
  Widget build(BuildContext context) {
    final data = widget.data;
    final filtered = _category != SavedCategory.all || _query.trim().isNotEmpty;
    final items = filtered
        ? data.messages
              .where((m) => savedMatches(m, _category, _query))
              .toList()
        : const <Message>[];
    final c = GrchatColors.of(context);
    return Column(
      children: [
        Padding(
          padding: const EdgeInsets.fromLTRB(14, 8, 14, 0),
          child: TextField(
            key: const ValueKey('saved.search'),
            onChanged: (s) => setState(() => _query = s),
            decoration: InputDecoration(
              isDense: true,
              constraints: const BoxConstraints(minHeight: 44),
              suffixIcon: _category == SavedCategory.audio
                  ? const PlayerLauncher()
                  : null,
              contentPadding: const EdgeInsets.symmetric(
                vertical: 13,
                horizontal: 12,
              ),
              prefixIcon: const Icon(Icons.search, size: 19),
              hintText: 'Поиск по тексту и именам файлов',
            ),
          ),
        ),
        SingleChildScrollView(
          scrollDirection: Axis.horizontal,
          padding: const EdgeInsets.symmetric(horizontal: 12, vertical: 6),
          child: Row(
            children: [
              for (final category in SavedCategory.values)
                Padding(
                  padding: const EdgeInsets.only(right: 6),
                  child: ChoiceChip(
                    key: ValueKey('saved.filter.${category.name}'),
                    label: Text(
                      category.label,
                      style: TextStyle(
                        color: category == _category
                            ? c.accent
                            : c.textSecondary,
                      ),
                    ),
                    visualDensity: VisualDensity.standard,
                    materialTapTargetSize: MaterialTapTargetSize.padded,
                    selected: category == _category,
                    showCheckmark: false,
                    selectedColor: c.accentMuted,
                    onSelected: (_) => setState(() => _category = category),
                  ),
                ),
            ],
          ),
        ),
        if (filtered && data.hasMore)
          TextButton.icon(
            onPressed: data.loadingOlder
                ? null
                : () => ref.read(homeStateProvider.notifier).loadOlder(),
            icon: const Icon(Icons.history, size: 16),
            label: Text(
              data.loadingOlder
                  ? 'Идёт поиск…'
                  : 'Искать в более ранних записях',
            ),
          ),
        Expanded(
          child: Stack(
            fit: StackFit.expand,
            children: [
              Offstage(offstage: filtered, child: widget.history),
              if (filtered)
                items.isEmpty
                    ? Center(
                        child: Text(
                          data.hasMore
                              ? 'Среди загруженных записей совпадений нет'
                              : 'Совпадений нет',
                          textAlign: TextAlign.center,
                        ),
                      )
                    : MessageList(
                        messages: items,
                        myId: ref.watch(sessionProvider)?.userId ?? '',
                      ),
            ],
          ),
        ),
      ],
    );
  }
}
