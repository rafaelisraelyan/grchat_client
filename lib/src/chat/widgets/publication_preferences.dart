import 'package:flutter/material.dart';
import 'package:flutter_riverpod/flutter_riverpod.dart';

import '../../app/providers.dart';
import '../../app/theme.dart';
import '../../auth/auth_repository.dart';
import '../../transport/grchat_connection.dart';
import '../home_state.dart';
import '../social_publications.dart';

Future<void> showPublicationPreferences(BuildContext context) async {
  final scope = ProviderScope.containerOf(context, listen: false);
  final session = scope.read(sessionProvider);
  if (session == null) return;
  final connection = scope.read(connectionProvider);
  await showDialog<void>(
    context: context,
    builder: (_) => UncontrolledProviderScope(
      container: scope,
      child: _Preferences(session, connection),
    ),
  );
}

enum _Confirm { visits, feedback, reset }

class _Preferences extends ConsumerStatefulWidget {
  const _Preferences(this.session, this.connection);

  final Session session;
  final GrchatConnection connection;

  @override
  ConsumerState<_Preferences> createState() => _PreferencesState();
}

class _PreferencesState extends ConsumerState<_Preferences> {
  _Confirm? _pending;

  bool get _active =>
      identical(ref.read(sessionProvider), widget.session) &&
      identical(ref.read(connectionProvider), widget.connection);

  void _update(PublicationPreferences Function(PublicationPreferences) change) {
    if (!_active) return;
    final value = ref.read(publicationPreferencesProvider);
    ref.read(publicationPreferencesProvider.notifier).configure(change(value));
  }

  void _confirm(_Confirm action) {
    if (!_active || action != _pending) return;
    switch (action) {
      case _Confirm.visits:
        _update((p) => p.copyWith(visits: true));
      case _Confirm.feedback:
        _update((p) => p.copyWith(feedback: true));
      case _Confirm.reset:
        ref.read(publicationPreferencesProvider.notifier).reset();
    }
    setState(() => _pending = null);
  }

  @override
  Widget build(BuildContext context) {
    ref.watch(sessionProvider);
    ref.watch(connectionProvider);
    if (!_active) {
      final route = ModalRoute.of(context);
      WidgetsBinding.instance.addPostFrameCallback((_) {
        if (mounted && route != null && route.isActive) {
          route.navigator?.removeRoute(route);
        }
      });
      return const SizedBox.shrink();
    }
    final prefs = ref.watch(publicationPreferencesProvider);
    final action = _pending;
    final ranking = ref.read(publicationPreferencesProvider.notifier);
    final hidden = ranking.hiddenPosts;
    final locale = MaterialLocalizations.of(context);
    final sources = {
      if (hidden.isNotEmpty)
        for (final channel in ref.watch(
          homeStateProvider.select((h) => h.myChannels),
        ))
          channel.id: channel.name,
    };
    String describe(int number, String source, DateTime created) {
      final time = created.toLocal();
      final date =
          '${time.day.toString().padLeft(2, '0')}.'
          '${time.month.toString().padLeft(2, '0')}.${time.year}';
      final clock = locale.formatTimeOfDay(
        TimeOfDay.fromDateTime(time),
        alwaysUse24HourFormat: true,
      );
      return "№$number · ${sources[source] ?? 'Публикация'}\n$date · $clock";
    }

    return LayoutBuilder(
      builder: (context, constraints) {
        final width = constraints.maxWidth;
        final theme = Theme.of(context).textTheme;
        final compact = width < 440;
        Widget option(
          String key,
          String title,
          bool value,
          ValueChanged<bool> change,
        ) => SwitchListTile(
          key: ValueKey<String>('social.preferences.$key'),
          contentPadding: EdgeInsets.zero,
          title: Text(title, style: theme.bodyLarge),
          value: value,
          onChanged: change,
        );

        return Center(
          child: SizedBox(
            key: const ValueKey<String>('social.preferences.panel'),
            width: 468.0.clamp(width * .28, width * .85),
            child: GrchatSurface(
              color: GrchatColors.of(context).surfaceElevated,
              radius: GrchatRadius.row,
              depth: GrchatDepth.overlay,
              child: Material(
                type: MaterialType.transparency,
                child: Padding(
                  padding: EdgeInsets.symmetric(
                    horizontal: compact ? 12 : 20,
                    vertical: 8,
                  ),
                  child: Column(
                    mainAxisSize: MainAxisSize.min,
                    children: [
                      Row(
                        children: [
                          Expanded(
                            child: Semantics(
                              header: true,
                              child: Text('Для вас', style: theme.titleLarge),
                            ),
                          ),
                          IconButton(
                            key: const ValueKey<String>(
                              'social.preferences.close',
                            ),
                            onPressed: () => Navigator.pop(context),
                            constraints: const BoxConstraints(
                              minWidth: 48,
                              minHeight: 48,
                            ),
                            tooltip: 'Закрыть',
                            icon: const Icon(Icons.close),
                          ),
                        ],
                      ),
                      Flexible(
                        child: SingleChildScrollView(
                          key: ValueKey<_Confirm?>(action),
                          padding: const EdgeInsets.symmetric(vertical: 8),
                          child: Column(
                            crossAxisAlignment: CrossAxisAlignment.stretch,
                            children: action == null
                                ? [
                                    Text(
                                      'Настройки действуют до выхода из аккаунта. Отключение учёта очищает соответствующие данные в памяти.',
                                      style: theme.bodyMedium,
                                    ),
                                    option(
                                      'visits',
                                      'Учитывать посещения каналов',
                                      prefs.visits,
                                      (on) {
                                        if (on) {
                                          setState(
                                            () => _pending = _Confirm.visits,
                                          );
                                        } else {
                                          _update(
                                            (p) => p.copyWith(visits: false),
                                          );
                                        }
                                      },
                                    ),
                                    option(
                                      'feedback',
                                      'Учитывать реакции и сохранения',
                                      prefs.feedback,
                                      (on) {
                                        if (on) {
                                          setState(
                                            () => _pending = _Confirm.feedback,
                                          );
                                        } else {
                                          _update(
                                            (p) => p.copyWith(feedback: false),
                                          );
                                        }
                                      },
                                    ),
                                    option(
                                      'friends',
                                      'Выше публикации, которыми поделились друзья',
                                      prefs.friendActivity,
                                      (on) => _update(
                                        (p) => p.copyWith(friendActivity: on),
                                      ),
                                    ),
                                    option(
                                      'seen',
                                      'Ниже уже просмотренные',
                                      prefs.downrankSeen,
                                      (on) => _update(
                                        (p) => p.copyWith(downrankSeen: on),
                                      ),
                                    ),
                                    const SizedBox(height: 8),
                                    if (hidden.isNotEmpty)
                                      ExpansionTile(
                                        key: const ValueKey(
                                          'social.preferences.hidden',
                                        ),
                                        tilePadding: EdgeInsets.zero,
                                        title: Text(
                                          'Скрытые публикации (${hidden.length})',
                                        ),
                                        children: [
                                          for (final (index, entry)
                                              in hidden.indexed)
                                            Row(
                                              key: ValueKey(
                                                'hidden.${entry.key}',
                                              ),
                                              children: [
                                                Expanded(
                                                  child: Text(
                                                    describe(
                                                      index + 1,
                                                      entry.value.source,
                                                      entry.value.created,
                                                    ),
                                                    maxLines: 4,
                                                    overflow:
                                                        TextOverflow.ellipsis,
                                                    style: theme.bodyMedium,
                                                  ),
                                                ),
                                                IconButton(
                                                  key: ValueKey(
                                                    'social.preferences.restore.${entry.key}',
                                                  ),
                                                  style: IconButton.styleFrom(
                                                    minimumSize:
                                                        const Size.square(44),
                                                    visualDensity:
                                                        VisualDensity.standard,
                                                  ),
                                                  tooltip:
                                                      'Вернуть публикацию №${index + 1} в рекомендации',
                                                  onPressed: () {
                                                    if (mounted && _active) {
                                                      ranking.restoreHidden(
                                                        entry.key,
                                                      );
                                                    }
                                                  },
                                                  icon: const Icon(
                                                    Icons.visibility_outlined,
                                                  ),
                                                ),
                                              ],
                                            ),
                                        ],
                                      ),
                                    OutlinedButton(
                                      key: const ValueKey<String>(
                                        'social.preferences.reset',
                                      ),
                                      style: OutlinedButton.styleFrom(
                                        visualDensity: VisualDensity.standard,
                                        minimumSize: const Size(44, 48),
                                      ),
                                      onPressed: () => setState(
                                        () => _pending = _Confirm.reset,
                                      ),
                                      child: const Text(
                                        'Сбросить настройки',
                                        textAlign: TextAlign.center,
                                      ),
                                    ),
                                  ]
                                : [
                                    Semantics(
                                      liveRegion: true,
                                      child: Text(switch (action) {
                                        _Confirm.visits => 'Поднимать каналы, которые вы часто открываете? Счётчики для 64 каналов останутся в памяти приложения до отключения или выхода.',
                                        _Confirm.feedback => 'Поднимать каналы по вашим реакциям и сохранениям? В памяти останутся отметки для подбора публикаций до отключения или выхода.',
                                        _Confirm.reset => 'Вернуть исходные настройки и снова показывать скрытые публикации? Данные для подбора очистятся. Реакции и сохранённые записи останутся.',
                                      }, style: theme.bodyLarge),
                                    ),
                                    const SizedBox(height: 16),
                                    FilledButton(
                                      key: const ValueKey<String>(
                                        'social.preferences.confirm',
                                      ),
                                      onPressed: () => _confirm(action),
                                      child: Text(
                                        action == _Confirm.reset
                                            ? 'Сбросить'
                                            : 'Включить',
                                      ),
                                    ),
                                    TextButton(
                                      key: const ValueKey<String>(
                                        'social.preferences.cancel',
                                      ),
                                      onPressed: () =>
                                          setState(() => _pending = null),
                                      child: const Text('Отмена'),
                                    ),
                                  ],
                          ),
                        ),
                      ),
                    ],
                  ),
                ),
              ),
            ),
          ),
        );
      },
    );
  }
}
