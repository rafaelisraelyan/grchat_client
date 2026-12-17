import 'dart:convert';
import 'dart:io';
import 'dart:math' as math;

import 'package:flutter/material.dart';
import 'package:flutter/services.dart';
import 'package:flutter_riverpod/flutter_riverpod.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:grchat_client/src/app/appearance.dart';
import 'package:grchat_client/src/app/theme.dart';
import 'package:grchat_client/src/settings/theme_picker.dart';
import 'package:shared_preferences/shared_preferences.dart';

void main() {
  test('the designer palettes use the exact source anchors', () {
    final source = jsonDecode(
      File('docs/design/GRCHAT_THEME_PALETTES.json').readAsStringSync(),
    ) as Map<String, dynamic>;
    final presets = [
      ...source['presets'] as List<dynamic>,
      source['constructor_preview'],
    ];
    expect(presets, hasLength(5));
    for (final preset in presets.cast<Map<String, dynamic>>()) {
      final theme = GrchatTheme.fromId(preset['id'] as String);
      expect(theme.label, preset['name']);
      final colors = theme.previewColors;
      final roles = {
        'canvas': colors.bgApp,
        'sidebar': colors.bgSidebar,
        'surface': colors.bgChat,
        'elevated': colors.surfaceElevated,
        'selection': colors.surfaceSelected,
        'accent': colors.accent,
        'text': colors.textPrimary,
      };
      for (final entry in (preset['colors'] as Map<String, dynamic>).entries) {
        expect(
          roles[entry.key]!.toARGB32(),
          0xFF000000 |
              int.parse((entry.value as String).substring(1), radix: 16),
          reason: '${theme.label} ${entry.key}',
        );
      }
    }
    final atlas = GrchatTheme.atlas.previewColors;
    expect(atlas.bgApp, grchatDarkColors.bgApp);
    expect(atlas.bgChat, grchatDarkColors.bgChat);
    expect(atlas.surfaceElevated, grchatDarkColors.surfaceElevated);
    expect(atlas.surfaceSelected, grchatDarkColors.surfaceSelected);
    expect(atlas.accent, grchatDarkColors.accent);
    expect(atlas.textPrimary, grchatDarkColors.textPrimary);
    expect(GrchatTheme.light.mode, ThemeMode.light);
    expect(GrchatTheme.system.mode, ThemeMode.system);
  });

  test(
    'text and action color pairs meet contrast on every working surface',
    () {
      for (final theme in GrchatTheme.values) {
        final c = theme.previewColors;
        final backgrounds = [
          c.bgApp,
          c.bgRail,
          c.bgSidebar,
          c.bgChat,
          c.surface,
          c.surfaceElevated,
          c.surfaceHover,
          c.surfaceSelected,
          c.accentMuted,
        ];
        final foregrounds = [
          c.textPrimary,
          c.textSecondary,
          c.textMuted,
          c.success,
          c.warning,
          c.danger,
          c.online,
          c.accent,
        ];
        for (final background in backgrounds) {
          for (final foreground in foregrounds) {
            expect(
              _contrast(foreground, background),
              greaterThanOrEqualTo(4.5),
              reason: '${theme.label} $foreground on $background',
            );
          }
        }
        expect(_contrast(c.onAccent, c.accent), greaterThanOrEqualTo(4.5));
        expect(_contrast(c.onAccent, c.accentHover), greaterThanOrEqualTo(4.5));
      }
    },
  );

  test(
    'rapid selections persist in order and restore in a fresh container',
    () async {
      SharedPreferences.setMockInitialValues({
        AppearanceState.preferenceKey: 'unknown-preset',
      });
      final preferences = (await loadAppearancePreferences())!;
      ProviderContainer makeContainer() => ProviderContainer(
        overrides: [
          appearancePreferencesProvider.overrideWithValue(preferences),
        ],
      );
      final first = makeContainer();
      expect(first.read(appearanceProvider), GrchatTheme.deepPetrol);
      final state = first.read(appearanceProvider.notifier);
      final cherry = state.select(GrchatTheme.blackCherry);
      final light = state.select(GrchatTheme.light);
      final rose = state.select(GrchatTheme.graphiteRose);
      expect(first.read(appearanceProvider), GrchatTheme.graphiteRose);
      await Future.wait([cherry, light, rose]);
      first.dispose();

      await preferences.reload();
      final restored = makeContainer();
      addTearDown(restored.dispose);
      expect(restored.read(appearanceProvider), GrchatTheme.graphiteRose);
    },
  );

  testWidgets('theme previews keep a visible keyboard focus at narrow width', (
    tester,
  ) async {
    final container = ProviderContainer();
    addTearDown(container.dispose);
    await tester.pumpWidget(
      UncontrolledProviderScope(
        container: container,
        child: MaterialApp(
          theme: grchatDark,
          home: Scaffold(
            body: Center(
              child: SizedBox(
                width: 300,
                child: MediaQuery.withClampedTextScaling(
                  minScaleFactor: 1.3,
                  maxScaleFactor: 1.3,
                  child: const SingleChildScrollView(child: ThemePicker()),
                ),
              ),
            ),
          ),
        ),
      ),
    );
    await tester.sendKeyEvent(LogicalKeyboardKey.tab);
    await tester.pump();
    await tester.sendKeyEvent(LogicalKeyboardKey.tab);
    await tester.pump();
    final option = find.byKey(const ValueKey('theme-black-jade'));
    final button = tester.widget<TextButton>(option);
    final focused = button.style!.side!.resolve({WidgetState.focused});
    expect(focused!.width, 2);
    expect(focused.color, GrchatTheme.defaultTheme.previewColors.accent);
    await tester.sendKeyEvent(LogicalKeyboardKey.enter);
    await tester.pumpAndSettle();
    expect(container.read(appearanceProvider), GrchatTheme.blackJade);
    expect(tester.takeException(), isNull);
  });

  test('a different preference value type uses the default', () async {
    SharedPreferences.setMockInitialValues({AppearanceState.preferenceKey: 3});
    final preferences = (await loadAppearancePreferences())!;
    final container = ProviderContainer(
      overrides: [appearancePreferencesProvider.overrideWithValue(preferences)],
    );
    addTearDown(container.dispose);
    expect(container.read(appearanceProvider), GrchatTheme.deepPetrol);
  });
}

double _contrast(Color foreground, Color background) {
  final a = foreground.computeLuminance();
  final b = background.computeLuminance();
  return (math.max(a, b) + .05) / (math.min(a, b) + .05);
}
