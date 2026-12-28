import '../../widgets/atlas_motion.dart';
import '../publication_source.dart';
import 'social_home.dart' show requestContact;
import 'workspace_folder_dialog.dart';
import 'community_channel_layout.dart';
import '../community_layout.dart';
import '../../widgets/scroll_fade.dart';

import 'package:flutter/material.dart';
import 'package:flutter/foundation.dart' show listEquals;
import 'package:flutter/services.dart';
import 'package:flutter_riverpod/flutter_riverpod.dart';

import '../../app/providers.dart';
import '../../secure/secure_navigation.dart';
import '../../secure/secure_dm.dart' show experimentalMlsBuild;
import '../../app/theme.dart';
import '../../auth/auth_repository.dart';
import '../../search/find_dialog.dart';
import '../../search/search_address.dart';
import '../../search/search_results.dart';
import '../../transport/grchat_connection.dart';
import '../../widgets/esc_pop.dart';
import '../../widgets/action_hints.dart';
import '../home_state.dart';
import '../models.dart';
import '../chat_repository.dart';
import '../forward_access.dart';
import '../forward_pins.dart';
import '../forward_draft.dart';
import '../workspace_folders.dart';
import '../../widgets/avatar.dart';
import 'community_setup.dart';
import 'space_creation.dart';
import '../../widgets/toast.dart';

import '../discovery_repository.dart';
import 'scope_search.dart';

part 'navigation_palette.dart';

Future<void> showServerDialog(
  BuildContext context,
  WidgetRef ref, {
  bool joining = false,
}) async {
  final account = ref.read(sessionProvider)?.userId;
  bool supported;
  try {
    supported = await ref
        .read(chatRepositoryProvider)
        .communitySetupSupported();
  } catch (_) {
    supported = false;
  }
  if (!context.mounted || ref.read(sessionProvider)?.userId != account) return;
  const demo = bool.fromEnvironment('GRCHAT_ATLAS31_DEMO');
  if (!joining && !supported && !demo) {
    return _showLegacyServerDialog(context, ref);
  }
  final id = await showCommunitySetup(context, joining: joining);
  if (!context.mounted ||
      id == null ||
      ref.read(sessionProvider)?.userId != account) {
    return;
  }
  final state = ref.read(homeStateProvider.notifier);
  await state.refresh();
  if (context.mounted && ref.read(sessionProvider)?.userId == account) {
    await _openCommunity(ref, state, id, context);
  }
}

Future<void> _showLegacyServerDialog(
  BuildContext context,
  WidgetRef ref,
) async {
  final name = TextEditingController();
  final alias = TextEditingController();
  final code = TextEditingController();
  var isPrivate = false;
  String? error;
  await showEscDialog(
    context: context,
    builder: (ctx) => StatefulBuilder(
      builder: (ctx, setD) => AlertDialog(
        title: const Text('Сервер'),
        content: Column(
          mainAxisSize: MainAxisSize.min,
          children: [
            TextField(
              controller: name,
              decoration: const InputDecoration(
                hintText: 'Название нового сервера',
              ),
            ),
            const SizedBox(height: 8),
            TextField(
              controller: alias,
              decoration: const InputDecoration(
                hintText: 'Код, напр. GRAUDIO (необязательно)',
              ),
            ),
            const SizedBox(height: 8),
            TextField(
              controller: code,
              decoration: const InputDecoration(
                hintText: 'Инвайт-код для входа',
              ),
            ),
            Row(
              children: [
                Checkbox(
                  value: isPrivate,
                  onChanged: (v) => setD(() => isPrivate = v ?? false),
                ),
                const Text('Приватный'),
              ],
            ),
            if (error != null) ...[
              const SizedBox(height: 4),
              Text(error!, style: const TextStyle(color: Colors.red)),
            ],
          ],
        ),
        actions: [
          TextButton(
            onPressed: () => Navigator.pop(ctx),
            child: const Text('Отмена'),
          ),
          TextButton(
            onPressed: () async {
              final repo = ref.read(chatRepositoryProvider);
              try {
                String? openedId;
                if (code.text.trim().isNotEmpty) {
                  await repo.joinByInvite(code.text);
                } else if (name.text.trim().isNotEmpty) {
                  final a = alias.text.trim();
                  final created = await repo.createCommunity(
                    name.text.trim(),
                    alias: a.isEmpty ? null : a,
                    isPrivate: isPrivate,
                  );
                  openedId = created.communityId;
                }
                final st = ref.read(homeStateProvider.notifier);
                await st.refresh();
                if (openedId != null && context.mounted) {
                  await _openCommunity(ref, st, openedId, context);
                }
              } catch (e) {
                setD(() => error = searchErrorText(SearchTargetType.server, e));
                return;
              }
              if (ctx.mounted) Navigator.pop(ctx);
            },
            child: const Text('Ок'),
          ),
        ],
      ),
    ),
  );
}

/// Selects the first text channel of a community (after create/join).
Future<void> _openCommunity(
  WidgetRef ref,
  HomeState st,
  String communityId,
  BuildContext context,
) async {
  try {
    final comms = ref
        .read(homeStateProvider)
        .communities
        .where((c) => c.id == communityId);
    if (comms.isNotEmpty) {
      final chs = comms.first.channels.where((c) => c.type == 'text');
      if (chs.isNotEmpty) {
        await st.selectChannel(comms.first, chs.first);
      } else {
        st.browseCommunity(communityId);
      }
    }
  } catch (e) {
    if (context.mounted) Toast.error(context, '$e');
  }
}

Future<void> showAddMenu(BuildContext context, WidgetRef ref) async {
  final account = ref.read(sessionProvider)?.userId;
  final folders = ref.read(workspaceFoldersProvider);
  final server = ref.read(homeStateProvider).activeCommunityId;
  if (server == null && folders.current != null) {
    await editWorkspaceFolders(context, ref);
    return;
  }
  final manage =
      server != null &&
      ref.read(communityLayoutProvider(server)).snapshot?.canManage == true;
  var query = "";
  final pick = await launchAtlas(
    context,
    manage
        ? 'rooms'
        : server != null
        ? 'servers'
        : folders.system.name,
    (value) => query = value,
    contacts: {
      for (final thread in ref.read(homeStateProvider).dms)
        for (final member in thread.members)
          if (member.userId != account && member.nick.isNotEmpty) member.nick,
    }.toList(),
  );
  bool valid() =>
      context.mounted && ref.read(sessionProvider)?.userId == account;
  if (!context.mounted || !valid() || pick == null) return;
  try {
    if (pick.startsWith('members:')) {
      final home = ref.read(homeStateProvider.notifier);
      final thread = await ref
          .read(chatRepositoryProvider)
          .openGroupDm(groupNames(pick.substring(8)));
      if (!valid()) return;
      await home.refreshDms();
      if (valid()) await home.selectDm(thread);
      return;
    }
    switch (pick) {
      case 'categories':
      case 'texts':
      case 'voice':
        if (server != null) await launchRoom(context, ref, server, pick);
      case 'dm':
      case 'find':
      case 'browse':
        final address = launcherAddress(query, browse: pick == 'browse');
        await showFindDialog(
          context,
          ref,
          initialQuery: address.query,
          initialType: address.type,
        );
      case 'add':
        if (account != null) await requestContact(context, account);
      case 'invite':
        await showServerDialog(context, ref, joining: true);
      case 'server':
        await showServerDialog(context, ref);
      case 'channel':
        await showCreateChannelDialog(context, ref);
    }
  } catch (e) {
    if (context.mounted && valid()) Toast.error(context, e.toString());
  }
}

Future<void> showCreateChannelDialog(
  BuildContext context,
  WidgetRef ref,
) async {
  final name = TextEditingController();
  final alias = TextEditingController();
  final description = TextEditingController();
  var isPrivate = false;
  String? error;
  var submitting = false;
  final account = ref.read(sessionProvider)?.userId;
  bool current() =>
      context.mounted && ref.read(sessionProvider)?.userId == account;
  await showEscDialog(
    context: context,
    builder: (ctx) => StatefulBuilder(
      builder: (ctx, setD) => PopScope(
        canPop: !submitting,
        child: Dialog(
          insetPadding: const EdgeInsets.all(16),
          backgroundColor: GrchatColors.of(ctx).surfaceElevated,
          shape: RoundedRectangleBorder(
            borderRadius: BorderRadius.circular(20),
          ),
          child: SizedBox(
            width: 640,
            child: Column(
              mainAxisSize: MainAxisSize.min,
              children: [
                Padding(
                  padding: const EdgeInsets.fromLTRB(24, 16, 12, 12),
                  child: Row(
                    children: [
                      Expanded(
                        child: Text(
                          'Новый канал',
                          style: Theme.of(ctx).textTheme.titleLarge
                              ?.copyWith(fontWeight: FontWeight.w700),
                        ),
                      ),
                      IconButton(
                        tooltip: 'Закрыть',
                        onPressed: submitting ? null : () => Navigator.pop(ctx),
                        icon: const Icon(Icons.close),
                      ),
                    ],
                  ),
                ),
                Flexible(
                  child: SingleChildScrollView(
                    padding: const EdgeInsets.fromLTRB(24, 6, 24, 16),
                    child: Column(
                      mainAxisSize: MainAxisSize.min,
                      crossAxisAlignment: CrossAxisAlignment.stretch,
                      children: [
                        SpaceField(
                          'Название канала',
                          name,
                          onChanged: (_) => setD(() {}),
                        ),
                        SpaceField(
                          'Адрес канала · необязательно',
                          alias,
                          prefix: 'channel/',
                        ),
                        SpaceField('Описание', description, lines: 2),
                        AccessChoices(
                          channel: true,
                          isPrivate: isPrivate,
                          onChanged: (value) => setD(() => isPrivate = value),
                        ),
                        if (error != null) ...[
                          const SizedBox(height: 4),
                          Text(
                            error!,
                            style: TextStyle(
                              color: GrchatColors.of(ctx).danger,
                            ),
                          ),
                        ],
                      ],
                    ),
                  ),
                ),
                const Divider(height: 1),
                Padding(
                  padding: const EdgeInsets.symmetric(
                    horizontal: 20,
                    vertical: 12,
                  ),
                  child: OverflowBar(
                    alignment: MainAxisAlignment.spaceBetween,
                    children: [
                      TextButton(
                        onPressed: submitting ? null : () => Navigator.pop(ctx),
                        child: const Text('Отмена'),
                      ),
                      FilledButton(
                        onPressed: submitting || name.text.trim().length < 2
                            ? null
                            : () async {
                                if (name.text.trim().length < 2) {
                                  setD(() => error = 'Некорректное название.');
                                  return;
                                }
                                if (!ctx.mounted || !current()) return;
                                setD(() => submitting = true);
                                try {
                                  final repo = ref.read(chatRepositoryProvider);
                                  final a = alias.text.trim();
                                  final created = await repo.createChannel(
                                    name: name.text.trim(),
                                    type: 'broadcast',
                                    alias: a.isEmpty ? null : a,
                                    isPrivate: isPrivate,
                                    description: description.text.trim().isEmpty
                                        ? null
                                        : description.text.trim(),
                                  );
                                  if (!ctx.mounted || !current()) return;
                                  final st = ref.read(
                                    homeStateProvider.notifier,
                                  );
                                  await st.refresh();
                                  if (!ctx.mounted || !current()) return;
                                  final mine = ref
                                      .read(homeStateProvider)
                                      .myChannels
                                      .where((c) => c.id == created.channelId);
                                  if (mine.isNotEmpty) {
                                    await st.selectStandaloneChannel(
                                      mine.first,
                                    );
                                  }
                                } catch (e) {
                                  if (ctx.mounted && current()) {
                                    setD(() {
                                      submitting = false;
                                      error = searchErrorText(
                                        SearchTargetType.channel,
                                        e,
                                      );
                                    });
                                  }
                                  return;
                                }
                                if (ctx.mounted) Navigator.pop(ctx);
                              },
                        child: Text(submitting ? 'Создаём…' : 'Создать'),
                      ),
                    ],
                  ),
                ),
              ],
            ),
          ),
        ),
      ),
    ),
  );
}

final broadcastRolesSupportedProvider = FutureProvider<bool>((ref) async {
  final status = ref.watch(connStatusProvider).value;
  if (ref.watch(sessionProvider) == null ||
      (status != null && status != ConnStatus.connected)) {
    return false;
  }
  final response = await ref.watch(connectionProvider).serverFeatures();
  return response['type'] == 'pong' && response['broadcast_roles_v'] == 1;
});

const _channelGrantLabels = {
  'member': 'Участник',
  'editor': 'Редактор',
  'moderator': 'Модератор',
  'admin': 'Админ',
};

Future<void> showChannelGrantDialog(
  BuildContext context,
  WidgetRef ref,
  String channelId, {
  bool adminChoice = false,
  List<String>? allowedRoles,
}) async {
  final roles = allowedRoles == null
      ? adminChoice
            ? const ['member', 'admin']
            : const ['member']
      : allowedRoles
            .where(_channelGrantLabels.containsKey)
            .toSet()
            .toList(growable: false);
  if (roles.isEmpty) return;
  await showEscDialog<void>(
    context: context,
    builder: (_) => _ChannelGrantDialog(
      roles: roles,
      grant: (nick, role) => ref
          .read(chatRepositoryProvider)
          .channelGrant(channelId, nick, role: role),
    ),
  );
}

class _ChannelGrantDialog extends StatefulWidget {
  const _ChannelGrantDialog({required this.roles, required this.grant});

  final List<String> roles;
  final Future<void> Function(String nick, String role) grant;

  @override
  State<_ChannelGrantDialog> createState() => _ChannelGrantDialogState();
}

class _ChannelGrantDialogState extends State<_ChannelGrantDialog> {
  final _nick = TextEditingController();
  late String _role = widget.roles.first;
  bool _saving = false;
  String? _error;

  @override
  void dispose() {
    _nick.dispose();
    super.dispose();
  }

  Future<void> _submit() async {
    final nick = _nick.text.trim();
    if (_saving || nick.isEmpty) return;
    setState(() {
      _saving = true;
      _error = null;
    });
    try {
      await widget.grant(nick, _role);
      if (mounted) Navigator.pop(context);
    } catch (error) {
      if (mounted) {
        setState(() {
          _error = switch (error) {
            GrchatException(code: 'NO_PERMISSION' || 'FORBIDDEN') =>
              'Нет прав для назначения этой роли',
            GrchatException(code: 'NOT_FOUND' || 'USER_NOT_FOUND') =>
              'Канал или пользователь больше недоступен',
            _ => searchErrorText(SearchTargetType.channel, error),
          };
        });
      }
    } finally {
      if (mounted) setState(() => _saving = false);
    }
  }

  @override
  Widget build(BuildContext context) => AlertDialog(
    title: const Text('Добавить участника'),
    scrollable: true,
    content: SizedBox(
      width: 300,
      child: Column(
        mainAxisSize: MainAxisSize.min,
        children: [
          TextField(
            controller: _nick,
            autofocus: true,
            readOnly: _saving,
            decoration: const InputDecoration(hintText: 'Ник пользователя'),
            onChanged: (_) => setState(() => _error = null),
            onSubmitted: (_) => _submit(),
          ),
          if (widget.roles.length > 1) ...[
            const SizedBox(height: 8),
            DropdownButtonFormField<String>(
              initialValue: _role,
              decoration: const InputDecoration(labelText: 'Роль в канале'),
              isExpanded: true,
              items: [
                for (final role in widget.roles)
                  DropdownMenuItem(
                    value: role,
                    child: Text(_channelGrantLabels[role]!),
                  ),
              ],
              onChanged: _saving
                  ? null
                  : (role) {
                      if (role == null) return;
                      setState(() {
                        _role = role;
                        _error = null;
                      });
                    },
            ),
          ],
          if (_error case final error?)
            Padding(
              padding: const EdgeInsets.only(top: 8),
              child: Text(
                error,
                style: TextStyle(color: Theme.of(context).colorScheme.error),
              ),
            ),
        ],
      ),
    ),
    actions: [
      TextButton(
        onPressed: _saving ? null : () => Navigator.pop(context),
        child: const Text('Отмена'),
      ),
      TextButton(
        onPressed: _saving || _nick.text.trim().isEmpty ? null : _submit,
        child: Text(_saving ? 'Сохранение…' : 'Добавить'),
      ),
    ],
  );
}

class _RepoFindApi implements FindSearchApi {
  _RepoFindApi(this.ref);
  final WidgetRef ref;

  @override
  Future<ServerHit> findServer(String alias) =>
      ref.read(chatRepositoryProvider).findServer(alias);

  @override
  Future<ChannelHit> findChannel(String alias) =>
      ref.read(chatRepositoryProvider).findChannel(alias);

  @override
  Future<({String userId, String nick})> findUser(String nick) =>
      ref.read(chatRepositoryProvider).findUser(nick);
}

Future<void> showQuickNav(
  BuildContext context,
  WidgetRef ref, {
  List<String> recentKeys = const [],
}) => _showNavigationPalette(context, ref, _NavigationMode.places, recentKeys);

Future<void> showSearchDialog(
  BuildContext context,
  WidgetRef ref, {
  List<String> recentKeys = const [],
}) => _showNavigationPalette(context, ref, _NavigationMode.people, recentKeys);

Future<void> _showNavigationPalette(
  BuildContext context,
  WidgetRef ref,
  _NavigationMode mode,
  List<String> recentKeys,
) async {
  final account = ref.read(sessionProvider)?.userId;
  bool isCurrentAccount() =>
      context.mounted && ref.read(sessionProvider)?.userId == account;

  final answer = await showEscDialog<_NavigationAnswer>(
    context: context,
    autofocus: false,
    builder: (_) =>
        _NavigationPalette(initialMode: mode, recentKeys: recentKeys),
  );
  if (!context.mounted || answer == null || !isCurrentAccount()) return;
  await _applyNavigationAnswer(context, ref, answer, account);
}

Future<void> _applyNavigationAnswer(
  BuildContext context,
  WidgetRef ref,
  _NavigationAnswer answer,
  String? account,
) async {
  bool isCurrentAccount() =>
      context.mounted && ref.read(sessionProvider)?.userId == account;
  try {
    final home = ref.read(homeStateProvider.notifier);
    switch (answer.action) {
      case _NavigationAction.openCatalog:
        await showFindDialog(
          context,
          ref,
          initialQuery: answer.value,
          communityOnly: true,
        );
      case _NavigationAction.writeUser:
        final dmId = await ref
            .read(chatRepositoryProvider)
            .openDm(answer.value);
        if (!isCurrentAccount()) return;
        await home.refresh();
        if (!isCurrentAccount()) return;
        final thread = ref
            .read(homeStateProvider)
            .dms
            .where((thread) => thread.id == dmId)
            .firstOrNull;
        if (thread != null) await home.selectDm(thread);
      case _NavigationAction.openPlace:
        final place = _availableNavigationPlaces(
          ref.read(homeStateProvider),
          account ?? '',
        ).where((place) => place.key == answer.value).firstOrNull;
        if (place == null) {
          Toast.warning(context, 'Это место больше недоступно.');
          return;
        }
        if (place.community case final community?) {
          home.browseCommunity(community.id);
          return;
        }
        switch (place.scope) {
          case DmScope(:final thread):
            await home.selectDm(thread);
          case ChannelScope(:final community, :final channel):
            if (channel.type == 'voice') {
              home.selectVoiceScope(community, channel);
            } else if (community != null) {
              await home.selectChannel(community, channel);
            } else {
              await home.selectStandaloneChannel(channel);
            }
          case null:
            break;
        }
    }
  } catch (error) {
    if (context.mounted && isCurrentAccount()) Toast.error(context, '$error');
  }
}

/// Unified find dialog wired to the live backend + navigation.
Future<void> showFindDialog(
  BuildContext context,
  WidgetRef ref, {
  String initialQuery = '',
  SearchTargetType initialType = SearchTargetType.channel,
  bool communityOnly = false,
}) async {
  final st = ref.read(homeStateProvider.notifier);
  await showEscDialog(
    context: context,
    builder: (ctx) => FindDialog(
      initialQuery: initialQuery,
      initialType: initialType,
      communityOnly: communityOnly,
      search: _RepoFindApi(ref),
      onOpenServer: (hit) async {
        await st.refresh();
        if (ctx.mounted) {
          await _openCommunity(ref, st, hit.communityId, ctx);
        }
      },
      onOpenChannel: (hit) async {
        await st.refresh();
        if (hit.communityId != null) {
          final comms = ref
              .read(homeStateProvider)
              .communities
              .where((c) => c.id == hit.communityId);
          if (comms.isNotEmpty) {
            final chs = comms.first.channels.where(
              (c) => c.id == hit.channelId,
            );
            if (chs.isNotEmpty) {
              await st.selectChannel(comms.first, chs.first);
            }
          }
        } else {
          final mine = ref
              .read(homeStateProvider)
              .myChannels
              .where((c) => c.id == hit.channelId);
          if (mine.isNotEmpty) {
            await st.selectStandaloneChannel(mine.first);
          } else {
            await st.selectStandaloneChannel(hit.toChannel());
          }
        }
      },
      onWriteUser: (nick) async {
        final repo = ref.read(chatRepositoryProvider);
        final dmId = await repo.openDm(nick);
        await st.refresh();
        final match = ref
            .read(homeStateProvider)
            .dms
            .where((d) => d.id == dmId);
        if (match.isNotEmpty) await st.selectDm(match.first);
      },
      onJoinServer: (hit) async {
        await ref.read(chatRepositoryProvider).joinServer(hit.alias);
        await st.refresh();
        if (ctx.mounted) {
          await _openCommunity(ref, st, hit.communityId, ctx);
        }
      },
      onSubscribeChannel: (hit) async {
        await ref.read(chatRepositoryProvider).subscribeChannel(hit.alias);
        await st.refresh();
        final mine = ref
            .read(homeStateProvider)
            .myChannels
            .where((c) => c.id == hit.channelId);
        if (mine.isNotEmpty) {
          await st.selectStandaloneChannel(mine.first);
        } else {
          // Community-bound public channel: access via membership list.
          final comms = ref.read(homeStateProvider).communities;
          for (final comm in comms) {
            final chs = comm.channels.where((c) => c.id == hit.channelId);
            if (chs.isNotEmpty) {
              await st.selectChannel(comm, chs.first);
              return;
            }
          }
          await st.selectStandaloneChannel(hit.toChannel());
        }
      },
    ),
  );
}

Future<void> showInviteDialog(BuildContext context, WidgetRef ref) async {
  final scope = ref.read(homeStateProvider).scope;
  if (scope is! ChannelScope) return;
  final community = scope.community;
  // Standalone channels have no community invites: grant by nick instead.
  if (community == null) {
    await showChannelGrantDialog(context, ref, scope.channel.id);
    return;
  }
  try {
    final code = await ref
        .read(chatRepositoryProvider)
        .createInvite(community.id);
    if (!context.mounted) return;
    await showEscDialog(
      context: context,
      builder: (ctx) => AlertDialog(
        title: const Text('Инвайт-код'),
        content: SelectableText(
          code,
          style: const TextStyle(fontSize: 20, fontWeight: FontWeight.w700),
        ),
        actions: [
          TextButton(
            onPressed: () {
              Clipboard.setData(ClipboardData(text: code));
              Navigator.pop(ctx);
              Toast.success(context, 'Код скопирован');
            },
            child: const Text('Копировать'),
          ),
        ],
      ),
    );
  } catch (e) {
    if (context.mounted) Toast.error(context, '$e');
  }
}

Future<void> showNewDmDialog(BuildContext context, WidgetRef ref) async {
  final nick = TextEditingController();
  final account = ref.read(sessionProvider);
  final research =
      experimentalMlsBuild &&
      ref.read(messageFeaturesProvider).asData?.value.contains('secure_dm_v') ==
          true;
  var secret = false;
  var opening = false;
  Future<void> open(BuildContext ctx, bool secure) async {
    if (opening || !context.mounted || ref.read(sessionProvider) != account) {
      return;
    }
    opening = true;
    try {
      final dmId = await ref
          .read(chatRepositoryProvider)
          .openDm(nick.text.trim());
      if (!ctx.mounted ||
          !context.mounted ||
          ref.read(sessionProvider) != account) {
        return;
      }
      secret = secure;
      Navigator.pop(ctx, dmId);
    } catch (e) {
      if (ctx.mounted && context.mounted) Toast.error(context, '$e');
    } finally {
      opening = false;
    }
  }

  final id = await showEscDialog<String>(
    context: context,
    builder: (ctx) => AlertDialog(
      title: const Text('Новая личка'),
      content: TextField(
        controller: nick,
        decoration: const InputDecoration(hintText: 'Ник пользователя'),
      ),
      actions: [
        TextButton(
          onPressed: () => Navigator.pop(ctx),
          child: const Text('Отмена'),
        ),
        if (research)
          TextButton.icon(
            onPressed: () => open(ctx, true),
            icon: const Icon(Icons.shield_outlined, size: 18),
            label: const Text('Создать секретный чат'),
          ),
        TextButton(
          onPressed: () => open(ctx, false),
          child: const Text('Открыть'),
        ),
      ],
    ),
  );
  if (id != null && context.mounted && ref.read(sessionProvider) == account) {
    await ref.read(homeStateProvider.notifier).refresh();
    if (!context.mounted || ref.read(sessionProvider) != account) return;
    final dms = ref.read(homeStateProvider).dms;
    final found = dms.where((d) => d.id == id);
    if (found.isNotEmpty && context.mounted) {
      final selecting = ref
          .read(homeStateProvider.notifier)
          .selectDm(found.first);
      if (secret) {
        ref.read(secureDestinationProvider.notifier).open(id);
      } else {
        ref.read(secureDestinationProvider.notifier).clear();
      }
      await selecting;
    }
  }
}
