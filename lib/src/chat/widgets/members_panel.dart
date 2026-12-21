import 'package:flutter/material.dart';
import 'package:flutter/services.dart';
import 'package:flutter_riverpod/flutter_riverpod.dart';

import '../../app/providers.dart';
import '../../app/theme.dart';
import '../../search/search_address.dart';
import '../../widgets/action_hints.dart';
import '../../widgets/atlas_motion.dart';
import '../../widgets/avatar.dart';
import '../../widgets/esc_pop.dart';
import '../../widgets/toast.dart';
import '../chat_repository.dart';
import '../home_state.dart';
import '../models.dart';
import 'community_roster_view.dart';

int _rank(String role) => switch (role) {
  'owner' => 4,
  'admin' => 3,
  'mod' => 2,
  _ => 1,
};

/// Right column: community members or DM participants.
class MembersPanel extends ConsumerWidget {
  const MembersPanel({super.key, this.settings = false});

  final bool settings;

  @override
  Widget build(BuildContext context, WidgetRef ref) {
    final data = ref.watch(homeStateProvider);
    final scope = data.scope;
    final community = scope is ChannelScope ? scope.community : null;
    return SizedBox(
      width: 230,
      child: Material(
        color: settings
            ? Colors.transparent
            : GrchatColors.of(context).bgSidebar,
        child: community != null
            ? CommunityRosterView(
                key: ValueKey(community.id),
                communityId: community.id,
                initialPage: data.memberPage,
                waitForInitialPage: data.loading,
                settings: settings,
                memberBuilder: (member) => _MemberRow(
                  key: ValueKey(member.userId),
                  member: member,
                  settings: settings,
                ),
              )
            : Column(
                crossAxisAlignment: CrossAxisAlignment.stretch,
                children: [
                  Padding(
                    padding: const EdgeInsets.fromLTRB(12, 12, 12, 4),
                    child: Text(
                      'В СЕТИ — ${data.members.length}',
                      style: TextStyle(
                        fontSize: 11,
                        color: GrchatColors.of(context).textMuted,
                        fontWeight: FontWeight.w600,
                      ),
                    ),
                  ),
                  Expanded(
                    child: data.members.isEmpty
                        ? Padding(
                            padding: const EdgeInsets.all(12),
                            child: Text(
                              '—',
                              style: TextStyle(
                                color: GrchatColors.of(context).textMuted,
                              ),
                            ),
                          )
                        : ListView.builder(
                            padding: const EdgeInsets.symmetric(horizontal: 8),
                            itemCount: data.members.length,
                            itemBuilder: (ctx, i) =>
                                _MemberRow(member: data.members[i]),
                          ),
                  ),
                ],
              ),
      ),
    );
  }
}

class _MemberRow extends ConsumerStatefulWidget {
  const _MemberRow({super.key, required this.member, this.settings = false});

  final Member member;
  final bool settings;

  @override
  ConsumerState<_MemberRow> createState() => _MemberRowState();
}

class _MemberRowState extends ConsumerState<_MemberRow> {
  bool _hover = false;

  @override
  Widget build(BuildContext context) {
    final m = widget.member;
    final repo = ref.read(chatRepositoryProvider);
    final data = ref.watch(homeStateProvider);
    final myId = ref.watch(sessionProvider)?.userId;
    final scope = data.scope;
    final communityId = scope is ChannelScope ? scope.community?.id : null;
    final myRole = scope is ChannelScope
        ? (_roleOf(data.members, myId) ?? scope.community?.role ?? '')
        : '';
    final menu = PopupMenuButton<_ModAction>(
      popUpAnimationStyle: AtlasMotion.menu(context),
      icon: const Icon(Icons.more_horiz, size: 18),
      tooltip: 'Действия',
      onSelected: (action) => _run(context, ref, repo, communityId, m, action),
      itemBuilder: (_) => [
        for (final action in [..._actions(myRole, m, myId), _ModAction.copy])
          PopupMenuItem(value: action, child: Text(action.label)),
      ],
    ).labelOnly;
    if (widget.settings) {
      return CommunitySettingsMemberRow(member: m, action: menu);
    }
    return MouseRegion(
      onEnter: (_) => setState(() => _hover = true),
      onExit: (_) => setState(() => _hover = false),
      child: Padding(
        padding: const EdgeInsets.symmetric(vertical: 5),
        child: Row(
          children: [
            Avatar(m.nick, radius: 14),
            const SizedBox(width: 8),
            Expanded(
              child: Column(
                crossAxisAlignment: CrossAxisAlignment.start,
                mainAxisSize: MainAxisSize.min,
                children: [
                  Text(
                    m.nick,
                    maxLines: 1,
                    overflow: TextOverflow.ellipsis,
                    style: const TextStyle(fontSize: 14),
                  ),
                  if (m.role.isNotEmpty && m.role != 'member')
                    Text(
                      switch (m.role) {
                        'owner' => 'Владелец',
                        'admin' => 'Администратор',
                        'mod' => 'Модератор',
                        _ => m.role,
                      },
                      style: TextStyle(
                        fontSize: 11,
                        color: GrchatColors.of(context).textMuted,
                      ),
                    ),
                ],
              ),
            ),
            Visibility(visible: _hover, maintainState: true, child: menu),
          ],
        ),
      ),
    );
  }

  static String? _roleOf(List<Member> members, String? myId) {
    for (final m in members) {
      if (m.userId == myId) return m.role;
    }
    return null;
  }

  List<_ModAction> _actions(String myRole, Member target, String? myId) {
    if (myId == null || myId == target.userId) return const [];
    final mine = _rank(myRole);
    final theirs = _rank(target.role);
    if (mine <= theirs) return const [];
    final out = <_ModAction>[];
    if (mine >= 2) {
      out.add(_ModAction.kick);
      out.add(_ModAction.mute);
      out.add(_ModAction.unmute);
      if (mine >= 4 || (mine == 3 && theirs < 3)) {
        out.add(_ModAction.role);
      }
    }
    if (mine >= 3) {
      out.add(_ModAction.ban);
      out.add(_ModAction.unban);
    }
    return out;
  }

  Future<void> _run(
    BuildContext context,
    WidgetRef ref,
    ChatRepository repo,
    String? cid,
    Member target,
    _ModAction a,
  ) async {
    if (a == _ModAction.copy) {
      await Clipboard.setData(
        ClipboardData(text: addressOf(SearchTargetType.user, target.nick)),
      );
      if (context.mounted) Toast.success(context, 'Адрес скопирован');
      return;
    }
    final id = cid;
    if (id == null) return;
    try {
      switch (a) {
        case _ModAction.copy:
          return; // handled above, kept for exhaustiveness
        case _ModAction.kick:
          await repo.kick(id, target.userId);
        case _ModAction.ban:
          final r = await _askMinutes(context, 'Бан (минут, пусто — навсегда)');
          if (!r.abort) await repo.ban(id, target.userId, untilMin: r.minutes);
        case _ModAction.unban:
          await repo.unban(id, target.userId);
        case _ModAction.mute:
          final r = await _askMinutes(context, 'Мут (минут)', required: true);
          if (!r.abort) {
            await repo.mute(id, target.userId, r.minutes ?? 60);
          }
        case _ModAction.unmute:
          await repo.unmute(id, target.userId);
        case _ModAction.role:
          final role = await _askRole(context, target.nick);
          if (role != null) {
            await repo.grantRole(id, target.userId, role);
          }
      }
    } catch (e) {
      if (context.mounted) Toast.error(context, '$e');
    }
  }

  Future<({bool abort, int? minutes})> _askMinutes(
    BuildContext context,
    String title, {
    bool required = false,
  }) async {
    final tc = TextEditingController();
    final ok = await showEscDialog<bool>(
      context: context,
      autofocus: false,
      builder: (ctx) => AlertDialog(
        title: Text(title),
        content: TextField(
          controller: tc,
          autofocus: true,
          keyboardType: TextInputType.number,
          decoration: const InputDecoration(hintText: 'Минут'),
        ),
        actions: [
          TextButton(
            onPressed: () => Navigator.pop(ctx, false),
            child: const Text('Отмена'),
          ),
          FilledButton(
            onPressed: () => Navigator.pop(ctx, true),
            child: const Text('Ок'),
          ),
        ],
      ),
    );
    if (ok != true) return (abort: true, minutes: null);
    final v = int.tryParse(tc.text.trim());
    if (v == null) {
      return required
          ? (abort: true, minutes: null)
          : (abort: false, minutes: null);
    }
    return (abort: false, minutes: v);
  }

  Future<String?> _askRole(BuildContext context, String nick) {
    const roles = ['admin', 'mod', 'member'];
    return showEscDialog<String>(
      context: context,
      builder: (ctx) => SimpleDialog(
        title: Text('Роль для $nick'),
        children: [
          for (final r in roles)
            SimpleDialogOption(
              onPressed: () => Navigator.pop(ctx, r),
              child: Text(r),
            ),
        ],
      ),
    );
  }
}

enum _ModAction {
  kick('Кикнуть'),
  ban('Забанить'),
  unban('Разбанить'),
  mute('Мут'),
  unmute('Размутить'),
  role('Выдать роль'),
  copy('Скопировать адрес');

  const _ModAction(this.label);
  final String label;
}
