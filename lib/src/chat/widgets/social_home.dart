import 'dart:async';

import 'package:flutter/material.dart';
import 'package:flutter_riverpod/flutter_riverpod.dart';

import '../../app/providers.dart';
import '../../app/theme.dart';
import '../../transport/client_request_id.dart';
import '../../widgets/atlas_motion.dart';
import '../../widgets/toast.dart';
import '../discovery_repository.dart';
import '../feed_density.dart';
import '../home_state.dart';
import '../models.dart';
import '../post_repository.dart';
import '../post_state.dart';
import '../publication_source.dart';
import '../social_publications.dart';
import 'atlas_unread_badge.dart';
import 'channel_feed.dart';
import 'dialogs.dart';
import 'history_motion.dart';
import 'message_context.dart';
import 'message_list.dart';
import 'post_engagement.dart';
import 'publication_preferences.dart';
import 'publication_viewport.dart';
import 'reaction_motion.dart';
import 'saved_messages.dart';
import 'social_moments_strip.dart';
import 'social_notification_center.dart';

part 'publication_feed.dart';

part 'server_social_feed.dart';
part 'social_header.dart';

class SocialHome extends ConsumerWidget {
  const SocialHome({
    super.key,
    required this.onBack,
    required this.onPost,
    this.backLabel = 'Вернуться к переписке',
    this.onSearch,
    this.onSettings,
    this.onStart,
  });
  final String backLabel;
  final VoidCallback? onSearch, onSettings, onStart;
  final VoidCallback onBack;
  final void Function(ChannelScope, String) onPost;
  @override
  Widget build(BuildContext context, WidgetRef ref) {
    final data = ref.watch(homeStateProvider.select((s) => s.myChannels));
    final channels = {for (final channel in data) channel.id: channel};
    final account = ref.watch(sessionProvider)?.userId;
    final connection = ref.watch(connectionProvider);
    final capabilities = ref.watch(discoveryCapabilitiesProvider);
    final features = ref.watch(messageFeaturesProvider);
    if (capabilities.isLoading ||
        (capabilities.value?.social == true && features.isLoading)) {
      return _SocialPage(
        header: _SocialHeader(
          home: this,
          actions: const [
            SizedBox.square(
              dimension: 20,
              child: CircularProgressIndicator(strokeWidth: 2),
            ),
          ],
        ),
        body: const SizedBox.expand(),
      );
    }
    if (capabilities.value?.social == true) {
      final flags = features.value ?? const <String>{};
      if (flags.contains('social_publications_v') ||
          flags.contains('social_notifications_v')) {
        return _PublicationFeed(
          key: ValueKey((
            ObjectKey(ref.watch(sessionProvider)),
            ObjectKey(connection),
            channels.keys.join(','),
          )),
          home: this,
          channels: channels,
        );
      }
      return _ServerSocialFeed(
        key: ValueKey((account, connection, channels.keys.join(","))),
        home: this,
        channels: channels,
      );
    }
    return _Digest(
      key: ValueKey((account, connection, channels.keys.join(','))),
      channels: channels,
      home: this,
    );
  }
}

class _Digest extends ConsumerStatefulWidget {
  const _Digest({super.key, required this.channels, required this.home});
  final Map<String, Channel> channels;
  final SocialHome home;
  @override
  ConsumerState<_Digest> createState() => _DigestState();
}

class _DigestState extends ConsumerState<_Digest> {
  final posts = <(String, String), Message>{};
  final pending = <String>[];
  final cursors = <String, String>{};
  final failed = <String>{};
  bool busy = false;
  int tab = 0;
  @override
  void initState() {
    super.initState();
    _load(refresh: true);
  }

  Future<void> _load({bool refresh = false}) async {
    if (busy) return;
    if (refresh) {
      posts.clear();
      cursors.clear();
      failed.clear();
      pending
        ..clear()
        ..addAll(widget.channels.keys);
    }
    setState(() => busy = true);
    final repo = ref.read(chatRepositoryProvider);
    final batch = pending.take(4).toList();
    pending.removeRange(0, batch.length);
    await Future.wait(
      batch.map((id) async {
        try {
          final messages = await repo.historyChannel(
            id,
            limit: 10,
            beforeId: cursors[id],
          );
          if (!mounted) return;
          for (final post in messages.where(
            (m) => m.isPost && m.channelId == id,
          )) {
            posts[(id, post.id)] = post;
          }
          if (messages.length >= 10 && messages.first.id != cursors[id]) {
            cursors[id] = messages.first.id;
            pending.add(id);
          }
        } catch (_) {
          failed.add(id);
        }
      }),
    );
    if (mounted) setState(() => busy = false);
  }

  Future<void> _open(Channel channel, String id) async {
    final callback = widget.home.onPost;
    final home = ref.read(homeStateProvider.notifier);
    await home.selectStandaloneChannel(channel);
    callback(ChannelScope(null, channel), id);
  }

  @override
  Widget build(BuildContext context) {
    final data = ref.watch(homeStateProvider);
    final colors = GrchatColors.of(context);
    final home = ref.read(homeStateProvider.notifier);
    final user = ref.watch(sessionProvider)?.userId ?? '';
    final feed = posts.values.toList()
      ..sort((a, b) => b.createdAt.compareTo(a.createdAt));
    final events = [
      for (final thread in data.dms)
        if ((data.unread['d:${thread.id}'] ?? 0) > 0)
          (
            name: thread.title(user),
            count: data.unread['d:${thread.id}']!,
            tap: () => home.selectDm(thread),
            icon: Icons.forum_outlined,
          ),
      for (final group in data.communities)
        for (final room in group.channels)
          if (room.type == 'text' && (data.unread['c:${room.id}'] ?? 0) > 0)
            (
              name: '${group.name} · ${room.name}',
              count: data.unread['c:${room.id}']!,
              tap: () => home.selectChannel(group, room),
              icon: Icons.tag,
            ),
    ];
    Widget eventList() => Column(
      crossAxisAlignment: CrossAxisAlignment.start,
      children: [
        Text('Активность', style: Theme.of(context).textTheme.titleMedium),
        const SizedBox(height: 12),
        if (events.isEmpty) ...[
          Icon(Icons.done_all_rounded, color: colors.accent),
          const SizedBox(height: 8),
          Text(
            'Вы всё прочитали',
            style: TextStyle(color: colors.textSecondary),
          ),
        ],
        for (final item in events.take(tab == 0 ? 4 : events.length))
          ListTile(
            contentPadding: EdgeInsets.zero,
            leading: Icon(item.icon, color: colors.accent),
            title: Text(
              item.name,
              maxLines: 2,
              overflow: TextOverflow.ellipsis,
            ),
            trailing: AtlasUnreadBadge.trailing(item.count),
            onTap: item.tap,
          ),
        if (tab == 0 && events.length > 4)
          TextButton(
            onPressed: () => setState(() => tab = 2),
            child: const Text('Показать все'),
          ),
      ],
    );
    return LayoutBuilder(
      builder: (context, box) {
        final split =
            box.maxWidth >= 780 &&
            MediaQuery.textScalerOf(context).scale(14) < 21 &&
            tab == 0;
        final pad = box.maxWidth > 680 ? 26.0 : 14.0;
        final digest = ListView(
          padding: EdgeInsets.fromLTRB(pad, 0, pad, pad),
          children: [
            Wrap(
              spacing: 8,
              runSpacing: 6,
              children: [
                for (final (i, label) in [
                  'Всё',
                  'Подписки',
                  'Активность',
                ].indexed)
                  ChoiceChip(
                    showCheckmark: false,
                    selected: tab == i,
                    label: Text(label),
                    onSelected: (_) => setState(() => tab = i),
                  ),
              ],
            ),
            const SizedBox(height: 20),
            if (tab == 2)
              eventList()
            else
              Row(
                crossAxisAlignment: CrossAxisAlignment.start,
                children: [
                  Expanded(
                    child: Column(
                      key: const ValueKey('social.feed'),
                      crossAxisAlignment: CrossAxisAlignment.stretch,
                      children: [
                        if (busy) const LinearProgressIndicator(),
                        if (failed.isNotEmpty)
                          TextButton.icon(
                            onPressed: () => _load(refresh: true),
                            icon: const Icon(Icons.refresh),
                            label: const Text(
                              'Часть каналов недоступна. Повторить',
                            ),
                          ),
                        if (feed.isEmpty && !busy && failed.isEmpty)
                          GrchatSurface(
                            child: Padding(
                              padding: const EdgeInsets.all(24),
                              child: Column(
                                children: [
                                  Icon(
                                    Icons.auto_stories_outlined,
                                    size: 38,
                                    color: colors.accent,
                                  ),
                                  const SizedBox(height: 16),
                                  const Text(
                                    'Здесь появятся публикации из ваших подписок',
                                  ),
                                  TextButton(
                                    onPressed: () => showQuickNav(context, ref),
                                    child: const Text('Найти канал'),
                                  ),
                                ],
                              ),
                            ),
                          ),
                        for (final post in feed)
                          Padding(
                            padding: const EdgeInsets.only(bottom: 14),
                            child: _Story(
                              channel: widget.channels[post.channelId]!,
                              post: post,
                              open: () => _open(
                                widget.channels[post.channelId]!,
                                post.id,
                              ),
                            ),
                          ),
                        if (!busy && pending.isNotEmpty)
                          OutlinedButton(
                            onPressed: _load,
                            child: const Text('Загрузить ещё'),
                          ),
                      ],
                    ),
                  ),
                  if (split) ...[
                    const SizedBox(width: 24),
                    SizedBox(width: 220, child: eventList()),
                  ],
                ],
              ),
            if (tab == 0 && !split) ...[
              const SizedBox(height: 20),
              eventList(),
            ],
          ],
        );
        return _SocialPage(
          header: _SocialHeader(
            home: widget.home,
            refresh: busy ? null : () => _load(refresh: true),
            entries: [
              (
                icon: Icons.link_rounded,
                label: 'Войти по приглашению',
                run: () => showServerDialog(context, ref, joining: true),
              ),
            ],
          ),
          body: digest,
        );
      },
    );
  }
}

class _Story extends StatelessWidget {
  const _Story({required this.channel, required this.post, required this.open});
  final Channel channel;
  final Message post;
  final VoidCallback open;
  @override
  Widget build(BuildContext context) {
    final c = GrchatColors.of(context);
    final date = DateTime.tryParse(post.createdAt)?.toLocal();
    final stamp = date == null
        ? ''
        : '${date.day} ${const ['янв', 'фев', 'мар', 'апр', 'мая', 'июн', 'июл', 'авг', 'сен', 'окт', 'ноя', 'дек'][date.month - 1]} · ${date.hour.toString().padLeft(2, '0')}:${date.minute.toString().padLeft(2, '0')}';
    final split = post.text.indexOf('\n\n');
    final headline = split > 0 && split <= 75
        ? post.text.substring(0, split)
        : '';
    final body = headline.isEmpty ? post.text : post.text.substring(split + 2);
    final picture = post.attachments
        .where((a) => a.mime.startsWith('image/') && a.sizeBytes <= 2000000)
        .firstOrNull;

    return GrchatSurface(
      color: c.surfaceElevated,
      depth: GrchatDepth.card,
      radius: 18,
      child: InkWell(
        borderRadius: BorderRadius.circular(18),
        onTap: open,
        child: Padding(
          padding: const EdgeInsets.all(18),
          child: Column(
            crossAxisAlignment: CrossAxisAlignment.start,
            children: [
              Row(
                children: [
                  CircleAvatar(
                    backgroundColor: c.accentMuted,
                    foregroundColor: c.accent,
                    child: Text(channel.name.characters.take(1).toString()),
                  ),
                  const SizedBox(width: 12),
                  Expanded(
                    child: Column(
                      crossAxisAlignment: CrossAxisAlignment.start,
                      children: [
                        Text(
                          channel.name,
                          maxLines: 1,
                          overflow: TextOverflow.ellipsis,
                          style: const TextStyle(fontWeight: FontWeight.w700),
                        ),
                        Text(
                          [
                            post.authorNick,
                            stamp,
                          ].where((s) => s.isNotEmpty).join(' · '),
                          style: TextStyle(
                            fontSize: 12,
                            color: c.textSecondary,
                          ),
                        ),
                      ],
                    ),
                  ),
                ],
              ),
              const SizedBox(height: 16),
              LayoutBuilder(
                builder: (context, box) {
                  final copy = Column(
                    crossAxisAlignment: CrossAxisAlignment.start,
                    children: [
                      if (headline.isNotEmpty) ...[
                        Text(
                          headline,
                          maxLines: 3,
                          overflow: TextOverflow.ellipsis,
                          style: const TextStyle(
                            fontWeight: FontWeight.w700,
                            fontSize: 21,
                            letterSpacing: -.35,
                          ),
                        ),
                        const SizedBox(height: 8),
                      ],
                      if (body.isNotEmpty)
                        Text(
                          body,
                          maxLines: 6,
                          overflow: TextOverflow.ellipsis,
                          style: TextStyle(
                            fontSize: 15,
                            height: 1.42,
                            color: c.textSecondary,
                          ),
                        ),
                      if (post.attachments.isNotEmpty && picture == null)
                        Text(
                          'Вложения · ${post.attachments.length}',
                          style: TextStyle(color: c.textSecondary),
                        ),
                    ],
                  );
                  if (picture == null) return copy;
                  final preview = SizedBox.square(
                    dimension: 132,
                    child: AttachmentView(attachment: picture),
                  );
                  return box.maxWidth >= 410
                      ? Row(
                          children: [
                            Expanded(child: copy),
                            const SizedBox(width: 16),
                            preview,
                          ],
                        )
                      : Column(
                          crossAxisAlignment: CrossAxisAlignment.start,
                          children: [copy, preview],
                        );
                },
              ),
              const SizedBox(height: 10),
              TextButton.icon(
                onPressed: open,
                label: const Text('Читать публикацию'),
                icon: const Icon(Icons.arrow_forward_rounded, size: 18),
                iconAlignment: IconAlignment.end,
              ),
            ],
          ),
        ),
      ),
    );
  }
}
