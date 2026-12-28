import 'package:flutter/material.dart';
import 'package:flutter_riverpod/flutter_riverpod.dart';

import '../../app/theme.dart';
import '../../update/update_activity.dart';
import '../../update/update_service.dart';

Future<void> showUpdatePanel(BuildContext context) =>
    showDialog<void>(context: context, builder: (_) => const UpdatePanel());

String updateSize(UpdateInfo info) =>
    '${(info.sizeBytes / 1048576).toStringAsFixed(1).replaceFirst('.', ',')} МБ';

String updateActionLabel(UpdateUiState update) => switch (update.status) {
  UpdateStatus.idle => 'Проверить обновления',
  UpdateStatus.checking => 'Проверяем обновления…',
  UpdateStatus.uptodate => 'Установлена последняя версия',
  UpdateStatus.available => 'Доступна версия ${update.info?.version ?? ''}',
  UpdateStatus.downloading =>
    'Скачиваем обновление · ${((update.progress ?? 0) * 100).round()}%',
  UpdateStatus.verifying => 'Проверяем подпись и целостность…',
  UpdateStatus.ready => 'Можно установить обновление',
  UpdateStatus.installing => 'Готовим перезапуск…',
  UpdateStatus.error => update.message ?? 'Не удалось обновить GRChat',
};

/// The shell and Settings share a single download. Closing the dialog never
/// grants permission to restart the client.
class UpdatePanel extends ConsumerWidget {
  const UpdatePanel({super.key});

  @override
  Widget build(BuildContext context, WidgetRef ref) {
    final colors = GrchatColors.of(context);
    final state = ref.watch(updateCenterProvider);
    final center = ref.read(updateCenterProvider.notifier);
    final info = state.info;
    final status = state.status;
    final ready = status == UpdateStatus.ready;
    final busy = ready ? ref.watch(restartActivityProvider) : null;
    final progress = status == UpdateStatus.downloading;
    final installing = status == UpdateStatus.installing;
    final error = status == UpdateStatus.error;
    final channel = ref.watch(updateChannelProvider).value;
    final hint = ready
        ? busy?.hint ?? 'Подпись проверена. Для установки GRChat закроется и запустится снова.'
        : state.message;
    return AlertDialog(
      key: const ValueKey('updater.panel'),
      scrollable: true,
      insetPadding: const EdgeInsets.symmetric(horizontal: 20, vertical: 24),
      backgroundColor: colors.surfaceElevated,
      title: Text(
        'Обновление GRChat',
        style: Theme.of(context).textTheme.titleLarge,
      ),
      content: SizedBox(
        width: 410,
        child: Column(
          crossAxisAlignment: CrossAxisAlignment.start,
          mainAxisSize: MainAxisSize.min,
          children: [
            if (info != null) ...[
              Text(
                [
                  info.version,
                  if (info.prerelease)
                    'Бета'
                  else if (channel == UpdateChannel.beta)
                    'Стабильная версия',
                  updateSize(info),
                ].join('  ·  '),
                style: TextStyle(color: colors.textSecondary),
              ),
              if (info.notes.isNotEmpty) ...[
                const SizedBox(height: 16),
                Text(
                  'Что изменилось',
                  style: Theme.of(context).textTheme.titleSmall,
                ),
                const SizedBox(height: 6),
                // Release notes are untrusted plain text. No HTML or active links.
                Text(
                  info.notes,
                  style: TextStyle(color: colors.textPrimary, height: 1.4),
                ),
              ],
              const SizedBox(height: 16),
            ],
            Semantics(
              liveRegion: !progress,
              child: Text(
                updateActionLabel(state),
                style: TextStyle(
                  fontWeight: FontWeight.w600,
                  color: error ? colors.danger : colors.textPrimary,
                ),
              ),
            ),
            if (progress ||
                status == UpdateStatus.verifying ||
                installing ||
                status == UpdateStatus.checking) ...[
              const SizedBox(height: 10),
              LinearProgressIndicator(value: progress ? state.progress : null),
            ],
            if (hint != null && !error) ...[
              const SizedBox(height: 8),
              Text(
                hint,
                key: const ValueKey('updater.hint'),
                style: TextStyle(
                  color: busy == null ? colors.textSecondary : colors.warning,
                ),
              ),
            ],
            if (status == UpdateStatus.available && state.message == null) ...[
              const SizedBox(height: 8),
              const Text(
                'Вы сможете выбрать время установки после загрузки и проверки файла.',
              ),
            ],
          ],
        ),
      ),
      actions: [
        TextButton(
          onPressed: () => Navigator.pop(context),
          child: Text(
            ready || status == UpdateStatus.available ? 'Позже' : 'Закрыть',
          ),
        ),
        if (progress)
          TextButton(
            onPressed: center.cancelDownload,
            child: const Text('Отменить загрузку'),
          ),
        if (status == UpdateStatus.available && UpdateCenter.supportsInstall)
          FilledButton.icon(
            key: const ValueKey('updater.download'),
            onPressed: center.download,
            icon: const Icon(Icons.download_rounded),
            label: const Text('Скачать'),
          ),
        if (ready && UpdateCenter.supportsInstall)
          FilledButton(
            key: const ValueKey('updater.install'),
            onPressed: busy == null ? center.install : null,
            child: const Text('Установить и перезапустить'),
          ),
        if (error || status == UpdateStatus.idle)
          FilledButton(
            onPressed: center.check,
            child: Text(error ? 'Повторить' : 'Проверить'),
          ),
      ],
    );
  }
}
