import 'dart:convert';

import 'package:flutter_riverpod/flutter_riverpod.dart';

import '../app/appearance.dart';
import '../app/providers.dart';
import '../media/media_cache_provider.dart';
import 'adaptive_workspace.dart';

final sidebarPreferencesProvider =
    NotifierProvider<SidebarPreferences, SidebarSize>(SidebarPreferences.new);

class SidebarPreferences extends Notifier<SidebarSize> {
  String? _key;
  Future<void> _writes = Future.value();

  @override
  SidebarSize build() {
    final id = ref.watch(sessionProvider.select((s) => s?.userId));
    final connection = ref.watch(connectionProvider);
    final account = id == null ? null : mediaCacheAccount(id, connection);
    _key = account == null ? null : 'workspace.sidebar.v1.$account';
    final preferences = ref.watch(appearancePreferencesProvider);
    final raw = _key == null ? null : preferences?.get(_key!);
    if (raw is! String) return SidebarGeometry.defaults;
    try {
      final json = jsonDecode(raw);
      if (json is Map<String, dynamic>) {
        final size = json['width'];
        return (
          compact: json['compact'] == true,
          width: size is num && size.isFinite
              ? size.toDouble().clamp(
                  SidebarGeometry.minimum,
                  SidebarGeometry.maximum,
                )
              : null,
        );
      }
    } on FormatException {
      return SidebarGeometry.defaults;
    }
    return SidebarGeometry.defaults;
  }

  /// Commit only at the end of a drag or after an explicit keyboard command.
  Future<void> save(SidebarSize next) {
    if (next == state || next.width?.isFinite == false) return _writes;
    state = next;
    final key = _key;
    final prefs = ref.read(appearancePreferencesProvider);
    if (key == null || prefs == null) return _writes;
    final payload = jsonEncode({'width': next.width, 'compact': next.compact});
    return _writes = _writes
        .then((_) async {
          await prefs.setString(key, payload);
        })
        .catchError((Object _) {});
  }
}
