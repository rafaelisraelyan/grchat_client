import 'package:flutter/material.dart';
import 'package:flutter_riverpod/flutter_riverpod.dart';

import '../../widgets/action_hints.dart';
import '../../app/providers.dart';
import '../../widgets/toast.dart';
import '../models.dart';
import '../home_state.dart';
import '../post_repository.dart';

class CaptionPositionField extends StatelessWidget {
  const CaptionPositionField(this.side, this.onChanged, {super.key});
  final CaptionSide? side;
  final ValueChanged<CaptionSide?> onChanged;

  @override
  Widget build(BuildContext context) => DropdownButtonFormField<CaptionSide>(
    initialValue: side,
    isExpanded: true,
    decoration: const InputDecoration(labelText: 'Расположение подписи'),
    hint: const Text('Автоматически'),
    items: const [
      DropdownMenuItem(value: CaptionSide.above, child: Text('Сверху')),
      DropdownMenuItem(value: CaptionSide.below, child: Text('Снизу')),
    ],
    onChanged: onChanged,
  );
}

Future<DateTime?> choosePostTime(
  BuildContext context, {
  DateTime? initial,
}) async {
  final now = DateTime.now();
  final suggested = initial?.toLocal();
  final selected = suggested != null && suggested.isAfter(now)
      ? suggested
      : now.add(const Duration(hours: 1));
  final date = await showDatePicker(
    context: context,
    initialDate: selected,
    firstDate: DateTime(now.year, now.month, now.day),
    lastDate: now.add(const Duration(days: 366)),
    helpText: 'Дата публикации',
  );
  if (date == null || !context.mounted) return null;
  final time = await showTimePicker(
    context: context,
    initialTime: TimeOfDay.fromDateTime(selected),
    helpText: 'Местное время публикации',
  );
  if (time == null || !context.mounted) return null;
  final local = DateTime(
    date.year,
    date.month,
    date.day,
    time.hour,
    time.minute,
  );
  if (!local.isAfter(DateTime.now())) {
    Toast.warning(context, 'Выберите время в будущем');
    return null;
  }
  return local.toUtc();
}

class PublicationSearchDialog extends ConsumerStatefulWidget {
  const PublicationSearchDialog({super.key, required this.channelId});

  final String channelId;

  @override
  ConsumerState<PublicationSearchDialog> createState() =>
      _PublicationSearchDialogState();
}

class _PublicationSearchDialogState
    extends ConsumerState<PublicationSearchDialog> {
  final _query = TextEditingController();
  List<Message> _hits = const [];
  String? _searched;
  bool _more = false;
  bool _loading = false;
  bool _failed = false;

  @override
  void dispose() {
    _query.dispose();
    super.dispose();
  }

  Future<void> _search({bool older = false}) async {
    final text = _query.text.trim();
    if (text.isEmpty || _loading) return;
    if (older && _searched != text) return;
    setState(() {
      _loading = true;
      _failed = false;
      if (!older) {
        _hits = const [];
        _searched = text;
        _more = false;
      }
    });
    try {
      final result = await ref
          .read(postRepositoryProvider)
          .searchPosts(
            widget.channelId,
            text,
            before: older && _hits.isNotEmpty ? _hits.first.id : null,
          );
      if (!mounted) return;
      setState(() {
        _hits = [...result.posts, if (older) ..._hits];
        _more = result.hasMore;
      });
    } catch (_) {
      if (mounted) setState(() => _failed = true);
    } finally {
      if (mounted) setState(() => _loading = false);
    }
  }

  @override
  Widget build(BuildContext context) => AlertDialog(
    title: const Text('Поиск публикаций'),
    content: SizedBox(
      width: 520,
      height: 325,
      child: Column(
        children: [
          TextField(
            controller: _query,
            autofocus: true,
            maxLength: 150,
            decoration: InputDecoration(
              hintText: 'Текст публикации',
              counterText: '',
              suffixIcon: IconButton(
                tooltip: 'Найти',
                onPressed: _loading ? null : () => _search(),
                icon: const Icon(Icons.search),
              ).labelOnly,
            ),
            onSubmitted: (_) => _search(),
          ),
          if (_loading) const LinearProgressIndicator(),
          if (_failed) const Text('Не удалось получить результаты'),
          if (_searched != null && !_loading && !_failed && _hits.isEmpty)
            const Text('Публикации не найдены'),
          Expanded(
            child: ListView.builder(
              itemCount: _hits.length,
              itemBuilder: (context, index) {
                final post = _hits[_hits.length - index - 1];
                return ListTile(
                  title: Text(
                    post.text,
                    maxLines: 2,
                    overflow: TextOverflow.ellipsis,
                  ),
                  subtitle: Text(post.authorNick),
                  onTap: () => Navigator.pop(context, post),
                );
              },
            ),
          ),
          if (_more)
            TextButton(
              onPressed: _loading ? null : () => _search(older: true),
              child: const Text('Более ранние результаты'),
            ),
        ],
      ),
    ),
    actions: [
      TextButton(
        onPressed: () => Navigator.pop(context),
        child: const Text('Закрыть'),
      ),
    ],
  );
}

class PublicationQueueDialog extends ConsumerStatefulWidget {
  const PublicationQueueDialog({
    super.key,
    required this.channelId,
    required this.canManage,
  });

  final String channelId;
  final bool canManage;

  @override
  ConsumerState<PublicationQueueDialog> createState() =>
      _PublicationQueueDialogState();
}

class _PublicationQueueDialogState
    extends ConsumerState<PublicationQueueDialog> {
  late Future<List<ScheduledPost>> _posts;
  bool _busy = false;

  @override
  void initState() {
    super.initState();
    _posts = _load();
  }

  Future<List<ScheduledPost>> _load() =>
      ref.read(postRepositoryProvider).listScheduledPosts(widget.channelId);

  Future<void> _change(Future<void> Function() action) async {
    if (_busy) return;
    setState(() => _busy = true);
    try {
      await action();
      if (mounted) setState(() => _posts = _load());
    } catch (_) {
      if (mounted) Toast.error(context, 'Не удалось изменить очередь');
    } finally {
      if (mounted) setState(() => _busy = false);
    }
  }

  Future<void> _edit(ScheduledPost post) async {
    var text = post.text;
    final positionable =
        post.attachmentCount > 0 &&
        ref.read(messageFeaturesProvider).value?.contains('caption_side_v') ==
            true;
    var side = post.captionSide;
    final edited = await showDialog<String>(
      context: context,
      builder: (context) => AlertDialog(
        title: const Text('Запланированная публикация'),
        scrollable: true,
        content: Column(
          mainAxisSize: MainAxisSize.min,
          children: [
            TextFormField(
              initialValue: post.text,
              maxLength: 2000,
              minLines: 2,
              maxLines: 5,
              onChanged: (value) => text = value,
            ),
            if (positionable)
              CaptionPositionField(side, (value) => side = value),
          ],
        ),
        actions: [
          TextButton(
            onPressed: () => Navigator.pop(context),
            child: const Text('Отмена'),
          ),
          FilledButton(
            onPressed: () => Navigator.pop(context, text.trim()),
            child: const Text('Выбрать время'),
          ),
        ],
      ),
    );
    if (edited == null ||
        (edited.isEmpty && post.attachmentCount == 0) ||
        !mounted) {
      return;
    }
    final publishAt = await choosePostTime(context, initial: post.publishAt);
    if (publishAt == null || !mounted) return;
    final changed = positionable && side != post.captionSide;
    if (changed &&
        ref.read(messageFeaturesProvider).value?.contains('caption_side_v') !=
            true) {
      Toast.error(context, 'Сервер больше не поддерживает выбор подписи');
      return;
    }
    await _change(
      () => ref
          .read(postRepositoryProvider)
          .schedulePost(
            widget.channelId,
            edited,
            publishAt,
            scheduleId: post.id,
            captionSide: changed ? side : null,
            edit: true,
          ),
    );
  }

  Future<void> _cancel(ScheduledPost post) async {
    final shouldCancel = await showDialog<bool>(
      context: context,
      builder: (context) => AlertDialog(
        title: const Text('Отменить публикацию?'),
        content: Text(post.text, maxLines: 3, overflow: TextOverflow.ellipsis),
        actions: [
          TextButton(
            onPressed: () => Navigator.pop(context, false),
            child: const Text('Назад'),
          ),
          FilledButton(
            onPressed: () => Navigator.pop(context, true),
            child: const Text('Отменить'),
          ),
        ],
      ),
    );
    if (shouldCancel != true || !mounted) return;
    await _change(
      () => ref
          .read(postRepositoryProvider)
          .cancelScheduledPost(widget.channelId, post.id),
    );
  }

  @override
  Widget build(BuildContext context) {
    final account = ref.watch(sessionProvider)?.userId;
    return AlertDialog(
      title: const Text('Очередь публикаций'),
      content: SizedBox(
        width: 560,
        height: 340,
        child: FutureBuilder<List<ScheduledPost>>(
          future: _posts,
          builder: (context, snapshot) {
            if (snapshot.connectionState != ConnectionState.done) {
              return const Center(child: CircularProgressIndicator());
            }
            if (snapshot.hasError) {
              return Center(
                child: TextButton(
                  onPressed: () => setState(() => _posts = _load()),
                  child: const Text('Повторить загрузку'),
                ),
              );
            }
            final posts = snapshot.data ?? const [];
            if (posts.isEmpty) {
              return const Center(child: Text('Очередь пуста'));
            }
            return ListView.builder(
              itemCount: posts.length,
              itemBuilder: (context, index) {
                final post = posts[index];
                final local = post.publishAt.toLocal();
                final labels = MaterialLocalizations.of(context);
                final time = labels.formatTimeOfDay(
                  TimeOfDay.fromDateTime(local),
                );
                final when =
                    '${labels.formatShortDate(local)} $time${post.silent ? " · Без уведомления" : ""}';
                final status = switch (post.status) {
                  'published' => 'Опубликовано',
                  'cancelled' => 'Отменено',
                  'rejected' => 'Отклонено',
                  _ => 'Запланировано',
                };
                final canEdit =
                    post.pending &&
                    (post.authorId == account || widget.canManage);
                return ListTile(
                  title: Text(
                    post.text,
                    maxLines: 2,
                    overflow: TextOverflow.ellipsis,
                  ),
                  subtitle: Text('$when · $status'),
                  trailing: canEdit
                      ? Row(
                          mainAxisSize: MainAxisSize.min,
                          children: [
                            IconButton(
                              tooltip: 'Изменить',
                              onPressed: _busy ? null : () => _edit(post),
                              icon: const Icon(Icons.edit_outlined),
                            ).labelOnly,
                            IconButton(
                              tooltip: 'Отменить публикацию',
                              onPressed: _busy ? null : () => _cancel(post),
                              icon: const Icon(Icons.event_busy_outlined),
                            ).labelOnly,
                          ],
                        )
                      : null,
                );
              },
            );
          },
        ),
      ),
      actions: [
        TextButton(
          onPressed: () => Navigator.pop(context),
          child: const Text('Закрыть'),
        ),
      ],
    );
  }
}
