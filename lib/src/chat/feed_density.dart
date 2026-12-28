import 'dart:async';
import 'dart:convert';

import 'package:crypto/crypto.dart';
import 'package:riverpod/riverpod.dart';
import 'package:shared_preferences/shared_preferences.dart';

import '../app/providers.dart';

enum FeedDensity {
  expanded,
  compact;

  FeedDensity get alternate => this == expanded ? compact : expanded;
}

typedef DensityPreference = ({FeedDensity density, bool saving, bool saved});

/// Only store the display choice. A changed server or user gets a separate
/// preference. There is no post ID, position, visit log or request in it.
String densityPreferenceKey(String server, String user) =>
    'grchat.feed.density.v1.${sha256.convert(utf8.encode(jsonEncode([server, user])))}';

final feedDensityProvider =
    NotifierProvider<FeedDensityState, DensityPreference>(FeedDensityState.new);

class FeedDensityState extends Notifier<DensityPreference> {
  int _revision = 0;
  String? _key;
  Future<void> _writes = Future.value();

  @override
  DensityPreference build() {
    final session = ref.watch(sessionProvider.select((s) => s?.userId));
    final connection = ref.watch(connectionProvider);
    final revision = ++_revision;
    _key = session == null
        ? null
        : densityPreferenceKey(connection.cacheEndpoint ?? 'local', session);
    final key = _key;
    if (key != null) unawaited(_restore(key, revision));
    ref.onDispose(() {
      ++_revision;
    });
    return (density: FeedDensity.expanded, saving: false, saved: true);
  }

  Future<void> _restore(String key, int revision) async {
    try {
      await _writes;
      final prefs = await SharedPreferences.getInstance();
      if (!ref.mounted || revision != _revision || key != _key) return;
      final density = prefs.getString(key) == 'compact'
          ? FeedDensity.compact
          : FeedDensity.expanded;
      state = (density: density, saving: false, saved: true);
    } catch (_) {
      if (ref.mounted && revision == _revision) {
        state = (density: state.density, saving: false, saved: false);
      }
    }
  }

  Future<void> toggle() {
    final key = _key;
    if (key == null) return Future.value();
    final revision = ++_revision;
    final next = state.density.alternate;
    state = (density: next, saving: true, saved: true);
    return _writes = _writes.then((_) async {
      bool ok;
      try {
        final prefs = await SharedPreferences.getInstance();
        ok = await prefs.setString(key, next.name);
      } catch (_) {
        ok = false;
      }
      if (!ref.mounted || revision != _revision || key != _key) return;
      state = (density: next, saving: false, saved: ok);
    });
  }
}
