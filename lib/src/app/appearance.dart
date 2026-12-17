import 'dart:convert';
import 'dart:io';

import 'package:flutter/foundation.dart';
import 'package:flutter_riverpod/flutter_riverpod.dart';
import 'package:shared_preferences/shared_preferences.dart';

import 'custom_theme.dart';
import 'theme.dart';

// Explicit Windows Debug ZIP check. Never load an installed profile.
final isolatedStartupCheck =
    kDebugMode && Platform.environment['GRCHAT_ISOLATED_STARTUP_CHECK'] == '1';

final appearancePreferencesProvider = Provider<SharedPreferences?>(
  (ref) => null,
);

Future<SharedPreferences?> loadAppearancePreferences() async {
  if (isolatedStartupCheck) return null;
  try {
    return await SharedPreferences.getInstance();
  } on Exception {
    return null;
  }
}

final appearanceProvider = NotifierProvider<AppearanceState, GrchatTheme>(
  AppearanceState.new,
);

class AppearanceState extends Notifier<GrchatTheme> {
  static const preferenceKey = 'appearance.theme';

  @override
  GrchatTheme build() =>
      ref.watch(customAppearanceProvider.select((library) => library.preset));

  Future<void> select(GrchatTheme theme) =>
      ref.read(customAppearanceProvider.notifier).selectPreset(theme);
}

final customAppearanceProvider =
    NotifierProvider<CustomAppearanceState, AppearanceLibrary>(
      CustomAppearanceState.new,
    );

@immutable
class AppearanceLibrary {
  const AppearanceLibrary._(this.preset, this.themes, this.active);

  final GrchatTheme preset;
  final List<CustomTheme> themes;
  final CustomTheme? active;
}

class CustomAppearanceState extends Notifier<AppearanceLibrary> {
  static const storageKey = 'appearance.library.v1';
  static const maxThemes = 32;
  Future<void> _writes = Future.value();

  @override
  AppearanceLibrary build() {
    final preferences = ref.watch(appearancePreferencesProvider);
    final legacy = preferences?.get(AppearanceState.preferenceKey);
    final defaultPreset = GrchatTheme.fromId(legacy is String ? legacy : null);
    final stored = preferences?.get(storageKey);
    if (stored is String && stored.length <= maxThemes * CustomTheme.maxBytes) {
      try {
        final data = jsonDecode(stored);
        if (data is Map<String, dynamic> && data['presets'] is List<dynamic>) {
          final themes = <String, CustomTheme>{};
          for (final serialized in (data['presets'] as List<dynamic>).take(
            maxThemes,
          )) {
            try {
              final theme = CustomTheme.fromJson(serialized);
              themes.putIfAbsent(theme.key, () => theme);
            } on FormatException {
              // Restore valid themes even when one stored entry is malformed.
            }
          }
          final selected = data['preset'];
          return AppearanceLibrary._(
            selected is String ? GrchatTheme.fromId(selected) : defaultPreset,
            List.unmodifiable(themes.values),
            themes[data['active']],
          );
        }
      } on FormatException {
        // Fall back to the original preference when the library cannot be read.
      }
    }
    return AppearanceLibrary._(defaultPreset, const [], null);
  }

  Future<void> selectPreset(GrchatTheme preset) {
    if (preset == state.preset && state.active == null) return _writes;
    return _set(AppearanceLibrary._(preset, state.themes, null));
  }

  Future<void> saveAndApply(CustomTheme theme, {String? replaceKey}) {
    final themes = [...state.themes];
    final previous = themes.indexWhere((item) => item.key == replaceKey);
    final duplicate = themes.indexWhere((item) => item.key == theme.key);
    if (duplicate >= 0 && duplicate != previous) {
      throw const FormatException('Тема с таким названием уже сохранена.');
    }
    if (previous >= 0) {
      themes[previous] = theme;
    } else {
      if (themes.length >= maxThemes) {
        throw const FormatException('Удалите одну из 32 сохранённых тем.');
      }
      themes.add(theme);
    }
    return _set(
      AppearanceLibrary._(state.preset, List.unmodifiable(themes), theme),
    );
  }

  Future<void> remove(CustomTheme theme) {
    if (!state.themes.contains(theme)) return _writes;
    return _set(
      AppearanceLibrary._(
        state.preset,
        List.unmodifiable(state.themes.where((item) => item != theme)),
        state.active == theme ? null : state.active,
      ),
    );
  }

  Future<void> _set(AppearanceLibrary next) {
    state = next;
    final preferences = ref.read(appearancePreferencesProvider);
    if (preferences == null) return _writes;
    final json = jsonEncode({
      'preset': next.preset.id,
      'presets': next.themes,
      'active': next.active?.key,
    });
    // The active selection and library are one preference, written in order.
    return _writes = _writes.then((_) async {
      try {
        await preferences.setString(storageKey, json);
      } on Exception {
        // Local access can be unavailable while the in-memory choice is valid.
      }
    });
  }
}
