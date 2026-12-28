import 'package:flutter/material.dart';
import 'package:flutter/services.dart';
import 'package:flutter_riverpod/flutter_riverpod.dart';

import '../../app/providers.dart';
import '../../secure/secure_navigation.dart';
import '../../app/theme.dart';
import '../../call/call_state.dart';
import '../../call/media_session.dart';
import '../../search/search_address.dart';
import '../../settings/account_photo.dart';
import '../../widgets/attachment_index_views.dart';
import '../../widgets/avatar.dart';
import '../../widgets/toast.dart';
import '../home_state.dart';
import '../models.dart';
import '../presence_text.dart';
import 'social_moments_strip.dart';

final _peerPhoto = FutureProvider.autoDispose.family<Uint8List?, DmMember>((
  ref,
  peer,
) async {
  final api = ref.watch(authRepositoryProvider);
  final session = ref.watch(sessionProvider);
  if (!peer.hasAvatar ||
      session?.profileV2 != true ||
      !identical(session, api.session)) {
    return null;
  }
  final changes = api.accountEvents.listen((event) {
    if (event == 'account_changed') ref.invalidateSelf();
  });
  ref.onDispose(changes.cancel);
  try {
    final response = await api.accountRequest('avatar_get', {
      'user_id': peer.userId,
    });
    return decodeAccountPhoto(response['avatar_data']);
  } catch (_) {
    return null;
  }
});

/// Right column for a 1-1 DM: peer profile + shared media from the
/// attachments index (full history, newest first — not just the loaded
/// page). Presence comes from the server feed (snapshot on open + pushes);
/// unknown renders as nothing, never a fake status. Group DMs keep the
/// members list instead.
class DmInfoPanel extends ConsumerWidget {
  const DmInfoPanel({super.key});

  @override
  Widget build(BuildContext context, WidgetRef ref) {
    final data = ref.watch(homeStateProvider);
    final scope = data.scope;
    if (scope is! DmScope || scope.thread.isGroup) {
      return const SizedBox.shrink();
    }
    final myId = ref.watch(sessionProvider)?.userId ?? '';
    final thread =
        data.dms.where((d) => d.id == scope.thread.id).firstOrNull ??
        scope.thread;
    final others = thread.members.where((m) => m.userId != myId).toList();
    if (others.isEmpty) return const SizedBox.shrink();
    final peer = others.first;
    final photo = peer.hasAvatar
        ? ref.watch(_peerPhoto(peer)).asData?.value
        : null;

    return SizedBox(
      width: 230,
      child: Material(
        color: GrchatColors.of(context).bgSidebar,
        child: AttachmentIndexView(
          key: ValueKey((myId, scope.key)),
          scope: scope,
          header: GrchatSurface(
            color: GrchatColors.of(context).surface,
            radius: 18,
            child: Padding(
              padding: const EdgeInsets.symmetric(vertical: 16, horizontal: 8),
              child: Column(
                mainAxisSize: MainAxisSize.min,
                children: [
                  Center(
                    child: photo == null
                        ? Avatar(peer.nick, radius: 36, preset: peer.avatar)
                        : ClipOval(
                            child: Image.memory(
                              photo,
                              width: 72,
                              height: 72,
                              fit: BoxFit.cover,
                              semanticLabel: 'Фото профиля',
                            ),
                          ),
                  ),
                  const SizedBox(height: 8),
                  Center(
                    child: Text(
                      peer.displayName ?? peer.nick,
                      textAlign: TextAlign.center,
                      style: const TextStyle(
                        fontSize: 18,
                        fontWeight: FontWeight.w700,
                      ),
                    ),
                  ),
                  _PeerStatus(peer.userId),
                  SocialMomentProfileStatus(userId: peer.userId),
                  if (secureAvailable(ref))
                    TextButton.icon(
                      icon: const Icon(Icons.shield_outlined, size: 17),
                      label: Text(
                        ref
                                    .watch(secureInboxProvider)
                                    .asData
                                    ?.value
                                    .containsKey(thread.id) ==
                                true
                            ? 'Открыть секретный чат'
                            : 'Создать секретный чат',
                      ),
                      onPressed: () => ref
                          .read(secureDestinationProvider.notifier)
                          .open(thread.id),
                    ),
                  Center(
                    child: InkWell(
                      onTap: () {
                        Clipboard.setData(
                          ClipboardData(
                            text: addressOf(SearchTargetType.user, peer.nick),
                          ),
                        );
                        Toast.success(context, 'Адрес скопирован');
                      },
                      child: Padding(
                        padding: const EdgeInsets.symmetric(vertical: 4),
                        child: Text(
                          addressOf(SearchTargetType.user, peer.nick),
                          style: TextStyle(
                            fontSize: 12,
                            color: GrchatColors.of(context).accent,
                          ),
                        ),
                      ),
                    ),
                  ),
                  const SizedBox(height: 8),
                  Row(
                    mainAxisAlignment: MainAxisAlignment.spaceEvenly,
                    children: [
                      _action(
                        context,
                        ref,
                        Icons.call,
                        'Аудио',
                        () => _call(ref, context, peer.nick, false),
                      ),
                      _action(
                        context,
                        ref,
                        Icons.videocam,
                        'Видео',
                        () => _call(ref, context, peer.nick, true),
                      ),
                    ],
                  ),
                ],
              ),
            ),
          ),
        ),
      ),
    );
  }

  Widget _action(
    BuildContext context,
    WidgetRef ref,
    IconData icon,
    String label,
    VoidCallback onTap,
  ) {
    final colors = GrchatColors.of(context);
    return Semantics(
      button: true,
      excludeSemantics: true,
      label: label,
      onTap: onTap,
      child: GrchatSurface(
        color: colors.surfaceHover,
        radius: 10,
        child: InkWell(
          onTap: onTap,
          borderRadius: BorderRadius.circular(10),
          child: SizedBox(
            width: 64,
            child: Padding(
              padding: const EdgeInsets.symmetric(vertical: 8),
              child: Column(
                mainAxisSize: MainAxisSize.min,
                children: [
                  Icon(icon, size: 20),
                  const SizedBox(height: 2),
                  Text(label, style: const TextStyle(fontSize: 11)),
                ],
              ),
            ),
          ),
        ),
      ),
    );
  }

  Future<void> _call(
    WidgetRef ref,
    BuildContext context,
    String nick,
    bool video,
  ) async {
    // Escalate option: a live P2P peer plus this target can continue
    // together in a group room instead of hanging up.
    final active = ref.read(mediaCoordinatorProvider.notifier).activeMedia();
    final groupPeer = active != null && active.kind == MediaSessionKind.direct
        ? active.label
        : null;
    await runMediaStart(
      context,
      ref,
      title: 'Позвонить $nick?',
      action: 'позвонить',
      start: () => ref
          .read(callStateProvider.notifier)
          .startCall(peerNick: nick, video: video),
      label: 'direct $nick',
      friendlyError: friendlyCallError,
      groupNicks: groupPeer == null ? null : [groupPeer, nick],
      groupVideo: video,
      onGroupEscalate: (nicks, v) => ref
          .read(mediaCoordinatorProvider.notifier)
          .escalateToGroup(nicks: nicks, video: v),
    );
  }
}

class _PeerStatus extends ConsumerWidget {
  const _PeerStatus(this.userId);
  final String userId;

  @override
  Widget build(BuildContext context, WidgetRef ref) {
    final p = ref.watch(homeStateProvider).presence[userId];
    final text = formatPresence(p, DateTime.now());
    if (text.isEmpty) return const SizedBox.shrink();
    final colors = GrchatColors.of(context);
    final statusColor = p?.online == true ? colors.online : colors.textMuted;
    return Padding(
      padding: const EdgeInsets.only(top: 2),
      child: Center(
        child: Row(
          mainAxisSize: MainAxisSize.min,
          children: [
            Container(
              width: 8,
              height: 8,
              decoration: BoxDecoration(
                shape: BoxShape.circle,
                color: statusColor,
              ),
            ),
            const SizedBox(width: 6),
            Text(text, style: TextStyle(fontSize: 12, color: statusColor)),
          ],
        ),
      ),
    );
  }
}
