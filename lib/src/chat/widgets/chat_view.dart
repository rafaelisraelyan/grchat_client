import 'dart:async';

import 'package:file_picker/file_picker.dart';
import 'package:flutter/material.dart';
import 'package:flutter/rendering.dart' show ScrollDirection;
import 'package:flutter/services.dart';
import 'package:flutter_riverpod/flutter_riverpod.dart';
import 'package:window_manager/window_manager.dart';

import '../../desktop/motion_window.dart';
import '../../app/providers.dart';
import '../../app/theme.dart';
import '../../auth/auth_repository.dart' show GrchatException;
import '../../call/call_state.dart';
import '../../call/group_call.dart';
import '../../call/media_session.dart';
import '../../desktop/desktop_log.dart';
import '../../media/media_cache_provider.dart';
import '../../media/media_capture.dart';
import '../../search/search_address.dart';
import '../../secure/secure_call_hub.dart';
import '../../secure/secure_dm.dart';
import '../../secure/secure_dm_screen.dart';
import '../../secure/secure_navigation.dart';
import '../../settings/workspace_preferences.dart';
import '../../transport/client_request_id.dart';
import '../../voice/voice_state.dart';
import '../../widgets/action_hints.dart';
import '../../widgets/atlas_motion.dart';
import '../../widgets/avatar.dart';
import '../../widgets/toast.dart';
import '../adaptive_workspace.dart';
import '../broadcast_notifications.dart';
import '../chat_repository.dart';
import '../community_channel_access.dart';
import '../file_api.dart';
import '../home_state.dart';
import '../models.dart';
import '../pending_operations.dart';
import '../pending_publication.dart';
import '../post_repository.dart';
import '../post_state.dart';
import '../presence_text.dart';
import 'album_order.dart';
import 'broadcast_composer.dart';
import 'channel_feed.dart';
import 'channel_info.dart';
import 'dialogs.dart';
import 'empty_chat.dart';
import 'forward_composer.dart';
import 'history_motion.dart';
import 'media_composer.dart';
import 'message_list.dart';
import 'message_motion.dart';
import 'ordinary_pins.dart';
import 'ownership_dialog.dart';
import 'pending_message_banner.dart';
import 'post_comments.dart';
import 'post_engagement.dart';
import 'publication_tools.dart';
import 'reaction_motion.dart';
import 'saved_messages.dart';
import 'unread_navigator.dart';

part 'compact_chat_navigation.dart';

final _secureLocalStateProvider = FutureProvider.autoDispose
    .family<bool, (String, String, String)>((ref, scope) {
      final (server, account, dm) = scope;
      return SecureDm.hasLocalState(
        serverId: server,
        accountId: account,
        dmId: dm,
      );
    });

/// Center column: header, message list, composer.
class ChatView extends ConsumerStatefulWidget {
  const ChatView({
    super.key,
    required this.onToggleMembers,
    required this.onInvite,
    this.short = false,
  });

  final VoidCallback onToggleMembers;
  final VoidCallback onInvite;
  final bool short;

  @override
  ConsumerState<ChatView> createState() => ChatViewState();
}

class ChatViewState extends ConsumerState<ChatView>
    with WidgetsBindingObserver {
  Timer? _readingTimer;
  String? _lastMark;
  int _readTicket = 0;

  @override
  void didChangeAppLifecycleState(AppLifecycleState state) {
    _readTicket++;
    _readingTimer?.cancel();
    if (state == AppLifecycleState.resumed) _queueRead();
  }

  void _queueRead() {
    _readingTimer?.cancel();
    final ticket = ++_readTicket;
    if (_securePane != null) return;
    final session = ref.read(sessionProvider);
    final scope = _historyKey(ref.read(homeStateProvider).scope);
    if (scope == null || session == null) return;
    _readingTimer = Timer(const Duration(milliseconds: 650), () async {
      bool current() =>
          mounted &&
          ticket == _readTicket &&
          ref.read(sessionProvider) == session &&
          ref.read(homeStateProvider).scope?.key == scope &&
          ModalRoute.of(context)?.isCurrent == true &&
          WidgetsBinding.instance.lifecycleState == AppLifecycleState.resumed &&
          TickerMode.valuesOf(context).enabled &&
          _hasScrollMetrics &&
          !_adjustingHistory &&
          !_scroll.position.isScrollingNotifier.value;
      if (!current()) return;
      try {
        if (!await windowManager.isFocused() || !current()) return;
        final home = ref.read(homeStateProvider.notifier);
        final data = ref.read(homeStateProvider);
        final first = home.firstUnread[scope];
        if (first == null || data.loading) return;
        final visible = _messageListKey.currentState?.visibleForRead(
          _scroll.position,
        );
        if (visible == null || !visible.contains(first)) return;
        Message? target;
        for (final message in data.messages.skipWhile((m) => m.id != first)) {
          if (message.authorId == session.userId || message.isCall) continue;
          if (!visible.contains(message.id)) break;
          target = message;
        }
        if (target == null || target.id == _lastMark || !current()) return;
        _lastMark = target.id;
        try {
          await home.markRead(target);
        } finally {
          _lastMark = null;
        }
      } catch (_) {
        /* Unsupported focus query or closed socket: leave unread. */
      }
    });
  }

  final _readingArea = GlobalKey();
  static const _nearHistoryEnd = 72.0;
  final _input = TextEditingController();
  final _draftsByScope = <String, TextEditingValue>{};
  TextEditingValue? _draftBeforeEdit;
  final _inputFocus = FocusNode();
  final _scroll = ScrollController();
  final _removals = GlobalKey<HistoryMotionState>();
  int? _motionRevision;
  final _messageListKey = GlobalKey<MessageListState>();
  final _readingLocations =
      <String, ({MessageViewportAnchor anchor, double pixels})>{};
  ({String scope, Size size, TextScaler textScale})? _historyViewport;
  int _scrollGeneration = 0;
  int _newMessages = 0;
  bool _adjustingHistory = false;
  bool _followsHistoryEnd = true;
  bool _atHistoryEnd = true;
  bool _locationPending = false;
  final _discussionDrafts = <PostDiscussionId, PostDiscussionDraft>{};
  final _discussionFocus = FocusNode(debugLabel: 'Post discussion');
  FocusNode? _focusBeforeDiscussion;
  Message? _discussionPost;
  bool _broadcastDocked = false;
  bool _broadcastInfoOpen = false;
  final _feedHighlights = ValueNotifier<String?>(null);
  Timer? _feedHighlightTimer;
  String? _feedCenter;
  String? _feedScope;
  final _feedViewportKey = GlobalKey();
  ({String scope, double width, TextScaler scaler})? _feedLayout;
  int _feedRelayout = 0;
  int _feedNavigation = 0;
  bool _typingSent = false;
  Timer? _typingTimer;
  double? _uploading;
  bool _cancelUpload = false;
  final _sendingText = <String>{};
  final _pendingText =
      <String, ({String text, String? reply, String? quote})>{};
  bool _replySending = false;
  String? _pendingReplyId;
  (String, String, String, String?)? _pendingReply;

  @override
  void initState() {
    super.initState();
    WidgetsBinding.instance.addObserver(this);
    _scroll.addListener(_onScroll);
  }

  @override
  void dispose() {
    WidgetsBinding.instance.removeObserver(this);
    _readingTimer?.cancel();
    _typingTimer?.cancel();
    _scroll.removeListener(_onScroll);
    _input.dispose();
    _inputFocus.dispose();
    _discussionFocus.dispose();
    _feedHighlightTimer?.cancel();
    _feedHighlights.dispose();
    _scroll.dispose();
    for (final draft in _discussionDrafts.values) {
      draft.dispose();
    }
    super.dispose();
  }

  void _finishCaptureIn(String scopeKey) {
    if (ref.read(mediaCaptureProvider).scopeKey != scopeKey) return;
    unawaited(ref.read(mediaCaptureProvider.notifier).finishWhenLeaving());
  }

  String? _historyKey(Scope? scope) => switch (scope) {
    DmScope() => scope.key,
    ChannelScope()
        when scope.community != null && scope.channel.type == 'text' =>
      scope.key,
    _ => null,
  };

  bool get _hasScrollMetrics =>
      _scroll.hasClients && _scroll.position.hasContentDimensions;

  void _afterFrame(VoidCallback callback) {
    WidgetsBinding.instance.addPostFrameCallback((_) => callback());
    WidgetsBinding.instance.ensureVisualUpdate();
  }

  void _rememberLocation(String key) {
    if (!_hasScrollMetrics) return;
    final position = _scroll.position;
    if (position.extentAfter <= _nearHistoryEnd) {
      _readingLocations.remove(key);
      return;
    }
    final anchor = _messageListKey.currentState?.visibleAnchor(position);
    if (anchor != null) {
      _readingLocations[key] = (anchor: anchor, pixels: position.pixels);
    }
  }

  void _sampleLocationAfterLayout(String key) {
    if (_locationPending) return;
    _locationPending = true;
    _afterFrame(() {
      _locationPending = false;
      if (!mounted || _adjustingHistory) return;
      if (_historyKey(ref.read(homeStateProvider).scope) == key) {
        _rememberLocation(key);
      }
    });
  }

  void _onScroll({bool settledLayout = false}) {
    _queueRead();
    if (!_hasScrollMetrics || _adjustingHistory) return;
    final data = ref.read(homeStateProvider);
    final key = _historyKey(data.scope);
    final position = _scroll.position;
    if (key != null) {
      // Scroll listeners can fire before lazy children have been laid out at
      // this offset. The position itself is current, the visible rows are not.
      _followsHistoryEnd = position.extentAfter <= _nearHistoryEnd;
      _atHistoryEnd = position.extentAfter <= 1;
      if (settledLayout) {
        // The restored row was measured in this frame. Sampling one frame
        // later can pick up a different row during a continuous window resize.
        _rememberLocation(key);
      } else {
        _sampleLocationAfterLayout(key);
      }
      if (_newMessages > 0 && position.extentAfter <= 1) {
        _afterFrame(() {
          if (!mounted || !_hasScrollMetrics || _newMessages == 0) return;
          if (_historyKey(ref.read(homeStateProvider).scope) == key &&
              _scroll.position.extentAfter <= 1) {
            setState(() => _newMessages = 0);
          }
        });
      }
    }

    if (position.extentBefore > 200) return;
    if (data.loadingOlder || !data.hasMore || data.messages.isEmpty) return;
    final home = ref.read(homeStateProvider.notifier);
    if (key != null) {
      // The state listener preserves the laid-out reading anchor on prepend.
      unawaited(home.loadOlder());
      return;
    }

    // Keep the publication feed's existing scrolling policy.
    final scopeKey = data.scope?.key;
    final previousMax = position.maxScrollExtent;
    final previousPixels = position.pixels;
    unawaited(
      home.loadOlder().then((count) {
        if (count == 0 || !mounted) return;
        _afterFrame(() {
          if (!mounted ||
              !_hasScrollMetrics ||
              ref.read(homeStateProvider).scope?.key != scopeKey) {
            return;
          }
          final current = _scroll.position;
          final grown = current.maxScrollExtent - previousMax;
          _scroll.jumpTo(
            (previousPixels + grown).clamp(0.0, current.maxScrollExtent),
          );
        });
      }),
    );
  }

  bool _isCurrentScroll(String key, int generation) =>
      mounted &&
      _scrollGeneration == generation &&
      _historyKey(ref.read(homeStateProvider).scope) == key;

  void _finishHistoryScroll(
    String key,
    int generation, {
    bool settledLayout = false,
  }) {
    if (!_isCurrentScroll(key, generation)) return;
    _adjustingHistory = false;
    _onScroll(settledLayout: settledLayout);
  }

  void _moveToLatest(String key, {bool animate = false}) {
    final generation = ++_scrollGeneration;
    _adjustingHistory = true;
    _followsHistoryEnd = true;

    void settle([int attempts = 0]) {
      _afterFrame(() {
        if (!_isCurrentScroll(key, generation)) return;
        if (!_hasScrollMetrics ||
            _scroll.position.extentAfter <= 1 ||
            attempts == 7) {
          _finishHistoryScroll(key, generation);
          return;
        }
        // A lazy list can revise its end after building the final rows.
        _scroll.jumpTo(_scroll.position.maxScrollExtent);
        settle(attempts + 1);
      });
    }

    if (!animate) {
      settle();
      return;
    }
    _afterFrame(() async {
      if (!_isCurrentScroll(key, generation)) return;
      if (_hasScrollMetrics && !AtlasMotion.disabled(context)) {
        final dy = _scroll.position.extentAfter;
        final compensate = dy >= 3 && dy <= 150;
        await _scroll.animateTo(
          _scroll.position.maxScrollExtent,
          duration: Duration(milliseconds: compensate ? 265 : 180),
          curve: compensate ? AtlasMotion.out : Curves.easeOut,
        );
      }
      if (_isCurrentScroll(key, generation)) settle();
    });
  }

  /// Seek inside the main list. Paging uses the same scoped history as
  /// scrolling, so stale responses are rejected by HomeState as well.
  Future<void> _navigateToMessage(String key, String id) async {
    final generation = ++_scrollGeneration;
    final session = ref.read(sessionProvider);
    final home = ref.read(homeStateProvider.notifier);
    final revision = home.selectionRevision;
    bool current() =>
        _isCurrentScroll(key, generation) &&
        ref.read(sessionProvider) == session &&
        ref.read(homeStateProvider.notifier) == home &&
        home.selectionRevision == revision &&
        _securePane == null;
    _adjustingHistory = true;
    _followsHistoryEnd = false;
    _atHistoryEnd = false;
    _seekGeneration = generation;
    try {
      while (current()) {
        final data = ref.read(homeStateProvider);
        if (data.messages.any((m) => m.id == id)) break;
        if (!data.hasMore || data.messages.isEmpty) break;
        if (data.loadingOlder) {
          // A manual scroll may already have requested this older page.
          await Future<void>.delayed(const Duration(milliseconds: 60));
          continue;
        }
        if (await home.loadOlder() == 0) break;
      }
      if (!mounted || !current()) return;
      final messages = ref.read(homeStateProvider).messages;
      final index = messages.indexWhere((m) => m.id == id);
      if (index < 0) {
        if (ref.read(homeStateProvider).error == HomeState.historyFrameError) {
          return;
        }
        Toast.show(context, 'Не удалось найти сообщение в переписке.');
        return;
      }
      // Lazy groups can have very different heights. Estimate the first
      // movement by index, then narrow the interval using laid-out rows.
      var low = double.negativeInfinity;
      var high = double.infinity;
      for (var step = 0; step < 24; step++) {
        await WidgetsBinding.instance.endOfFrame;
        if (!mounted || !current() || !_hasScrollMetrics) return;
        final position = _scroll.position;
        final list = _messageListKey.currentState;
        if (list == null) return;
        final exact = list.scrollOffsetFor((
          messageId: id,
          leading: position.viewportDimension * .18,
        ));
        final double offset;
        if (exact != null) {
          offset = exact.clamp(
            position.minScrollExtent,
            position.maxScrollExtent,
          );
          if ((offset - position.pixels).abs() <= 1) {
            list.highlight(id);
            return;
          }
        } else {
          final first = list.visibleAnchor(position)?.messageId;
          final visible = messages.indexWhere((m) => m.id == first);
          if (visible >= 0) {
            if (index < visible) {
              high = position.pixels;
            } else {
              low = position.pixels;
            }
          }
          // Both ends are estimates until laid out. Never freeze a provisional
          // minScrollExtent as a proven bound while seeking an older page.
          final lower = low.isFinite ? low : position.minScrollExtent;
          final limit = high.isFinite ? high : position.maxScrollExtent;
          final estimated =
              position.minScrollExtent +
              (position.maxScrollExtent - position.minScrollExtent) *
                  index /
                  messages.length;
          offset =
              (step == 0 && estimated > lower && estimated < limit
                      ? estimated
                      : (lower + limit) / 2)
                  .clamp(position.minScrollExtent, position.maxScrollExtent);
        }
        if (step < 2 && !MediaQuery.disableAnimationsOf(context)) {
          await _scroll.animateTo(
            offset,
            duration: Duration(milliseconds: step == 0 ? 240 : 130),
            curve: Curves.easeOutCubic,
          );
        } else {
          _scroll.jumpTo(offset);
        }
      }
      if (mounted && current()) {
        Toast.show(context, 'Не удалось перейти к сообщению.');
      }
    } finally {
      if (_seekGeneration == generation) _seekGeneration = null;
      _finishHistoryScroll(key, generation);
    }
  }

  int? _seekGeneration;

  void _restoreLocation(
    String key,
    MessageViewportAnchor anchor,
    double fallback, {
    double? extentBeforePrepend,
  }) {
    final generation = ++_scrollGeneration;
    _adjustingHistory = true;
    var viewport = _historyViewport;

    void restore([int attempts = 0]) {
      _afterFrame(() {
        if (!_isCurrentScroll(key, generation)) return;
        // A live window resize can deliver a new layout every frame. Keep
        // the original reading anchor while the viewport is still changing.
        if (viewport != _historyViewport) {
          viewport = _historyViewport;
          attempts = 0;
        }
        if (!_hasScrollMetrics) {
          _finishHistoryScroll(key, generation);
          return;
        }
        final position = _scroll.position;
        final exact = _messageListKey.currentState?.scrollOffsetFor(anchor);
        if (attempts == 4 || (exact == null && attempts > 0)) {
          _finishHistoryScroll(key, generation);
          return;
        }
        final growth = extentBeforePrepend == null
            ? 0.0
            : position.maxScrollExtent - extentBeforePrepend;
        final target = (exact ?? (fallback + growth)).clamp(
          position.minScrollExtent,
          position.maxScrollExtent,
        );
        if ((target - position.pixels).abs() <= 0.5) {
          _finishHistoryScroll(key, generation, settledLayout: exact != null);
        } else {
          _scroll.jumpTo(target);
          restore(attempts + 1);
        }
      });
    }

    restore();
  }

  void _watchHistory(HomeData? before, HomeData after) {
    if (after.error == HomeState.historyFrameError &&
        before?.error != after.error) {
      Toast.error(context, HomeState.historyFrameError);
    }
    final scope = after.scope;
    final changedScope = before?.scope?.key != scope?.key;
    final ledger = ref.read(homeStateProvider.notifier).arrivals;
    final removed = ledger.takeRemoved();
    // Drain inserts here even if painting is paused until the next resume.
    if (!MotionWindow.active(context)) ledger.take(visible: false);
    if (!changedScope &&
        _motionRevision == ledger.revision &&
        !after.loading &&
        removed.isNotEmpty) {
      _removals.currentState?.removing(removed);
    }
    if (changedScope) {
      _scrollGeneration++;
      _adjustingHistory = false;
      _historyViewport = null;
      _newMessages = 0;
      _followsHistoryEnd = true;
      _atHistoryEnd = true;
    }

    final key = _historyKey(scope);
    final oldMessages = before?.messages ?? const <Message>[];
    final messages = after.messages;
    if (key == null) {
      if (scope is ChannelScope &&
          scope.community == null &&
          messages.isNotEmpty &&
          oldMessages.lastOrNull?.id != messages.last.id &&
          (changedScope ||
              oldMessages.isEmpty ||
              !_hasScrollMetrics ||
              _scroll.position.extentAfter <= _nearHistoryEnd ||
              messages.last.authorId == ref.read(sessionProvider)?.userId)) {
        final navigation = _feedNavigation;
        _afterFrame(() {
          if (mounted &&
              navigation == _feedNavigation &&
              ref.read(homeStateProvider).scope?.key == scope.key) {
            _scrollDown();
          }
        });
      }
      return;
    }
    if (messages.isEmpty || after.loading) return;

    final location = _readingLocations[key];
    if (changedScope || oldMessages.isEmpty || before?.loading == true) {
      if (location != null &&
          messages.any((message) => message.id == location.anchor.messageId)) {
        _restoreLocation(key, location.anchor, location.pixels);
      } else {
        _moveToLatest(key);
      }
      return;
    }
    if (identical(oldMessages, messages) ||
        _seekGeneration == _scrollGeneration) {
      return;
    }

    final previousTail = oldMessages.last.id;
    if (messages.last.id != previousTail) {
      final tailIndex = messages.lastIndexWhere(
        (message) => message.id == previousTail,
      );
      if (tailIndex >= 0) {
        final added = messages.skip(tailIndex + 1);
        final myId = ref.read(sessionProvider)?.userId;
        if (_followsHistoryEnd ||
            added.any((message) => message.authorId == myId)) {
          _newMessages = 0;
          _moveToLatest(key, animate: true);
          return;
        }
        _newMessages += added.length;
      }
    }

    if (location != null &&
        !_locationPending &&
        _hasScrollMetrics &&
        messages.any((message) => message.id == location.anchor.messageId)) {
      final prepended =
          messages.first.id != oldMessages.first.id &&
          messages.any((message) => message.id == oldMessages.first.id);
      _restoreLocation(
        key,
        location.anchor,
        location.pixels,
        extentBeforePrepend: prepended
            ? _scroll.position.maxScrollExtent
            : null,
      );
    }
  }

  void _keepHistoryOnResize(String key, {required bool viewportChanged}) {
    if (!_hasScrollMetrics || _adjustingHistory || _locationPending) return;
    final location = _readingLocations[key];
    if ((viewportChanged && _followsHistoryEnd) ||
        (!viewportChanged && _atHistoryEnd)) {
      _moveToLatest(key);
    } else if (location != null && !_followsHistoryEnd) {
      _restoreLocation(key, location.anchor, location.pixels);
    }
  }

  Widget _historyMotion(BuildContext context, String? key, Widget child) {
    final colors = GrchatColors.of(context);
    return HistoryMotion(
      key: _removals,
      scope: (key, _motionRevision),
      surface: colors.surface,
      accent: colors.accentMuted,
      ink: colors.textSecondary,
      child: child,
    );
  }

  Widget _messageHistory(BuildContext context, HomeData data) {
    final key = _historyKey(data.scope)!;
    final myId = ref.watch(sessionProvider)?.userId ?? '';
    return LayoutBuilder(
      builder: (context, constraints) {
        final viewport = (
          scope: key,
          size: Size(constraints.maxWidth, constraints.maxHeight),
          textScale: MediaQuery.textScalerOf(context),
        );
        if (_historyViewport?.scope == key && _historyViewport != viewport) {
          _keepHistoryOnResize(key, viewportChanged: true);
        }
        _historyViewport = viewport;

        final unread = ref.read(homeStateProvider.notifier).firstUnread[key];
        return Stack(
          fit: StackFit.expand,
          children: [
            Positioned.fill(
              child: NotificationListener<ScrollMetricsNotification>(
                onNotification: (notification) {
                  if (notification.depth == 0) {
                    _keepHistoryOnResize(key, viewportChanged: false);
                  }
                  return false;
                },
                child: NotificationListener<UserScrollNotification>(
                  onNotification: (notification) {
                    if (notification.depth == 0 &&
                        notification.direction != ScrollDirection.idle) {
                      _scrollGeneration++;
                      _adjustingHistory = false;
                      _onScroll();
                    }
                    return false;
                  },
                  child: ReactionStage(
                    scope: (key, _motionRevision),
                    child: MessageList(
                      key: _messageListKey,
                      controller: _scroll,
                      onOpenOriginal: (id) => _navigateToMessage(key, id),
                      messages: data.messages,
                      myId: myId,
                    ),
                  ),
                ),
              ),
            ),
            Positioned(
              right: 16,
              bottom: 10,
              child: ListenableBuilder(
                listenable: _scroll,
                builder: (context, _) {
                  final count = unread == null
                      ? _newMessages
                      : (data.unread[key] ?? 0);
                  final show =
                      unread != null ||
                      _newMessages > 0 ||
                      (_hasScrollMetrics &&
                          _scroll.position.extentAfter > _nearHistoryEnd);
                  return IgnorePointer(
                    ignoring: !show,
                    child: AtlasEnter(
                      enabled: show,
                      trigger: show,
                      alpha: 0,
                      ms: 175,
                      offset: const Offset(0, 8),
                      child: show
                          ? UnreadNavigator(
                              count: count,
                              firstUnread: unread != null,
                              onPressed: () {
                                if (unread == null) {
                                  _moveToLatest(key, animate: true);
                                } else {
                                  unawaited(_navigateToMessage(key, unread));
                                }
                              },
                            )
                          : const SizedBox.shrink(),
                    ),
                  );
                },
              ),
            ),
          ],
        );
      },
    );
  }

  Widget? _securePane;
  String? _secureScope;

  void _leaveSecure() {
    ref.read(secureDestinationProvider.notifier).clear();
    ref.invalidate(secureInboxProvider);
    setState(() {
      _secureScope = null;
      _securePane = null;
    });
    WidgetsBinding.instance.addPostFrameCallback((_) {
      if (mounted) _queueRead();
    });
  }

  Widget _secureAction(DmScope scope) {
    final command = _secureCommand(scope);
    if (command == null) return const SizedBox.shrink();
    return IconButton(
      key: const ValueKey('dm.secure'),
      tooltip: command.label,
      icon: Icon(command.icon, size: 20),
      onPressed: command.run,
    ).labelOnly;
  }

  _ChatCommand? _secureCommand(DmScope scope) {
    final account = ref.watch(sessionProvider)?.userId;
    final endpoint = ref.watch(connectionProvider).cacheEndpoint;
    if (account == null || endpoint == null) return null;
    final exchangeEnabled =
        experimentalMlsBuild &&
        ref
                .watch(messageFeaturesProvider)
                .asData
                ?.value
                .contains('secure_dm_v') ==
            true;
    final archive =
        ref
            .watch(
              _secureLocalStateProvider((endpoint, account, scope.thread.id)),
            )
            .asData
            ?.value ==
        true;
    if (!experimentalMlsBuild && !archive) return null;
    return (
      label: exchangeEnabled
          ? archive
                ? 'Открыть секретный чат'
                : 'Создать секретный чат'
          : archive
          ? 'Локальный архив переписки'
          : 'Экспериментальный обмен отключён',
      icon: exchangeEnabled ? Icons.shield_outlined : Icons.archive_outlined,
      run: () {
        if (exchangeEnabled) {
          ref.read(secureDestinationProvider.notifier).open(scope.thread.id);
        } else {
          _openSecure(scope, exchangeEnabled: false);
        }
      },
    );
  }

  void _openSecure(DmScope scope, {required bool exchangeEnabled}) {
    final session = ref.read(sessionProvider);
    final connection = ref.read(connectionProvider);
    final endpoint = connection.cacheEndpoint;
    if (session == null || endpoint == null) return;
    final id = scope.thread.id;
    int? capabilityGeneration;
    var supported = false;
    _readingTimer?.cancel();
    _readTicket++;
    FocusManager.instance.primaryFocus?.unfocus();
    setState(() {
      _secureScope = scope.key;
      _securePane = Consumer(
        builder: (context, watch, _) {
          if (watch.watch(sessionProvider)?.userId != session.userId ||
              watch.watch(connectionProvider) != connection ||
              connection.cacheEndpoint != endpoint) {
            return Center(
              child: TextButton(
                onPressed: _leaveSecure,
                child: const Text('Сеанс завершён · Назад'),
              ),
            );
          }
          final registered = exchangeEnabled
              ? watch.watch(secureInboxProvider).asData?.value
              : null;
          final destinations = {
            for (final thread in watch.watch(
              homeStateProvider.select((data) => data.dms),
            ))
              if (!thread.isGroup &&
                  thread.id != id &&
                  registered?[thread.id] == SecureEntry.registered)
                thread.id: thread.title(session.userId),
          };
          Future<Map<String, dynamic>> request(
            String target,
            String type,
            Map<String, dynamic> fields,
          ) async {
            if (!context.mounted ||
                (target != id && !destinations.containsKey(target))) {
              throw StateError('Destination unavailable');
            }
            final current = watch.read(sessionProvider);
            if (current == null ||
                current.userId != session.userId ||
                watch.read(connectionProvider) != connection ||
                connection.cacheEndpoint != endpoint) {
              throw StateError('Account changed');
            }
            final generation = connection.socketGeneration;
            bool sessionUnchanged() =>
                context.mounted &&
                watch.read(sessionProvider) == current &&
                generation == connection.socketGeneration;
            // After each reconnect, use the capabilities of that socket.
            // Never replay secure operations with cached capabilities.
            if (generation != capabilityGeneration) {
              final reply = await connection.request('ping');
              if (!sessionUnchanged()) throw StateError('Session changed');
              if (reply['type'] != 'pong') throw StateError('Expected pong');
              supported = reply['secure_dm_v'] == 1;
              capabilityGeneration = generation;
            }
            if (!supported) throw GrchatException('MLS_DISABLED');
            final result = await connection.request(
              type,
              fields: {
                ...fields,
                'dm_id': target,
                'session_token': current.token,
              },
            );
            if (!sessionUnchanged()) {
              throw StateError('Session changed');
            }
            return result;
          }

          return SecureDmScreen(
            callHub: exchangeEnabled
                ? watch.watch(secureCallHubProvider)
                : null,
            onExit: _leaveSecure,
            peerLabel: scope.thread.title(session.userId),
            serverId: endpoint,
            accountId: session.userId,
            dmId: id,
            exchangeEnabled: exchangeEnabled,
            request: (type, fields) => request(id, type, fields),
            destinations: destinations,
            forwardRequest: destinations.isEmpty
                ? null
                : (type, fields) =>
                      request(fields['dm_id'] as String, type, fields),
          );
        },
      );
    });
  }

  void _scrollDown() {
    if (!_scroll.hasClients) return;
    _scroll.animateTo(
      _scroll.position.maxScrollExtent,
      duration: const Duration(milliseconds: 200),
      curve: Curves.easeOut,
    );
  }

  @override
  Widget build(BuildContext context) {
    final data = ref.watch(homeStateProvider);
    final scope = data.scope;
    final arrivals = ref.read(homeStateProvider.notifier).arrivals;
    final inserted = arrivals.take(
      visible:
          _motionRevision == arrivals.revision &&
          !data.loading &&
          _historyKey(scope) != null &&
          !AtlasMotion.disabled(context),
    );
    _motionRevision = arrivals.revision;
    final textCommunity = scope is ChannelScope && scope.channel.type == 'text'
        ? scope.community
        : null;
    var canWrite = true;
    if (textCommunity != null &&
        scope is ChannelScope &&
        ref.watch(communityChannelAclSupportedProvider).value == true) {
      final aclProvider = communityChannelAccessProvider((
        communityId: textCommunity.id,
        channelId: scope.channel.id,
      ));
      canWrite = ref.watch(aclProvider).value?.canWrite ?? true;
      ref.listen(aclProvider.select((state) => state.value?.canWrite), (
        before,
        after,
      ) {
        if (after != false || before == false) return;
        _finishCaptureIn(scope.key);
      });
    }
    ref.listen(homeStateProvider, _watchHistory);
    ref.listen(sessionProvider, (before, after) {
      if (before?.userId != after?.userId) _pendingText.clear();
    });
    ref.listen(homeStateProvider, (before, after) {
      if (before?.messages != after.messages ||
          before?.unread != after.unread ||
          before?.scope?.key != after.scope?.key) {
        _queueRead();
      }
    });
    ref.listen(homeStateProvider.select((value) => value.scope?.key), (
      previous,
      next,
    ) {
      if (previous == next) return;
      _securePane = null;
      _secureScope = null;
      if (previous != null) {
        final previousDraft = _draftBeforeEdit ?? _input.value;
        if (previousDraft.text.isEmpty) {
          _draftsByScope.remove(previous);
        } else {
          _draftsByScope[previous] = previousDraft.copyWith(
            composing: TextRange.empty,
          );
        }
      }
      _draftBeforeEdit = null;
      _input.value = _draftsByScope.remove(next) ?? TextEditingValue.empty;
      _typingTimer?.cancel();
      _typingSent = false;
      _focusBeforeDiscussion = null;
      _discussionPost = null;
      _broadcastInfoOpen = false;
      if (previous != null) _finishCaptureIn(previous);
    });
    ref.listen(
      homeStateProvider.select((data) {
        final scope = data.scope;
        return scope is ChannelScope && scope.community == null
            ? (key: scope.key, canPublish: scope.channel.canPublish)
            : null;
      }),
      (previous, next) {
        if (next != null &&
            previous?.key == next.key &&
            previous?.canPublish == true &&
            !next.canPublish) {
          _finishCaptureIn(next.key);
        }
      },
    );
    ref.listen<ReplyDraft?>(replyingMessageProvider, (before, after) {
      if (after != null) _inputFocus.requestFocus();
    });
    // Inline edit prefill: once per edit session, then focus the field.
    ref.listen<Message?>(editingMessageProvider, (prev, next) {
      if (next != null && prev?.id != next.id) {
        _draftBeforeEdit ??= _input.value;
        _input.text = next.text;
        _inputFocus.requestFocus();
      } else if (next == null && prev != null) {
        _input.value = _draftBeforeEdit ?? TextEditingValue.empty;
        _draftBeforeEdit = null;
      }
    });
    final destination = ref.watch(secureDestinationProvider);
    ref.listen(secureDestinationProvider, (before, after) {
      if (before != null && after == null && _securePane != null) {
        _securePane = null;
        _secureScope = null;
      }
    });
    if (scope is DmScope &&
        !scope.thread.isGroup &&
        destination == scope.thread.id &&
        _securePane == null &&
        experimentalMlsBuild) {
      WidgetsBinding.instance.addPostFrameCallback((_) {
        if (!mounted ||
            ref.read(secureDestinationProvider) != destination ||
            ref.read(homeStateProvider).scope?.key != scope.key ||
            _securePane != null) {
          return;
        }
        _openSecure(
          scope,
          exchangeEnabled:
              ref
                  .read(messageFeaturesProvider)
                  .asData
                  ?.value
                  .contains('secure_dm_v') ==
              true,
        );
      });
      return const Center(child: CircularProgressIndicator());
    }
    if (scope is DmScope && _secureScope == scope.key && _securePane != null) {
      return _securePane!;
    }
    // Standalone channels are broadcast feeds, not chatrooms (§4, §19).
    if (scope is ChannelScope && scope.community == null) {
      return _buildBroadcast(context, data, scope);
    }
    // A selected voice channel shows no chat UI: the Call Window overlay
    // carries the call, this panel only offers joining/expanding.
    if (scope is ChannelScope && scope.channel.type == 'voice') {
      return _buildVoiceScope(context, ref, scope);
    }
    final colors = GrchatColors.of(context);
    final compact = CompactChatNavigation.of(context);
    return MessageMotion(
      scope: (scope?.key, _motionRevision),
      receipts: arrivals,
      arrivals: inserted,
      accent: colors.accent,
      child: Column(
        children: [
          AtlasEnter(
            trigger: scope?.key,
            enabled: scope != null,
            skipDuringPanel: true,
            onMount: false,
            ms: 160,
            offset: const Offset(6, 0),
            child: compact != null && scope != null
                ? _compactHeader(compact, scope, colors)
                : Container(
                    constraints: const BoxConstraints(minHeight: 64),
                    padding: const EdgeInsets.symmetric(
                      horizontal: 16,
                      vertical: 8,
                    ),
                    color: Color.lerp(colors.bgChat, colors.surface, .55),
                    child: Row(
                      children: [
                        if (scope != null) ...[
                          if (isSavedScope(scope))
                            _DestinationIcon(icon: Icons.bookmark_rounded)
                          else if (scope is DmScope)
                            Avatar(scope.title, radius: 17)
                          else
                            _DestinationIcon(icon: Icons.tag_rounded),
                          const SizedBox(width: 10),
                        ],
                        Expanded(
                          child: Column(
                            crossAxisAlignment: CrossAxisAlignment.start,
                            mainAxisSize: MainAxisSize.min,
                            children: [
                              Text(
                                (scope is ChannelScope
                                        ? scope.channel.name
                                        : scope?.title) ??
                                    'Переписка',
                                maxLines: 1,
                                overflow: TextOverflow.ellipsis,
                                style: const TextStyle(
                                  fontSize: 20,
                                  fontWeight: FontWeight.w700,
                                  letterSpacing: -.4,
                                ),
                              ),
                              if (scope is DmScope && scope.thread.isSaved)
                                Text(
                                  'Личное пространство',
                                  style: TextStyle(
                                    fontSize: 12,
                                    color: colors.textMuted,
                                  ),
                                )
                              else if (scope is DmScope &&
                                  !scope.thread.isGroup)
                                _DmHeaderStatus(scope: scope),
                              if (scope is ChannelScope &&
                                  scope.community != null)
                                Text(
                                  scope.community!.name,
                                  maxLines: 1,
                                  overflow: TextOverflow.ellipsis,
                                  style: TextStyle(
                                    fontSize: 12,
                                    color: colors.textMuted,
                                  ),
                                ),
                            ],
                          ),
                        ),
                        if (scope is ChannelScope) ...[
                          if (scope.channel.alias.isNotEmpty)
                            IconButton(
                              tooltip: 'Копировать адрес канала',
                              icon: const Icon(Icons.link, size: 20),
                              onPressed: () => _copyRoomLink(scope),
                            ).labelOnly,
                          IconButton(
                            tooltip: scope.community == null
                                ? 'Добавить участника'
                                : 'Скопировать инвайт',
                            icon: const Icon(Icons.person_add, size: 20),
                            onPressed: widget.onInvite,
                          ).labelOnly,
                        ],
                        if (scope is DmScope && !scope.thread.isSaved) ...[
                          if (!scope.thread.isGroup) _secureAction(scope),
                          IconButton(
                            tooltip: 'Позвонить',
                            icon: const Icon(Icons.call, size: 20),
                            onPressed: () => _startCall(video: false),
                          ).labelOnly,
                          IconButton(
                            tooltip: 'Видеозвонок',
                            icon: const Icon(Icons.videocam, size: 20),
                            onPressed: () => _startCall(video: true),
                          ).labelOnly,
                        ],
                        if (scope != null &&
                            !isSavedScope(scope) &&
                            ref
                                    .watch(messageFeaturesProvider)
                                    .value
                                    ?.contains('notifications_v') ==
                                true)
                          _notificationMenu(scope),
                        if (scope != null && !isSavedScope(scope))
                          IconButton(
                            tooltip: scope is DmScope && !scope.thread.isGroup
                                ? 'Профиль'
                                : 'Участники',
                            icon: const Icon(Icons.badge_outlined, size: 20),
                            onPressed: widget.onToggleMembers,
                          ).labelOnly,
                      ],
                    ),
                  ),
          ),
          if (scope != null && _historyKey(scope) != null)
            OrdinaryPinBar(scope: scope),
          Expanded(
            key: _readingArea,
            child: AtlasEnter(
              trigger: scope?.key,
              onMount: false,
              enabled: scope != null,
              skipDuringPanel: true,
              ms: 195,
              offset: compact == null
                  ? const Offset(0, 7)
                  : const Offset(14, 0),
              child: _historyMotion(
                context,
                scope?.key,
                ToastViewport(
                  child: data.loading
                      ? const Center(child: CircularProgressIndicator())
                      : data.scope == null
                      ? const Center(child: Text('Выберите диалог или канал'))
                      : isSavedScope(scope)
                      ? SavedHistory(
                          key: ValueKey(scope!.key),
                          data: data,
                          history: data.messages.isEmpty
                              ? Center(
                                  child: Text(
                                    'Сохраните сообщение или напишите заметку',
                                    textAlign: TextAlign.center,
                                    style: TextStyle(
                                      color: colors.textSecondary,
                                    ),
                                  ),
                                )
                              : _messageHistory(context, data),
                        )
                      : data.messages.isEmpty
                      ? EmptyChat(
                          scope: data.scope!,
                          myId: ref.watch(sessionProvider)?.userId ?? '',
                        )
                      : _messageHistory(context, data),
                ),
              ),
            ),
          ),
          if (scope != null && !canWrite)
            const Padding(
              padding: EdgeInsets.all(14),
              child: Text('Канал только для чтения'),
            ),
          if (scope != null && canWrite)
            Padding(
              padding: const EdgeInsets.fromLTRB(16, 4, 16, 14),
              child: Column(
                mainAxisSize: MainAxisSize.min,
                children: [
                  if (data.typing.isNotEmpty)
                    Align(
                      alignment: Alignment.centerLeft,
                      child: Padding(
                        padding: const EdgeInsets.only(left: 4, bottom: 4),
                        child: Text(
                          '${data.typing.join(', ')} печатает…',
                          style: TextStyle(
                            color: GrchatColors.of(context).textMuted,
                            fontSize: 12,
                          ),
                        ),
                      ),
                    ),
                  if (_uploading != null)
                    Padding(
                      padding: const EdgeInsets.only(bottom: 8),
                      child: Row(
                        children: [
                          Expanded(
                            child: LinearProgressIndicator(value: _uploading),
                          ),
                          IconButton(
                            tooltip: 'Отменить загрузку',
                            icon: const Icon(Icons.close, size: 18),
                            onPressed: () => _cancelUpload = true,
                          ),
                        ],
                      ),
                    ),
                  ForwardComposerSlot(
                    scope: scope,
                    short: widget.short,
                    child: UnifiedMediaComposer(
                      readingArea: _readingArea,
                      key: ValueKey(scope.key),
                      scope: scope,
                      canRecord:
                          _uploading == null &&
                          ref.watch(editingMessageProvider) == null &&
                          ref.watch(replyingMessageProvider) == null,
                      showRecorder:
                          ref.watch(editingMessageProvider) == null &&
                          ref.watch(replyingMessageProvider) == null,
                      textBuilder: (context, recordActions) =>
                          _textComposer(context, scope, recordActions),
                    ),
                  ),
                ],
              ),
            ),
        ],
      ),
    );
  }

  Widget _textComposer(
    BuildContext context,
    Scope scope,
    Widget? recordActions,
  ) {
    final attach = AtlasInteraction(
      child: IconButton(
        tooltip: 'Прикрепить файл',
        style: IconButton.styleFrom(minimumSize: const Size.square(44)),
        icon: const AtlasPart(
          scale: 1.08,
          angle: -9,
          press: .89,
          child: Icon(Icons.attach_file, size: 20),
        ),
        onPressed:
            _uploading == null && ref.watch(replyingMessageProvider) == null
            ? _pickAndSend
            : null,
      ).labelOnly,
    );
    final send = SendMotionSlot(
      child: _ComposerSendButton(
        input: _input,
        onSend: _send,
        hideWhenEmpty: recordActions != null,
      ),
    );
    return Column(
      mainAxisSize: MainAxisSize.min,
      children: [
        _pendingSummary(scope),
        const _EditBanner(),
        ListenableBuilder(
          listenable: _inputFocus,
          builder: (context, child) => GrchatSurface(
            depth: GrchatDepth.composer,
            radius: 18,
            color: GrchatColors.of(context).surface,
            outline: _inputFocus.hasFocus
                ? GrchatColors.of(context).accent
                : null,
            child: child!,
          ),
          child: Container(
            constraints: const BoxConstraints(minHeight: 60),
            padding: const EdgeInsets.symmetric(horizontal: 8),
            child: LayoutBuilder(
              builder: (context, box) {
                final scale = MediaQuery.textScalerOf(context).scale(16) / 16;
                final stacked = box.maxWidth < 168 + 154 * scale;
                final short =
                    MediaQuery.sizeOf(context).height -
                        MediaQuery.viewInsetsOf(context).bottom <
                    450;
                // Keep the editable element under the same keyed flex child on
                // both sides of the breakpoint, including during IME composition.
                return Flex(
                  direction: stacked ? Axis.vertical : Axis.horizontal,
                  mainAxisSize: MainAxisSize.min,
                  crossAxisAlignment: stacked
                      ? CrossAxisAlignment.stretch
                      : CrossAxisAlignment.center,
                  children: [
                    if (!stacked) attach,
                    Flexible(
                      key: const ValueKey('chat.input.slot'),
                      flex: stacked ? 0 : 1,
                      fit: FlexFit.tight,
                      child: Focus(
                        onKeyEvent: (_, event) => _composerKeys(event),
                        child: TextField(
                          controller: _input,
                          focusNode: _inputFocus,
                          minLines: 1,
                          key: const ValueKey('chat.editor'),
                          maxLines: short
                              ? (scale > 1.4 ? 1 : 2)
                              : (stacked ? 3 : 4),
                          decoration: InputDecoration(
                            hintText: isSavedScope(scope)
                                ? 'Написать заметку…'
                                : scope is DmScope
                                ? 'Написать сообщение…'
                                : 'Написать в ${scope.title}…',
                            filled: false,
                            enabledBorder: InputBorder.none,
                            focusedBorder: InputBorder.none,
                            border: InputBorder.none,
                            contentPadding: const EdgeInsets.symmetric(
                              horizontal: 8,
                              vertical: 12,
                            ),
                          ),
                          onChanged: (_) => _onInputChanged(),
                          onSubmitted: (_) => _send(),
                        ),
                      ),
                    ),
                    if (stacked)
                      Row(
                        children: [
                          attach,
                          const Spacer(),
                          ?recordActions,
                          send,
                        ],
                      )
                    else ...[
                      ?recordActions,
                      send,
                    ],
                  ],
                );
              },
            ),
          ),
        ),
      ],
    );
  }

  (String?, String?) _messageTarget(Scope scope) => switch (scope) {
    DmScope() => (null, scope.thread.id),
    ChannelScope() => (scope.channel.id, null),
    _ => (null, null),
  };

  Widget _pendingSummary(Scope scope) {
    final items = ref
        .watch(pendingMessagesProvider(_messageTarget(scope)))
        .asData
        ?.value;
    if (items == null || items.isEmpty) return const SizedBox.shrink();
    return Padding(
      padding: const EdgeInsets.only(bottom: 6),
      child: PendingMessageBanner(
        count: items.length,
        onOpen: () => _openPending(scope),
      ),
    );
  }

  Future<bool> _rememberPendingText(
    ChatRepository repo,
    Scope scope,
    String text,
    String? reply,
    String? quote,
  ) async {
    final session = ref.read(sessionProvider);
    final (channel, dm) = _messageTarget(scope);
    final key = repo.pendingTextIntent(
      text,
      channelId: channel,
      dmId: dm,
      replyTo: reply,
      quote: quote,
    );
    if (key == null) return false;
    try {
      final items = await repo.pendingMessages(channelId: channel, dmId: dm);
      if (!mounted ||
          ref.read(sessionProvider) != session ||
          !items.any((item) => item.key == key)) {
        return false;
      }
    } on Exception {
      return false;
    }
    _pendingText.remove(key);
    _pendingText[key] = (text: text, reply: reply, quote: quote);
    if (_pendingText.length > 16) _pendingText.remove(_pendingText.keys.first);
    return true;
  }

  Future<void> _showSendFailure(
    ChatRepository repo,
    Scope scope,
    String text,
    String? reply,
    Object error, {
    String? quote,
  }) async {
    final session = ref.read(sessionProvider);
    final hasRecord = await _rememberPendingText(
      repo,
      scope,
      text,
      reply,
      quote,
    );
    if (!mounted ||
        ref.read(sessionProvider) != session ||
        ref.read(homeStateProvider).scope?.key != scope.key) {
      return;
    }
    final code = error is GrchatException ? error.code : null;
    final notice = switch (code) {
      'QUOTE_UNAVAILABLE' =>
        'Сервер не поддерживает выделенные цитаты. Черновик сохранён.',
      'BATCH_NOT_SAVED' =>
        'Не удалось сохранить операцию на этом устройстве. Проверьте историю.',
      'OPERATION_LIMIT' =>
        'Слишком много незавершённых отправок. Разберите сохранённые записи.',
      'REQUEST_EXPIRED' =>
        'Срок подтверждения истёк. Проверьте историю. Повтор остановлен.',
      'BAD_TEXT' ||
      'NOT_MEMBER' ||
      'NO_PERMISSION' ||
      'RATE_LIMITED' => 'Сервер отклонил отправку. Текст остался в поле ввода.',
      _ when hasRecord => null,
      _ => 'Нет подтверждения. Проверьте историю перед повтором.',
    };
    if (notice != null) Toast.error(context, notice, critical: true);
  }

  Future<void> _openPending(Scope scope) async {
    final session = ref.read(sessionProvider);
    final conn = ref.read(connectionProvider);
    final endpoint = conn.cacheEndpoint;
    final target = _messageTarget(scope);
    final (channel, dm) = target;
    final repo = ref.read(chatRepositoryProvider);
    bool current() =>
        mounted &&
        ref.read(sessionProvider) == session &&
        ref.read(connectionProvider) == conn &&
        conn.cacheEndpoint == endpoint &&
        ref.read(homeStateProvider).scope?.key == scope.key;

    final List<PendingOperation> items;
    try {
      items = await ref.refresh(pendingMessagesProvider(target).future);
    } on GrchatException {
      if (mounted && current()) {
        Toast.error(context, 'Не удалось прочитать квитанции.');
      }
      return;
    }
    if (!mounted || !current() || items.isEmpty) return;

    final inputReply = ref.read(replyingMessageProvider);
    final reply = inputReply?.id;
    final quote = inputReply?.quote;
    final entered = reply == null ? _input.text.trim() : _input.text;
    final fromInput =
        ref.read(editingMessageProvider) == null && entered.isNotEmpty
        ? repo.pendingTextIntent(
            entered,
            channelId: channel,
            dmId: dm,
            replyTo: reply,
            quote: quote,
          )
        : null;
    final choices = {
      ..._pendingText,
      ?fromInput: (text: entered, reply: reply, quote: quote),
    };
    final action = await showPendingMessages(
      context,
      items,
      (item) => choices.containsKey(item.key),
    );
    if (!mounted || action == null || !current()) return;
    final selected = action.item;
    try {
      if (!action.retry) {
        if (!await confirmForgetPendingMessage(context) || !current()) return;
        await repo.forgetPendingMessage(selected, channelId: channel, dmId: dm);
        if (current()) _pendingText.remove(selected.key);
        return;
      }
      final payload = choices[selected.key];
      if (payload == null || !conn.isOpen) {
        throw GrchatException('OPERATION_OFFLINE');
      }
      final generation = conn.socketGeneration;
      final ping = await conn.request('ping');
      if (!current() || generation != conn.socketGeneration) return;
      if (ping['type'] != 'pong' || ping['message_reply_v'] != 1) {
        throw GrchatException('OPERATION_OFFLINE');
      }
      final before = _input.value;
      final beforeReply = ref.read(replyingMessageProvider);
      await repo.messageAction(
        'message_send',
        requestId: selected.id,
        expectedPendingId: selected.id,
        channelId: channel,
        dmId: dm,
        origin: payload.reply,
        quote: payload.quote,
        text: payload.text,
      );
      if (!mounted || !current()) return;
      _pendingText.remove(selected.key);
      if (_pendingReply ==
          (scope.key, payload.reply, payload.text, payload.quote)) {
        _pendingReply = null;
        _pendingReplyId = null;
      }
      if (_input.value == before &&
          before.text.trim() == payload.text.trim() &&
          beforeReply?.id == payload.reply &&
          beforeReply?.quote == payload.quote &&
          ref.read(replyingMessageProvider) == beforeReply &&
          ref.read(editingMessageProvider) == null) {
        _input.clear();
        if (beforeReply != null) {
          ref.read(replyingMessageProvider.notifier).clear();
        }
      }
    } catch (error) {
      if (!mounted || !current()) return;
      Toast.error(context, switch (error is GrchatException
          ? error.code
          : null) {
        'REQUEST_EXPIRED' => 'Срок подтверждения истёк. Проверьте историю.',
        'NOT_MEMBER' || 'NO_PERMISSION' => 'Доступ к отправке отозван.',
        'OPERATION_MISSING' =>
          'Локальная запись уже обработана. Проверьте историю.',
        'OPERATION_OFFLINE' =>
          'Дождитесь подключения к серверу с поддержкой подтверждений.',
        'QUOTE_UNAVAILABLE' =>
          'Для повтора нужен сервер с поддержкой выделенных цитат.',
        _ => 'Подтверждение пока недоступно. Запись сохранена для повтора.',
      });
    } finally {
      if (mounted) ref.invalidate(pendingMessagesProvider(target));
    }
  }

  void _onInputChanged() {
    if (_typingSent) return;
    _typingSent = true;
    ref.read(homeStateProvider.notifier).sendTyping(true);
    _typingTimer?.cancel();
    _typingTimer = Timer(const Duration(seconds: 3), () {
      if (!mounted) return;
      _typingSent = false;
      ref.read(homeStateProvider.notifier).sendTyping(false);
    });
  }

  /// Broadcast feed layout (§4, §6, §19): header, posts, publish
  /// composer for owners/admins, subscription state for the rest.
  /// Central content for a selected voice channel: no chat, no composer.
  /// The Call Window overlay carries the call; this panel shows context and
  /// offers joining (fresh) or expanding (already in, minimized).
  Widget _buildVoiceScope(
    BuildContext context,
    WidgetRef ref,
    ChannelScope scope,
  ) {
    final colors = GrchatColors.of(context);
    final ch = scope.channel;
    final compact = CompactChatNavigation.of(context);
    final session = ref.watch(voiceSessionProvider);
    final inHere = session != null && session.channelId == ch.id;
    final count = ref.watch(voiceStateProvider)[ch.id]?.length ?? 0;
    return Column(
      children: [
        Container(
          constraints: const BoxConstraints(minHeight: 64),
          padding: EdgeInsets.symmetric(
            horizontal: compact == null ? 16 : 4,
            vertical: 8,
          ),
          color: Color.lerp(colors.bgChat, colors.surface, .55),
          child: Row(
            children: [
              if (compact != null) compact.back,
              const Icon(Icons.volume_up, size: 20),
              const SizedBox(width: 10),
              Expanded(
                child: Text(
                  ch.name,
                  maxLines: 1,
                  overflow: TextOverflow.ellipsis,
                  style: const TextStyle(
                    fontSize: 16,
                    fontWeight: FontWeight.w700,
                  ),
                ),
              ),
              if (compact != null) _compactMenu(compact, scope),
            ],
          ),
        ),
        Expanded(
          child: Center(
            child: Column(
              mainAxisSize: MainAxisSize.min,
              children: [
                const _DestinationIcon(
                  icon: Icons.graphic_eq_rounded,
                  size: 66,
                ),
                const SizedBox(height: 12),
                Text(
                  ch.name,
                  style: const TextStyle(
                    fontSize: 18,
                    fontWeight: FontWeight.w700,
                  ),
                ),
                const SizedBox(height: 4),
                Text(
                  inHere
                      ? '$count ${_plural(count, 'участник', 'участника', 'участников')}'
                      : count > 0
                      ? 'Внутри: $count — присоединяйся'
                      : 'Пока пусто — заходи первым',
                  style: TextStyle(fontSize: 13, color: colors.textMuted),
                ),
                if (!inHere) ...[
                  const SizedBox(height: 8),
                  Text(
                    'Микрофон выключен при входе',
                    textAlign: TextAlign.center,
                    style: TextStyle(fontSize: 13, color: colors.textMuted),
                  ),
                ],
                const SizedBox(height: 16),
                FilledButton.icon(
                  key: ValueKey('voice-join-${ch.id}'),
                  onPressed: () async {
                    if (inHere) {
                      ref
                          .read(voiceSessionProvider.notifier)
                          .setMinimized(false);
                      return;
                    }
                    // Warm the waiting-GIF decode in parallel with the connect.
                    precacheWaitingGif(context);
                    await runMediaStart(
                      context,
                      ref,
                      title: 'Подключиться к ${ch.name}?',
                      action: 'подключиться',
                      start: () => ref
                          .read(voiceSessionProvider.notifier)
                          .join(channelId: ch.id, title: ch.name),
                      label: 'voice ${ch.name}',
                      friendlyError: friendlyVoiceError,
                    );
                  },
                  icon: Icon(
                    inHere ? Icons.open_in_full : Icons.call,
                    size: 18,
                  ),
                  label: Text(inHere ? 'Развернуть звонок' : 'Подключиться'),
                ),
              ],
            ),
          ),
        ),
      ],
    );
  }

  static String _plural(int n, String one, String few, String many) {
    if (n % 10 == 1 && n % 100 != 11) return one;
    if (n % 10 >= 2 && n % 10 <= 4 && (n % 100 < 12 || n % 100 > 14)) {
      return few;
    }
    return many;
  }

  Widget _buildBroadcast(
    BuildContext context,
    HomeData data,
    ChannelScope scope,
  ) {
    final channel = scope.channel;
    final posts = data.messages.where((message) => message.isPost).toList();
    final selected = _discussionPost;
    final current = selected == null
        ? null
        : posts.where((post) => post.id == selected.id).firstOrNull ?? selected;
    final discussionId = current == null
        ? null
        : (channelId: channel.id, postId: current.id);
    final showPane = discussionId != null || _broadcastInfoOpen;
    final discussionPlacement = ref.watch(discussionPlacementProvider);

    return Material(
      color: GrchatColors.of(context).bgChat,
      child: CallbackShortcuts(
        bindings: {
          if (showPane)
            const SingleActivator(LogicalKeyboardKey.escape):
                _closeBroadcastPane,
        },
        child: Column(
          children: [
            _broadcastHeader(context, scope),
            Expanded(
              child: LayoutBuilder(
                builder: (context, constraints) {
                  final width = constraints.maxWidth;
                  final dockWidth = AdaptiveWorkspaceLayout.discussionWidth(
                    width: width,
                    textScale: MediaQuery.textScalerOf(context).scale(14) / 14,
                    wasDocked: _broadcastDocked,
                  );
                  _broadcastDocked =
                      showPane &&
                      dockWidth < width &&
                      (discussionId == null ||
                          discussionPlacement == DiscussionPlacement.side);
                  final compact = showPane && !_broadcastDocked;
                  final panelWidth = !showPane
                      ? 0.0
                      : compact
                      ? width
                      : discussionId != null
                      ? dockWidth
                      : 230.0;
                  final limit = _broadcastDocked ? 675.0 : 715.0;
                  final feedWidth = (width - panelWidth).clamp(0.0, limit);
                  final inset = (width - panelWidth - feedWidth) / 2;
                  _trackFeedLayout(
                    scope,
                    compact ? width : feedWidth,
                    MediaQuery.textScalerOf(context),
                  );
                  return Stack(
                    children: [
                      Positioned.fill(
                        right: compact ? 0 : panelWidth + inset,
                        left: compact ? 0 : inset,
                        child: Offstage(
                          offstage: compact,
                          child: ExcludeFocus(
                            excluding: compact,
                            child: TickerMode(
                              enabled: !compact,
                              child: Center(
                                child: ConstrainedBox(
                                  key: const ValueKey(
                                    'channel-editorial-column',
                                  ),
                                  constraints: BoxConstraints(maxWidth: limit),
                                  child: Column(
                                    children: [
                                      PinnedPostBar(
                                        channelId: channel.id,
                                        posts: posts,
                                        onOpen: (id) =>
                                            _jumpToPinned(scope, id),
                                        onShowList: (id) => openPost(scope, id),
                                      ),
                                      Expanded(
                                        key: _readingArea,
                                        child: _historyMotion(
                                          context,
                                          scope.key,
                                          ToastViewport(
                                            child: data.loading
                                                ? const Center(
                                                    child:
                                                        CircularProgressIndicator(),
                                                  )
                                                : posts.isEmpty
                                                ? _broadcastEmpty(channel)
                                                : _feedList(
                                                    posts,
                                                    scope,
                                                    current?.id,
                                                  ),
                                          ),
                                        ),
                                      ),
                                      _broadcastFooter(context, scope),
                                    ],
                                  ),
                                ),
                              ),
                            ),
                          ),
                        ),
                      ),
                      if (current != null && discussionId != null)
                        Positioned(
                          key: const ValueKey('broadcast-discussion'),
                          top: 0,
                          bottom: 0,
                          right: compact ? 0 : inset,
                          width: panelWidth,
                          child: Focus(
                            focusNode: _discussionFocus,
                            skipTraversal: true,
                            child: WorkspacePane(
                              gap: compact ? 0 : 8,
                              child: PostDiscussionPane(
                                key: ValueKey(discussionId),
                                compact: compact,
                                id: discussionId,
                                canModerate: channel.canModerate,
                                postText: current.text,
                                postAuthor: current.authorNick,
                                draft: _discussionDrafts.putIfAbsent(
                                  discussionId,
                                  PostDiscussionDraft.new,
                                ),
                                onClose: _closeBroadcastPane,
                              ),
                            ),
                          ),
                        )
                      else if (_broadcastInfoOpen)
                        Positioned(
                          top: 0,
                          bottom: 0,
                          right: compact ? 0 : inset,
                          width: panelWidth,
                          child: const ChannelInfoPanel(),
                        ),
                    ],
                  );
                },
              ),
            ),
          ],
        ),
      ),
    );
  }

  void _closeBroadcastPane() {
    final previous = _focusBeforeDiscussion;
    _focusBeforeDiscussion = null;
    setState(() {
      _discussionPost = null;
      _broadcastInfoOpen = false;
    });
    WidgetsBinding.instance.addPostFrameCallback((_) {
      if (mounted && _discussionPost == null && previous?.context != null) {
        previous!.requestFocus();
      }
    });
  }

  void _showDiscussion(Message post) {
    if (_discussionPost == null) {
      _focusBeforeDiscussion = FocusManager.instance.primaryFocus;
    }
    setState(() {
      _discussionPost = post;
      _broadcastInfoOpen = false;
    });
    WidgetsBinding.instance.addPostFrameCallback((_) {
      if (mounted && _discussionPost?.id == post.id) {
        _discussionFocus.requestFocus();
      }
    });
  }

  Widget _broadcastHeader(BuildContext context, ChannelScope scope) {
    final ch = scope.channel;
    final compact = CompactChatNavigation.of(context);
    final hasTools = ref.watch(channelPostToolsSupportedProvider).value == true;
    final canTransfer =
        ch.role == 'owner' &&
        ref
                .watch(messageFeaturesProvider)
                .value
                ?.contains('ownership_transfer_v') ==
            true;
    final extendedRoles =
        ref.watch(broadcastRolesSupportedProvider).value == true;
    final owner = _menuOwner;
    final session = ref.watch(sessionProvider);
    final account = session?.userId;
    final muted = account == null
        ? false
        : ref
                  .watch(
                    broadcastNotificationsMutedProvider((
                      account: account,
                      channel: ch.id,
                    )),
                  )
                  .value ==
              true;
    return Container(
      padding: EdgeInsets.symmetric(
        horizontal: compact == null ? 20 : 4,
        vertical: 8,
      ),
      color: Color.lerp(
        GrchatColors.of(context).bgChat,
        GrchatColors.of(context).surface,
        .55,
      ),
      child: Row(
        children: [
          if (compact != null) compact.back,
          if (compact == null || MediaQuery.sizeOf(context).width > 460) ...[
            const _DestinationIcon(icon: Icons.campaign_outlined),
            const SizedBox(width: 10),
          ],
          Expanded(
            child: Column(
              crossAxisAlignment: CrossAxisAlignment.start,
              mainAxisSize: MainAxisSize.min,
              children: [
                Text(
                  ch.name,
                  maxLines: 1,
                  overflow: TextOverflow.ellipsis,
                  style: const TextStyle(
                    fontSize: 16,
                    fontWeight: FontWeight.w700,
                  ),
                ),
                Text(
                  ch.subscribersCount >= 0
                      ? '${ch.subscribersCount} ${_plural(ch.subscribersCount, 'подписчик', 'подписчика', 'подписчиков')}'
                      : 'Канал',
                  style: TextStyle(
                    fontSize: 12,
                    color: GrchatColors.of(context).textMuted,
                  ),
                ),
              ],
            ),
          ),
          if (hasTools)
            IconButton(
              tooltip: 'Поиск публикаций',
              icon: const Icon(Icons.search),
              onPressed: () => _searchPosts(scope),
            ).labelOnly,
          KeyedSubtree(
            key: owner,
            child: PopupMenuButton<Object>(
              popUpAnimationStyle: AtlasMotion.menu(context),
              key: compact == null ? null : const ValueKey('chat.more'),
              style: compact == null ? null : _compactButton,
              icon: const Icon(Icons.more_vert, size: 20),
              tooltip: 'Действия канала',
              onSelected: (a) {
                if (!mounted ||
                    owner != _menuOwner ||
                    ref.read(homeStateProvider).scope?.key != scope.key) {
                  return;
                }
                if (a is _ChatCommand) {
                  a.run();
                } else if (a is String) {
                  _broadcastMenu(a, scope);
                }
              },
              itemBuilder: (ctx) => [
                if (account != null)
                  PopupMenuItem(
                    value: 'mute-posts',
                    child: Text(
                      muted ? 'Включить уведомления' : 'Выключить уведомления',
                    ),
                  ),

                if (canTransfer)
                  const PopupMenuItem(
                    value: 'transfer',
                    child: Text('Передать владение'),
                  ),
                if (extendedRoles && ch.canManageRoles)
                  const PopupMenuItem(
                    value: 'grant-role',
                    child: Text('Выдать роль'),
                  ),
                if (!extendedRoles && ch.role == 'owner') ...[
                  const PopupMenuItem(
                    value: 'grant-member',
                    child: Text('Добавить участника'),
                  ),
                  const PopupMenuItem(
                    value: 'grant-admin',
                    child: Text('Добавить администратора'),
                  ),
                ],
                if (ch.role.isNotEmpty && ch.role != 'owner')
                  const PopupMenuItem(
                    value: 'unsub',
                    child: Text('Отписаться'),
                  ),
                if (ch.alias.isNotEmpty)
                  const PopupMenuItem(
                    value: 'copy',
                    child: Text('Копировать адрес'),
                  ),
                if (compact != null) ...[
                  const PopupMenuDivider(),
                  for (final item in compact._commands)
                    PopupMenuItem(value: item, child: _commandLabel(item)),
                ],
              ],
            ).labelOnly,
          ),
          IconButton(
            tooltip: _broadcastInfoOpen
                ? 'Закрыть сведения о канале'
                : 'О канале',
            icon: Icon(
              _broadcastInfoOpen ? Icons.close : Icons.info_outline,
              size: 20,
            ),
            onPressed: () => setState(() {
              _discussionPost = null;
              _broadcastInfoOpen = !_broadcastInfoOpen;
            }),
          ).labelOnly,
        ],
      ),
    );
  }

  // PopupMenuButton can receive a new onSelected callback while its previous
  // route is still open. Invalidate the button and recheck pending events.
  LocalKey get _menuOwner {
    final home = ref.read(homeStateProvider.notifier);
    return ValueKey((
      ObjectKey(ref.read(sessionProvider)),
      ObjectKey(ref.read(connectionProvider)),
      ObjectKey(home),
      home.selectionRevision,
      ref.read(homeStateProvider).scope?.key,
    ));
  }

  Widget _compactMenu(
    CompactChatNavigation nav,
    Scope scope, {
    List<_ChatCommand> actions = const [],
    bool searchOnBar = false,
  }) {
    final owner = _menuOwner;
    return KeyedSubtree(
      key: owner,
      child: PopupMenuButton<_ChatCommand>(
        popUpAnimationStyle: AtlasMotion.menu(context),
        key: const ValueKey('chat.more'),
        style: _compactButton,
        tooltip: 'Ещё',
        position: PopupMenuPosition.under,
        icon: const Icon(Icons.more_horiz_rounded),
        onSelected: (command) {
          if (!mounted ||
              owner != _menuOwner ||
              ref.read(homeStateProvider).scope?.key != scope.key) {
            return;
          }
          command.run();
        },
        itemBuilder: (_) => [
          for (final item in actions)
            PopupMenuItem(value: item, child: _commandLabel(item)),
          if (actions.isNotEmpty) const PopupMenuDivider(),
          for (final item in nav._commands.skip(searchOnBar ? 1 : 0))
            PopupMenuItem(value: item, child: _commandLabel(item)),
        ],
      ).labelOnly,
    );
  }

  Widget _compactHeader(
    CompactChatNavigation nav,
    Scope scope,
    GrchatColors colors,
  ) {
    final saved = isSavedScope(scope);
    final direct = scope is DmScope && !scope.thread.isGroup;
    final calls = scope is DmScope && !saved;
    final channel = scope is ChannelScope ? scope : null;
    final community = channel?.community;
    final canMute =
        !saved &&
        ref.watch(messageFeaturesProvider).value?.contains('notifications_v') ==
            true;
    final actions = <_ChatCommand>[
      if (direct && !saved) ?_secureCommand(scope),
      if (channel != null) ...[
        if (channel.channel.alias.isNotEmpty)
          (
            label: 'Копировать адрес канала',
            icon: Icons.link_rounded,
            run: () => _copyRoomLink(channel),
          ),
        (
          label: 'Скопировать инвайт',
          icon: Icons.person_add_outlined,
          run: widget.onInvite,
        ),
      ],
      if (canMute) ...[
        _notificationCommand(
          scope,
          scope.key,
          community == null ? '' : 'комната',
        ),
        if (community != null)
          _notificationCommand(scope, 'g:${community.id}', 'сообщество'),
      ],
    ];
    // Read providers in the ConsumerState build, outside LayoutBuilder.
    final width = MediaQuery.sizeOf(context).width;
    final crowded = MediaQuery.textScalerOf(context).scale(16) > 24;
    final directSearch = width >= (crowded ? 580 : 500);
    final showAvatar = !calls || width >= (crowded ? 440 : 365);
    final title = Row(
      children: [
        if (showAvatar) ...[
          if (saved)
            const _DestinationIcon(icon: Icons.bookmark_rounded)
          else if (scope is DmScope)
            Avatar(scope.title, radius: 17)
          else
            const _DestinationIcon(icon: Icons.tag_rounded),
          const SizedBox(width: 8),
        ],
        Expanded(
          child: Column(
            crossAxisAlignment: CrossAxisAlignment.start,
            mainAxisSize: MainAxisSize.min,
            children: [
              Text(
                channel?.channel.name ?? scope.title,
                maxLines: 1,
                overflow: TextOverflow.ellipsis,
                style: const TextStyle(
                  fontSize: 18,
                  height: 1.18,
                  fontWeight: FontWeight.w700,
                  letterSpacing: -.35,
                ),
              ),
              if (direct && !saved) _DmHeaderStatus(scope: scope),
              if (community != null)
                Text(
                  community.name,
                  maxLines: 1,
                  overflow: TextOverflow.ellipsis,
                  style: TextStyle(fontSize: 12, color: colors.textMuted),
                ),
            ],
          ),
        ),
      ],
    );
    return Material(
      key: const ValueKey('chat.header'),
      color: Color.lerp(colors.bgChat, colors.surface, .55),
      child: IconButtonTheme(
        data: IconButtonThemeData(style: _compactButton),
        child: Padding(
          padding: const EdgeInsets.symmetric(horizontal: 4, vertical: 6),
          child: Row(
            children: [
              nav.back,
              Expanded(
                child: saved
                    ? title
                    : Tooltip(
                        message: direct ? 'Профиль' : 'Участники',
                        child: InkWell(
                          borderRadius: BorderRadius.circular(12),
                          onTap: widget.onToggleMembers,
                          child: ConstrainedBox(
                            constraints: const BoxConstraints(minHeight: 44),
                            child: title,
                          ),
                        ),
                      ).labelOnly,
              ),
              if (directSearch)
                IconButton(
                  tooltip: 'Поиск',
                  focusNode: nav.searchFocus,
                  onPressed: nav.onSearch,
                  icon: const Icon(Icons.search_rounded, size: 21),
                ).labelOnly,
              if (calls) ...[
                IconButton(
                  tooltip: 'Позвонить',
                  icon: const Icon(Icons.call, size: 20),
                  onPressed: () => _startCall(video: false),
                ).labelOnly,
                IconButton(
                  tooltip: 'Видеозвонок',
                  icon: const Icon(Icons.videocam, size: 20),
                  onPressed: () => _startCall(video: true),
                ).labelOnly,
              ],
              _compactMenu(
                nav,
                scope,
                actions: actions,
                searchOnBar: directSearch,
              ),
            ],
          ),
        ),
      ),
    );
  }

  void _copyRoomLink(ChannelScope scope) {
    Clipboard.setData(
      ClipboardData(
        text: addressOf(SearchTargetType.channel, scope.channel.alias),
      ),
    );
    Toast.success(context, 'Адрес скопирован');
  }

  _ChatCommand _notificationCommand(Scope scope, String key, String target) {
    final muted = ref.read(homeStateProvider.notifier).muted(key);
    final verb = muted ? 'Включить' : 'Выключить';
    return (
      label: target.isEmpty
          ? '$verb уведомления'
          : '$verb уведомления · $target',
      icon: muted
          ? Icons.notifications_off_outlined
          : Icons.notifications_active_outlined,
      run: () => _toggleNotifications(scope, key),
    );
  }

  Future<void> _toggleNotifications(Scope scope, String key) async {
    if (!mounted || ref.read(homeStateProvider).scope?.key != scope.key) return;
    final home = ref.read(homeStateProvider.notifier);
    try {
      await home.setMuted(key, !home.muted(key));
    } catch (_) {
      if (mounted) Toast.error(context, 'Не удалось изменить уведомления');
    }
  }

  Widget _notificationMenu(Scope scope) {
    final home = ref.read(homeStateProvider.notifier);
    final group = scope is ChannelScope ? scope.community : null;
    final groupKey = group == null ? null : 'g:${group.id}';
    final muted =
        home.muted(scope.key) || groupKey != null && home.muted(groupKey);
    PopupMenuItem<String> item(String key, String label) => PopupMenuItem(
      value: key,
      child: Row(
        children: [
          Icon(
            home.muted(key)
                ? Icons.notifications_off_outlined
                : Icons.notifications_active_outlined,
            size: 19,
          ),
          const SizedBox(width: 12),
          Flexible(
            child: Text(
              '${home.muted(key) ? "Включить" : "Выключить"} уведомления\n$label',
            ),
          ),
        ],
      ),
    );
    return PopupMenuButton<String>(
      popUpAnimationStyle: AtlasMotion.menu(context),
      key: const ValueKey('notify.toggle'),
      tooltip: 'Уведомления',
      icon: Icon(
        muted
            ? Icons.notifications_off_outlined
            : Icons.notifications_none_rounded,
        size: 20,
      ),
      onSelected: (key) => _toggleNotifications(scope, key),
      itemBuilder: (_) => [
        item(scope.key, group == null ? 'Эта переписка' : 'Эта комната'),
        if (groupKey != null) item(groupKey, 'Всё сообщество'),
      ],
    );
  }

  Future<void> _broadcastMenu(String action, ChannelScope scope) async {
    final ch = scope.channel;
    final repo = ref.read(chatRepositoryProvider);
    switch (action) {
      case 'mute-posts':
        final account = ref.read(sessionProvider)?.userId;
        if (account == null) return;
        final key = (account: account, channel: ch.id);
        try {
          final muted = await broadcastNotificationsMuted(key);
          if (!mounted || ref.read(sessionProvider)?.userId != account) return;
          await ref
              .read(homeStateProvider.notifier)
              .setMuted(scope.key, !muted);
          if (mounted) ref.invalidate(broadcastNotificationsMutedProvider(key));
        } catch (_) {
          if (mounted) Toast.error(context, 'Не удалось изменить уведомления');
        }
      case 'copy':
        if (ch.alias.isNotEmpty) {
          await Clipboard.setData(
            ClipboardData(text: addressOf(SearchTargetType.channel, ch.alias)),
          );
          if (mounted) Toast.success(context, 'Адрес скопирован');
        }
      case 'transfer':
        if (mounted && ch.role == 'owner') {
          await showOwnershipDialog(
            context,
            ref,
            title: ch.name,
            channelId: ch.id,
          );
        }
      case 'grant-role':
        if (mounted) {
          await showChannelGrantDialog(
            context,
            ref,
            ch.id,
            allowedRoles: ch.grantableRoles(extended: true),
          );
        }
      case 'grant-member':
        if (mounted) {
          await showChannelGrantDialog(context, ref, ch.id);
        }
      case 'grant-admin':
        if (mounted) {
          await showChannelGrantDialog(context, ref, ch.id, adminChoice: true);
        }
      case 'unsub':
        try {
          await repo.unsubscribeChannel(ch.alias);
          await _reselectBroadcast(ch.alias);
        } catch (e) {
          if (mounted) Toast.error(context, '$e');
        }
    }
  }

  /// Refreshes lists and reselects the channel by alias (role/counts
  /// may have changed after subscribe/unsubscribe).
  Future<void> _reselectBroadcast(String alias) async {
    final st = ref.read(homeStateProvider.notifier);
    await st.refresh();
    final mine = ref
        .read(homeStateProvider)
        .myChannels
        .where((c) => c.alias == alias);
    if (mine.isNotEmpty) {
      await st.selectStandaloneChannel(mine.first);
    } else {
      try {
        final hit = await ref.read(chatRepositoryProvider).findChannel(alias);
        if (hit.hasAccess) await st.selectStandaloneChannel(hit.toChannel());
      } catch (_) {}
    }
  }

  Widget _feedList(
    List<Message> posts,
    ChannelScope scope,
    String? discussionId,
  ) {
    if (_feedScope != scope.key) {
      _feedScope = scope.key;
      _feedCenter = null;
    }
    final anchor = posts.indexWhere((post) => post.id == _feedCenter);
    final centerIndex = anchor < 0 ? 0 : anchor;
    const center = ValueKey('feed-position-anchor');
    Widget postAt(int index) {
      final post = posts[index];
      return markMessageViewport(
        post.id,
        HistoryMotionRow(
          id: post.id,
          child: ValueListenableBuilder<String?>(
            valueListenable: _feedHighlights,
            builder: (_, highlighted, _) => _postCard(
              scope,
              post,
              discussionSelected: post.id == discussionId,
              highlighted: post.id == highlighted,
              onOpenComments: () => _showDiscussion(post),
            ),
          ),
        ),
      );
    }

    const insets = EdgeInsets.fromLTRB(
      GrchatSpace.x5,
      GrchatSpace.x4,
      GrchatSpace.x5,
      GrchatSpace.x5,
    );
    return ReactionStage(
      scope: (scope.key, _motionRevision),
      child: ScrollConfiguration(
        behavior: ScrollConfiguration.of(context).copyWith(scrollbars: false),
        child: Scrollbar(
          key: _feedViewportKey,
          controller: _scroll,
          child: CustomScrollView(
            key: PageStorageKey(scope.key),
            controller: _scroll,
            center: center,
            slivers: [
              if (centerIndex > 0)
                SliverPadding(
                  padding: insets.copyWith(bottom: 0),
                  sliver: SliverList.builder(
                    itemCount: centerIndex,
                    itemBuilder: (_, index) => postAt(centerIndex - index - 1),
                  ),
                ),
              SliverPadding(
                key: center,
                padding: insets,
                sliver: SliverList.builder(
                  itemCount: posts.length - centerIndex,
                  itemBuilder: (_, index) => postAt(centerIndex + index),
                ),
              ),
            ],
          ),
        ),
      ),
    );
  }

  void _trackFeedLayout(ChannelScope scope, double width, TextScaler scaler) {
    final previous = _feedLayout;
    final geometry = (scope: scope.key, width: width, scaler: scaler);
    if (previous == geometry) return;
    _feedLayout = geometry;
    final view = _feedViewportKey.currentContext;
    if (previous?.scope != scope.key || view == null || !_hasScrollMetrics) {
      return;
    }
    final position = _scroll.position;
    if ((position.pixels - position.minScrollExtent).abs() <= 1) return;
    final anchor = visibleMessageViewportAnchor(view, position);
    if (anchor == null) return;
    final relayout = ++_feedRelayout;
    final navigation = _feedNavigation;
    _feedCenter = anchor.messageId;
    _afterFrame(() {
      final viewport = _feedViewportKey.currentContext;
      if (!mounted ||
          viewport == null ||
          !_hasScrollMetrics ||
          relayout != _feedRelayout ||
          navigation != _feedNavigation ||
          _feedLayout?.scope != scope.key) {
        return;
      }
      final offset = messageViewportOffset(viewport, anchor);
      if (offset != null) {
        final metrics = _scroll.position;
        _scroll.jumpTo(
          offset.clamp(metrics.minScrollExtent, metrics.maxScrollExtent),
        );
      }
    });
  }

  Widget _postCard(
    ChannelScope scope,
    Message message, {
    bool discussionSelected = false,
    bool highlighted = false,
    required VoidCallback onOpenComments,
  }) => PostViewTracker(
    key: ValueKey(message.id),
    channelId: scope.channel.id,
    postId: message.id,
    child: PostCard(
      inChannel: !message.action.forwarded,
      message: message,
      canModerate: scope.channel.canModerate,
      moderationChannel: scope.channel.id,
      discussionSelected: discussionSelected,
      highlighted: highlighted,
      canEdit: scope.channel.canEditPost(
        isOwn: ref.read(sessionProvider)?.userId == message.authorId,
      ),
      canDelete: scope.channel.canDeletePost(
        isOwn: ref.read(sessionProvider)?.userId == message.authorId,
      ),
      engagement: PostEngagementFooter(
        channelId: scope.channel.id,
        post: message,
        canModerate: scope.channel.canModerate,
        onOpenComments: onOpenComments,
        discussionSelected: discussionSelected,
      ),
    ),
  );

  Future<void> _jumpToPinned(ChannelScope scope, String id) async {
    final state = ref.read(homeStateProvider.notifier);
    final navigation = ++_feedNavigation;
    bool current() =>
        mounted &&
        navigation == _feedNavigation &&
        ref.read(homeStateProvider).scope?.key == scope.key;
    bool loaded() => ref
        .read(homeStateProvider)
        .messages
        .any((item) => item.id == id && item.isPost);
    for (var page = 0; current() && !loaded() && page < 12; page++) {
      if (await state.loadOlder() == 0) break;
    }
    if (!mounted || !current()) return;
    if (!loaded()) {
      Toast.error(
        context,
        'Не удалось найти закреплённую публикацию в истории.',
      );
      return;
    }
    setState(() {
      _feedScope = scope.key;
      _feedCenter = id;
    });
    _afterFrame(() {
      if (!current() || !_scroll.hasClients) return;
      _scroll.jumpTo(0);
      _feedHighlights.value = id;
      _feedHighlightTimer?.cancel();
      _feedHighlightTimer = Timer(const Duration(milliseconds: 1100), () {
        if (mounted) _feedHighlights.value = null;
      });
    });
  }

  Future<void> openPost(ChannelScope scope, String id) async {
    try {
      final visible = ref
          .read(homeStateProvider)
          .messages
          .where((message) => message.id == id);
      final post =
          visible.firstOrNull ??
          await ref.read(postRepositoryProvider).getPost(scope.channel.id, id);
      if (mounted && ref.read(homeStateProvider).scope?.key == scope.key) {
        await _showPost(scope, post);
      }
    } catch (_) {
      if (mounted) Toast.warning(context, 'Публикация недоступна');
    }
  }

  Future<void> _showPost(ChannelScope scope, Message post) => showDialog<void>(
    context: context,
    builder: (context) => AlertDialog(
      title: Text(scope.channel.name),
      content: SizedBox(
        width: 560,
        child: SingleChildScrollView(
          child: _postCard(
            scope,
            post,
            onOpenComments: () {
              Navigator.pop(context);
              _showDiscussion(post);
            },
          ),
        ),
      ),
      actions: [
        TextButton(
          onPressed: () => Navigator.pop(context),
          child: const Text('Закрыть'),
        ),
      ],
    ),
  );

  Future<void> _searchPosts(ChannelScope scope) async {
    final post = await showDialog<Message>(
      context: context,
      builder: (context) =>
          PublicationSearchDialog(channelId: scope.channel.id),
    );
    if (post != null &&
        mounted &&
        ref.read(homeStateProvider).scope?.key == scope.key) {
      await _showPost(scope, post);
    }
  }

  Widget _broadcastEmpty(Channel channel) {
    final text = channel.canPublish
        ? 'Создайте первую публикацию.'
        : (channel.role == 'member' || channel.role == 'admin'
              ? 'Новые публикации появятся здесь.'
              : 'Публикаций пока нет.');
    return Center(
      child: Column(
        mainAxisSize: MainAxisSize.min,
        children: [
          Text(
            channel.name,
            style: const TextStyle(fontSize: 18, fontWeight: FontWeight.w700),
          ),
          const SizedBox(height: 8),
          Text(
            text,
            style: TextStyle(color: GrchatColors.of(context).textMuted),
          ),
          if (channel.role.isEmpty && channel.alias.isNotEmpty) ...[
            const SizedBox(height: 12),
            FilledButton(
              onPressed: () => _subscribe(channel),
              child: const Text('Подписаться'),
            ),
          ],
        ],
      ),
    );
  }

  Widget _broadcastFooter(BuildContext context, ChannelScope scope) {
    final ch = scope.channel;
    if (ch.canPublish) {
      final account = ref.watch(sessionProvider)?.userId;
      final hasTools =
          ref.watch(channelPostToolsSupportedProvider).value == true;
      return ForwardComposerSlot(
        scope: scope,
        short: widget.short,
        child: BroadcastComposer(
          readingArea: _readingArea,
          key: ValueKey((account, ch.id)),
          scope: scope,
          accountId: account,
          onPublish: (text, attachment) =>
              _publishBroadcast(scope, account, text, attachment),
          onQuietFiles: (text, attachment) =>
              _publishBroadcast(scope, account, text, attachment, silent: true),
          onScheduleFiles:
              hasTools &&
                  ref
                          .watch(messageFeaturesProvider)
                          .value
                          ?.contains('schedule_files_v') ==
                      true
              ? (text, file, silent) =>
                    _schedulePost(scope, text, silent: silent, attachment: file)
              : null,
          onQuietSchedule: hasTools
              ? (text) => _schedulePost(scope, text, silent: true)
              : null,
          onSchedule: hasTools ? (text) => _schedulePost(scope, text) : null,
          onQueue: hasTools
              ? () => showDialog<void>(
                  context: context,
                  builder: (context) => PublicationQueueDialog(
                    channelId: ch.id,
                    canManage: ch.canManageRoles,
                  ),
                )
              : null,
        ),
      );
    }
    if (ch.role.isNotEmpty && ch.role != 'owner') {
      return Padding(
        padding: const EdgeInsets.fromLTRB(16, 4, 16, 14),
        child: Text(
          'Вы подписаны на канал',
          style: TextStyle(color: GrchatColors.of(context).textMuted),
        ),
      );
    }
    if (ch.alias.isEmpty) return const SizedBox.shrink();
    return Padding(
      padding: const EdgeInsets.fromLTRB(16, 4, 16, 14),
      child: FilledButton(
        onPressed: () => _subscribe(ch),
        child: const Text('Подписаться'),
      ),
    );
  }

  Future<bool> _schedulePost(
    ChannelScope scope,
    String text, {
    bool silent = false,
    ReviewedPublicationFile? attachment,
  }) async {
    final author = ref.read(sessionProvider)?.userId;
    if (author == null) return false;
    final account = mediaCacheAccount(author, ref.read(connectionProvider));
    return sendPendingPublication(
      account: account,
      channelId: scope.channel.id,
      text: text,
      silent: silent,
      files: attachment == null
          ? null
          : [
              for (final f in [attachment, ...attachment.others]) ...[
                f.name,
                f.fingerprint,
                if (f.captionSide != null) f.captionSide!.name,
              ],
            ],
      chooseTime: () => mounted ? choosePostTime(context) : Future.value(),
      send: (id, date) async {
        if (!mounted ||
            ref.read(homeStateProvider).scope?.key != scope.key ||
            ref.read(sessionProvider)?.userId != author) {
          throw StateError('The selected publication changed');
        }
        if (attachment != null) {
          if (attachment.captionSide != null &&
              ref
                      .read(messageFeaturesProvider)
                      .value
                      ?.contains('caption_side_v') !=
                  true) {
            throw StateError('Caption placement unavailable');
          }
          final files = [attachment, ...attachment.others];
          await ref
              .read(fileApiProvider)
              .uploadFiles(
                channelId: scope.channel.id,
                text: text,
                silent: silent,
                captionSide: attachment.captionSide,
                schedule: (id: id, date: date),
                paths: [for (final f in files) f.path],
                files: [
                  for (final f in files) f.source(attachmentMime(f.name)),
                ],
                active: () =>
                    mounted &&
                    ref.read(homeStateProvider).scope?.key == scope.key &&
                    ref.read(sessionProvider)?.userId == author,
              );
          return;
        }
        await ref
            .read(postRepositoryProvider)
            .schedulePost(
              scope.channel.id,
              text,
              date,
              scheduleId: id,
              silent: silent ? true : null,
            );
      },
    );
  }

  Future<void> _subscribe(Channel channel) async {
    try {
      await ref.read(chatRepositoryProvider).subscribeChannel(channel.alias);
      await _reselectBroadcast(channel.alias);
    } catch (e) {
      if (mounted) Toast.error(context, '$e');
    }
  }

  /// Enter sends, Shift+Enter inserts a newline.
  KeyEventResult _enterToSend(KeyEvent event, VoidCallback send) {
    if (event is KeyDownEvent &&
        event.logicalKey == LogicalKeyboardKey.enter &&
        !HardwareKeyboard.instance.isShiftPressed &&
        !HardwareKeyboard.instance.isControlPressed) {
      send();
      return KeyEventResult.handled;
    }
    return KeyEventResult.ignored;
  }

  KeyEventResult _composerKeys(KeyEvent event) {
    // Let the platform accept or cancel the candidate before chat shortcuts.
    final value = _input.value;
    if (value.isComposingRangeValid &&
        !value.composing.isCollapsed &&
        (event.logicalKey == LogicalKeyboardKey.escape ||
            event.logicalKey == LogicalKeyboardKey.enter)) {
      return KeyEventResult.skipRemainingHandlers;
    }
    if (event is KeyDownEvent &&
        event.logicalKey == LogicalKeyboardKey.escape &&
        ref.read(replyingMessageProvider) != null) {
      ref.read(replyingMessageProvider.notifier).clear();
      return KeyEventResult.handled;
    }
    // Esc cancels inline editing; Enter sends/saves.
    if (event is KeyDownEvent &&
        event.logicalKey == LogicalKeyboardKey.escape &&
        ref.read(editingMessageProvider) != null) {
      _cancelEdit();
      return KeyEventResult.handled;
    }
    // Up in an empty composer edits my last message (§81).
    if (event is KeyDownEvent &&
        event.logicalKey == LogicalKeyboardKey.arrowUp &&
        _input.text.isEmpty &&
        ref.read(editingMessageProvider) == null) {
      final last = _lastOwnMessage();
      if (last != null) {
        ref.read(editingMessageProvider.notifier).begin(last);
        return KeyEventResult.handled;
      }
    }
    return _enterToSend(event, _send);
  }

  Message? _lastOwnMessage() {
    final myId = ref.read(sessionProvider)?.userId;
    if (myId == null) return null;
    final messages = ref.read(homeStateProvider).messages;
    for (var i = messages.length - 1; i >= 0; i--) {
      final m = messages[i];
      // Only plain text messages I authored (posts live in their dialog).
      if (m.authorId == myId && m.kind == 'text') return m;
    }
    return null;
  }

  void _send() {
    final editing = ref.read(editingMessageProvider);
    final t = _input.text;
    if (t.trim().isEmpty) return;
    if (editing != null) {
      _saveEdit(editing, t);
      return;
    }
    final reply = ref.read(replyingMessageProvider);
    if (reply != null) {
      unawaited(_reply(reply, t));
      return;
    }
    unawaited(_sendText(t));
  }

  Future<void> _sendText(String draft) async {
    final session = ref.read(sessionProvider);
    final scope = ref.read(homeStateProvider).scope;
    if (session == null || scope == null || !_sendingText.add(scope.key)) {
      return;
    }
    final key = scope.key;
    final repo = ref.read(chatRepositoryProvider);
    try {
      await ref.read(homeStateProvider.notifier).send(draft);
      if (!mounted || ref.read(sessionProvider) != session) return;
      if (ref.read(homeStateProvider).scope?.key == key) {
        if (_input.text == draft &&
            ref.read(editingMessageProvider) == null &&
            ref.read(replyingMessageProvider) == null) {
          _input.clear();
          _typingSent = false;
        }
      } else if (_draftsByScope[key]?.text == draft) {
        _draftsByScope.remove(key);
      }
    } catch (error) {
      if (mounted && ref.read(sessionProvider) == session) {
        await _showSendFailure(repo, scope, draft.trim(), null, error);
      }
    } finally {
      _sendingText.remove(key);
      if (mounted) {
        ref.invalidate(pendingMessagesProvider(_messageTarget(scope)));
      }
    }
  }

  Future<void> _reply(ReplyDraft original, String text) async {
    if (_replySending) return;
    final scope = ref.read(homeStateProvider).scope;
    final session = ref.read(sessionProvider);
    if (scope == null || session == null) return;
    final repo = ref.read(chatRepositoryProvider);
    final key = (scope.key, original.id, text, original.quote);
    if (_pendingReply != key) {
      _pendingReply = key;
      _pendingReplyId = newClientRequestId();
    }
    _replySending = true;
    try {
      if (ref
              .read(messageFeaturesProvider)
              .value
              ?.contains('message_reply_v') !=
          true) {
        throw StateError('unavailable');
      }
      final arrivals = ref.read(homeStateProvider.notifier).arrivals;
      final revision = arrivals.revision;
      final ack = await repo.messageAction(
        'message_send',
        requestId: _pendingReplyId!,
        origin: original.id,
        quote: original.quote,
        text: text,
        dmId: scope is DmScope ? scope.thread.id : null,
        channelId: scope is ChannelScope ? scope.channel.id : null,
      );
      if (ack['type'] == 'message_sent') {
        arrivals.confirmed(revision, ack['message_id']);
      }
      _pendingReply = null;
      if (!mounted ||
          ref.read(sessionProvider) != session ||
          ref.read(homeStateProvider).scope?.key != scope.key ||
          ref.read(replyingMessageProvider) != original) {
        return;
      }
      if (_input.text == text) _input.clear();
      _typingSent = false;
      ref.read(replyingMessageProvider.notifier).clear();
    } catch (error) {
      if (mounted && ref.read(sessionProvider) == session) {
        await _showSendFailure(
          repo,
          scope,
          text,
          original.id,
          error,
          quote: original.quote,
        );
      }
    } finally {
      _replySending = false;
      if (mounted) {
        ref.invalidate(pendingMessagesProvider(_messageTarget(scope)));
      }
    }
  }

  Future<void> _saveEdit(Message message, String text) async {
    try {
      await ref.read(homeStateProvider.notifier).editMessage(message.id, text);
      if (mounted && ref.read(editingMessageProvider)?.id == message.id) {
        ref.read(editingMessageProvider.notifier).clear();
      }
    } catch (e) {
      if (mounted) Toast.error(context, '$e');
    }
  }

  void _cancelEdit() {
    ref.read(editingMessageProvider.notifier).clear();
  }

  Future<void> _startCall({required bool video}) async {
    final scope = ref.read(homeStateProvider).scope;
    if (scope is! DmScope) return;
    final myId = ref.read(sessionProvider)?.userId;
    final others = scope.thread.members.where((m) => m.userId != myId).toList();
    final group = scope.thread.isGroup || others.length != 1;
    if (!group) {
      final nick = others.first.nick;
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
    } else {
      // Group DMs go through the SFU; 1-1 stays on direct P2P.
      final title = scope.thread.title(myId ?? '');
      await runMediaStart(
        context,
        ref,
        title: 'Присоединиться к «$title»?',
        action: 'присоединиться',
        start: () => ref
            .read(groupCallProvider.notifier)
            .join(dmId: scope.thread.id, title: title, video: video),
        label: 'group $title',
        friendlyError: friendlyGroupError,
      );
    }
  }

  Future<void> _publishBroadcast(
    ChannelScope target,
    String? account,
    String text,
    ReviewedPublicationFile? attachment, {
    bool silent = false,
  }) async {
    bool canPublishHere() {
      if (!mounted || ref.read(sessionProvider)?.userId != account) {
        return false;
      }
      final scope = ref.read(homeStateProvider).scope;
      return scope is ChannelScope &&
          scope.key == target.key &&
          scope.channel.canPublish;
    }

    if (!canPublishHere()) throw StateError('Publication destination changed');
    if (attachment == null) {
      await ref
          .read(chatRepositoryProvider)
          .sendChannel(target.channel.id, text);
      return;
    }

    if (attachment.captionSide != null &&
        ref.read(messageFeaturesProvider).value?.contains('caption_side_v') !=
            true) {
      throw StateError('Caption placement unavailable');
    }
    if (attachment.others.isNotEmpty ||
        silent ||
        ref
                .read(messageFeaturesProvider)
                .value
                ?.contains('multi_attachment_v') ==
            true) {
      if (ref
              .read(messageFeaturesProvider)
              .value
              ?.contains('multi_attachment_v') !=
          true) {
        throw StateError('unavailable');
      }
      await ref
          .read(fileApiProvider)
          .uploadFiles(
            channelId: target.channel.id,
            captionSide: attachment.captionSide,
            text: text,
            files: [
              for (final f in [attachment, ...attachment.others])
                f.source(attachmentMime(f.name)),
            ],
            paths: [
              for (final f in [attachment, ...attachment.others]) f.path,
            ],
            active: canPublishHere,
            silent: silent,
          );
      return;
    }
    final bytes = await attachment.readVerifiedBytes();
    if (!canPublishHere()) throw StateError('Publication destination changed');
    await _uploadAttachment(target, attachment.name, bytes, text);
  }

  Future<void> _uploadAttachment(
    Scope scope,
    String filename,
    Uint8List bytes,
    String caption, {
    void Function(double)? onProgress,
  }) => ref
      .read(fileApiProvider)
      .upload(
        channelId: scope is ChannelScope ? scope.channel.id : null,
        dmId: scope is DmScope ? scope.thread.id : null,
        filename: filename,
        bytes: bytes,
        mime: attachmentMime(filename),
        text: caption,
        onProgress: onProgress,
      );

  Future<bool> _pickAndSend() async {
    final scope = ref.read(homeStateProvider).scope;
    if (scope == null) return false;
    final author = ref.read(sessionProvider);
    final connection = ref.read(connectionProvider);
    final input = _input.text;
    DesktopLog.write('picker: requested');
    List<PlatformFile> picked;
    try {
      picked = await FilePicker.pickFiles();
    } catch (e) {
      DesktopLog.write('picker: open failed $e');
      if (mounted) Toast.error(context, 'Не удалось открыть выбор файла.');
      return false;
    }
    if (picked.isEmpty) {
      DesktopLog.write('picker: cancelled by user');
      return false;
    }
    if (!mounted) return false;
    if (picked.length > 5 ||
        picked.length > 1 &&
            ref
                    .read(messageFeaturesProvider)
                    .value
                    ?.contains('multi_attachment_v') !=
                true) {
      Toast.error(
        context,
        picked.length > 5
            ? 'Выберите не более пяти файлов.'
            : 'Этот сервер принимает один файл за раз.',
      );
      return false;
    }
    _cancelUpload = false;
    bool active() =>
        mounted &&
        !_cancelUpload &&
        ref.read(homeStateProvider).scope?.key == scope.key &&
        identical(ref.read(sessionProvider), author) &&
        identical(ref.read(connectionProvider), connection);
    if (!active()) return false;
    if (picked.length > 1) {
      final order = await showAlbumOrder(context, [
        for (final file in picked) (name: file.name, path: file.path),
      ], confirm: 'Отправить');
      if (order == null || !active() || _input.text != input) return false;
      picked = [for (final index in order) picked[index]];
    }
    setState(() => _uploading = 0);
    try {
      final arrivals = ref.read(homeStateProvider.notifier).arrivals;
      final revision = arrivals.revision;
      await ref
          .read(fileApiProvider)
          .uploadFiles(
            onConfirmed: (id) => arrivals.confirmed(revision, id),
            channelId: scope is ChannelScope ? scope.channel.id : null,
            dmId: scope is DmScope ? scope.thread.id : null,
            text: input.trim(),
            active: active,
            paths: [for (final f in picked) f.path],
            files: [
              for (final f in picked)
                (
                  name: f.name,
                  mime: attachmentMime(f.name),
                  length: await f.length() ?? await f.xFile.length(),
                  open: () => f.readAsByteStream(),
                  digest: null,
                ),
            ],
            onProgress: (p) {
              if (mounted) setState(() => _uploading = p);
            },
          );
      if (mounted &&
          ref.read(homeStateProvider).scope?.key == scope.key &&
          _input.text == input) {
        _input.clear();
      }
      return true;
    } on MediaTransferCancelled {
      return false;
    } catch (e) {
      if (mounted) Toast.error(context, friendlyUploadError(e));
      return false;
    } finally {
      if (mounted) setState(() => _uploading = null);
    }
  }
}

/// Telegram-style edit banner above the composer: original text + cancel.
/// Presence subtitle under a 1-1 DM title. Unknown renders as nothing —
/// the header keeps its single-line height instead of a fake status.
class _DestinationIcon extends StatelessWidget {
  const _DestinationIcon({required this.icon, this.size = 36});

  final IconData icon;
  final double size;

  @override
  Widget build(BuildContext context) {
    final colors = GrchatColors.of(context);
    return Container(
      alignment: Alignment.center,
      width: size,
      height: size,
      decoration: BoxDecoration(
        color: colors.surfaceSelected,
        borderRadius: BorderRadius.circular(size * .31),
      ),
      child: Icon(icon, size: size * .53, color: colors.accent),
    );
  }
}

class _DmHeaderStatus extends ConsumerWidget {
  const _DmHeaderStatus({required this.scope});
  final DmScope scope;

  @override
  Widget build(BuildContext context, WidgetRef ref) {
    final myId = ref.watch(sessionProvider)?.userId ?? '';
    final others = scope.thread.members.where((m) => m.userId != myId).toList();
    if (others.isEmpty) return const SizedBox.shrink();
    final p = ref.watch(homeStateProvider).presence[others.first.userId];
    final text = formatPresence(p, DateTime.now());
    if (text.isEmpty) return const SizedBox.shrink();
    return Text(
      text,
      maxLines: 1,
      overflow: TextOverflow.ellipsis,
      style: TextStyle(
        fontSize: 12,
        color: (p?.online ?? false)
            ? GrchatColors.of(context).online
            : GrchatColors.of(context).textMuted,
      ),
    );
  }
}

class _EditBanner extends ConsumerWidget {
  const _EditBanner();

  @override
  Widget build(BuildContext context, WidgetRef ref) {
    final reply = ref.watch(replyingMessageProvider);
    final editing = ref.watch(editingMessageProvider) ?? reply?.message;
    if (editing == null) return const SizedBox.shrink();
    return AtlasEnter(
      ms: 175,
      alpha: 0,
      offset: const Offset(0, 8),
      trigger: editing.id,
      child: Container(
        margin: const EdgeInsets.only(bottom: 6),
        padding: const EdgeInsets.symmetric(horizontal: 10, vertical: 6),
        decoration: BoxDecoration(
          color: GrchatColors.of(context).surfaceSelected,
          borderRadius: BorderRadius.circular(GrchatRadius.control),
        ),
        child: Row(
          children: [
            Padding(
              padding: const EdgeInsets.only(right: 8),
              child: Icon(
                reply?.quote != null
                    ? Icons.format_quote_rounded
                    : reply != null
                    ? Icons.reply_rounded
                    : Icons.edit,
                size: 18,
                color: GrchatColors.of(context).accent,
              ),
            ),
            Expanded(
              child: Column(
                crossAxisAlignment: CrossAxisAlignment.start,
                mainAxisSize: MainAxisSize.min,
                children: [
                  Text(
                    reply == null
                        ? 'Редактирование'
                        : reply.quote == null
                        ? 'Ответ · ${editing.authorNick}'
                        : 'Цитата · ${editing.authorNick}',
                    maxLines: 1,
                    overflow: TextOverflow.ellipsis,
                    style: TextStyle(
                      color: GrchatColors.of(context).accent,
                      fontWeight: FontWeight.w600,
                    ),
                  ),
                  Text(
                    reply?.quote ??
                        (editing.text.isNotEmpty ? editing.text : 'Вложение'),
                    maxLines: 1,
                    overflow: TextOverflow.ellipsis,
                    style: const TextStyle(fontSize: 13),
                  ),
                ],
              ),
            ),
            IconButton(
              tooltip: 'Отменить',
              icon: const Icon(Icons.close, size: 18),
              onPressed: () => reply == null
                  ? ref.read(editingMessageProvider.notifier).clear()
                  : ref.read(replyingMessageProvider.notifier).clear(),
            ).labelOnly,
          ],
        ),
      ),
    );
  }
}

/// Send button: checkmark while editing, plane otherwise.
class _ComposerSendButton extends ConsumerWidget {
  const _ComposerSendButton({
    required this.input,
    required this.onSend,
    this.hideWhenEmpty = false,
  });

  final TextEditingController input;
  final VoidCallback onSend;
  final bool hideWhenEmpty;

  @override
  Widget build(BuildContext context, WidgetRef ref) {
    final editing = ref.watch(editingMessageProvider) != null;
    return ValueListenableBuilder<TextEditingValue>(
      valueListenable: input,
      builder: (ctx, v, _) {
        final can = v.text.trim().isNotEmpty;
        if (!can && hideWhenEmpty && !editing) return const SizedBox.shrink();
        return AtlasInteraction(
          child: IconButton(
            tooltip: editing ? 'Сохранить' : 'Отправить',
            icon: AtlasPart(
              ms: 200,
              press: .89,
              offset: const Offset(2, 0),
              child: AtlasEnter(
                ms: 165,
                trigger: editing,
                alpha: 0,
                scale: .56,
                angle: -32,
                child: Icon(editing ? Icons.check : Icons.send, size: 20),
              ),
            ),
            color: can
                ? GrchatColors.of(context).accent
                : GrchatColors.of(context).textMuted,
            onPressed: can ? onSend : null,
          ).labelOnly,
        );
      },
    );
  }
}
