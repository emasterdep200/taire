import 'package:flutter/material.dart';

import '../l10n.dart';
import '../fonts.dart';
import '../state/app_state.dart';
import '../theme/themes.dart';

/// Theme gallery: clicking a card applies it at once (GUI and terminals).
Future<void> showThemePicker(BuildContext context, AppState state) => showDialog<void>(
      context: context,
      barrierColor: Colors.black26, // keep the app visible behind: it is the live preview
      builder: (_) => _ThemePicker(state: state),
    );

class _ThemePicker extends StatelessWidget {
  const _ThemePicker({required this.state});
  final AppState state;

  @override
  Widget build(BuildContext context) {
    final scheme = Theme.of(context).colorScheme;
    return ValueListenableBuilder(
      valueListenable: currentTheme,
      builder: (context, selected, _) => Dialog(
        child: SizedBox(
          width: 720,
          height: 560,
          child: Column(
            crossAxisAlignment: CrossAxisAlignment.stretch,
            children: [
              Padding(
                padding: const EdgeInsets.fromLTRB(20, 18, 12, 4),
                child: Row(children: [
                  Icon(Icons.palette_outlined, color: scheme.primary),
                  const SizedBox(width: 10),
                  Text(tr('Temas'), style: Theme.of(context).textTheme.titleLarge),
                  const Spacer(),
                  Text(tr(selected.name), style: TextStyle(color: scheme.onSurfaceVariant)),
                  const SizedBox(width: 8),
                  IconButton(
                      onPressed: () => Navigator.pop(context), icon: const Icon(Icons.close)),
                ]),
              ),
              Expanded(
                child: ListView(
                  padding: const EdgeInsets.fromLTRB(20, 4, 20, 20),
                  children: [
                    for (final group in ['Taire', 'Clásicos']) ...[
                      Padding(
                        padding: const EdgeInsets.only(top: 12, bottom: 8),
                        child: Text(tr(group).toUpperCase(),
                            style: TextStyle(
                                fontSize: 11,
                                letterSpacing: 1.2,
                                fontWeight: FontWeight.w600,
                                color: scheme.outline)),
                      ),
                      Wrap(
                        spacing: 12,
                        runSpacing: 12,
                        children: [
                          for (final t in appThemes.where((t) => t.group == group))
                            _ThemeCard(
                              theme: t,
                              selected: t.id == selected.id,
                              onTap: () => state.setTheme(t),
                            ),
                        ],
                      ),
                    ],
                  ],
                ),
              ),
            ],
          ),
        ),
      ),
    );
  }
}

/// A miniature of the app in [theme]: tab bar, a terminal with colored output
/// and the 16 ANSI colors.
class _ThemeCard extends StatelessWidget {
  const _ThemeCard({required this.theme, required this.selected, required this.onTap});
  final AppTheme theme;
  final bool selected;
  final VoidCallback onTap;

  @override
  Widget build(BuildContext context) {
    final s = theme.scheme;
    final t = theme.terminal;
    final mono = TextStyle(
        fontFamily: monoFont, fontFamilyFallback: monoFontFallback, fontSize: 10, height: 1.35);
    final ansi = [
      t.black, t.red, t.green, t.yellow, t.blue, t.magenta, t.cyan, t.white,
      t.brightBlack, t.brightRed, t.brightGreen, t.brightYellow, t.brightBlue,
      t.brightMagenta, t.brightCyan, t.brightWhite,
    ];
    final current = Theme.of(context).colorScheme;
    return InkWell(
      onTap: onTap,
      borderRadius: BorderRadius.circular(10),
      child: Container(
        width: 212,
        decoration: BoxDecoration(
          borderRadius: BorderRadius.circular(10),
          border: Border.all(
            color: selected ? current.primary : current.outlineVariant,
            width: selected ? 2.5 : 1,
          ),
        ),
        clipBehavior: Clip.antiAlias,
        child: Column(
          crossAxisAlignment: CrossAxisAlignment.stretch,
          children: [
            // Tab bar.
            Container(
              color: s.surfaceContainer,
              padding: const EdgeInsets.symmetric(horizontal: 8, vertical: 5),
              child: Row(children: [
                Container(
                  padding: const EdgeInsets.symmetric(horizontal: 6, vertical: 2),
                  decoration: BoxDecoration(
                      color: s.primaryContainer, borderRadius: BorderRadius.circular(4)),
                  child: Text('1  WS', style: TextStyle(fontSize: 9, color: s.onPrimaryContainer)),
                ),
                const SizedBox(width: 6),
                Text('2  api', style: TextStyle(fontSize: 9, color: s.onSurfaceVariant)),
                const Spacer(),
                Container(
                    width: 8,
                    height: 8,
                    decoration: BoxDecoration(color: s.primary, shape: BoxShape.circle)),
              ]),
            ),
            // Terminal.
            Container(
              color: t.background,
              padding: const EdgeInsets.fromLTRB(8, 6, 8, 6),
              child: Text.rich(
                TextSpan(style: mono.copyWith(color: t.foreground), children: [
                  TextSpan(text: '~/taire ', style: TextStyle(color: t.blue)),
                  TextSpan(text: 'main ', style: TextStyle(color: t.magenta)),
                  const TextSpan(text: '\$ git status\n'),
                  TextSpan(text: 'modified: ', style: TextStyle(color: t.red)),
                  const TextSpan(text: 'app.dart\n'),
                  TextSpan(text: '✓ tests ok ', style: TextStyle(color: t.green)),
                  TextSpan(text: '2 warn', style: TextStyle(color: t.yellow)),
                  TextSpan(text: ' █', style: TextStyle(color: t.cursor)),
                ]),
              ),
            ),
            Container(
              color: t.background,
              padding: const EdgeInsets.fromLTRB(8, 0, 8, 8),
              child: Row(children: [
                for (final c in ansi)
                  Expanded(child: Container(height: 8, color: c)),
              ]),
            ),
            // Name.
            Container(
              color: s.surfaceContainerHigh,
              padding: const EdgeInsets.symmetric(horizontal: 10, vertical: 7),
              child: Row(children: [
                Expanded(
                  child: Text(tr(theme.name),
                      style: TextStyle(fontSize: 12, color: s.onSurface, fontWeight: FontWeight.w500)),
                ),
                Icon(theme.isDark ? Icons.dark_mode_outlined : Icons.light_mode_outlined,
                    size: 14, color: s.onSurfaceVariant),
                if (selected) ...[
                  const SizedBox(width: 6),
                  Icon(Icons.check_circle, size: 16, color: s.primary),
                ],
              ]),
            ),
          ],
        ),
      ),
    );
  }
}
