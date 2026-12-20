import 'widgets/social_home.dart';

import 'dart:async';

import 'package:flutter/material.dart';
import 'package:flutter/services.dart';
import 'package:flutter_riverpod/flutter_riverpod.dart';

import '../widgets/action_hints.dart';
import '../app/providers.dart';
import '../app/theme.dart';
import '../settings/settings_screen.dart';
import '../desktop/window.dart';
import '../notify/notify.dart';
import '../transport/grchat_connection.dart';
import '../widgets/connection_banner.dart';
import 'adaptive_workspace.dart';
import 'home_state.dart';
import 'workspace_folders.dart';
import '../call/call_surface.dart';
import '../call/group_call.dart';
import '../call/call_state.dart';
import '../voice/voice_state.dart';
import 'widgets/chat_view.dart';
import 'widgets/community_rail.dart';
import 'widgets/dm_info_panel.dart';
import 'widgets/context_sidebar.dart';
import 'widgets/dialogs.dart';
import 'widgets/members_panel.dart';
import '../secure/secure_navigation.dart';
import '../secure/secure_call_hub.dart';
import 'widgets/missed_banner.dart';

class HomeScreen extends ConsumerStatefulWidget {
  const HomeScreen({super.key});

  @override
  ConsumerState<HomeScreen> createState() => _HomeScreenState();
}

enum _InspectorMode { closed, dock, page }

class _HomeScreenState extends ConsumerState<HomeScreen> {
  final _scaffold = GlobalKey<ScaffoldState>();
  final _navigationRecents = <String>[];
  final _collapsedCategories = <({String communityId, String? categoryId})>{};
  final _inspectorScope = FocusScopeNode(debugLabel: 'Workspace inspector');
  final _inspectorClose = FocusNode(debugLabel: 'Close workspace inspector');
  final _workspaceFocus = FocusNode(debugLabel: "Workspace shortcuts");
  final _searchButton = FocusNode(debugLabel: 'Open universal search');
  final _chatKey = GlobalKey<ChatViewState>();
  String _collectionQuery = '';
  final _queries = <String, String>{};
  final _lastScope = <String, String>{};

  // Keep the user's collection whenever an external navigation target belongs to it.
  void _syncCollection(Scope target) {
    final entry = switch (target) {
      DmScope() => target.key,
      ChannelScope(:final community, :final channel) =>
        community == null ? 'channel:${channel.id}' : 'server:${community.id}',
      _ => null,
    };
    if (entry == null) return;
    if (!ref.read(workspaceFoldersProvider).permits(entry)) {
      final system = target is DmScope
          ? SystemCollection.personal
          : entry.startsWith('server:')
          ? SystemCollection.servers
          : SystemCollection.channels;
      ref.read(workspaceFoldersProvider.notifier).select(null, system: system);
    }
    _lastScope[ref.read(workspaceFoldersProvider).scopeId] = target.key;
  }

  void _browseSection() {
    final section = ref.read(workspaceFoldersProvider);
    if (section.current == null && section.system == SystemCollection.all) {
      return;
    }
    final data = ref.read(homeStateProvider);
    final current = data.scope;
    final home = ref.read(homeStateProvider.notifier);
    final key = _lastScope[section.scopeId];
    if (current != null &&
        section.permits(switch (current) {
          ChannelScope(:final community, :final channel) =>
            community == null
                ? 'channel:${channel.id}'
                : 'server:${community.id}',
          _ => current.key,
        })) {
      if (_social) setState(() => _social = false);
      return;
    }
    if (key != null) {
      for (final dm in data.dms) {
        if (key == 'd:${dm.id}' && section.permits(key)) {
          unawaited(home.selectDm(dm));
          return;
        }
      }
      for (final ch in data.myChannels) {
        if (key == 'c:${ch.id}' && section.permits('channel:${ch.id}')) {
          unawaited(home.selectStandaloneChannel(ch));
          return;
        }
      }
      for (final server in data.communities) {
        if (!section.permits('server:${server.id}')) continue;
        for (final channel in server.channels) {
          if (key == 'c:${channel.id}' && channel.type == 'text') {
            unawaited(home.selectChannel(server, channel));
            return;
          }
        }
      }
    }
    // Never open an arbitrary unread conversation.
    _showSocial();
  }

  bool _social = false;
  int _socialSelection = 0;
  void _showSocial() {
    _scaffold.currentState?.closeDrawer();
    _workspaceFocus.requestFocus();
    setState(() {
      _closeInspector(restoreFocus: false);
      _searchOpen = false;
      _socialSelection = ref.read(homeStateProvider.notifier).selectionRevision;
      _social = true;
    });
  }

  bool _searchOpen = false;
  _InspectorMode _inspector = _InspectorMode.closed;
  String? _visitedInspectorKey;
  FocusNode? _focusBeforeInspector;
  AdaptiveWorkspaceLayout? _workspaceLayout;
  StreamSubscription<ConnStatus>? _connSub;
  bool _wasDown = false;

  @override
  void initState() {
    super.initState();
    Future.microtask(() {
      ref.read(homeStateProvider.notifier).init();
      ref.read(callStateProvider.notifier).ensureListening();
      ref.read(groupCallProvider.notifier).ensureListening();
      ref.read(voiceStateProvider.notifier).ensureListening();
    });
    _connSub = ref.read(connectionProvider).status.listen((s) async {
      if (s != ConnStatus.connected) {
        _wasDown = true;
        return;
      }
      if (!_wasDown) return;
      _wasDown = false;
      final ok = await ref.read(homeStateProvider.notifier).resync();
      if (!ok && mounted) {
        await ref.read(connectionProvider).dispose();
        ref.read(sessionProvider.notifier).set(null);
      }
    });
  }

  @override
  void dispose() {
    _connSub?.cancel();
    _inspectorClose.dispose();
    _inspectorScope.dispose();
    _workspaceFocus.dispose();
    _searchButton.dispose();
    super.dispose();
  }

  void _toggleInspector() {
    if (_inspector != _InspectorMode.closed) {
      setState(_closeInspector);
      return;
    }
    _focusBeforeInspector = FocusManager.instance.primaryFocus;
    setState(() {
      _visitedInspectorKey = ref.read(homeStateProvider).scope?.key;
      _inspector = _workspaceLayout?.canDockDetails == true
          ? _InspectorMode.dock
          : _InspectorMode.page;
    });
    if (_inspector == _InspectorMode.page) {
      WidgetsBinding.instance.addPostFrameCallback((_) {
        if (mounted && _inspector == _InspectorMode.page) {
          _inspectorClose.requestFocus();
        }
      });
    }
  }

  void _closeInspector({bool restoreFocus = true}) {
    _inspector = _InspectorMode.closed;
    final previous = restoreFocus ? _focusBeforeInspector : null;
    _focusBeforeInspector = null;
    WidgetsBinding.instance.addPostFrameCallback((_) {
      if (mounted &&
          _inspector == _InspectorMode.closed &&
          previous?.context?.mounted == true &&
          previous!.canRequestFocus) {
        previous.requestFocus();
      }
    });
  }

  @override
  Widget build(BuildContext context) {
    // Keep the opt-in inbox alive even when neither sidebar nor DM is mounted.
    if (ref.watch(secureCallHubProvider) != null) {
      ref.listen(secureInboxProvider, (_, _) {});
    }
    // Incoming call: bring the window forward + system notification.
    // The overlay handles accept/decline; the toast covers tray mode.
    ref.listen<ActiveCall?>(callStateProvider, (prev, next) {
      final backend = ref.read(notifyBackendProvider);
      if (next != null &&
          !next.outgoing &&
          next.phase == CallPhase.ringing &&
          (prev?.callId != next.callId)) {
        () async {
          final scaffold = _scaffold.currentState;
          if (scaffold?.isDrawerOpen == true) scaffold!.closeDrawer();
          await focusWindow();
          // Keep the verified pair, media type and call ID out of OS history.
          if (!mounted ||
              next.protection != null ||
              ref.read(callStateProvider)?.callId != next.callId ||
              ref.read(callStateProvider)?.phase != CallPhase.ringing) {
            return;
          }
          final st = ref.read(callStateProvider.notifier);
          backend.showCall(
            tag: 'call:${next.callId}',
            title: next.video ? 'Входящий видеозвонок' : 'Входящий звонок',
            body: next.peerNick,
            onOpen: () => focusWindow(),
            onDecline: () {
              if (mounted &&
                  ref.read(callStateProvider)?.callId == next.callId) {
                st.decline();
              }
            },
          );
        }();
      }
      if (next == null && prev != null && prev.protection == null) {
        backend.cancel('call:${prev.callId}');
      }
    });
    ref.listen(sessionProvider.select((session) => session?.userId), (_, _) {
      _social = false;
      _collectionQuery = '';
      _queries.clear();
      _lastScope.clear();
      _navigationRecents.clear();
      _collapsedCategories.clear();
      _inspector = _InspectorMode.closed;
      _visitedInspectorKey = null;
      _focusBeforeInspector = null;
      _searchOpen = false;
    });
    ref.listen(workspaceFoldersProvider.select((f) => f.scopeId), (old, next) {
      if (old != null) _queries[old] = _collectionQuery;
      _collectionQuery = _queries[next] ?? '';
    });
    ref.listen(homeStateProvider.select((data) => data.activeCommunityId), (
      previous,
      id,
    ) {
      if (id != null &&
          !ref.read(workspaceFoldersProvider).permits('server:$id')) {
        ref
            .read(workspaceFoldersProvider.notifier)
            .select(null, system: SystemCollection.servers);
      }
    });
    ref.listen(homeStateProvider.select((data) => data.scope), (before, after) {
      if (after != null && before?.key != after.key) _syncCollection(after);
      if (_social &&
          after != null &&
          (before?.key != after.key ||
              _socialSelection !=
                  ref.read(homeStateProvider.notifier).selectionRevision)) {
        setState(() => _social = false);
      }
    });
    ref.listen(homeStateProvider.select((data) => data.scope?.key), (
      previous,
      key,
    ) {
      if (_inspector != _InspectorMode.closed && key != _visitedInspectorKey) {
        _inspector = _InspectorMode.closed;
        _focusBeforeInspector = null;
      }
      if (key != null) {
        _navigationRecents
          ..remove(key)
          ..insert(0, key);
        if (_navigationRecents.length > 12) _navigationRecents.removeLast();
      }
      final scaffold = _scaffold.currentState;
      if (scaffold?.isDrawerOpen == true) scaffold!.closeDrawer();
    });
    ref.listen(secureDestinationProvider, (before, after) {
      if (before == null && after == null) return;
      if (_social || _inspector != _InspectorMode.closed) {
        setState(() {
          _social = false;
          _inspector = _InspectorMode.closed;
          _focusBeforeInspector = null;
        });
      }
      final scaffold = _scaffold.currentState;
      if (scaffold?.isDrawerOpen == true) scaffold!.closeDrawer();
    });
    final colors = GrchatColors.of(context);
    final scope = ref.watch(homeStateProvider.select((data) => data.scope));
    final communityOpen = ref.watch(
      homeStateProvider.select((data) => data.activeCommunityId != null),
    );
    return Scaffold(
      backgroundColor: colors.bgApp,
      key: _scaffold,
      drawer: _drawer(
        context,
        title: 'Навигация',
        width: 310,
        close: () => _scaffold.currentState?.closeDrawer(),
        child: _navigation(context),
      ),
      body: CallbackShortcuts(
        bindings: {
          const SingleActivator(LogicalKeyboardKey.keyK, control: true): () =>
              _showPlaces(context),
        },
        child: Focus(
          focusNode: _workspaceFocus,
          autofocus: true,
          child: LayoutBuilder(
            builder: (ctx, constraints) {
              final broadcast =
                  scope is ChannelScope && scope.community == null;
              final canInspect = scope != null && !broadcast;
              final layout = _workspaceLayout = AdaptiveWorkspaceLayout.resolve(
                width: constraints.maxWidth,
                textScale: MediaQuery.textScalerOf(context).scale(14) / 14,
                publication: broadcast && !communityOpen,
                detailsRequested:
                    canInspect && _inspector == _InspectorMode.dock,
                previous: _workspaceLayout,
              );
              if (!canInspect ||
                  (_inspector == _InspectorMode.dock && !layout.dockDetails)) {
                if (_inspector != _InspectorMode.closed) {
                  _closeInspector(restoreFocus: _inspectorScope.hasFocus);
                }
              }
              final page = canInspect && _inspector == _InspectorMode.page;
              return Stack(
                children: [
                  Column(
                    children: [
                      if ((!layout.rail && (!layout.hasSidebar || page)) ||
                          _searchOpen)
                        _toolbar(
                          context,
                          compact: !layout.rail,
                          showNavigation: !page && !layout.rail,
                        ),
                      const ConnectionBanner(),
                      const MissedBanner(),
                      Expanded(
                        child: Stack(
                          fit: StackFit.expand,
                          children: [
                            Offstage(
                              offstage: _searchOpen,
                              child: ExcludeFocus(
                                excluding: _searchOpen,
                                child: Padding(
                                  padding: EdgeInsets.fromLTRB(
                                    layout.inset,
                                    layout.inset,
                                    layout.inset,
                                    layout.inset,
                                  ),
                                  child: SizedBox.expand(
                                    child: Stack(
                                      fit: StackFit.expand,
                                      children: [
                                        Offstage(
                                          offstage: page,
                                          child: ExcludeFocus(
                                            excluding: page,
                                            child: TickerMode(
                                              enabled: !page,
                                              child: Row(
                                                children: [
                                                  _dockNavigation(
                                                    context,
                                                    layout,
                                                    constraints.maxWidth,
                                                  ),
                                                  Expanded(
                                                    key: const ValueKey(
                                                      'conversation',
                                                    ),
                                                    child: WorkspacePane(
                                                      radius: layout.rail
                                                          ? 14
                                                          : 0,
                                                      child: Stack(
                                                        fit: StackFit.expand,
                                                        children: [
                                                          Offstage(
                                                            offstage: _social,
                                                            child: ExcludeFocus(
                                                              excluding:
                                                                  _social,
                                                              child: TickerMode(
                                                                enabled:
                                                                    !_social,
                                                                child: ChatView(
                                                                  key: _chatKey,
                                                                  short:
                                                                      constraints
                                                                          .maxHeight <
                                                                      420,
                                                                  onToggleMembers:
                                                                      _toggleInspector,
                                                                  onInvite: () =>
                                                                      showInviteDialog(
                                                                        context,
                                                                        ref,
                                                                      ),
                                                                ),
                                                              ),
                                                            ),
                                                          ),
                                                          if (_social)
                                                            SocialHome(
                                                              onPost:
                                                                  (
                                                                    scope,
                                                                    id,
                                                                  ) => _chatKey
                                                                      .currentState
                                                                      ?.openPost(
                                                                        scope,
                                                                        id,
                                                                      ),
                                                              onBack: () =>
                                                                  setState(
                                                                    () => _social =
                                                                        false,
                                                                  ),
                                                            ),
                                                        ],
                                                      ),
                                                    ),
                                                  ),
                                                  if (layout.dockDetails)
                                                    const SizedBox(
                                                      width:
                                                          AdaptiveWorkspaceLayout
                                                              .detailsWidth,
                                                    ),
                                                ],
                                              ),
                                            ),
                                          ),
                                        ),
                                        if (canInspect &&
                                            scope.key == _visitedInspectorKey)
                                          Positioned(
                                            key: ValueKey((
                                              'workspace-details',
                                              scope.key,
                                            )),
                                            top: 0,
                                            bottom: 0,
                                            right: 0,
                                            width: page
                                                ? constraints.maxWidth -
                                                      2 * layout.inset
                                                : AdaptiveWorkspaceLayout
                                                      .detailsWidth,
                                            child: Offstage(
                                              offstage:
                                                  _inspector ==
                                                  _InspectorMode.closed,
                                              child: ExcludeFocus(
                                                excluding:
                                                    _inspector ==
                                                    _InspectorMode.closed,
                                                child: SizedBox.expand(
                                                  key: const ValueKey(
                                                    'workspace-details',
                                                  ),
                                                  child: WorkspacePane(
                                                    gap: page ? 0 : 8,
                                                    child: _detailsInspector(
                                                      scope,
                                                      page: page,
                                                    ),
                                                  ),
                                                ),
                                              ),
                                            ),
                                          ),
                                      ],
                                    ),
                                  ),
                                ),
                              ),
                            ),
                            if (_searchOpen)
                              Padding(
                                padding: EdgeInsets.all(layout.inset),
                                child: Row(
                                  children: [
                                    if (layout.rail)
                                      WorkspacePane(
                                        endGap: layout.gap,
                                        child: CommunityRail(
                                          onHome: _showSocial,
                                          expanded:
                                              layout.railMode ==
                                              WorkspaceRail.expanded,
                                          onBrowse: () {
                                            setState(() => _searchOpen = false);
                                            _browseSection();
                                          },
                                          onAddServer: () =>
                                              showAddMenu(context, ref),
                                        ),
                                      ),
                                    Expanded(
                                      child: WorkspacePane(
                                        child: UniversalSearchPage(
                                          onPost: (scope, id) {
                                            setState(() => _searchOpen = false);
                                            _chatKey.currentState?.openPost(
                                              scope,
                                              id,
                                            );
                                          },
                                          recentKeys: List.of(
                                            _navigationRecents,
                                          ),
                                          onBack: () {
                                            setState(() => _searchOpen = false);
                                            _searchButton.requestFocus();
                                          },
                                        ),
                                      ),
                                    ),
                                  ],
                                ),
                              ),
                          ],
                        ),
                      ),
                    ],
                  ),
                  const CallOverlayHost(),
                ],
              );
            },
          ),
        ),
      ),
    );
  }

  Widget _drawer(
    BuildContext context, {
    required String title,
    required double width,
    required VoidCallback close,
    required Widget child,
  }) {
    final colors = GrchatColors.of(context);
    return Drawer(
      backgroundColor: colors.bgSidebar,
      elevation: GrchatDepth.overlay.elevation,
      shadowColor: GrchatDepth.shadow(Theme.brightnessOf(context)),
      surfaceTintColor: Colors.transparent,
      width: width,
      child: SafeArea(
        child: Column(
          children: [
            Padding(
              padding: const EdgeInsets.only(left: 14, right: 4),
              child: Row(
                children: [
                  Expanded(
                    child: Text(
                      title,
                      style: Theme.of(context).textTheme.titleMedium,
                    ),
                  ),
                  IconButton(
                    tooltip: 'Закрыть панель',
                    onPressed: close,
                    icon: const Icon(Icons.close),
                  ).labelOnly,
                ],
              ),
            ),
            const SizedBox(height: 4),
            Expanded(child: child),
          ],
        ),
      ),
    );
  }

  Widget _details(Scope? scope) => scope is DmScope && !scope.thread.isGroup
      ? const DmInfoPanel()
      : const MembersPanel();

  Widget _dockNavigation(
    BuildContext context,
    AdaptiveWorkspaceLayout layout,
    double viewport,
  ) {
    final expanded = layout.railMode == WorkspaceRail.expanded;
    final railWidth = layout.railExtent;
    final total = railWidth + layout.sidebar + 2 * layout.gap;
    final reserved = layout.dockDetails
        ? AdaptiveWorkspaceLayout.detailsWidth
        : 0;
    final available =
        (viewport - 2 * layout.inset - layout.readingMinimum - reserved).clamp(
          0.0,
          viewport,
        );
    return TweenAnimationBuilder<double>(
      tween: Tween(end: total),
      duration: MediaQuery.disableAnimationsOf(context)
          ? Duration.zero
          : const Duration(milliseconds: 150),
      curve: Curves.easeOutCubic,
      builder: (context, occupied, child) {
        final width = occupied.clamp(0.0, available);
        if (width <= 0 || total == 0) return SizedBox(width: width);
        return SizedBox(
          width: width,
          child: ClipRect(
            child: OverflowBox(
              alignment: AlignmentDirectional.centerStart,
              minWidth: total,
              maxWidth: total,
              child: child,
            ),
          ),
        );
      },
      child: Row(
        children: [
          if (layout.rail)
            SizedBox(
              width: railWidth + layout.gap,
              child: WorkspacePane(
                endGap: layout.gap,
                child: CommunityRail(
                  onHome: _showSocial,
                  onBrowse: _browseSection,
                  expanded: expanded,
                  onAddServer: () => showAddMenu(context, ref),
                ),
              ),
            ),
          if (layout.hasSidebar)
            SizedBox(
              width: layout.sidebar + layout.gap,
              child: WorkspacePane(
                endGap: layout.gap,
                child: layout.rail
                    ? _contextSidebar(context)
                    : Column(
                        children: [
                          Expanded(child: _contextSidebar(context)),
                          Row(
                            children: [
                              Expanded(
                                child: TextButton.icon(
                                  onPressed: () =>
                                      _scaffold.currentState?.openDrawer(),
                                  icon: const Icon(Icons.grid_view_outlined),
                                  label: const Text('Разделы'),
                                ),
                              ),
                              IconButton.filled(
                                tooltip: 'Начать общение',
                                onPressed: () => showAddMenu(context, ref),
                                icon: const Icon(Icons.add),
                              ),
                            ],
                          ),
                        ],
                      ),
              ),
            ),
        ],
      ),
    );
  }

  Widget _detailsInspector(Scope scope, {required bool page}) {
    final title = scope is DmScope && !scope.thread.isGroup
        ? 'Профиль'
        : 'Участники';
    final titleStyle = Theme.of(context).textTheme.titleMedium;
    void close() => setState(_closeInspector);
    _inspectorScope.traversalEdgeBehavior = page
        ? TraversalEdgeBehavior.closedLoop
        : TraversalEdgeBehavior.parentScope;
    return CallbackShortcuts(
      bindings: {const SingleActivator(LogicalKeyboardKey.escape): close},
      child: FocusScope(
        node: _inspectorScope,
        child: Material(
          color: GrchatColors.of(context).bgSidebar,
          child: Column(
            children: [
              Padding(
                padding: const EdgeInsets.only(left: 14, right: 4),
                child: Row(
                  children: [
                    if (page)
                      IconButton(
                        focusNode: _inspectorClose,
                        tooltip: 'Назад к переписке',
                        onPressed: close,
                        icon: const Icon(Icons.arrow_back),
                      ).labelOnly,
                    Expanded(
                      child: Text(
                        title,
                        overflow: TextOverflow.ellipsis,
                        style: titleStyle,
                      ),
                    ),
                    if (!page)
                      IconButton(
                        focusNode: _inspectorClose,
                        tooltip: 'Закрыть панель',
                        onPressed: close,
                        icon: const Icon(Icons.close),
                      ).labelOnly,
                  ],
                ),
              ),
              Expanded(
                child: page
                    ? Align(
                        alignment: Alignment.topCenter,
                        child: ConstrainedBox(
                          constraints: const BoxConstraints(maxWidth: 720),
                          child: SizedBox.expand(child: _details(scope)),
                        ),
                      )
                    : _details(scope),
              ),
            ],
          ),
        ),
      ),
    );
  }

  Future<void> _showPlaces(BuildContext context) =>
      showQuickNav(context, ref, recentKeys: List.of(_navigationRecents));

  Widget _contextSidebar(BuildContext context) => ContextSidebar(
    social: _social,
    onGlobal: () => setState(() => _searchOpen = true),
    onPlaces: () => _showPlaces(context),
    initialQuery: _collectionQuery,
    onQuery: (value) => _collectionQuery = value,
    onClear: _workspaceFocus.requestFocus,
    onNewDm: () => showNewDmDialog(context, ref),
    collapsedCategories: _collapsedCategories,
  );

  Widget _navigation(BuildContext context) {
    final communityOpen = ref.watch(
      homeStateProvider.select((data) => data.activeCommunityId != null),
    );
    return DefaultTabController(
      length: 2,
      child: Column(
        children: [
          TabBar(
            tabs: [
              Tab(
                text: communityOpen
                    ? 'Комнаты'
                    : ref.watch(workspaceFoldersProvider).personal
                    ? 'Переписки'
                    : 'Содержимое',
              ),
              const Tab(text: 'Пространства'),
            ],
          ),
          Expanded(
            child: Builder(
              builder: (context) => TabBarView(
                children: [
                  _contextSidebar(context),
                  CommunityRail(
                    onHome: _showSocial,
                    expanded: true,
                    drawer: true,
                    onBrowse: () =>
                        DefaultTabController.of(context).animateTo(0),
                    onAddServer: () => showAddMenu(context, ref),
                  ),
                ],
              ),
            ),
          ),
        ],
      ),
    );
  }

  Widget _toolbar(
    BuildContext context, {
    required bool compact,
    required bool showNavigation,
  }) {
    final colors = GrchatColors.of(context);
    return Padding(
      padding: EdgeInsets.symmetric(horizontal: compact ? 4 : 12),
      child: SizedBox(
        height: 48,
        child: Row(
          children: [
            if (showNavigation)
              IconButton(
                tooltip: 'Открыть навигацию',
                onPressed: () => _scaffold.currentState?.openDrawer(),
                icon: const Icon(Icons.menu_rounded),
              ).labelOnly,
            const SizedBox(width: 8),
            Expanded(
              child: Text(
                'GRChat',
                maxLines: 1,
                overflow: TextOverflow.ellipsis,
                style: TextStyle(
                  color: colors.textPrimary,
                  fontSize: 18,
                  fontWeight: FontWeight.w800,
                  letterSpacing: -.6,
                ),
              ),
            ),
            if (compact &&
                showNavigation &&
                _workspaceLayout?.hasSidebar == false)
              IconButton(
                tooltip: 'Начать общение',
                onPressed: () => showAddMenu(context, ref),
                icon: Icon(
                  Icons.add_circle_outline_rounded,
                  color: colors.accent,
                ),
              ),
            if (!compact)
              TextButton.icon(
                onPressed: () => _showPlaces(context),
                icon: const Icon(Icons.swap_horiz_rounded, size: 19),
                label: const Text('Перейти · Ctrl+K'),
              ),
            IconButton(
              focusNode: _searchButton,
              tooltip: 'Поиск',
              onPressed: () => setState(() => _searchOpen = true),
              icon: const Icon(Icons.search_rounded),
            ).labelOnly,
            IconButton(
              tooltip: 'Настройки приложения',
              style: IconButton.styleFrom(minimumSize: const Size.square(44)),
              onPressed: () => Navigator.push(
                context,
                MaterialPageRoute(builder: (_) => const SettingsScreen()),
              ),
              icon: const Icon(Icons.settings_outlined),
            ).labelOnly,
          ],
        ),
      ),
    );
  }
}
