import 'package:flutter/material.dart';
import 'package:flutter_riverpod/flutter_riverpod.dart';

import '../app/providers.dart';
import '../media/media_cache_provider.dart';
import '../widgets/toast.dart';

class MediaCacheSettings extends ConsumerStatefulWidget {
  const MediaCacheSettings({super.key});

  @override
  ConsumerState<MediaCacheSettings> createState() => _MediaCacheSettingsState();
}

class _MediaCacheSettingsState extends ConsumerState<MediaCacheSettings> {
  bool _saving = false;
  bool _clearing = false;

  Future<void> _selectLimit(int? limit) async {
    if (limit == null || _saving) return;
    final cache = ref.read(mediaDiskCacheProvider);
    setState(() => _saving = true);
    try {
      await saveMediaCacheLimit(limit);
      if (mounted) ref.invalidate(mediaCacheLimitProvider);
      await cache.resize(limit * 1024 * 1024);
    } catch (_) {
      if (mounted) Toast.error(context, 'Не удалось изменить размер кэша');
    } finally {
      if (mounted) setState(() => _saving = false);
    }
  }

  Future<void> _clear(String account) async {
    if (_clearing) return;
    final cache = ref.read(mediaDiskCacheProvider);
    setState(() => _clearing = true);
    try {
      await cache.clearAccount(account);
      if (mounted) Toast.success(context, 'Кэш медиа очищен');
    } catch (_) {
      if (mounted) Toast.error(context, 'Не удалось очистить кэш медиа');
    } finally {
      if (mounted) setState(() => _clearing = false);
    }
  }

  @override
  Widget build(BuildContext context) {
    final session = ref.watch(sessionProvider);
    final limit = ref.watch(mediaCacheLimitProvider);
    final account = session == null
        ? null
        : mediaCacheAccount(session.userId, ref.read(connectionProvider));
    return Material(
      type: MaterialType.transparency,
      child: Column(
        children: [
          ListTile(
            leading: const Icon(Icons.storage_outlined),
            title: const Text('Лимит кэша медиа'),
            trailing: DropdownButton<int>(
              value: limit.value ?? 128,
              onChanged: _saving ? null : _selectLimit,
              items: [
                for (final size in mediaCacheLimitsMiB)
                  DropdownMenuItem(value: size, child: Text('$size МиБ')),
              ],
            ),
          ),
          ListTile(
            leading: const Icon(Icons.cleaning_services_outlined),
            title: const Text('Очистить кэш медиа'),
            subtitle: const Text(
              'Открытые файлы удалятся после завершения воспроизведения',
            ),
            onTap: _clearing || account == null ? null : () => _clear(account),
          ),
        ],
      ),
    );
  }
}
