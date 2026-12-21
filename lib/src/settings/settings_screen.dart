import '../widgets/atlas_motion.dart';
import '../chat/workspace_folders.dart';
import '../chat/widgets/workspace_folder_dialog.dart';

import 'package:flutter/foundation.dart';
import 'package:flutter/material.dart';
import 'package:flutter_riverpod/flutter_riverpod.dart';
import 'package:flutter_webrtc/flutter_webrtc.dart' show MediaDeviceInfo;

import '../widgets/action_hints.dart';
import '../app/providers.dart';
import '../auth/auth_screen.dart' show requestPasswordResetOnLogin;
import '../app/theme.dart';
import '../call/call_state.dart';
import '../call/group_call.dart' show GroupPhase, groupCallProvider;
import '../call/reconnect_watch.dart';
import '../desktop/autostart.dart';
import '../desktop/desktop.dart';
import '../desktop/desktop_log.dart';
import '../media/media_prefs.dart';
import '../notify/notify.dart';
import '../desktop/shell/update_panel.dart';
import '../update/update_service.dart';
import '../voice/voice_state.dart';
import '../widgets/esc_pop.dart';
import '../widgets/toast.dart';
import 'account_panel.dart';
import 'media_cache_settings.dart';
import 'theme_picker.dart';
import 'theme_editor.dart';
import 'workspace_preferences.dart';

final storageUsageProvider = FutureProvider<Map<String, int>>((ref) async {
  final s = ref.watch(sessionProvider);
  if (s == null) return {'used_bytes': 0, 'quota_bytes': 0};
  try {
    final r = await ref
        .watch(connectionProvider)
        .request('storage_usage', fields: {'session_token': s.token});
    if (r['type'] == 'error') throw Exception(r['code']);
    return {
      'used_bytes': (r['used_bytes'] as num).toInt(),
      'quota_bytes': (r['quota_bytes'] as num).toInt(),
    };
  } catch (_) {
    return {'used_bytes': 0, 'quota_bytes': 0};
  }
});

/// «Аудио и видео»: выбор камеры и микрофона из устройств системы.
/// Выбор сохраняется и используется при открытии медиа в звонках; когда
/// звонок уже активен, смена применяется ЖИВО (switchCamera / LiveKit
/// setVideoInputDevice) - без перезвона. Дефолт по правилу «первая
/// физическая камера» описан в media_prefs (виртуальные помечены, но
/// приоритета больше не имеют).
class _MediaDevicesSection extends ConsumerStatefulWidget {
  const _MediaDevicesSection();

  @override
  ConsumerState<_MediaDevicesSection> createState() =>
      _MediaDevicesSectionState();
}

class _MediaDevicesSectionState extends ConsumerState<_MediaDevicesSection> {
  String? _cameraId;
  String? _micId;
  List<MediaDeviceInfo>? _cameras;
  List<MediaDeviceInfo>? _mics;
  bool _loading = false;
  bool _selecting = false;

  @override
  void initState() {
    super.initState();
    _loadSelection();
  }

  /// Only reads the persisted selection: device enumeration touches native
  /// capture plumbing, which must not run on every settings open (and in
  /// tests would raise plugin exceptions).
  Future<void> _loadSelection() async {
    final camId = await MediaPrefs.cameraDeviceId();
    final micId = await MediaPrefs.micDeviceId();
    if (mounted) {
      setState(() {
        _cameraId = camId;
        _micId = micId;
      });
    }
  }

  Future<void> _refresh() async {
    if (_loading) return;
    if (!mounted) return;
    setState(() => _loading = true);
    try {
      // Enumerating walks platform channels; errors (e.g. no plugin in
      // tests) are surfaced as an empty list.
      final cams = await MediaPrefs.cameras();
      final mics = await MediaPrefs.mics();
      if (!mounted) return;
      setState(() {
        _cameras = cams;
        _mics = mics;
        _loading = false;
      });
    } catch (_) {
      if (!mounted) return;
      setState(() {
        _cameras = const [];
        _mics = const [];
        _loading = false;
      });
    }
  }

  /// Use the same device list that produced the user's choice. Pick exactly
  /// one live session before awaiting a native switch. A failed operation
  /// cannot change the saved preference or try the device in another room.
  Future<void> _selectDevice(String? requested, {required bool camera}) async {
    final automatic = requested == null || requested.isEmpty;
    final entries = (camera ? _cameras : _mics) ?? const <MediaDeviceInfo>[];
    final target = automatic
        ? MediaPrefs.defaultDeviceIdFrom(
            entries.map((e) => (id: e.deviceId, label: e.label)).toList(),
          )
        : requested;
    if (_selecting) return;
    if (target == null) {
      Toast.error(context, 'Устройство недоступно. Обновите список.');
      return;
    }
    setState(() => _selecting = true);
    var saving = false;
    try {
      final call = ref.read(callStateProvider);
      final direct =
          call?.phase == CallPhase.active &&
          (!camera || (call!.video && !call.sharingScreen));
      String? selection = automatic ? null : requested;
      if (direct) {
        final session = ref.read(callStateProvider.notifier);
        final applied = camera
            ? await session.switchCamera(target, auto: automatic)
            : await session.switchMicrophone(target);
        if (!applied) throw StateError('device switch failed');
        if (camera && automatic && session.activeCameraId != target) {
          selection = session.activeCameraId;
        }
      } else if (ref.read(groupCallProvider)?.phase == GroupPhase.active) {
        final session = ref.read(groupCallProvider.notifier);
        final applied = camera
            ? await session.switchVideoDevice(target)
            : await session.switchMicDevice(target);
        if (!applied) throw StateError('device switch failed');
      } else if (ref.read(voiceSessionProvider) != null) {
        final session = ref.read(voiceSessionProvider.notifier);
        final applied = camera
            ? await session.switchVideoDevice(target)
            : await session.switchMicDevice(target);
        if (!applied) throw StateError('device switch failed');
      }
      saving = true;
      if (camera) {
        await MediaPrefs.setCameraDeviceId(selection);
      } else {
        await MediaPrefs.setMicDeviceId(selection);
      }
      await _loadSelection();
      if (mounted && (camera ? _cameraId : _micId) != selection) {
        throw StateError('device preference not saved');
      }
    } catch (_) {
      if (mounted) {
        Toast.error(
          context,
          saving
              ? 'Не удалось сохранить выбор устройства.'
              : (camera
                    ? 'Не удалось сменить камеру.'
                    : 'Не удалось сменить микрофон.'),
        );
      }
    } finally {
      if (mounted) {
        setState(() => _selecting = false);
        await _refresh();
      }
    }
  }

  @override
  Widget build(BuildContext context) {
    return Column(
      children: [
        _pickRow(
          icon: Icons.videocam,
          title: 'Камера',
          entries: _cameras,
          currentId: _cameraId,
          virtualLabels: true,
          onChange: (id) => _selectDevice(id, camera: true),
        ),
        _pickRow(
          icon: Icons.mic,
          title: 'Микрофон',
          entries: _mics,
          currentId: _micId,
          virtualLabels: false,
          onChange: (id) => _selectDevice(id, camera: false),
        ),
        Padding(
          padding: const EdgeInsets.symmetric(horizontal: 12, vertical: 6),
          child: Align(
            alignment: Alignment.centerRight,
            child: OutlinedButton.icon(
              icon: _loading
                  ? const SizedBox(
                      width: 16,
                      height: 16,
                      child: CircularProgressIndicator(strokeWidth: 2),
                    )
                  : const Icon(Icons.refresh, size: 18),
              label: Text(
                _cameras == null
                    ? 'Загрузить список устройств'
                    : 'Перечитать устройства',
              ),
              onPressed: _loading ? null : _refresh,
            ),
          ),
        ),
      ],
    );
  }

  Widget _pickRow({
    required IconData icon,
    required String title,
    required List<MediaDeviceInfo>? entries,
    required String? currentId,
    required bool virtualLabels,
    required Future<void> Function(String?) onChange,
  }) {
    return ListTile(
      leading: Icon(icon),
      title: Text(title),
      subtitle: (entries == null || entries.isEmpty)
          ? const Text('Нажми «Загрузить список устройств»')
          : DropdownButtonHideUnderline(
              child: DropdownButton<String>(
                isExpanded: true,
                value: entries.any((d) => d.deviceId == currentId)
                    ? currentId
                    : null,
                hint: Text(_labelFor(entries, currentId)),
                items: [
                  DropdownMenuItem<String>(
                    value: '',
                    child: Text(
                      currentId == null || currentId.isEmpty
                          ? 'Автоматически'
                          : 'Автоматически (сбросить выбор)',
                    ),
                  ),
                  for (final d in entries)
                    DropdownMenuItem<String>(
                      value: d.deviceId,
                      child: Row(
                        children: [
                          Expanded(
                            child: Text(
                              _devLabel(d, virtualLabels),
                              overflow: TextOverflow.ellipsis,
                            ),
                          ),
                        ],
                      ),
                    ),
                ],
                onChanged: _selecting ? null : (v) => onChange(v),
              ),
            ),
    );
  }

  String _devLabel(MediaDeviceInfo d, bool virtualLabels) {
    final label = d.label.isEmpty ? 'Устройство ${d.deviceId}' : d.label;
    return virtualLabels && MediaPrefs.looksVirtual(d.label)
        ? '$label (виртуальная)'
        : label;
  }

  String _labelFor(List<MediaDeviceInfo> entries, String? currentId) {
    if (currentId == null || currentId.isEmpty) {
      return 'Автоматически (первая физическая камера)';
    }
    final d = entries.where((e) => e.deviceId == currentId).toList();
    if (d.isEmpty) return 'Автоматически (устройство недоступно)';
    return _devLabel(d.first, true);
  }
}

class _AutostartRow extends StatefulWidget {
  const _AutostartRow();

  @override
  State<_AutostartRow> createState() => _AutostartRowState();
}

class _AutostartRowState extends State<_AutostartRow> {
  bool? _on;

  @override
  void initState() {
    super.initState();
    Autostart.isOn().then((v) {
      if (mounted) setState(() => _on = v);
    });
  }

  @override
  Widget build(BuildContext context) {
    return ListTile(
      leading: const Icon(Icons.rocket_launch),
      title: const Text('Запускать вместе с системой'),
      trailing: Switch(
        value: _on ?? false,
        onChanged: _on == null
            ? null
            : (_) async {
                await Autostart.toggle();
                if (mounted) {
                  setState(() => _on = !(_on ?? false));
                }
              },
      ),
    );
  }
}

class _NotificationsRow extends ConsumerStatefulWidget {
  const _NotificationsRow();

  @override
  ConsumerState<_NotificationsRow> createState() => _NotificationsRowState();
}

class _NotificationsRowState extends ConsumerState<_NotificationsRow> {
  bool? _on;

  @override
  void initState() {
    super.initState();
    ref.read(notifyBackendProvider).enabled().then((v) {
      if (mounted) setState(() => _on = v);
    });
  }

  @override
  Widget build(BuildContext context) {
    return ListTile(
      leading: const Icon(Icons.notifications),
      title: const Text('Уведомления'),
      trailing: Switch(
        value: _on ?? true,
        onChanged: _on == null
            ? null
            : (_) async {
                final next = !(_on ?? true);
                await ref.read(notifyBackendProvider).setEnabled(next);
                if (mounted) setState(() => _on = next);
              },
      ),
    );
  }
}

enum _SettingsSection {
  account('Аккаунт', Icons.person_outline),
  appearance('Оформление', Icons.palette_outlined),
  folders('Папки и коллекции', Icons.folder_copy_outlined),
  audioVideo('Аудио и видео', Icons.videocam_outlined),
  notifications('Уведомления', Icons.notifications_outlined),
  storage('Хранилище', Icons.storage_outlined),
  system('Система', Icons.settings_outlined),
  about('О приложении', Icons.info_outline),
  diagnostics('Диагностика', Icons.monitor_heart_outlined);

  const _SettingsSection(this.label, this.icon);
  final String label;
  final IconData icon;

  bool get available => switch (this) {
    notifications || system => Autostart.supported,
    diagnostics => Autostart.supported || kDebugMode,
    _ => true,
  };
}

class SettingsScreen extends ConsumerStatefulWidget {
  const SettingsScreen({super.key}) : _initialSection = null;

  const SettingsScreen.account({super.key})
    : _initialSection = _SettingsSection.account;
  const SettingsScreen.folders({super.key})
    : _initialSection = _SettingsSection.folders;
  const SettingsScreen.audioVideo({super.key})
    : _initialSection = _SettingsSection.audioVideo;

  final _SettingsSection? _initialSection;

  @override
  ConsumerState<SettingsScreen> createState() => _SettingsScreenState();
}

class _SettingsScreenState extends ConsumerState<SettingsScreen> {
  double _navigationWidth(BuildContext context) {
    final scale = MediaQuery.textScalerOf(context).scale(16) / 16;
    return 224.0 + 140.0 * (scale - 1).clamp(0, 1);
  }

  static const _minimumDetailWidth = 560.0;
  static const _maximumDetailWidth = 976.0;
  static const _dividerWidth = 1.0;

  final _sectionFocus = {
    for (final section in _SettingsSection.values)
      section: FocusNode(debugLabel: section.name),
  };
  final _returnToSectionsFocus = FocusNode(debugLabel: 'settings sections');
  FolderEditor? _editor;
  void _closeEditor() => setState(() => _editor = null);
  void _editFolder(WorkspaceFolder? folder) => setState(
    () => _editor = FolderEditor(folder: folder, close: _closeEditor),
  );
  _SettingsSection? _active;
  bool _initialized = false;

  bool _wide(BuildContext context) =>
      MediaQuery.sizeOf(context).width >=
      _navigationWidth(context) + _dividerWidth + _minimumDetailWidth;

  @override
  void didChangeDependencies() {
    super.didChangeDependencies();
    if (_initialized) return;
    _initialized = true;
    _active =
        widget._initialSection ??
        (_wide(context) ? _SettingsSection.appearance : null);
  }

  @override
  void dispose() {
    _returnToSectionsFocus.dispose();
    for (final node in _sectionFocus.values) {
      node.dispose();
    }
    super.dispose();
  }

  void _focusAfterLayout(FocusNode node) {
    WidgetsBinding.instance.addPostFrameCallback((_) {
      if (mounted && node.context != null) node.requestFocus();
    });
  }

  void _select(_SettingsSection section, {required bool compact}) {
    setState(() {
      _editor = null;
      _active = section;
    });
    if (compact) _focusAfterLayout(_returnToSectionsFocus);
  }

  void _backToSections() {
    final section = _active;
    if (section == null) return;
    setState(() => _active = null);
    _focusAfterLayout(_sectionFocus[section]!);
  }

  @override
  Widget build(BuildContext context) {
    final wide = _wide(context);
    final compactDetail = !wide && _active != null;
    final selected = _active ?? _SettingsSection.appearance;
    return EscPop(
      child: PopScope<void>(
        canPop: !compactDetail && _editor == null,
        onPopInvokedWithResult: (didPop, _) {
          if (!didPop && _editor != null) {
            _closeEditor();
            return;
          }
          if (!didPop && compactDetail) _backToSections();
        },
        child: Scaffold(
          appBar: _editor != null && !wide
              ? null
              : AppBar(
                  title: const Text('Настройки'),
                  leading: compactDetail
                      ? IconButton(
                          focusNode: _returnToSectionsFocus,
                          tooltip: 'Назад к разделам',
                          icon: const BackButtonIcon(),
                          onPressed: _backToSections,
                        ).labelOnly
                      : null,
                ),
          body: Center(
            child: ConstrainedBox(
              constraints: BoxConstraints(
                maxWidth:
                    _navigationWidth(context) +
                    _dividerWidth +
                    _maximumDetailWidth,
              ),
              child: Row(
                children: [
                  if (wide) ...[
                    SizedBox(
                      width: _navigationWidth(context),
                      child: _navigation(context, selected: selected),
                    ),
                    const SizedBox(width: _dividerWidth),
                  ],
                  Expanded(
                    key: const ValueKey('settings-detail-slot'),
                    child:
                        _editor ??
                        (wide || compactDetail
                            ? AtlasEnter(
                                ms: 185,
                                trigger: selected,
                                offset: const Offset(7, 0),
                                child: ListView(
                                  key: PageStorageKey(
                                    'settings-body-${selected.name}',
                                  ),
                                  primary: false,
                                  padding: const EdgeInsets.fromLTRB(
                                    20,
                                    8,
                                    20,
                                    28,
                                  ),
                                  children: [_content(context, selected)],
                                ),
                              )
                            : _navigation(context)),
                  ),
                ],
              ),
            ),
          ),
        ),
      ),
    );
  }

  Widget _navigation(BuildContext context, {_SettingsSection? selected}) {
    final colors = GrchatColors.of(context);
    final compact = selected == null;
    return Material(
      color: colors.bgSidebar,
      shape: RoundedRectangleBorder(
        side: BorderSide(color: colors.borderSubtle),
        borderRadius: BorderRadius.circular(18),
      ),
      clipBehavior: Clip.antiAlias,
      child: FocusTraversalGroup(
        child: ListView(
          key: const PageStorageKey('settings-navigation'),
          primary: false,
          padding: const EdgeInsets.all(GrchatSpace.x3),
          children: [
            for (final section in _SettingsSection.values)
              if (section.available)
                ListTile(
                  key: ValueKey('settings-nav-${section.name}'),
                  focusNode: _sectionFocus[section],
                  minTileHeight: 48,
                  leading: Icon(
                    section.icon,
                    size: 20,
                    color: selected == section ? colors.accent : null,
                  ),
                  title: Text(
                    section.label,
                    style: TextStyle(
                      fontWeight: selected == section
                          ? FontWeight.w700
                          : FontWeight.w400,
                    ),
                  ),
                  trailing: compact ? const Icon(Icons.chevron_right) : null,
                  selected: selected == section,
                  selectedTileColor: colors.surfaceSelected,
                  selectedColor: colors.textPrimary,
                  focusColor: colors.accentMuted,
                  textColor: colors.textSecondary,
                  iconColor: colors.textSecondary,
                  shape: RoundedRectangleBorder(
                    borderRadius: BorderRadius.circular(GrchatRadius.control),
                  ),
                  contentPadding: const EdgeInsets.symmetric(horizontal: 10),
                  horizontalTitleGap: 8,
                  onTap: () => _select(section, compact: compact),
                ),
          ],
        ),
      ),
    );
  }

  Future<void> _leaveAccount({bool reset = false}) async {
    final session = ref.read(sessionProvider);
    if (reset) {
      final yes = await showDialog<bool>(
        context: context,
        builder: (context) => AlertDialog(
          scrollable: true,
          title: const Text('Сбросить пароль?'),
          content: const Text(
            'Ты выйдешь из аккаунта на этом устройстве. Затем укажи почту и запроси код для нового пароля. Несохранённые изменения пропадут.',
          ),
          actions: [
            TextButton(
              onPressed: () => Navigator.pop(context),
              child: const Text('Отмена'),
            ),
            FilledButton(
              onPressed: () => Navigator.pop(context, true),
              child: const Text('Выйти и продолжить'),
            ),
          ],
        ),
      );
      if (!mounted || yes != true || ref.read(sessionProvider) != session) {
        return;
      }
    }
    final connection = ref.read(connectionProvider);
    try {
      await ref.read(authRepositoryProvider).logout();
    } catch (_) {
      if (mounted) {
        Toast.error(
          context,
          'Локальный выход. Сервер не подтвердил завершение сеанса.',
          critical: true,
        );
      }
    }
    if (!mounted || ref.read(sessionProvider) != session) return;
    await connection.dispose();
    if (!mounted || ref.read(sessionProvider) != session) return;
    if (reset) requestPasswordResetOnLogin(ref);
    ref.read(sessionProvider.notifier).set(null);
    if (mounted) Navigator.pop(context);
  }

  Widget _content(BuildContext context, _SettingsSection selected) {
    final colors = GrchatColors.of(context);
    if (selected == _SettingsSection.account &&
        ref.watch(sessionProvider)?.sessionId != null) {
      return AccountPanel(
        key: ValueKey(ref.watch(sessionProvider)?.sessionId),
        onLogout: _leaveAccount,
        onResetPassword: () => _leaveAccount(reset: true),
      );
    }
    return _section(context, selected.label, switch (selected) {
      _SettingsSection.account => [
        _row(
          context,
          icon: Icons.person,
          title: ref.watch(sessionProvider)?.nick ?? '?',
          subtitle: 'Никнейм',
        ),
        Padding(
          padding: const EdgeInsets.all(GrchatSpace.x3),
          child: Align(
            alignment: AlignmentDirectional.centerStart,
            child: OutlinedButton.icon(
              icon: Icon(Icons.logout, color: colors.danger),
              label: Text('Выйти', style: TextStyle(color: colors.danger)),
              onPressed: _leaveAccount,
            ),
          ),
        ),
      ],
      _SettingsSection.appearance => [
        Padding(
          padding: const EdgeInsets.fromLTRB(
            GrchatSpace.x4,
            GrchatSpace.x4,
            GrchatSpace.x4,
            0,
          ),
          child: Align(
            alignment: AlignmentDirectional.centerStart,
            child: OutlinedButton.icon(
              key: const ValueKey('theme-editor-open'),
              onPressed: () => ThemeEditor.show(context),
              icon: const Icon(Icons.palette_outlined),
              label: const Text('Конструктор темы'),
            ),
          ),
        ),
        const Padding(
          padding: EdgeInsets.all(GrchatSpace.x4),
          child: ThemePicker(),
        ),
        ListTile(
          title: const Text('Открывать обсуждения'),
          subtitle: DropdownButton<DiscussionPlacement>(
            isExpanded: true,
            value: ref.watch(discussionPlacementProvider),
            onChanged: (placement) {
              if (placement != null) {
                ref
                    .read(discussionPlacementProvider.notifier)
                    .select(placement);
              }
            },
            items: const [
              DropdownMenuItem(
                value: DiscussionPlacement.side,
                child: Text('Сбоку, если хватает места'),
              ),
              DropdownMenuItem(
                value: DiscussionPlacement.workspace,
                child: Text('На всю рабочую область'),
              ),
            ],
          ),
        ),
      ],
      _SettingsSection.folders => [FolderManager(onEdit: _editFolder)],
      _SettingsSection.audioVideo => [const _MediaDevicesSection()],
      _SettingsSection.notifications => [const _NotificationsRow()],
      _SettingsSection.storage => [
        _storageRow(context, ref),
        const MediaCacheSettings(),
      ],
      _SettingsSection.system => [const _AutostartRow()],
      _SettingsSection.about => [_updateRows(context, ref)],
      _SettingsSection.diagnostics => [
        if (Autostart.supported) ...[
          _row(
            context,
            icon: Icons.notifications,
            title: 'Уведомления: ${DesktopKit.notify?.status ?? '—'}',
            subtitle: 'Системные тосты',
          ),
          _row(
            context,
            icon: Icons.web_asset,
            title: 'Трей: ${DesktopKit.tray?.status ?? '—'}',
            subtitle: 'Иконка и меню',
          ),
          _row(
            context,
            icon: Icons.description,
            title: 'Лог трея и тостов',
            subtitle: DesktopLog.path,
          ),
        ],
        if (kDebugMode) _callDiagnostics(context),
      ],
    });
  }

  Widget _callDiagnostics(BuildContext context) => Padding(
    padding: const EdgeInsets.symmetric(horizontal: 12, vertical: 8),
    child: Column(
      crossAxisAlignment: CrossAxisAlignment.start,
      children: [
        Text(
          'Диагностика звонка (debug)',
          style: TextStyle(
            fontSize: 12,
            color: GrchatColors.of(context).textMuted,
          ),
        ),
        const SizedBox(height: GrchatSpace.x2),
        // Drive the existing reconnect machine independently of device enumeration.
        Wrap(
          spacing: 8,
          runSpacing: 8,
          children: [
            OutlinedButton.icon(
              icon: const Icon(Icons.wifi_off, size: 18),
              label: const Text('Обрыв 2 с'),
              onPressed: () => ref
                  .read(callStateProvider.notifier)
                  .debugSimulateLinkState(
                    link: LinkState.disconnected,
                    recoverAfter: const Duration(seconds: 2),
                  ),
            ),
            OutlinedButton.icon(
              icon: const Icon(Icons.timer_off, size: 18),
              label: const Text('Обрыв >10 с'),
              onPressed: () => ref
                  .read(callStateProvider.notifier)
                  .debugSimulateLinkState(link: LinkState.disconnected),
            ),
            OutlinedButton.icon(
              icon: const Icon(Icons.link_off, size: 18),
              label: const Text('Сброс сразу'),
              onPressed: () => ref
                  .read(callStateProvider.notifier)
                  .debugSimulateLinkState(link: LinkState.failed),
            ),
          ],
        ),
      ],
    ),
  );

  Widget _section(BuildContext context, String title, List<Widget> rows) {
    final c = GrchatColors.of(context);
    return Column(
      crossAxisAlignment: CrossAxisAlignment.start,
      children: [
        Padding(
          padding: const EdgeInsets.fromLTRB(
            GrchatSpace.x1,
            GrchatSpace.x5,
            GrchatSpace.x1,
            GrchatSpace.x3,
          ),
          child: Text(
            title,
            style: TextStyle(
              fontSize: 22,
              fontWeight: FontWeight.w700,
              color: c.textPrimary,
            ),
          ),
        ),
        GrchatSurface(
          color: c.bgSidebar,
          radius: 18,
          child: Column(children: rows),
        ),
      ],
    );
  }

  Widget _row(
    BuildContext context, {
    required IconData icon,
    required String title,
    required String subtitle,
  }) {
    return ListTile(
      leading: Icon(icon),
      title: Text(title),
      subtitle: Text(subtitle),
    );
  }

  Widget _storageRow(BuildContext context, WidgetRef ref) {
    final colors = GrchatColors.of(context);
    final usage = ref.watch(storageUsageProvider);
    return usage.when(
      data: (u) {
        final used = u['used_bytes']!;
        final quota = u['quota_bytes']!;
        final frac = quota == 0 ? 0.0 : (used / quota).clamp(0.0, 1.0);
        return ListTile(
          leading: const Icon(Icons.cloud),
          title: Text('${_size(used)} из ${_size(quota)} использовано'),
          subtitle: Padding(
            padding: const EdgeInsets.only(top: 8),
            child: LinearProgressIndicator(
              value: frac,
              color: colors.accent,
              backgroundColor: colors.borderSubtle,
              stopIndicatorRadius: 0,
            ),
          ),
        );
      },
      loading: () =>
          const ListTile(leading: Icon(Icons.cloud), title: Text('…')),
      error: (_, _) =>
          const ListTile(leading: Icon(Icons.cloud), title: Text('—')),
    );
  }

  String _size(int b) => b < 1048576
      ? '${(b / 1024).toStringAsFixed(1)} КБ'
      : '${(b / 1048576).toStringAsFixed(1)} МБ';

  Widget _updateRows(BuildContext context, WidgetRef ref) {
    final channel = ref.watch(updateChannelProvider);
    final upd = ref.watch(updateCenterProvider);
    final center = ref.read(updateCenterProvider.notifier);
    // Transparent Material: tappable ListTiles below need a Material
    // ancestor inside the section's background container for ink.
    return Material(
      color: Colors.transparent,
      child: Column(
        mainAxisSize: MainAxisSize.min,
        children: [
          FutureBuilder<String>(
            future: center.currentVersion(),
            builder: (ctx, snap) => ListTile(
              leading: const Icon(Icons.system_update),
              title: Text('Версия ${snap.data ?? '…'}'),
              subtitle: channel.when(
                data: (c) => Text(
                  c == UpdateChannel.beta
                      ? 'Канал обновлений — бета'
                      : 'Канал обновлений — релиз',
                ),
                loading: () => const Text('Загружаем настройки…'),
                error: (_, _) => const Text('Канал недоступен'),
              ),
            ),
          ),
          Padding(
            padding: const EdgeInsets.fromLTRB(16, 0, 16, 8),
            child: Align(
              alignment: Alignment.centerLeft,
              child: SegmentedButton<UpdateChannel>(
                showSelectedIcon: false,
                segments: const [
                  ButtonSegment(
                    value: UpdateChannel.release,
                    label: Text('Релиз'),
                  ),
                  ButtonSegment(value: UpdateChannel.beta, label: Text('Бета')),
                ],
                selected: {channel.value ?? UpdateChannel.release},
                onSelectionChanged:
                    !channel.hasValue ||
                        switch (upd.status) {
                          UpdateStatus.downloading ||
                          UpdateStatus.verifying ||
                          UpdateStatus.installing ||
                          UpdateStatus.checking => true,
                          _ => false,
                        }
                    ? null
                    : (s) => center.setChannel(s.first),
              ),
            ),
          ),
          _updateStatus(context, ref, upd),
        ],
      ),
    );
  }

  Widget _updateStatus(BuildContext context, WidgetRef ref, UpdateUiState upd) {
    final center = ref.read(updateCenterProvider.notifier);
    switch (upd.status) {
      case UpdateStatus.idle:
        return ListTile(
          leading: const Icon(Icons.refresh),
          title: const Text('Проверить обновления'),
          onTap: () => center.check(),
        );
      case UpdateStatus.checking:
        return const ListTile(
          leading: SizedBox(
            width: 20,
            height: 20,
            child: CircularProgressIndicator(strokeWidth: 2),
          ),
          title: Text('Проверяем…'),
        );
      case UpdateStatus.uptodate:
        return ListTile(
          leading: Icon(Icons.check, color: GrchatColors.of(context).success),
          title: const Text('Установлена последняя версия'),
          onTap: () => center.check(),
        );
      case UpdateStatus.available:
        final info = upd.info!;
        final size = '${(info.sizeBytes / 1048576).toStringAsFixed(1)} МБ';
        if (!UpdateCenter.supportsInstall) {
          // macOS/Linux: no in-place install yet, the dmg is fetched by hand.
          return ListTile(
            leading: const Icon(Icons.download),
            title: Text(
              'Доступна ${info.version}${info.prerelease ? ' (бета)' : ''}',
            ),
            subtitle: Text(
              '$size — для этой платформы скачайте сборку из grchat-releases вручную',
            ),
          );
        }
        return ListTile(
          leading: const Icon(Icons.download),
          title: Text(updateActionLabel(upd)),
          subtitle: Text('$size · Список изменений и загрузка'),
          onTap: () => showUpdatePanel(context),
        );
      case UpdateStatus.downloading:
      case UpdateStatus.verifying:
      case UpdateStatus.installing:
      case UpdateStatus.ready:
        final ready = upd.status == UpdateStatus.ready;
        return ListTile(
          leading: Icon(
            ready ? Icons.verified_outlined : Icons.system_update_alt,
          ),
          title: Text(updateActionLabel(upd)),
          subtitle: ready
              ? const Text('Подпись и целостность проверены')
              : Padding(
                  padding: const EdgeInsets.only(top: 8),
                  child: LinearProgressIndicator(value: upd.progress),
                ),
          onTap: () => showUpdatePanel(context),
        );
      case UpdateStatus.error:
        return ListTile(
          leading: Icon(
            Icons.error_outline,
            color: GrchatColors.of(context).danger,
          ),
          title: Text(upd.message ?? 'Ошибка'),
          onTap: () => center.check(),
        );
    }
  }
}
