import 'dart:io';

import 'package:flutter_riverpod/flutter_riverpod.dart';
import 'package:path_provider/path_provider.dart';
import 'package:shared_preferences/shared_preferences.dart';

import '../transport/grchat_connection.dart';
import 'media_disk_cache.dart';

const mediaCacheLimitsMiB = [32, 64, 128, 256, 512];
const _limitPreference = 'media.cache.limit.mib.v1';
const _defaultLimitMiB = 128;

final mediaCacheLimitProvider = FutureProvider<int>((ref) async {
  final preferences = await SharedPreferences.getInstance();
  final saved = preferences.getInt(_limitPreference);
  return mediaCacheLimitsMiB.contains(saved) ? saved! : _defaultLimitMiB;
});

Future<void> saveMediaCacheLimit(int mebibytes) async {
  final preferences = await SharedPreferences.getInstance();
  if (!await preferences.setInt(_limitPreference, mebibytes)) {
    throw StateError('Cache settings could not be saved');
  }
}

final mediaDiskCacheProvider = Provider<MediaDiskCache>((ref) {
  final limit = ref.watch(mediaCacheLimitProvider).value ?? _defaultLimitMiB;
  return MediaDiskCache(
    root: () async {
      final cache = await getApplicationCacheDirectory();
      return Directory.fromUri(cache.uri.resolve('grchat-media-cache/'));
    },
    maxBytes: limit * 1024 * 1024,
  );
});

String mediaCacheAccount(String userId, GrchatConnection connection) {
  final server = connection.cacheEndpoint ?? 'unbound';
  return '$server|$userId';
}
