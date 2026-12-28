import 'package:flutter/material.dart';

import 'custom_theme.dart';

/// Semantic color tokens. Every widget uses these — no scattered
/// hardcoded colors. Same token names drive dark and light themes.
@immutable
class GrchatColors extends ThemeExtension<GrchatColors> {
  const GrchatColors({
    required this.bgApp,
    required this.bgRail,
    required this.bgSidebar,
    required this.bgChat,
    required this.surface,
    required this.surfaceElevated,
    required this.surfaceHover,
    required this.surfaceSelected,
    required this.textPrimary,
    required this.textSecondary,
    required this.textMuted,
    required this.borderSubtle,
    required this.accent,
    required this.accentHover,
    required this.accentMuted,
    required this.success,
    required this.warning,
    required this.danger,
    required this.online,
    required this.onAccent,
  });

  final Color bgApp;
  final Color bgRail;
  final Color bgSidebar;
  final Color bgChat;
  final Color surface;
  final Color surfaceElevated;
  final Color surfaceHover;
  final Color surfaceSelected;
  final Color textPrimary;
  final Color textSecondary;
  final Color textMuted;
  final Color borderSubtle;
  final Color accent;
  final Color accentHover;
  final Color accentMuted;
  final Color success;
  final Color warning;
  final Color danger;
  final Color online;
  final Color onAccent;

  static GrchatColors of(BuildContext context) =>
      Theme.of(context).extension<GrchatColors>()!;

  @override
  GrchatColors copyWith({
    Color? bgApp,
    Color? bgRail,
    Color? bgSidebar,
    Color? bgChat,
    Color? surface,
    Color? surfaceElevated,
    Color? surfaceHover,
    Color? surfaceSelected,
    Color? textPrimary,
    Color? textSecondary,
    Color? textMuted,
    Color? borderSubtle,
    Color? accent,
    Color? accentHover,
    Color? accentMuted,
    Color? success,
    Color? warning,
    Color? danger,
    Color? online,
    Color? onAccent,
  }) {
    return GrchatColors(
      bgApp: bgApp ?? this.bgApp,
      bgRail: bgRail ?? this.bgRail,
      bgSidebar: bgSidebar ?? this.bgSidebar,
      bgChat: bgChat ?? this.bgChat,
      surface: surface ?? this.surface,
      surfaceElevated: surfaceElevated ?? this.surfaceElevated,
      surfaceHover: surfaceHover ?? this.surfaceHover,
      surfaceSelected: surfaceSelected ?? this.surfaceSelected,
      textPrimary: textPrimary ?? this.textPrimary,
      textSecondary: textSecondary ?? this.textSecondary,
      textMuted: textMuted ?? this.textMuted,
      borderSubtle: borderSubtle ?? this.borderSubtle,
      accent: accent ?? this.accent,
      accentHover: accentHover ?? this.accentHover,
      accentMuted: accentMuted ?? this.accentMuted,
      success: success ?? this.success,
      warning: warning ?? this.warning,
      danger: danger ?? this.danger,
      online: online ?? this.online,
      onAccent: onAccent ?? this.onAccent,
    );
  }

  @override
  GrchatColors lerp(ThemeExtension<GrchatColors>? other, double t) {
    if (other is! GrchatColors) return this;
    Color l(Color a, Color b) => Color.lerp(a, b, t)!;
    return GrchatColors(
      bgApp: l(bgApp, other.bgApp),
      bgRail: l(bgRail, other.bgRail),
      bgSidebar: l(bgSidebar, other.bgSidebar),
      bgChat: l(bgChat, other.bgChat),
      surface: l(surface, other.surface),
      surfaceElevated: l(surfaceElevated, other.surfaceElevated),
      surfaceHover: l(surfaceHover, other.surfaceHover),
      surfaceSelected: l(surfaceSelected, other.surfaceSelected),
      textPrimary: l(textPrimary, other.textPrimary),
      textSecondary: l(textSecondary, other.textSecondary),
      textMuted: l(textMuted, other.textMuted),
      borderSubtle: l(borderSubtle, other.borderSubtle),
      accent: l(accent, other.accent),
      accentHover: l(accentHover, other.accentHover),
      accentMuted: l(accentMuted, other.accentMuted),
      success: l(success, other.success),
      warning: l(warning, other.warning),
      danger: l(danger, other.danger),
      online: l(online, other.online),
      onAccent: l(onAccent, other.onAccent),
    );
  }
}

const grchatDarkColors = GrchatColors(
  bgApp: Color(0xFF141E1A),
  bgRail: Color(0xFF172620),
  bgSidebar: Color(0xFF1E2D27),
  bgChat: Color(0xFF202B26),
  surface: Color(0xFF293730),
  surfaceElevated: Color(0xFF30423A),
  surfaceHover: Color(0xFF34463D),
  surfaceSelected: Color(0xFF365348),
  textPrimary: Color(0xFFF4F4E9),
  textSecondary: Color(0xFFCDD7C9),
  textMuted: Color(0xFFABBDAE),
  borderSubtle: Color(0xFF415349),
  accent: Color(0xFFB2E5CC),
  accentHover: Color(0xFFD8F8E7),
  accentMuted: Color(0xFF3C5449),
  success: Color(0xFF8FDCAB),
  warning: Color(0xFFFFCD86),
  danger: Color(0xFFFFA89E),
  online: Color(0xFF8FDCAB),
  onAccent: Color(0xFF133329),
);

const grchatLightColors = GrchatColors(
  bgApp: Color(0xFFE0E9F1),
  bgRail: Color(0xFFE0E9F1),
  bgSidebar: Color(0xFFFFFFFF),
  bgChat: Color(0xFFF4F7FA),
  surface: Color(0xFFE9EFF4),
  surfaceElevated: Color(0xFFDAE5ED),
  surfaceHover: Color(0xFFDAE5ED),
  surfaceSelected: Color(0xFFD4EFEB),
  textPrimary: Color(0xFF132E40),
  textSecondary: Color(0xFF354A5C),
  textMuted: Color(0xFF53677A),
  borderSubtle: Color(0xFFD8E2EB),
  accent: Color(0xFF017268),
  accentHover: Color(0xFF017268),
  accentMuted: Color(0xFFCDF1EA),
  success: Color(0xFF23623F),
  warning: Color(0xFF79501E),
  danger: Color(0xFFB03030),
  online: Color(0xFF23623F),
  onAccent: Color(0xFFFFFFFF),
);

/// 4px base grid. Use these, not random values.
abstract final class GrchatSpace {
  static const double x1 = 4;
  static const double x2 = 8;
  static const double x3 = 12;
  static const double x4 = 16;
  static const double x5 = 20;
  static const double x6 = 24;
  static const double x8 = 32;
}

/// Radii: small controls 6-8, rows 8, composer 10-14, modal 12-16.
abstract final class GrchatRadius {
  static const double control = 8;
  static const double row = 14;
  static const double composer = 18;
  static const double modal = 24;
  static const double image = 10;
}

ThemeData _base(Brightness brightness, GrchatColors c) {
  final scheme = ColorScheme(
    brightness: brightness,
    primary: c.accent,
    onPrimary: c.onAccent,
    secondary: c.accent,
    onSecondary: c.onAccent,
    error: c.danger,
    onError: brightness == Brightness.dark ? c.bgApp : Colors.white,
    surface: c.bgChat,
    onSurface: c.textPrimary,
    onSurfaceVariant: c.textSecondary,
    outline: c.textMuted,
    outlineVariant: c.borderSubtle,
    surfaceContainer: c.surface,
    surfaceContainerHigh: c.surfaceElevated,
    surfaceContainerHighest: c.surfaceHover,
    surfaceTint: Colors.transparent,
  );
  return ThemeData(
    useMaterial3: true,
    colorScheme: scheme,
    badgeTheme: BadgeThemeData(
      backgroundColor: c.accent,
      textColor: c.onAccent,
    ),
    scaffoldBackgroundColor: c.bgApp,
    dividerColor: c.borderSubtle,
    shadowColor: GrchatDepth.shadow(brightness),
    focusColor: c.accent.withValues(alpha: .24),
    hoverColor: c.accent.withValues(alpha: .09),
    extensions: [c],
    appBarTheme: AppBarTheme(
      backgroundColor: c.bgApp,
      foregroundColor: c.textPrimary,
      titleTextStyle: TextStyle(
        color: c.textPrimary,
        fontSize: 20,
        fontWeight: FontWeight.w700,
      ),
    ),
    textSelectionTheme: TextSelectionThemeData(
      cursorColor: c.accent,
      selectionColor: c.accent.withValues(alpha: .28),
      selectionHandleColor: c.accent,
    ),
    inputDecorationTheme: InputDecorationThemeData(
      filled: true,
      fillColor: c.surface,
      hintStyle: TextStyle(color: c.textMuted),
      labelStyle: TextStyle(color: c.textSecondary),
      enabledBorder: OutlineInputBorder(
        borderSide: BorderSide(color: c.borderSubtle),
        borderRadius: BorderRadius.circular(GrchatRadius.control),
      ),
      focusedBorder: OutlineInputBorder(
        borderSide: BorderSide(color: c.accent, width: 2),
        borderRadius: BorderRadius.circular(GrchatRadius.control),
      ),
    ),
    filledButtonTheme: FilledButtonThemeData(
      style: FilledButton.styleFrom(
        minimumSize: const Size(64, 42),
        shape: RoundedRectangleBorder(
          borderRadius: BorderRadius.circular(GrchatRadius.control),
        ),
      ),
    ),
    popupMenuTheme: PopupMenuThemeData(
      color: c.surfaceElevated,
      elevation: GrchatDepth.overlay.elevation,
      shadowColor: GrchatDepth.shadow(brightness),
      surfaceTintColor: Colors.transparent,
      shape: RoundedRectangleBorder(
        side: BorderSide(color: c.borderSubtle),
        borderRadius: BorderRadius.circular(GrchatRadius.modal),
      ),
    ),
    dialogTheme: DialogThemeData(
      titleTextStyle: TextStyle(
        fontSize: 22,
        fontWeight: FontWeight.w700,
        color: c.textPrimary,
      ),
      backgroundColor: c.bgSidebar,
      elevation: GrchatDepth.modal.elevation,
      shadowColor: GrchatDepth.shadow(brightness),
      surfaceTintColor: Colors.transparent,
      shape: RoundedRectangleBorder(
        side: BorderSide(color: c.borderSubtle),
        borderRadius: BorderRadius.circular(GrchatRadius.modal),
      ),
    ),
    // §79: thin desktop scrollbar, ghost until hover/drag.
    scrollbarTheme: ScrollbarThemeData(
      thickness: WidgetStateProperty.resolveWith(
        (s) => s.contains(WidgetState.hovered) ? 8 : 5,
      ),
      thumbVisibility: WidgetStateProperty.all(false),
      trackVisibility: WidgetStateProperty.resolveWith(
        (s) => s.contains(WidgetState.hovered),
      ),
      interactive: true,
      radius: const Radius.circular(4),
      minThumbLength: 40,
      thumbColor: WidgetStateProperty.resolveWith(
        (s) =>
            s.contains(WidgetState.hovered) || s.contains(WidgetState.dragged)
            ? c.textMuted.withValues(alpha: 0.65)
            : c.textMuted.withValues(alpha: 0.22),
      ),
      trackColor: WidgetStateProperty.resolveWith(
        (s) => s.contains(WidgetState.hovered)
            ? c.borderSubtle.withValues(alpha: 0.5)
            : Colors.transparent,
      ),
    ),
    // §77 backs the single Toast helper.
    snackBarTheme: SnackBarThemeData(
      behavior: SnackBarBehavior.floating,
      shape: RoundedRectangleBorder(borderRadius: BorderRadius.circular(10)),
    ),
  );
}

/// Stable preference IDs are independent of labels and enum order.
enum GrchatTheme {
  deepPetrol('deep-petrol', 'Deep Petrol'),
  blackJade('black-jade', 'Black Jade'),
  blackCherry('black-cherry', 'Black Cherry'),
  ember('ember', 'Ember'),
  graphiteRose('graphite-rose-preview', 'Graphite Rose'),
  atlas('atlas', 'Зелёный Атлас'),
  light('light', 'Светлая'),
  system('system', 'Как в системе');

  const GrchatTheme(this.id, this.label);
  final String id;
  final String label;

  static const defaultTheme = deepPetrol;

  static GrchatTheme fromId(String? id) =>
      values.firstWhere((theme) => theme.id == id, orElse: () => defaultTheme);

  ThemeMode get mode => switch (this) {
    GrchatTheme.light => ThemeMode.light,
    GrchatTheme.system => ThemeMode.system,
    _ => ThemeMode.dark,
  };

  ThemeData get darkTheme => _darkThemes[this] ?? _darkThemes[defaultTheme]!;

  GrchatColors get previewColors =>
      this == light ? grchatLightColors : darkTheme.extension<GrchatColors>()!;
}

// Source: docs/design/GRCHAT_THEME_PALETTES.json.
// The literal colors retain the roles specified by the author. Related
// surfaces and text emphasis are mixed from these anchors.
GrchatColors _palette({
  required Color canvas,
  required Color surface,
  required Color elevated,
  required Color accent,
  required Color text,
  Color? sidebar,
  Color? selection,
}) {
  final selected = selection ?? Color.lerp(elevated, accent, .18)!;
  return GrchatColors(
    bgApp: canvas,
    bgRail: canvas,
    bgSidebar: sidebar ?? Color.lerp(canvas, surface, .48)!,
    bgChat: surface,
    surface: Color.lerp(surface, elevated, .63)!,
    surfaceElevated: elevated,
    surfaceHover: Color.lerp(elevated, selected, .59)!,
    surfaceSelected: selected,
    textPrimary: text,
    textSecondary: Color.lerp(text, elevated, .14)!,
    textMuted: Color.lerp(text, elevated, .23)!,
    borderSubtle: Color.lerp(elevated, text, .13)!,
    accent: accent,
    accentHover: Color.lerp(accent, text, .34)!,
    accentMuted: Color.lerp(elevated, accent, .19)!,
    onAccent: canvas,
    success: grchatDarkColors.success,
    warning: grchatDarkColors.warning,
    danger: grchatDarkColors.danger,
    online: grchatDarkColors.online,
  );
}

ThemeData buildCustomTheme(CustomTheme custom) =>
    _base(Brightness.dark, customThemeColors(custom));

/// Resolves a user's chosen accent to a semantic dark palette. The document
/// keeps the original RGB color for editing and export.
GrchatColors customThemeColors(CustomTheme custom) {
  Color tone(double lightness) => HSLColor.fromAHSL(
    1,
    custom.base.hue,
    custom.base.saturation,
    lightness + (100 - custom.depth) / 1000,
  ).toColor();
  final canvas = tone(.04);
  final sidebar = tone(.07);
  final surface = tone(.09);
  final elevated = tone(.14);
  final selection = Color.lerp(elevated, custom.accent, .14)!;
  final hover = Color.lerp(elevated, selection, .59)!;
  final mutedAccent = Color.lerp(elevated, custom.accent, .16)!;
  final backgrounds = [
    canvas,
    sidebar,
    surface,
    elevated,
    selection,
    hover,
    mutedAccent,
  ];
  Color readable(Color seed) {
    // Adjust towards white only as much as required on the brightest surface.
    // 4.55 leaves a margin for conversion from component values to 8-bit RGB.
    bool passes(Color color) =>
        backgrounds.every((surface) => themeContrast(color, surface) >= 4.55);
    if (passes(seed)) return seed;
    var low = 0.0;
    var high = 1.0;
    for (var index = 0; index < 12; index++) {
      final blend = (low + high) / 2;
      if (passes(Color.lerp(seed, Colors.white, blend)!)) {
        high = blend;
      } else {
        low = blend;
      }
    }
    return Color.lerp(seed, Colors.white, high)!;
  }

  final accent = readable(custom.accent);
  final text = readable(
    HSLColor.fromAHSL(
      1,
      custom.base.hue,
      custom.base.saturation / 4,
      .94,
    ).toColor(),
  );
  return _palette(
    canvas: canvas,
    sidebar: sidebar,
    surface: surface,
    elevated: elevated,
    selection: selection,
    accent: accent,
    text: text,
  ).copyWith(
    surfaceHover: hover,
    accentMuted: mutedAccent,
    textSecondary: readable(Color.lerp(text, elevated, .14)!),
    textMuted: readable(Color.lerp(text, elevated, .23)!),
    success: readable(grchatDarkColors.success),
    online: readable(grchatDarkColors.online),
    danger: readable(grchatDarkColors.danger),
    warning: readable(grchatDarkColors.warning),
    onAccent: Colors.black,
  );
}

double themeContrast(Color first, Color second) {
  final a = first.computeLuminance();
  final b = second.computeLuminance();
  return a >= b ? (a + .05) / (b + .05) : (b + .05) / (a + .05);
}

final _darkThemes = {
  GrchatTheme.deepPetrol: _base(
    Brightness.dark,
    const GrchatColors(
      bgApp: Color(0xFF0C121A),
      bgRail: Color(0xFF0C121A),
      bgSidebar: Color(0xFF141D28),
      bgChat: Color(0xFF101720),
      surface: Color(0xFF1C2836),
      surfaceElevated: Color(0xFF202E3D),
      surfaceHover: Color(0xFF202E3D),
      surfaceSelected: Color(0xFF1D3B44),
      textPrimary: Color(0xFFEDF3FA),
      textSecondary: Color(0xFFC2CEDB),
      textMuted: Color(0xFF9AABBF),
      borderSubtle: Color(0xFF25313E),
      accent: Color(0xFF72DFD1),
      accentHover: Color(0xFF72DFD1),
      accentMuted: Color(0xFF1C444B),
      danger: Color(0xFFFF9191),
      onAccent: Color(0xFF0C121A),
      success: Color(0xFF5FDAB3),
      online: Color(0xFF5FDAB3),
      warning: Color(0xFFFFB476),
    ),
  ),
  GrchatTheme.blackJade: _base(
    Brightness.dark,
    _palette(
      canvas: const Color(0xFF0B1210),
      surface: const Color(0xFF101D18),
      elevated: const Color(0xFF182A23),
      selection: const Color(0xFF294139),
      accent: const Color(0xFF9EDEC3),
      text: const Color(0xFFE1EEE7),
    ),
  ),
  GrchatTheme.blackCherry: _base(
    Brightness.dark,
    _palette(
      canvas: const Color(0xFF130D13),
      surface: const Color(0xFF1E141E),
      elevated: const Color(0xFF2C1E2B),
      selection: const Color(0xFF432B40),
      accent: const Color(0xFFDBA0BD),
      text: const Color(0xFFF0E2E9),
    ),
  ),
  GrchatTheme.ember: _base(
    Brightness.dark,
    _palette(
      canvas: const Color(0xFF14110F),
      surface: const Color(0xFF1E1915),
      elevated: const Color(0xFF2B231E),
      selection: const Color(0xFF423329),
      accent: const Color(0xFFE8B88B),
      text: const Color(0xFFF1E7DB),
    ),
  ),
  GrchatTheme.graphiteRose: _base(
    Brightness.dark,
    _palette(
      canvas: const Color(0xFF0A0A0B),
      sidebar: const Color(0xFF111113),
      surface: const Color(0xFF161618),
      elevated: const Color(0xFF232225),
      accent: const Color(0xFFDBA0BD),
      text: const Color(0xFFEDE9ED),
    ),
  ),
  GrchatTheme.atlas: _base(
    Brightness.dark,
    grchatDarkColors.copyWith(
      // Preserve the Atlas foundations and keep muted labels and errors
      // readable on its selection and accent-tinted surfaces.
      textMuted: const Color(0xFFB6C7B8),
      danger: const Color(0xFFFFADA4),
    ),
  ),
};

/// Flat regions use [resting]. Only a discrete card, composer or overlay
/// casts a shadow. Material paints directional shadows without a filter layer.
enum GrchatDepth {
  resting(0),
  card(1),
  composer(3),
  overlay(15),
  modal(22);

  const GrchatDepth(this.elevation);
  final double elevation;

  static Color shadow(Brightness brightness) => brightness == Brightness.dark
      ? const Color(0xCC000000)
      : const Color(0x66213042);
}

class GrchatSurface extends StatelessWidget {
  const GrchatSurface({
    super.key,
    required this.child,
    this.color,
    this.depth = GrchatDepth.resting,
    this.radius = GrchatRadius.composer,
    this.outline,
  });

  final Widget child;
  final Color? color;
  final GrchatDepth depth;
  final double radius;
  final Color? outline;

  @override
  Widget build(BuildContext context) {
    return Material(
      color: color ?? GrchatColors.of(context).surface,
      elevation: depth.elevation,
      shadowColor: GrchatDepth.shadow(Theme.brightnessOf(context)),
      surfaceTintColor: Colors.transparent,
      shape: RoundedRectangleBorder(
        borderRadius: BorderRadius.circular(radius),
        side: outline == null
            ? BorderSide.none
            : BorderSide(color: outline!, width: 1.5),
      ),
      child: child,
    );
  }
}

final grchatDark = GrchatTheme.defaultTheme.darkTheme;
final grchatLight = _base(Brightness.light, grchatLightColors);

class WorkspacePane extends StatelessWidget {
  const WorkspacePane({
    super.key,
    required this.child,
    this.endGap = 0,
    this.gap = 0,
    this.radius = 18,
  });
  final Widget child;
  final double endGap, gap, radius;
  @override
  Widget build(BuildContext context) => Padding(
    padding: EdgeInsets.only(left: gap, right: endGap),
    child: Material(
      color: GrchatColors.of(context).bgChat,
      elevation: radius == 0 ? 0 : GrchatDepth.composer.elevation,
      shadowColor: GrchatDepth.shadow(Theme.brightnessOf(context)),
      surfaceTintColor: Colors.transparent,
      borderRadius: BorderRadius.circular(radius),
      clipBehavior: Clip.antiAlias,
      child: child,
    ),
  );
}
