import 'package:flutter/material.dart';
import 'package:flutter/services.dart';
import 'package:flutter_riverpod/flutter_riverpod.dart';

import '../../app/providers.dart';
import '../../app/theme.dart';
import '../../call/call_session.dart' show leaveVoice;
import '../../secure/secure_navigation.dart';
import '../../settings/settings_screen.dart';
import '../../voice/voice_state.dart';
import '../../widgets/action_hints.dart';
import '../../widgets/atlas_motion.dart';
import '../../widgets/avatar.dart';
import '../../widgets/toast.dart';
import '../community_channel_access.dart';
import '../home_state.dart';
import '../models.dart';
import '../workspace_folders.dart';
import 'atlas_unread_badge.dart';
import 'community_avatar.dart';
import 'community_channel_access_dialog.dart';
import 'community_channel_layout.dart';
import 'community_settings_dialog.dart';
import 'community_voice_access_dialog.dart';
import 'dialogs.dart';
import 'members_panel.dart';
import 'saved_messages.dart';
import 'server_panel_style.dart';
import 'sidebar_avatar.dart';
import 'workspace_folder_dialog.dart';

/// Middle column: community channels or DM list, depending on rail context.
class ContextSidebar extends ConsumerWidget {
  const ContextSidebar({
    super.key,
    this.navigation,
    this.mobile = false,
    this.onReveal,
    this.onHome,
    this.avatarsOnly = false,
    this.social = false,
    this.onGlobal,
    this.onPlaces,
    this.onClear,
    this.initialQuery = "",
    this.onQuery,
    required this.onNewDm,
    this.collapsedCategories,
  });

  final VoidCallback? onGlobal, onPlaces, onHome, onReveal;
  final Widget? navigation;
  final bool mobile, avatarsOnly;
  final bool social;
  final VoidCallback? onClear;
  final String initialQuery;
  final ValueChanged<String>? onQuery;
  final VoidCallback onNewDm;
  final Set<({String communityId, String? categoryId})>? collapsedCategories;

  @override
  Widget build(BuildContext context, WidgetRef ref) {
    final data = ref.watch(homeStateProvider);
    final st = ref.read(homeStateProvider.notifier);
    final scope = data.scope;

    final folders = ref.watch(workspaceFoldersProvider);
    final rooms = data.activeCommunityId != null;
    Widget frame(Widget content) => Material(
      color: GrchatColors.of(context).bgSidebar,
      child: LayoutBuilder(
        builder: (context, box) {
          final short = box.maxHeight < 405;
          return Column(
            crossAxisAlignment: CrossAxisAlignment.stretch,
            children: [
              Expanded(
                child: ClipRect(
                  child: AtlasEnter(
                    trigger: (folders.scopeId, data.activeCommunityId),
                    onMount: false,
                    offset: rooms ? const Offset(12, 0) : const Offset(0, 6),
                    child: content,
                  ),
                ),
              ),
              if (navigation != null && !mobile && !short) navigation!,
              if (!short || navigation == null)
                UserPanel(
                  onGlobal: rooms ? onGlobal : null,
                  onPlaces: rooms && box.maxWidth >= 306 ? onPlaces : null,
                  onHome: onHome,
                  avatarsOnly: !rooms && avatarsOnly,
                  onReveal: onReveal,
                ),
              if (navigation != null && mobile && !short) navigation!,
            ],
          );
        },
      ),
    );
    if (!rooms) {
      return frame(
        _CollectionList(
          avatarsOnly: avatarsOnly,
          showFolders: navigation != null,
          onReveal: onReveal,
          onGlobal: onGlobal,
          onPlaces: onPlaces,
          key: ValueKey(folders.scopeId),
          data: data,
          folders: folders,
          social: social,
          onClear: onClear,
          initialQuery: initialQuery,
          onQuery: onQuery,
          onNewDm: onNewDm,
        ),
      );
    }
    final found = data.communities.where((c) => c.id == data.activeCommunityId);
    final Community? comm = found.isNotEmpty ? found.first : null;
    final isManager = comm?.canManage == true;
    final voiceAccess =
        isManager &&
        ref.watch(communityVoiceAccessSupportedProvider).value == true;
    return frame(
      SizedBox(
        width: double.infinity,
        child: Material(
          color: GrchatColors.of(context).bgSidebar,
          child: Column(
            crossAxisAlignment: CrossAxisAlignment.stretch,
            children: [
              Align(
                alignment: Alignment.centerLeft,
                child: TextButton.icon(
                  onPressed: () {
                    st.browseCommunity(null);
                  },
                  icon: const Icon(Icons.arrow_back, size: 17),
                  label: Text(
                    folders.label,
                    maxLines: 1,
                    overflow: TextOverflow.ellipsis,
                  ),
                ),
              ),
              if (comm != null)
                Tooltip(
                  message: comm.name,
                  child: Padding(
                    padding: const EdgeInsets.fromLTRB(10, 4, 10, 6),
                    child: InkWell(
                      key: ValueKey(('community-heading', comm.id)),
                      borderRadius: BorderRadius.circular(GrchatRadius.row),
                      onTap: () => showCommunitySettings(
                        context,
                        community: comm,
                        membersBuilder: (_) =>
                            const MembersPanel(settings: true),
                        onCreateInvite: (dialogContext) async {
                          final selected = ref.read(homeStateProvider).scope;
                          if (selected is ChannelScope &&
                              selected.community?.id == comm.id) {
                            await showInviteDialog(dialogContext, ref);
                          }
                        },
                        onEditVoiceAccess: voiceAccess
                            ? (dialogContext, channel) =>
                                  showCommunityVoiceAccess(
                                    dialogContext,
                                    communityId: comm.id,
                                    channel: channel,
                                  )
                            : null,
                      ),
                      child: Padding(
                        padding: const EdgeInsets.symmetric(
                          horizontal: 6,
                          vertical: 6,
                        ),
                        child: Row(
                          children: [
                            CommunityAvatar(comm, radius: 16),
                            const SizedBox(width: 8),
                            Expanded(
                              child: Text(
                                comm.name,
                                maxLines: 1,
                                overflow: TextOverflow.ellipsis,
                                style: ServerPanelStyle.heading,
                              ),
                            ),
                            Icon(
                              comm.canModerate
                                  ? Icons.settings_outlined
                                  : Icons.info_outline,
                              size: 18,
                              color: GrchatColors.of(context).textSecondary,
                            ),
                          ],
                        ),
                      ),
                    ),
                  ),
                ),
              Expanded(
                child: comm == null
                    ? const SizedBox.shrink()
                    : _communityChannels(context, ref, comm, data, st, scope),
              ),
            ],
          ),
        ),
      ),
    );
  }

  Widget _communityChannels(
    BuildContext context,
    WidgetRef ref,
    Community community,
    HomeData data,
    HomeState state,
    Scope? scope,
  ) {
    Widget channelRow(Channel channel) => channel.type == 'text'
        ? ChannelTile(
            title: channel.name,
            selected: scope?.key == 'c:${channel.id}',
            onTap: () {
              if (scope?.key != 'c:${channel.id}') {
                state.selectChannel(community, channel);
              }
              onReveal?.call();
            },
            unread: data.unread['c:${channel.id}'],
          )
        : VoiceTile(
            channel: channel,
            community: community,
            members: data.members,
            onReveal: onReveal,
          );

    return CommunityChannelLayoutView(
      key: ValueKey(community.id),
      communityId: community.id,
      channels: community.channels,
      channelBuilder: channelRow,
      collapsedCategories: collapsedCategories,
      onEditChannelAccess:
          community.canManage &&
              ref.watch(communityChannelAclSupportedProvider).value == true
          ? (channel) => showCommunityChannelAccess(
              context,
              communityId: community.id,
              channel: channel,
            )
          : null,
      fallback: ListView(
        padding: const EdgeInsets.symmetric(horizontal: 8),
        children: community.channels.map(channelRow).toList(),
      ),
    );
  }
}

class ChannelTile extends StatelessWidget {
  const ChannelTile({
    super.key,
    required this.title,
    required this.selected,
    required this.onTap,
    this.unread,
  });

  final String title;
  final bool selected;
  final VoidCallback onTap;
  final int? unread;

  @override
  Widget build(BuildContext context) {
    final c = GrchatColors.of(context);
    return Semantics(
      button: true,
      selected: selected,
      excludeSemantics: true,
      label: 'Канал $title',
      value: (unread ?? 0) > 0 ? 'Непрочитанных $unread' : null,
      onTap: onTap,
      child: InkWell(
        borderRadius: BorderRadius.circular(8),
        onTap: onTap,
        child: AnimatedContainer(
          duration: MediaQuery.disableAnimationsOf(context)
              ? Duration.zero
              : const Duration(milliseconds: 150),
          height: ServerPanelStyle.roomHeight(context),
          padding: const EdgeInsets.symmetric(horizontal: 8),
          decoration: BoxDecoration(
            color: selected ? c.surfaceSelected : Colors.transparent,
            borderRadius: BorderRadius.circular(8),
          ),
          child: Row(
            children: [
              Icon(
                Icons.tag,
                size: ServerPanelStyle.roomIcon,
                color: selected ? c.textPrimary : c.textSecondary,
              ),
              const SizedBox(width: 6),
              Expanded(
                child: Text(
                  title,
                  maxLines: 1,
                  overflow: TextOverflow.ellipsis,
                  style: TextStyle(
                    color: selected ? c.textPrimary : c.textSecondary,
                    fontSize: ServerPanelStyle.room,
                    fontWeight: selected ? FontWeight.w600 : FontWeight.w400,
                  ),
                ),
              ),
              if ((unread ?? 0) > 0)
                Container(
                  width: 8,
                  height: 8,
                  decoration: BoxDecoration(
                    color: c.accent,
                    shape: BoxShape.circle,
                  ),
                ),
            ],
          ),
        ),
      ),
    );
  }
}

class VoiceTile extends ConsumerStatefulWidget {
  const VoiceTile({
    super.key,
    required this.channel,
    required this.community,
    required this.members,
    this.onReveal,
  });

  final VoidCallback? onReveal;
  final Channel channel;
  final Community? community;
  final List<Member> members;

  @override
  ConsumerState<VoiceTile> createState() => _VoiceTileState();
}

class _VoiceTileState extends ConsumerState<VoiceTile> {
  bool _hovered = false;
  bool _focused = false;

  @override
  Widget build(BuildContext context) {
    final VoiceTile(:channel, :community, :members) = widget;
    final c = GrchatColors.of(context);
    final voice = ref.watch(voiceStateProvider);
    final session = ref.watch(voiceSessionProvider);
    final sessionSt = ref.read(voiceSessionProvider.notifier);
    final homeSt = ref.read(homeStateProvider.notifier);
    final myId = ref.read(sessionProvider)?.userId ?? '';
    final joined = session?.channelId == channel.id;
    final ids = voice[channel.id] ?? const {};
    final limit = sessionSt.limits[channel.id] ?? 0;
    String nick(String id) {
      for (final m in members) {
        if (m.userId == id) return m.nick;
      }
      final peer = session != null && session.channelId == channel.id
          ? session.peers.where((p) => p.id == id)
          : const <VoicePeer>[];
      if (peer.isNotEmpty) return peer.first.nick;
      return id.length > 8 ? id.substring(0, 8) : id;
    }

    bool speaking(String id) {
      if (session == null || session.channelId != channel.id) return false;
      for (final p in session.peers) {
        if (p.id == id) return p.speaking;
      }
      return false;
    }

    VoicePeer? peerOf(String id) {
      if (session == null || session.channelId != channel.id) return null;
      for (final p in session.peers) {
        if (p.id == id) return p;
      }
      return null;
    }

    // Moderation power for this community (owner/admin/mod).
    final myRole =
        members.where((member) => member.userId == myId).firstOrNull?.role ??
        community?.role ??
        '';
    final canMod = myRole == 'owner' || myRole == 'admin' || myRole == 'mod';
    final canManage = myRole == 'owner' || myRole == 'admin';
    final voiceCommunity = community;
    final showAccess =
        voiceCommunity != null &&
        const {'owner', 'admin'}.contains(voiceCommunity.role) &&
        ref.watch(communityVoiceAccessSupportedProvider).value == true;

    return Focus(
      canRequestFocus: false,
      onFocusChange: (focused) => setState(() => _focused = focused),
      child: MouseRegion(
        onEnter: (_) => setState(() => _hovered = true),
        onExit: (_) => setState(() => _hovered = false),
        child: InkWell(
          borderRadius: BorderRadius.circular(8),
          onTap: () {
            homeSt.selectVoiceScope(community, channel);
            widget.onReveal?.call();
          },
          child: Container(
            padding: const EdgeInsets.symmetric(horizontal: 8),
            decoration: BoxDecoration(
              color: joined ? c.surfaceSelected : Colors.transparent,
              borderRadius: BorderRadius.circular(8),
            ),
            child: Column(
              crossAxisAlignment: CrossAxisAlignment.start,
              mainAxisSize: MainAxisSize.min,
              children: [
                SizedBox(
                  height: ServerPanelStyle.roomHeight(context),
                  child: Row(
                    children: [
                      Icon(
                        Icons.volume_up_outlined,
                        size: ServerPanelStyle.roomIcon,
                        color: joined ? c.textPrimary : c.textSecondary,
                      ),
                      const SizedBox(width: 6),
                      Expanded(
                        child: Text(
                          limit > 0
                              ? '${channel.name} · ${ids.length}/$limit'
                              : channel.name,
                          maxLines: 1,
                          overflow: TextOverflow.ellipsis,
                          style: TextStyle(
                            color: joined ? c.textPrimary : c.textSecondary,
                            fontSize: ServerPanelStyle.room,
                            fontWeight: joined
                                ? FontWeight.w700
                                : FontWeight.w400,
                          ),
                        ),
                      ),
                      if (canManage || showAccess)
                        Visibility(
                          visible: _hovered || _focused,
                          maintainState: true,
                          child: SizedBox(
                            height: 32,
                            child: PopupMenuButton<_VoiceRoomAction>(
                              popUpAnimationStyle: AtlasMotion.menu(context),
                              tooltip: 'Настройки голосового канала',
                              icon: const Icon(Icons.tune, size: 16),
                              padding: EdgeInsets.zero,
                              style: IconButton.styleFrom(
                                minimumSize: const Size(28, 28),
                                tapTargetSize: MaterialTapTargetSize.shrinkWrap,
                              ),
                              onSelected: (action) {
                                if (action == _VoiceRoomAction.limit) {
                                  _limitDialog(
                                    context,
                                    sessionSt,
                                    channel,
                                    limit,
                                  );
                                } else if (voiceCommunity != null) {
                                  showCommunityVoiceAccess(
                                    context,
                                    communityId: voiceCommunity.id,
                                    channel: channel,
                                  );
                                }
                              },
                              itemBuilder: (_) => [
                                if (canManage)
                                  const PopupMenuItem(
                                    value: _VoiceRoomAction.limit,
                                    child: Text('Лимит участников'),
                                  ),
                                if (showAccess)
                                  const PopupMenuItem(
                                    value: _VoiceRoomAction.access,
                                    child: Text('Доступ к голосовой комнате'),
                                  ),
                              ],
                            ).labelOnly,
                          ),
                        ),
                      if (joined)
                        Tooltip(
                          message: 'Выйти из войса',
                          child: InkWell(
                            borderRadius: BorderRadius.circular(12),
                            onTap: () async {
                              try {
                                await leaveVoice(
                                  ref.read(voiceSessionProvider.notifier),
                                  ref.read(homeStateProvider.notifier),
                                  ref.read(homeStateProvider).scope,
                                  channel.id,
                                );
                              } catch (e) {
                                if (context.mounted) {
                                  Toast.error(context, friendlyVoiceError(e));
                                }
                              }
                            },
                            child: const Padding(
                              padding: EdgeInsets.all(4),
                              child: Icon(Icons.logout, size: 14),
                            ),
                          ),
                        ).shortHint,
                    ],
                  ),
                ),
                for (final id in ids)
                  Padding(
                    padding: const EdgeInsets.only(left: 25, top: 2, bottom: 2),
                    child: _VoiceRowButton(
                      id: id,
                      nick: nick(id),
                      speaking: speaking(id),
                      peer: peerOf(id),
                      canMod: canMod,
                      onMenu: () => _peerMenu(
                        context,
                        sessionSt,
                        channel.id,
                        id,
                        nick(id),
                        peerOf(id),
                        canMod,
                        inChannel: joined,
                      ),
                    ),
                  ),
              ],
            ),
          ),
        ),
      ),
    );
  }
}

enum _VoiceRoomAction { limit, access }

/// Speaking-ring green (Discord-style): fixed hue, loudness drives opacity.
const _speakGreen = Color(0xFF57F287);

/// Roster row: avatar with a loudness-driven green ring while speaking,
/// mic-off when muted. Tappable for the peer menu
/// (local mute for everyone, server mute for moderators).
class _VoiceRowButton extends StatelessWidget {
  const _VoiceRowButton({
    required this.id,
    required this.nick,
    required this.speaking,
    required this.peer,
    required this.canMod,
    required this.onMenu,
  });

  final String id;
  final String nick;
  final bool speaking;
  final VoicePeer? peer;
  final bool canMod;
  final VoidCallback onMenu;

  @override
  Widget build(BuildContext context) {
    final self = peer?.self ?? false;
    return InkWell(
      borderRadius: BorderRadius.circular(8),
      onTap: self ? null : onMenu,
      child: _VoiceRow(
        nick: nick,
        speaking: speaking,
        muted: peer?.muted ?? true,
        serverMuted: peer?.serverMuted ?? false,
        level: peer?.audioLevel ?? 0.0,
      ),
    );
  }
}

/// Roster row: avatar with a loudness-driven green ring while speaking,
/// mic-off when muted.
class _VoiceRow extends StatelessWidget {
  const _VoiceRow({
    required this.nick,
    required this.speaking,
    required this.muted,
    this.serverMuted = false,
    this.level = 0.0,
  });

  final String nick;
  final bool speaking;
  final bool muted;
  final bool serverMuted;

  /// Mic loudness 0..1: louder = more solid green. Silent = no ring.
  final double level;

  @override
  Widget build(BuildContext context) {
    final c = GrchatColors.of(context);
    // Discord-style speaking ring: fixed 2px, only the opacity breathes
    // with the voice. Speaking always shows at least a faint ring (quiet
    // frames quantize to 0 but must not blink out); louder = more solid.
    final ring = speaking
        ? _speakGreen.withValues(alpha: 0.35 + 0.65 * level.clamp(0.0, 1.0))
        : Colors.transparent;
    return Row(
      mainAxisSize: MainAxisSize.min,
      children: [
        AnimatedContainer(
          // Appear fast (voice already audible), fade out smoothly.
          duration: MediaQuery.disableAnimationsOf(context)
              ? Duration.zero
              : Duration(milliseconds: speaking ? 120 : 250),
          padding: const EdgeInsets.all(2),
          decoration: BoxDecoration(
            shape: BoxShape.circle,
            border: Border.all(color: ring, width: 2),
          ),
          child: Avatar(nick, radius: ServerPanelStyle.participantRadius),
        ),
        const SizedBox(width: 6),
        Flexible(
          child: Text(
            nick,
            maxLines: 1,
            overflow: TextOverflow.ellipsis,
            style: TextStyle(
              fontSize: ServerPanelStyle.participant,
              color: c.textSecondary,
            ),
          ),
        ),
        if (muted) ...[const SizedBox(width: 4), _muteStatus(c)],
      ],
    );
  }

  Widget _muteStatus(GrchatColors colors) {
    final status = Tooltip(
      message: serverMuted
          ? 'Микрофон выключен модератором'
          : 'Микрофон выключен',
      child: Icon(
        Icons.mic_off,
        size: ServerPanelStyle.micIcon,
        color: serverMuted ? Colors.red : colors.textMuted,
      ),
    );
    return serverMuted ? status.shortHint : status.labelOnly;
  }
}

Future<void> _peerMenu(
  BuildContext context,
  VoiceSessionState st,
  String channelId,
  String id,
  String nick,
  VoicePeer? peer,
  bool canMod, {
  bool inChannel = true,
}) async {
  final locallyMuted = peer?.localMuted ?? false;
  final sm = peer?.serverMuted ?? false;
  final action = await showDialog<String>(
    context: context,
    builder: (ctx) => SimpleDialog(
      title: Text(nick, maxLines: 1, overflow: TextOverflow.ellipsis),
      children: [
        SimpleDialogOption(
          onPressed: () => Navigator.pop(ctx, 'local'),
          child: Text(
            locallyMuted ? 'Включить звук для себя' : 'Заглушить для себя',
          ),
        ),
        if (canMod)
          SimpleDialogOption(
            onPressed: () => Navigator.pop(ctx, 'server'),
            child: Text(
              sm ? 'Размутить (модер)' : 'Замутить (модер)',
              style: const TextStyle(color: Colors.red),
            ),
          ),
      ],
    ),
  );
  if (action == null || !context.mounted) return;
  if (action == 'local' && !inChannel) {
    // Local mute only affects what I hear in my current room.
    Toast.warning(context, 'Зайди в войс, чтобы заглушить');
    return;
  }
  try {
    final s = st;
    if (action == 'local') {
      await s.setPeerMuted(id, !locallyMuted);
    } else {
      final r = await s.serverMute(
        channelId: channelId,
        userId: id,
        muted: !sm,
      );
      if (context.mounted && r != null) Toast.show(context, r);
    }
  } catch (e) {
    if (context.mounted) Toast.error(context, friendlyVoiceError(e));
  }
}

Future<void> _limitDialog(
  BuildContext context,
  VoiceSessionState st,
  Channel channel,
  int current,
) async {
  final ctl = TextEditingController(text: current == 0 ? '' : '$current');
  final value = await showDialog<int>(
    context: context,
    builder: (ctx) => AlertDialog(
      title: Text('Лимит: ${channel.name}'),
      content: TextField(
        controller: ctl,
        keyboardType: TextInputType.number,
        autofocus: true,
        decoration: const InputDecoration(hintText: '0–99, пусто = без лимита'),
      ),
      actions: [
        TextButton(
          onPressed: () => Navigator.pop(ctx),
          child: const Text('Отмена'),
        ),
        TextButton(
          onPressed: () {
            final v = int.tryParse(ctl.text.trim());
            Navigator.pop(ctx, ctl.text.trim().isEmpty ? 0 : v);
          },
          child: const Text('Сохранить'),
        ),
      ],
    ),
  );
  if (value == null || value < 0 || value > 99) return;
  if (!context.mounted) return;
  try {
    await st.setLimit(channelId: channel.id, limit: value);
    if (context.mounted) {
      Toast.success(context, value == 0 ? 'Лимит снят' : 'Лимит: $value уч.');
    }
  } catch (e) {
    if (context.mounted) Toast.error(context, friendlyVoiceError(e));
  }
}

String dmTimeLabel(DateTime sent, DateTime now) {
  String two(int value) => value.toString().padLeft(2, '0');
  final date = sent.toLocal();
  final today = now.toLocal();
  if (DateUtils.isSameDay(date, today)) {
    return '${two(date.hour)}:${two(date.minute)}';
  }
  // Calendar days rather than 24h durations across a clock change.
  if (DateUtils.isSameDay(
    date,
    DateTime(today.year, today.month, today.day - 1),
  )) {
    return 'Вчера';
  }
  final day = '${two(date.day)}.${two(date.month)}';
  return date.year == today.year ? day : '$day.${two(date.year % 100)}';
}

enum _DmAction { pin, mute }

/// DM conversation row: avatar, name, last message, unread badge.
class DmRow extends StatelessWidget {
  const DmRow({
    super.key,
    required this.thread,
    required this.myId,
    required this.selected,
    required this.onTap,
    this.unread,
    this.avatarsOnly = false,
    this.muted = false,
    this.onPin,
    this.onMute,
  });

  final DmThread thread;
  final String myId;
  final bool selected;
  final VoidCallback onTap;
  final int? unread;
  final bool avatarsOnly;
  final bool muted;
  final VoidCallback? onPin, onMute;

  Future<void> _menu(BuildContext context, [Offset? point]) async {
    final overlay = Overlay.of(context).context.findRenderObject() as RenderBox;
    final row = context.findRenderObject() as RenderBox;
    final at = point == null
        ? row.localToGlobal(row.size.center(Offset.zero), ancestor: overlay)
        : overlay.globalToLocal(point);
    PopupMenuItem<_DmAction> item(
      _DmAction action,
      IconData icon,
      String label,
    ) => PopupMenuItem(
      value: action,
      child: Row(
        children: [
          Icon(icon, size: 19),
          const SizedBox(width: 12),
          Flexible(child: Text(label)),
        ],
      ),
    );
    final action = await showMenu<_DmAction>(
      popUpAnimationStyle: AtlasMotion.menu(context),
      context: context,
      position: RelativeRect.fromSize(at & Size.zero, overlay.size),
      semanticLabel: 'Действия с перепиской',
      items: [
        if (onPin != null)
          item(
            _DmAction.pin,
            thread.pinned ? Icons.push_pin : Icons.push_pin_outlined,
            thread.pinned ? 'Открепить чат' : 'Закрепить чат',
          ),
        if (onMute != null)
          item(
            _DmAction.mute,
            muted
                ? Icons.notifications_active_outlined
                : Icons.notifications_off_outlined,
            muted ? 'Включить уведомления' : 'Выключить уведомления',
          ),
      ],
    );
    if (!context.mounted) return;
    if (action == _DmAction.pin) onPin?.call();
    if (action == _DmAction.mute) onMute?.call();
  }

  @override
  Widget build(BuildContext context) {
    final c = GrchatColors.of(context);
    final others = thread.members.where((m) => m.userId != myId).toList();
    final name = !thread.isGroup && others.length == 1
        ? others.first.displayName ?? thread.title(myId)
        : thread.title(myId);
    final canManage = onPin != null || onMute != null;
    void menu() => _menu(context);
    Widget withMenu(Widget content) {
      if (!canManage) return content;
      return CallbackShortcuts(
        bindings: {
          const SingleActivator(LogicalKeyboardKey.f10, shift: true): menu,
          const SingleActivator(LogicalKeyboardKey.contextMenu): menu,
        },
        child: GestureDetector(
          onSecondaryTapUp: (details) => _menu(context, details.globalPosition),
          child: content,
        ),
      );
    }

    if (avatarsOnly) {
      return withMenu(
        SidebarAvatar(
          name: name,
          unread: unread ?? 0,
          muted: muted,
          selected: selected,
          onTap: onTap,
          onLongPress: canManage ? menu : null,
          avatar: thread.isGroup
              ? _GroupAvatar(members: others)
              : others.isEmpty
              ? Icon(Icons.bookmark_border_rounded, color: c.accent)
              : Avatar(
                  others.first.nick,
                  preset: others.first.avatar,
                  radius: 22,
                ),
        ),
      );
    }
    final hasUnread = (unread ?? 0) > 0;
    final stamp = thread.lastAt == null
        ? null
        : dmTimeLabel(thread.lastAt!, DateTime.now());
    final showStatus = muted || thread.pinned || stamp != null;
    final preview =
        thread.preview(myId) ??
        (thread.isGroup
            ? 'Участников: ${thread.members.length}'
            : others.isEmpty
            ? 'Личные заметки'
            : '@${others.first.nick}');
    final content = Semantics(
      button: true,
      selected: selected,
      excludeSemantics: true,
      label: [
        name,
        if (thread.pinned) 'закреплён',
        if (muted) 'уведомления выключены',
        if (hasUnread) 'непрочитанных: $unread',
        ?stamp,
        preview,
      ].join(', '),
      onTap: onTap,
      onLongPress: canManage ? menu : null,
      child: AtlasInteraction(
        child: InkWell(
          borderRadius: BorderRadius.circular(14),
          onTap: onTap,
          onLongPress: canManage ? menu : null,
          child: AnimatedContainer(
            duration: AtlasMotion.duration(context, 150),
            curve: AtlasMotion.ease,
            padding: const EdgeInsets.symmetric(horizontal: 12, vertical: 10),
            decoration: BoxDecoration(
              color: selected ? c.surfaceSelected : Colors.transparent,
              borderRadius: BorderRadius.circular(14),
            ),
            child: Row(
              children: [
                AtlasPart(
                  scale: 1.045,
                  press: .955,
                  child: thread.isGroup
                      ? _GroupAvatar(members: others)
                      : others.isEmpty
                      ? CircleAvatar(
                          radius: 22,
                          backgroundColor: c.accentMuted,
                          child: Icon(
                            Icons.bookmark_border_rounded,
                            color: c.accent,
                          ),
                        )
                      : Consumer(
                          builder: (context, ref, _) {
                            final peer = others.first;
                            final online = ref.watch(
                              homeStateProvider.select(
                                (state) =>
                                    state.presence[peer.userId]?.online == true,
                              ),
                            );
                            return Stack(
                              children: [
                                Avatar(
                                  peer.nick,
                                  preset: peer.avatar,
                                  radius: 22,
                                ),
                                if (online)
                                  Positioned(
                                    right: 0,
                                    bottom: 0,
                                    child: Container(
                                      width: 12,
                                      height: 12,
                                      decoration: BoxDecoration(
                                        shape: BoxShape.circle,
                                        color: c.online,
                                        border: Border.all(
                                          width: 2,
                                          color: selected
                                              ? c.surfaceSelected
                                              : c.bgSidebar,
                                        ),
                                      ),
                                    ),
                                  ),
                              ],
                            );
                          },
                        ),
                ),
                const SizedBox(width: 8),
                Expanded(
                  child: AtlasPart(
                    offset: const Offset(3, 0),
                    ms: 200,
                    child: Column(
                      crossAxisAlignment: CrossAxisAlignment.start,
                      mainAxisSize: MainAxisSize.min,
                      children: [
                        Text(
                          name,
                          maxLines: 1,
                          overflow: TextOverflow.ellipsis,
                          style: TextStyle(
                            fontSize: 16,
                            fontWeight: hasUnread || selected
                                ? FontWeight.w700
                                : FontWeight.w600,
                            color: hasUnread || selected
                                ? c.textPrimary
                                : c.textSecondary,
                          ),
                        ),
                        Text(
                          preview,
                          maxLines: 1,
                          overflow: TextOverflow.ellipsis,
                          style: TextStyle(fontSize: 14, color: c.textMuted),
                        ),
                      ],
                    ),
                  ),
                ),
                if (showStatus || hasUnread)
                  Column(
                    mainAxisSize: MainAxisSize.min,
                    crossAxisAlignment: CrossAxisAlignment.end,
                    children: [
                      if (stamp != null)
                        Text(
                          stamp,
                          style: TextStyle(
                            fontSize: 12,
                            color: selected ? c.accent : c.textMuted,
                          ),
                        ),
                      Row(
                        mainAxisSize: MainAxisSize.min,
                        children: [
                          if (thread.pinned)
                            Icon(
                              Icons.push_pin_outlined,
                              size: 15,
                              color: c.textMuted,
                            ),
                          if (muted)
                            Icon(
                              Icons.notifications_off_outlined,
                              size: 15,
                              color: c.textMuted,
                            ),
                          if (hasUnread && (muted || thread.pinned))
                            const SizedBox(width: 4),
                          if (hasUnread)
                            Container(
                              padding: const EdgeInsets.symmetric(
                                horizontal: 7,
                                vertical: 2,
                              ),
                              decoration: BoxDecoration(
                                color: muted ? c.textMuted : c.accent,
                                borderRadius: BorderRadius.circular(10),
                              ),
                              child: Text(
                                AtlasUnreadBadge.label(unread!),
                                style: TextStyle(
                                  fontSize: 11,
                                  color: c.onAccent,
                                ),
                              ),
                            ),
                        ],
                      ),
                    ],
                  ),
              ],
            ),
          ),
        ),
      ),
    );
    return withMenu(content);
  }
}

class _GroupAvatar extends StatelessWidget {
  const _GroupAvatar({required this.members});

  final List<DmMember> members;

  @override
  Widget build(BuildContext context) {
    if (members.isEmpty) return const Avatar('?', radius: 22);
    if (members.length == 1) return Avatar(members.first.nick, radius: 22);
    return SizedBox(
      width: 44,
      height: 44,
      child: Stack(
        children: [
          Positioned(
            left: 0,
            top: 0,
            child: Avatar(members[0].nick, radius: 15),
          ),
          Positioned(
            right: 0,
            bottom: 0,
            child: Avatar(
              members.length > 1 ? members[1].nick : members[0].nick,
              radius: 15,
            ),
          ),
        ],
      ),
    );
  }
}

/// Bottom of the sidebar: me + settings. Theme/logout live in Settings.
class UserPanel extends ConsumerWidget {
  const UserPanel({
    super.key,
    this.onGlobal,
    this.onPlaces,
    this.onHome,
    this.onReveal,
    this.avatarsOnly = false,
  });
  final VoidCallback? onGlobal, onPlaces, onHome, onReveal;
  final bool avatarsOnly;

  @override
  Widget build(BuildContext context, WidgetRef ref) {
    final s = ref.watch(sessionProvider);
    final colors = GrchatColors.of(context);
    void openSettings() => Navigator.push(
      context,
      MaterialPageRoute(builder: (_) => const SettingsScreen()),
    );
    final settings = IconButton(
      tooltip: 'Настройки',
      style: IconButton.styleFrom(minimumSize: const Size.square(44)),
      icon: const Icon(Icons.settings_outlined, size: 21),
      onPressed: openSettings,
    ).labelOnly;
    final saved = SavedButton(onReveal: onReveal);
    if (avatarsOnly) {
      return Column(
        children: [
          saved,
          IconButton(
            tooltip: 'Мой профиль',
            onPressed: () => Navigator.push(
              context,
              MaterialPageRoute(builder: (_) => const SettingsScreen.account()),
            ),
            icon: Avatar(s?.nick ?? '?', radius: 18),
          ),
          settings,
        ],
      );
    }
    return Container(
      color: Color.lerp(colors.bgSidebar, colors.surface, .34),
      padding: const EdgeInsets.fromLTRB(12, 6, 8, 6),
      child: Row(
        children: [
          if (onHome == null)
            Avatar(s?.nick ?? '?', radius: 20)
          else
            IconButton(
              tooltip: 'Ваше пространство',
              padding: EdgeInsets.zero,
              onPressed: onHome,
              icon: Avatar(s?.nick ?? '?', radius: 20),
            ),
          const SizedBox(width: 8),
          Expanded(
            child: Text(
              s?.nick ?? '?',
              maxLines: 1,
              overflow: TextOverflow.ellipsis,
            ),
          ),
          if (onGlobal != null)
            IconButton(
              tooltip: 'Поиск',
              onPressed: onGlobal,
              icon: const Icon(Icons.search),
            ),
          if (onPlaces != null)
            IconButton(
              tooltip: 'Перейти · Ctrl+K',
              onPressed: onPlaces,
              icon: const Icon(Icons.swap_horiz),
            ),
          saved,
          settings,
        ],
      ),
    );
  }
}

class _CollectionList extends ConsumerStatefulWidget {
  const _CollectionList({
    required this.avatarsOnly,
    required this.showFolders,
    this.onReveal,
    this.onGlobal,
    this.onPlaces,
    super.key,
    required this.data,
    required this.folders,
    this.social = false,
    this.onClear,
    this.initialQuery = "",
    this.onQuery,
    required this.onNewDm,
  });
  final VoidCallback? onGlobal, onPlaces;
  final VoidCallback? onReveal;
  final bool avatarsOnly, showFolders;
  final HomeData data;
  final WorkspaceFolders folders;
  final bool social;
  final VoidCallback? onClear;
  final String initialQuery;
  final ValueChanged<String>? onQuery;
  final VoidCallback onNewDm;
  @override
  ConsumerState<_CollectionList> createState() => _CollectionListState();
}

class _CollectionListState extends ConsumerState<_CollectionList> {
  late final _query = TextEditingController(text: widget.initialQuery);
  final _focus = FocusNode();
  @override
  void dispose() {
    _query.dispose();
    _focus.dispose();
    super.dispose();
  }

  void clear() {
    _query.clear();
    widget.onQuery?.call("");
    widget.onClear?.call();
    setState(() {});
  }

  @override
  Widget build(BuildContext context) {
    final data = widget.data;
    final folders = widget.folders;
    final colors = GrchatColors.of(context);
    final state = ref.read(homeStateProvider.notifier);
    final myId = ref.watch(sessionProvider)?.userId ?? '';
    final entries = <String, Widget>{};
    Widget section(String label) => Padding(
      padding: const EdgeInsets.fromLTRB(12, 18, 8, 7),
      child: Text(
        label,
        style: TextStyle(
          fontSize: 11,
          fontWeight: FontWeight.w700,
          letterSpacing: 1,
          color: colors.textMuted,
        ),
      ),
    );
    Widget row(
      String key,
      String name,
      String hint,
      int unread,
      Widget avatar,
      VoidCallback tap,
    ) {
      final selected =
          !widget.social &&
          data.scope?.key == key.replaceFirst('channel:', 'c:');
      final content = widget.avatarsOnly
          ? SidebarAvatar(
              name: name,
              unread: unread,
              avatar: avatar,
              selected: selected,
              onTap: tap,
            )
          : ListTile(
              minTileHeight: 66,
              contentPadding: const EdgeInsets.symmetric(horizontal: 9),
              horizontalTitleGap: 9,
              minLeadingWidth: 32,
              shape: RoundedRectangleBorder(
                borderRadius: BorderRadius.circular(12),
              ),
              leading: avatar,
              selected: selected,
              selectedTileColor: colors.surfaceSelected,
              title: Text(
                name,
                maxLines: 1,
                overflow: TextOverflow.ellipsis,
                style: const TextStyle(
                  fontSize: 16,
                  fontWeight: FontWeight.w600,
                ),
              ),
              subtitle: Text(
                hint,
                maxLines: 1,
                overflow: TextOverflow.ellipsis,
                style: TextStyle(fontSize: 14, color: colors.textSecondary),
              ),
              trailing: unread > 0
                  ? AtlasUnreadBadge.trailing(
                      unread,
                      backgroundColor: colors.accent,
                      textColor: colors.onAccent,
                    )
                  : null,
              onTap: tap,
            );
      return Draggable<String>(
        affinity: Axis.horizontal,
        data: key,
        feedback: Material(
          elevation: 6,
          borderRadius: BorderRadius.circular(12),
          child: SizedBox(width: 230, child: content),
        ),
        child: content,
      );
    }

    final sections = <String, String>{};
    void group(String key, String title) {
      if (folders.current == null && !sections.containsValue(title)) {
        sections[key] = title;
      }
    }

    final secure = secureAvailable(ref)
        ? ref.watch(secureInboxProvider).asData?.value
        : null;
    final destination = ref.watch(secureDestinationProvider);
    final features = ref.watch(messageFeaturesProvider).value;
    for (final dm in data.dms) {
      final key = 'd:${dm.id}';
      if (!folders.permits(key)) continue;
      group(key, 'ЛИЧНЫЕ');
      final muted = state.muted(key);
      Future<void> update(bool pin) async {
        if (!mounted ||
            ref.read(sessionProvider)?.userId != myId ||
            !ref.read(homeStateProvider).dms.any((d) => d.id == dm.id)) {
          return;
        }
        try {
          if (pin) {
            await state.setDmPinned(dm.id, !dm.pinned);
          } else {
            await state.setMuted(key, !muted);
          }
        } catch (_) {
          if (context.mounted) {
            Toast.error(
              context,
              pin
                  ? 'Не удалось изменить закрепление'
                  : 'Не удалось изменить уведомления',
            );
          }
        }
      }

      final tile = DmRow(
        avatarsOnly: widget.avatarsOnly,
        thread: dm,
        myId: myId,
        muted: muted,
        onPin: features?.contains('dm_metadata_v') == true
            ? () => update(true)
            : null,
        onMute: features?.contains('notifications_v') == true
            ? () => update(false)
            : null,
        selected:
            !widget.social && data.scope?.key == key && destination != dm.id,
        onTap: () {
          ref.read(secureDestinationProvider.notifier).clear();
          if (data.scope?.key != key) state.selectDm(dm);
          widget.onReveal?.call();
        },
        unread: data.unread[key],
      );
      entries[key] = Draggable<String>(
        key: ValueKey('dm.row.${dm.id}'),
        affinity: Axis.horizontal,
        data: key,
        feedback: Material(child: SizedBox(width: 220, child: tile)),
        child: tile,
      );
      final entry = secure?[dm.id];
      if (!dm.isGroup && entry != null) {
        void openSecure() {
          if (data.scope?.key != key) state.selectDm(dm);
          ref.read(secureDestinationProvider.notifier).open(dm.id);
          widget.onReveal?.call();
        }

        entries['secure:${dm.id}'] = widget.avatarsOnly
            ? SidebarAvatar(
                key: ValueKey('secure.entry.${dm.id}'),
                name: '${dm.title(myId)}, ${entry.label}',
                avatar: Icon(Icons.shield_outlined, color: colors.accent),
                selected: destination == dm.id && !widget.social,
                onTap: openSecure,
              )
            : ListTile(
                key: ValueKey('secure.entry.${dm.id}'),
                leading: Icon(
                  Icons.shield_outlined,
                  size: 22,
                  color: colors.accent,
                ),
                selected: destination == dm.id && !widget.social,
                selectedTileColor: colors.surfaceSelected,
                contentPadding: const EdgeInsets.symmetric(horizontal: 12),
                minLeadingWidth: 26,
                title: Text(
                  dm.title(myId),
                  maxLines: 1,
                  overflow: TextOverflow.ellipsis,
                ),
                subtitle: Text(
                  entry.label,
                  style: TextStyle(color: colors.textSecondary, fontSize: 12),
                ),
                onTap: openSecure,
              );
      }
    }
    for (final server in data.communities) {
      final key = 'server:${server.id}';
      if (!folders.permits(key)) continue;
      group(key, 'СЕРВЕРЫ');
      entries[key] = row(
        key,
        server.name,
        'Комнат: ${server.channels.length}',
        server.channels
            .map((c) => c.id)
            .toSet()
            .fold(0, (sum, id) => sum + (data.unread['c:$id'] ?? 0)),
        CommunityAvatar(server, radius: 22),
        () => state.browseCommunity(server.id),
      );
    }
    for (final channel in data.myChannels) {
      final key = 'channel:${channel.id}';
      if (!folders.permits(key)) continue;
      group(key, 'КАНАЛЫ');
      entries[key] = row(
        key,
        channel.name,
        channel.description.isNotEmpty
            ? channel.description
            : 'Канал публикаций',
        data.unread['c:${channel.id}'] ?? 0,
        CircleAvatar(
          radius: 22,
          backgroundColor: colors.accentMuted,
          foregroundColor: colors.accent,
          child: Text(channel.name.characters.take(1).toString()),
        ),
        () {
          if (data.scope?.key != 'c:${channel.id}') {
            state.selectStandaloneChannel(channel);
          }
          widget.onReveal?.call();
        },
      );
    }
    final searching = !widget.avatarsOnly && _query.text.trim().isNotEmpty;
    final personalFolders =
        widget.showFolders && (folders.personal || folders.current != null);
    return Material(
      color: colors.bgSidebar,
      child: Column(
        children: [
          if (widget.avatarsOnly)
            IconButton(
              tooltip: 'Поиск',
              onPressed: widget.onGlobal,
              icon: const Icon(Icons.search_rounded),
            )
          else ...[
            ConstrainedBox(
              constraints: const BoxConstraints(minHeight: 64),
              child: Padding(
                padding: const EdgeInsets.only(left: 20, right: 8),
                child: Row(
                  children: [
                    Expanded(
                      child: Tooltip(
                        message: folders.label,
                        child: Text(
                          folders.label,
                          key: const ValueKey('collection.title'),
                          maxLines: 2,
                          overflow: TextOverflow.ellipsis,
                          style: const TextStyle(
                            fontSize: 23,
                            fontWeight: FontWeight.w700,
                          ),
                        ),
                      ),
                    ),
                    if (personalFolders)
                      _FoldersMenu(
                        onManage: () => editWorkspaceFolders(context, ref),
                      ),
                    if (widget.onGlobal != null)
                      IconButton(
                        tooltip: 'Поиск',
                        onPressed: widget.onGlobal,
                        icon: const Icon(Icons.travel_explore_outlined),
                      ),
                  ],
                ),
              ),
            ),
            Padding(
              padding: const EdgeInsets.symmetric(horizontal: 9),
              child: CallbackShortcuts(
                bindings: {
                  const SingleActivator(LogicalKeyboardKey.escape): clear,
                },
                child: AnimatedBuilder(
                  animation: _focus,
                  builder: (context, child) => Material(
                    key: const ValueKey('scope.field'),
                    shape: RoundedRectangleBorder(
                      borderRadius: BorderRadius.circular(13),
                      side: BorderSide(
                        color: _focus.hasFocus
                            ? colors.accent
                            : Colors.transparent,
                      ),
                    ),
                    color: colors.surface,
                    child: ConstrainedBox(
                      constraints: const BoxConstraints(minHeight: 42),
                      child: child,
                    ),
                  ),
                  child: Row(
                    children: [
                      const SizedBox(width: 6),
                      Tooltip(
                        message: folders.label,
                        child: Icon(
                          Icons.search,
                          size: 20,
                          color: colors.textMuted,
                        ),
                      ),
                      const SizedBox(width: 7),
                      Expanded(
                        flex: 6,
                        child: TextField(
                          key: const ValueKey('scope.input'),
                          focusNode: _focus,
                          controller: _query,
                          onChanged: (value) {
                            widget.onQuery?.call(value);
                            setState(() {});
                          },
                          style: const TextStyle(fontSize: 14),
                          decoration: const InputDecoration(
                            isCollapsed: true,
                            filled: false,
                            border: InputBorder.none,
                            enabledBorder: InputBorder.none,
                            focusedBorder: InputBorder.none,
                            hintText: 'Поиск…',
                          ),
                        ),
                      ),
                      if (_query.text.isNotEmpty)
                        IconButton(
                          tooltip: 'Очистить поиск',
                          icon: const Icon(Icons.close, size: 17),
                          onPressed: clear,
                        )
                      else if (widget.onPlaces != null)
                        TextButton(
                          onPressed: widget.onPlaces,
                          child: const Text(
                            'Ctrl + K',
                            style: TextStyle(fontSize: 12),
                          ),
                        )
                      else
                        const SizedBox(width: 8, height: 44),
                    ],
                  ),
                ),
              ),
            ),
          ],
          const SizedBox(height: 6),
          Expanded(
            child: IndexedStack(
              key: const ValueKey('scope.results'),
              index: searching ? 1 : 0,
              sizing: StackFit.expand,
              children: [
                ListView(
                  key: PageStorageKey('collections.list.${folders.scopeId}'),
                  padding: const EdgeInsets.symmetric(horizontal: 6),
                  children: [
                    if (entries.isEmpty && widget.avatarsOnly)
                      IconButton(
                        tooltip: folders.current != null
                            ? 'Выбрать пространства'
                            : 'Начать общение',
                        onPressed: folders.current != null
                            ? () => editWorkspaceFolders(context, ref)
                            : widget.onNewDm,
                        icon: const Icon(Icons.add_rounded),
                      ),
                    if (entries.isEmpty && !widget.avatarsOnly)
                      Padding(
                        padding: const EdgeInsets.all(14),
                        child: folders.current != null
                            ? TextButton(
                                onPressed: () =>
                                    editWorkspaceFolders(context, ref),
                                child: const Text('Выбрать пространства'),
                              )
                            : const Text('Здесь пока пусто'),
                      ),
                    for (final id
                        in folders.current?.entries ?? entries.keys) ...[
                      if (!widget.avatarsOnly &&
                          folders.current == null &&
                          folders.system == SystemCollection.all &&
                          sections[id] != null &&
                          entries.length > 12)
                        section(sections[id]!),
                      ?entries[id],
                      if (folders.current != null && id.startsWith('d:'))
                        ?entries['secure:${id.substring(2)}'],
                    ],
                    if (folders.personal && !widget.avatarsOnly)
                      ListTile(
                        dense: true,
                        leading: const Icon(Icons.add, size: 18),
                        title: const Text('Начать переписку'),
                        onTap: widget.onNewDm,
                      ),
                  ],
                ),
                if (searching)
                  ScopedPlaces(
                    key: ValueKey(_query.text),
                    query: _query.text,
                    scope: folders,
                  ),
              ],
            ),
          ),
        ],
      ),
    );
  }
}

class _FoldersMenu extends ConsumerWidget {
  const _FoldersMenu({required this.onManage});
  final VoidCallback onManage;
  @override
  Widget build(BuildContext context, WidgetRef ref) {
    final folders = ref.watch(workspaceFoldersProvider);
    return PopupMenuButton<String>(
      popUpAnimationStyle: AtlasMotion.menu(context),
      tooltip: 'Папки навигации',
      icon: const Icon(Icons.folder_outlined),
      onSelected: (id) {
        if (id.isEmpty) return onManage();
        final current = ref.read(workspaceFoldersProvider);
        final index = current.items.indexWhere((item) => item.id == id);
        if (index >= 0) {
          ref.read(workspaceFoldersProvider.notifier).select(index);
        }
      },
      itemBuilder: (_) => [
        for (final folder in folders.items)
          CheckedPopupMenuItem(
            checked: folders.current?.id == folder.id,
            value: folder.id,
            child: Text(
              folder.name,
              maxLines: 2,
              overflow: TextOverflow.ellipsis,
            ),
          ),
        if (folders.items.isNotEmpty) const PopupMenuDivider(),
        const PopupMenuItem(value: '', child: Text('Управление папками')),
      ],
    );
  }
}
