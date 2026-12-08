import 'package:flutter/material.dart';
import 'package:xterm/xterm.dart';

/// Terminal colors, carried in [ThemeData.extensions] so panes repaint with
/// the rest of the UI when the theme changes.
class TerminalColors extends ThemeExtension<TerminalColors> {
  const TerminalColors(this.theme);
  final TerminalTheme theme;

  @override
  TerminalColors copyWith({TerminalTheme? theme}) => TerminalColors(theme ?? this.theme);

  @override
  TerminalColors lerp(TerminalColors? other, double t) => t < 0.5 ? this : (other ?? this);
}

/// A complete look: GUI color scheme + terminal palette.
class AppTheme {
  const AppTheme({
    required this.id,
    required this.name,
    required this.group,
    required this.scheme,
    required this.terminal,
  });

  final String id;
  final String name;

  /// Section in the picker ("Taire" variants or "Clásicos").
  final String group;
  final ColorScheme scheme;
  final TerminalTheme terminal;

  bool get isDark => scheme.brightness == Brightness.dark;

  ThemeData get data => ThemeData(
        colorScheme: scheme,
        useMaterial3: true,
        scaffoldBackgroundColor: scheme.surface,
        extensions: [TerminalColors(terminal)],
      );
}

// ---- palettes ----

/// ANSI colors in order: black, red, green, yellow, blue, magenta, cyan, white,
/// then the eight bright variants.
typedef Ansi = List<int>;

const Ansi _vscodeDarkAnsi = [
  0xFF000000, 0xFFCD3131, 0xFF0DBC79, 0xFFE5E510, 0xFF2472C8, 0xFFBC3FBC, 0xFF11A8CD, 0xFFE5E5E5,
  0xFF666666, 0xFFF14C4C, 0xFF23D18B, 0xFFF5F543, 0xFF3B8EEA, 0xFFD670D6, 0xFF29B8DB, 0xFFFFFFFF,
];
const Ansi _vscodeLightAnsi = [
  0xFF000000, 0xFFCD3131, 0xFF00BC00, 0xFF949800, 0xFF0451A5, 0xFFBC05BC, 0xFF0598BC, 0xFF555555,
  0xFF666666, 0xFFCD3131, 0xFF14CE14, 0xFFB5BA00, 0xFF0451A5, 0xFFBC05BC, 0xFF0598BC, 0xFFA5A5A5,
];

TerminalTheme _terminal({
  required Color bg,
  required Color fg,
  required Ansi ansi,
  required Color cursor,
  Color? selection,
}) {
  Color c(int i) => Color(ansi[i]);
  return TerminalTheme(
    cursor: cursor,
    selection: selection ?? cursor.withValues(alpha: 0.35),
    foreground: fg,
    background: bg,
    black: c(0),
    red: c(1),
    green: c(2),
    yellow: c(3),
    blue: c(4),
    magenta: c(5),
    cyan: c(6),
    white: c(7),
    brightBlack: c(8),
    brightRed: c(9),
    brightGreen: c(10),
    brightYellow: c(11),
    brightBlue: c(12),
    brightMagenta: c(13),
    brightCyan: c(14),
    brightWhite: c(15),
    searchHitBackground: const Color(0xFFFFFF2B),
    searchHitBackgroundCurrent: const Color(0xFF31FF26),
    searchHitForeground: const Color(0xFF000000),
  );
}

/// A Material scheme generated from one accent color (Taire variants).
AppTheme _seeded(String id, String name, Color seed, Brightness b, {TerminalTheme? terminal}) {
  final scheme = ColorScheme.fromSeed(seedColor: seed, brightness: b);
  final dark = b == Brightness.dark;
  return AppTheme(
    id: id,
    name: name,
    group: 'Taire',
    scheme: scheme,
    terminal: terminal ??
        _terminal(
          bg: dark ? scheme.surfaceContainerLowest : scheme.surface,
          fg: scheme.onSurface,
          ansi: dark ? _vscodeDarkAnsi : _vscodeLightAnsi,
          cursor: scheme.primary,
        ),
  );
}

/// An editor-style theme from explicit colors (like VS Code's built-in ones):
/// [bg] editor/terminal, [panel] title and tab bars, [accent] focus and buttons.
AppTheme _classic(
  String id,
  String name, {
  required Brightness b,
  required int bg,
  required int panel,
  required int fg,
  required int muted,
  required int accent,
  required int border,
  required Ansi ansi,
  int? cursor,
}) {
  final bgC = Color(bg), panelC = Color(panel), fgC = Color(fg), accentC = Color(accent);
  Color mix(Color a, Color c, double t) => Color.lerp(a, c, t)!;
  final onAccent = ThemeData.estimateBrightnessForColor(accentC) == Brightness.dark
      ? Colors.white
      : Colors.black;
  final scheme = ColorScheme.fromSeed(seedColor: accentC, brightness: b).copyWith(
    primary: accentC,
    onPrimary: onAccent,
    primaryContainer: mix(panelC, accentC, 0.30),
    onPrimaryContainer: fgC,
    secondaryContainer: mix(panelC, accentC, 0.18),
    onSecondaryContainer: fgC,
    surface: bgC,
    onSurface: fgC,
    onSurfaceVariant: Color(muted),
    surfaceContainerLowest: bgC,
    surfaceContainerLow: mix(bgC, panelC, 0.5),
    surfaceContainer: panelC,
    surfaceContainerHigh: mix(panelC, fgC, 0.06),
    surfaceContainerHighest: mix(panelC, fgC, 0.12),
    outline: Color(muted),
    outlineVariant: Color(border),
  );
  return AppTheme(
    id: id,
    name: name,
    group: 'Clásicos',
    scheme: scheme,
    terminal: _terminal(bg: bgC, fg: fgC, ansi: ansi, cursor: Color(cursor ?? fg)),
  );
}

// The original look: teal seed, VS Code's default terminal palette.
final _taireVerde = AppTheme(
  id: 'taire-verde',
  name: 'Taire Verde',
  group: 'Taire',
  scheme: ColorScheme.fromSeed(seedColor: Colors.teal, brightness: Brightness.dark),
  terminal: TerminalThemes.defaultTheme,
);

/// Every theme, in picker order. The first is the default.
final List<AppTheme> appThemes = [
  _taireVerde,
  _seeded('taire-oceano', 'Taire Océano', const Color(0xFF1E88E5), Brightness.dark),
  _seeded('taire-violeta', 'Taire Violeta', const Color(0xFF7E57C2), Brightness.dark),
  _seeded('taire-ambar', 'Taire Ámbar', const Color(0xFFFFA000), Brightness.dark),
  _seeded('taire-rosa', 'Taire Rosa', const Color(0xFFE91E63), Brightness.dark),
  _seeded('taire-claro', 'Taire Claro', Colors.teal, Brightness.light),
  _classic('oscuro-moderno', 'Oscuro moderno',
      b: Brightness.dark,
      bg: 0xFF1F1F1F,
      panel: 0xFF181818,
      fg: 0xFFCCCCCC,
      muted: 0xFF9D9D9D,
      accent: 0xFF0078D4,
      border: 0xFF2B2B2B,
      ansi: _vscodeDarkAnsi),
  _classic('claro-moderno', 'Claro moderno',
      b: Brightness.light,
      bg: 0xFFFFFFFF,
      panel: 0xFFF8F8F8,
      fg: 0xFF3B3B3B,
      muted: 0xFF616161,
      accent: 0xFF005FB8,
      border: 0xFFE5E5E5,
      ansi: _vscodeLightAnsi,
      cursor: 0xFF005FB8),
  _classic('monokai', 'Monokai',
      b: Brightness.dark,
      bg: 0xFF272822,
      panel: 0xFF1E1F1C,
      fg: 0xFFF8F8F2,
      muted: 0xFF90908A,
      accent: 0xFFF92672,
      border: 0xFF3E3D32,
      ansi: [
        0xFF272822, 0xFFF92672, 0xFFA6E22E, 0xFFF4BF75, 0xFF66D9EF, 0xFFAE81FF, 0xFFA1EFE4, 0xFFF8F8F2,
        0xFF75715E, 0xFFF92672, 0xFFA6E22E, 0xFFF4BF75, 0xFF66D9EF, 0xFFAE81FF, 0xFFA1EFE4, 0xFFF9F8F5,
      ]),
  _classic('dracula', 'Dracula',
      b: Brightness.dark,
      bg: 0xFF282A36,
      panel: 0xFF21222C,
      fg: 0xFFF8F8F2,
      muted: 0xFF8A93B8,
      accent: 0xFFBD93F9,
      border: 0xFF343746,
      ansi: [
        0xFF21222C, 0xFFFF5555, 0xFF50FA7B, 0xFFF1FA8C, 0xFFBD93F9, 0xFFFF79C6, 0xFF8BE9FD, 0xFFF8F8F2,
        0xFF6272A4, 0xFFFF6E6E, 0xFF69FF94, 0xFFFFFFA5, 0xFFD6ACFF, 0xFFFF92DF, 0xFFA4FFFF, 0xFFFFFFFF,
      ]),
  _classic('one-dark', 'One Dark',
      b: Brightness.dark,
      bg: 0xFF282C34,
      panel: 0xFF21252B,
      fg: 0xFFABB2BF,
      muted: 0xFF7F848E,
      accent: 0xFF61AFEF,
      border: 0xFF3B4048,
      ansi: [
        0xFF3F4451, 0xFFE06C75, 0xFF98C379, 0xFFE5C07B, 0xFF61AFEF, 0xFFC678DD, 0xFF56B6C2, 0xFFD7DAE0,
        0xFF5C6370, 0xFFE06C75, 0xFF98C379, 0xFFE5C07B, 0xFF61AFEF, 0xFFC678DD, 0xFF56B6C2, 0xFFFFFFFF,
      ]),
  _classic('nord', 'Nord',
      b: Brightness.dark,
      bg: 0xFF2E3440,
      panel: 0xFF272C36,
      fg: 0xFFD8DEE9,
      muted: 0xFF8C97AD,
      accent: 0xFF88C0D0,
      border: 0xFF3B4252,
      ansi: [
        0xFF3B4252, 0xFFBF616A, 0xFFA3BE8C, 0xFFEBCB8B, 0xFF81A1C1, 0xFFB48EAD, 0xFF88C0D0, 0xFFE5E9F0,
        0xFF616E88, 0xFFBF616A, 0xFFA3BE8C, 0xFFEBCB8B, 0xFF81A1C1, 0xFFB48EAD, 0xFF8FBCBB, 0xFFECEFF4,
      ]),
  _classic('solarized-oscuro', 'Solarized oscuro',
      b: Brightness.dark,
      bg: 0xFF002B36,
      panel: 0xFF00212B,
      fg: 0xFF93A1A1,
      muted: 0xFF708284,
      accent: 0xFF268BD2,
      border: 0xFF073642,
      ansi: [
        0xFF073642, 0xFFDC322F, 0xFF859900, 0xFFB58900, 0xFF268BD2, 0xFFD33682, 0xFF2AA198, 0xFFEEE8D5,
        0xFF586E75, 0xFFCB4B16, 0xFF859900, 0xFFB58900, 0xFF268BD2, 0xFF6C71C4, 0xFF2AA198, 0xFFFDF6E3,
      ]),
  _classic('solarized-claro', 'Solarized claro',
      b: Brightness.light,
      bg: 0xFFFDF6E3,
      panel: 0xFFEEE8D5,
      fg: 0xFF586E75,
      muted: 0xFF839496,
      accent: 0xFF268BD2,
      border: 0xFFDDD6C1,
      ansi: [
        0xFF073642, 0xFFDC322F, 0xFF859900, 0xFFB58900, 0xFF268BD2, 0xFFD33682, 0xFF2AA198, 0xFF93A1A1,
        0xFF586E75, 0xFFCB4B16, 0xFF859900, 0xFFB58900, 0xFF268BD2, 0xFF6C71C4, 0xFF2AA198, 0xFF657B83,
      ]),
  _classic('alto-contraste', 'Alto contraste',
      b: Brightness.dark,
      bg: 0xFF000000,
      panel: 0xFF000000,
      fg: 0xFFFFFFFF,
      muted: 0xFFD0D0D0,
      accent: 0xFFF38518,
      border: 0xFF6FC3DF,
      ansi: [
        0xFF000000, 0xFFCD0000, 0xFF00CD00, 0xFFCDCD00, 0xFF0000EE, 0xFFCD00CD, 0xFF00CDCD, 0xFFE5E5E5,
        0xFF7F7F7F, 0xFFFF0000, 0xFF00FF00, 0xFFFFFF00, 0xFF5C5CFF, 0xFFFF00FF, 0xFF00FFFF, 0xFFFFFFFF,
      ]),
];

bool themeExists(String id) => appThemes.any((t) => t.id == id);

AppTheme themeById(String? id) =>
    appThemes.firstWhere((t) => t.id == id, orElse: () => appThemes.first);

/// The theme in use. Lives outside AppState because MaterialApp sits above it.
final currentTheme = ValueNotifier<AppTheme>(appThemes.first);
