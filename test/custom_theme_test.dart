import 'dart:convert';

import 'package:flutter/material.dart';
import 'package:flutter_riverpod/flutter_riverpod.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:grchat_client/src/app/appearance.dart';
import 'package:grchat_client/src/app/custom_theme.dart';
import 'package:grchat_client/src/app/theme.dart';
import 'package:grchat_client/src/settings/theme_editor.dart';
import 'package:shared_preferences/shared_preferences.dart';

void main() {
  test('theme JSON round trips authored inputs and replaces no presets', () {
    final theme = CustomTheme(
      name: 'Порт на закате',
      base: ThemeBase.petrol,
      accent: const Color(0xFF0102E7),
      depth: 53,
    );

    final decoded = CustomTheme.decode(theme.encode());
    expect(decoded.toJson(), theme.toJson());
    expect(decoded.accentHex, '#0102E7');
    expect(decoded.depth, 53);
    expect(
      GrchatTheme.deepPetrol.previewColors.accent,
      const Color(0xFF8DD5D9),
    );
  });

  test('theme JSON rejects malformed and non-declarative documents', () {
    final original = CustomTheme.defaults.toJson();
    for (final fields in [
      {'schema_version': 2},
      {'schema_version': 1.0},
      {'name': []},
      {'name': 'строка\nвторая строка'},
      {'name': List.filled(49, 'А').join()},
      {'base': 'colourful'},
      {'accent': '#FF112233'},
      {'accent': 'https://test.invalid/'},
      {'depth': 101},
      {'depth': -1},
      {'depth': '100'},
      {'depth': 100.0},
      {
        'resources': ['https://test.invalid/'],
      },
    ]) {
      final bytes = utf8.encode(jsonEncode({...original, ...fields}));
      expect(
        () => CustomTheme.decode(bytes),
        throwsFormatException,
        reason: '$fields',
      );
    }
    expect(() => CustomTheme.decode([255, 254]), throwsFormatException);
    expect(() => CustomTheme.decode(utf8.encode('[]')), throwsFormatException);
    expect(
      () => CustomTheme.decode(List.filled(4097, 0x20)),
      throwsFormatException,
    );
  });

  test('extreme custom accents remain readable on working surfaces', () {
    const accents = [
      Color(0xFF000000),
      Color(0xFFFFFFFF),
      Color(0xFF001108),
      Color(0xFF0055FF),
      Color(0xFFEE0044),
      Color(0xFF9033FF),
      Color(0xFF00FFC8),
      Color(0xFFFFF700),
    ];
    for (final base in ThemeBase.values) {
      for (final depth in [0, 25, 50, 75, 100]) {
        for (final accent in accents) {
          final c = customThemeColors(
            CustomTheme(
              name: 'Проверка',
              base: base,
              accent: accent,
              depth: depth,
            ),
          );
          final surfaces = [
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
            c.accent,
            c.online,
            c.success,
            c.danger,
            c.warning,
          ];
          for (final surface in surfaces) {
            for (final color in foregrounds) {
              expect(
                themeContrast(_rgb(color), _rgb(surface)),
                greaterThanOrEqualTo(4.5),
                reason: '${base.name} at $depth, requested $accent',
              );
            }
          }
          expect(
            themeContrast(_rgb(c.accent), _rgb(c.onAccent)),
            greaterThanOrEqualTo(4.5),
          );
          expect(
            themeContrast(_rgb(c.accentHover), _rgb(c.onAccent)),
            greaterThanOrEqualTo(4.5),
          );
        }
      }
    }
  });

  test('library restores custom selection, refuses duplicates, and remembers palette choices', () async {
    SharedPreferences.setMockInitialValues({
      AppearanceState.preferenceKey: GrchatTheme.blackJade.id,
    });
    final preferences = (await loadAppearancePreferences())!;
    ProviderContainer open() => ProviderContainer(
      overrides: [appearancePreferencesProvider.overrideWithValue(preferences)],
    );
    final first = open();
    expect(first.read(appearanceProvider), GrchatTheme.blackJade);
    final state = first.read(customAppearanceProvider.notifier);
    final custom = CustomTheme.defaults;
    await state.saveAndApply(custom);
    expect(() => state.saveAndApply(custom), throwsFormatException);
    final renamed = CustomTheme(
      name: 'Станция',
      base: ThemeBase.ember,
      accent: custom.accent,
      depth: 35,
    );
    await state.saveAndApply(renamed, replaceKey: custom.key);
    first.dispose();

    await preferences.reload();
    final restored = open();
    addTearDown(restored.dispose);
    final library = restored.read(customAppearanceProvider);
    expect(library.active?.toJson(), renamed.toJson());
    expect(library.themes, hasLength(1));

    await restored
        .read(appearanceProvider.notifier)
        .select(GrchatTheme.blackJade);
    expect(restored.read(customAppearanceProvider).active, isNull);
    expect(
      restored.read(customAppearanceProvider).themes.single.name,
      'Станция',
    );
    await restored
        .read(customAppearanceProvider.notifier)
        .saveAndApply(renamed, replaceKey: renamed.key);
    await restored
        .read(customAppearanceProvider.notifier)
        .remove(restored.read(customAppearanceProvider).themes.single);
    expect(restored.read(customAppearanceProvider).themes, isEmpty);
    expect(restored.read(appearanceProvider), GrchatTheme.blackJade);
  });

  testWidgets('draft preview cancels and applies at 560 dp with 150% text', (
    tester,
  ) async {
    tester.view.physicalSize = const Size(560, 720);
    tester.view.devicePixelRatio = 1;
    addTearDown(tester.view.resetPhysicalSize);
    addTearDown(tester.view.resetDevicePixelRatio);

    final container = ProviderContainer();
    addTearDown(container.dispose);
    await tester.pumpWidget(
      UncontrolledProviderScope(
        container: container,
        child: MaterialApp(
          theme: grchatDark,
          builder: (context, child) => MediaQuery(
            data: MediaQuery.of(context)
                .copyWith(textScaler: TextScaler.linear(1.5)),
            child: child!,
          ),
          home: Builder(
            builder: (context) => Scaffold(
              body: TextButton(
                onPressed: () => ThemeEditor.show(context),
                child: const Text('Открыть редактор'),
              ),
            ),
          ),
        ),
      ),
    );
    final open = find.text('Открыть редактор');
    final name = find.byKey(const ValueKey('theme-editor-name'));
    final accent = find.byKey(const ValueKey('theme-editor-accent'));
    final preview = find.byKey(const ValueKey('theme-editor-preview'));
    final apply = find.byKey(const ValueKey('theme-editor-apply'));

    await tester.tap(open);
    await tester.pumpAndSettle();
    expect(preview, findsOneWidget);
    await tester.ensureVisible(accent);
    await tester.enterText(accent, '#000000');
    await tester.pump();
    expect(
      find.text('Акцент осветлён для читаемости текста и значков.'),
      findsOneWidget,
    );
    expect(container.read(customAppearanceProvider).active, isNull);
    await tester.tap(find.text('Отмена'));
    await tester.pumpAndSettle();
    expect(find.text('Есть несохранённые изменения'), findsOneWidget);
    await tester.tap(find.text('Выйти без сохранения'));
    await tester.pumpAndSettle();
    expect(container.read(customAppearanceProvider).themes, isEmpty);

    await tester.tap(open);
    await tester.pumpAndSettle();
    await tester.ensureVisible(name);
    await tester.enterText(name, 'Оформление северного порта');
    await tester.ensureVisible(accent);
    await tester.enterText(accent, '#124FCC');
    await tester.tap(apply);
    await tester.pumpAndSettle();
    expect(find.byType(ThemeEditor), findsNothing);
    expect(
      container.read(customAppearanceProvider).active?.name,
      'Оформление северного порта',
    );
    expect(
      container.read(customAppearanceProvider).active?.accentHex,
      '#124FCC',
    );
    expect(tester.takeException(), isNull);
  });
}

Color _rgb(Color color) => Color(color.toARGB32());
