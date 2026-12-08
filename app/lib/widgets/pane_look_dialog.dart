import 'package:flutter/material.dart';
import 'package:flutter/services.dart';

import '../l10n.dart';
import '../state/app_state.dart';
import '../theme/themes.dart';

/// Border colors offered as swatches (any other can be typed as hex).
const paneBorderColors = <Color>[
  Color(0xFFE53935), // rojo
  Color(0xFFFB8C00), // naranja
  Color(0xFFFDD835), // amarillo
  Color(0xFF43A047), // verde
  Color(0xFF00ACC1), // cian
  Color(0xFF1E88E5), // azul
  Color(0xFF5E35B1), // índigo
  Color(0xFF8E24AA), // morado
  Color(0xFFD81B60), // rosa
  Color(0xFF6D4C41), // marrón
  Color(0xFF9E9E9E), // gris
  Color(0xFFFFFFFF), // blanco
];

/// Per-pane look: its own theme and an optional colored border. Changes apply
/// as they are picked and are saved with the session, workspaces and global spaces.
Future<void> showPaneLookDialog(BuildContext context, AppState state, PaneSession session) =>
    showDialog<void>(
      context: context,
      barrierColor: Colors.black12, // the pane behind is the live preview
      builder: (_) => _PaneLookDialog(state: state, session: session),
    );

class _PaneLookDialog extends StatelessWidget {
  const _PaneLookDialog({required this.state, required this.session});
  final AppState state;
  final PaneSession session;

  void _set({required String? theme, required Color? border}) =>
      state.setPaneLook(session.id, themeId: theme, border: border);

  @override
  Widget build(BuildContext context) {
    return ListenableBuilder(
      listenable: state,
      builder: (context, _) {
        final scheme = Theme.of(context).colorScheme;
        final theme = session.themeId;
        final border = session.borderColor;
        final label = session.name.value ?? session.title.value;
        TextStyle section() => TextStyle(
            fontSize: 11, letterSpacing: 1.2, fontWeight: FontWeight.w600, color: scheme.outline);

        return Dialog(
          child: SizedBox(
            width: 640,
            height: 580,
            child: Column(
              crossAxisAlignment: CrossAxisAlignment.stretch,
              children: [
                Padding(
                  padding: const EdgeInsets.fromLTRB(20, 16, 12, 0),
                  child: Row(children: [
                    Icon(Icons.palette_outlined, color: scheme.primary),
                    const SizedBox(width: 10),
                    Expanded(
                      child: Text(tr('Apariencia del panel #{id} · {label}', {'id': session.id, 'label': label}),
                          overflow: TextOverflow.ellipsis,
                          style: Theme.of(context).textTheme.titleMedium),
                    ),
                    IconButton(
                        onPressed: () => Navigator.pop(context), icon: const Icon(Icons.close)),
                  ]),
                ),
                Expanded(
                  child: ListView(
                    padding: const EdgeInsets.fromLTRB(20, 8, 20, 12),
                    children: [
                      Text(tr('TEMA DEL PANEL'), style: section()),
                      const SizedBox(height: 4),
                      Text(tr('Colores de la cabecera y de la terminal de este panel.'),
                          style: TextStyle(fontSize: 12, color: scheme.onSurfaceVariant)),
                      const SizedBox(height: 10),
                      Wrap(
                        spacing: 8,
                        runSpacing: 8,
                        children: [
                          _ThemeTile(
                            theme: currentTheme.value,
                            label: tr('General'),
                            subtitle: tr('el de la app'),
                            selected: theme == null,
                            onTap: () => _set(theme: null, border: border),
                          ),
                          for (final t in appThemes)
                            _ThemeTile(
                              theme: t,
                              label: tr(t.name),
                              selected: theme == t.id,
                              onTap: () => _set(theme: t.id, border: border),
                            ),
                        ],
                      ),
                      const SizedBox(height: 20),
                      Text(tr('BORDE'), style: section()),
                      const SizedBox(height: 4),
                      Text(tr('Un borde de color para distinguir el panel. Por defecto no tiene.'),
                          style: TextStyle(fontSize: 12, color: scheme.onSurfaceVariant)),
                      const SizedBox(height: 10),
                      Wrap(
                        spacing: 8,
                        runSpacing: 8,
                        crossAxisAlignment: WrapCrossAlignment.center,
                        children: [
                          _Swatch(
                            color: null,
                            selected: border == null,
                            onTap: () => _set(theme: theme, border: null),
                          ),
                          for (final c in paneBorderColors)
                            _Swatch(
                              color: c,
                              selected: border?.toARGB32() == c.toARGB32(),
                              onTap: () => _set(theme: theme, border: c),
                            ),
                          _HexField(
                            key: ValueKey(border?.toARGB32()),
                            color: border,
                            onColor: (c) => _set(theme: theme, border: c),
                          ),
                        ],
                      ),
                    ],
                  ),
                ),
                Padding(
                  padding: const EdgeInsets.fromLTRB(20, 0, 16, 14),
                  child: Row(children: [
                    Expanded(
                      child: Text(tr('Se guarda con la sesión, los workspaces y los global spaces.'),
                          style: TextStyle(fontSize: 11, color: scheme.outline)),
                    ),
                    TextButton(
                      onPressed: theme == null && border == null
                          ? null
                          : () => _set(theme: null, border: null),
                      child: Text(tr('Restablecer')),
                    ),
                    const SizedBox(width: 8),
                    FilledButton(onPressed: () => Navigator.pop(context), child: Text(tr('Listo'))),
                  ]),
                ),
              ],
            ),
          ),
        );
      },
    );
  }
}

/// A small theme sample: terminal background with a prompt and ANSI dots.
class _ThemeTile extends StatelessWidget {
  const _ThemeTile({
    required this.theme,
    required this.label,
    required this.selected,
    required this.onTap,
    this.subtitle,
  });

  final AppTheme theme;
  final String label;
  final String? subtitle;
  final bool selected;
  final VoidCallback onTap;

  @override
  Widget build(BuildContext context) {
    final t = theme.terminal;
    final current = Theme.of(context).colorScheme;
    return InkWell(
      onTap: onTap,
      borderRadius: BorderRadius.circular(8),
      child: Container(
        width: 140,
        decoration: BoxDecoration(
          borderRadius: BorderRadius.circular(8),
          border: Border.all(
            color: selected ? current.primary : current.outlineVariant,
            width: selected ? 2.5 : 1,
          ),
        ),
        clipBehavior: Clip.antiAlias,
        child: Column(
          crossAxisAlignment: CrossAxisAlignment.stretch,
          children: [
            Container(height: 6, color: theme.scheme.primary),
            Container(
              color: t.background,
              padding: const EdgeInsets.fromLTRB(8, 6, 8, 6),
              child: Row(children: [
                Text('\$ ', style: TextStyle(fontSize: 11, color: t.foreground)),
                for (final c in [t.red, t.green, t.yellow, t.blue, t.magenta, t.cyan])
                  Container(
                    width: 8,
                    height: 8,
                    margin: const EdgeInsets.only(right: 3),
                    decoration: BoxDecoration(color: c, shape: BoxShape.circle),
                  ),
              ]),
            ),
            Container(
              color: theme.scheme.surfaceContainerHigh,
              padding: const EdgeInsets.symmetric(horizontal: 8, vertical: 5),
              child: Row(children: [
                Expanded(
                  child: Text.rich(
                    TextSpan(children: [
                      TextSpan(text: label),
                      if (subtitle != null)
                        TextSpan(
                            text: '  $subtitle',
                            style: TextStyle(color: theme.scheme.onSurfaceVariant)),
                    ]),
                    maxLines: 1,
                    overflow: TextOverflow.ellipsis,
                    style: TextStyle(fontSize: 11, color: theme.scheme.onSurface),
                  ),
                ),
                if (selected) Icon(Icons.check_circle, size: 14, color: current.primary),
              ]),
            ),
          ],
        ),
      ),
    );
  }
}

/// A border color choice; [color] null is "no border".
class _Swatch extends StatelessWidget {
  const _Swatch({required this.color, required this.selected, required this.onTap});
  final Color? color;
  final bool selected;
  final VoidCallback onTap;

  @override
  Widget build(BuildContext context) {
    final scheme = Theme.of(context).colorScheme;
    return Tooltip(
      message: color == null ? tr('Sin borde') : _hex(color!),
      child: InkWell(
        onTap: onTap,
        customBorder: const CircleBorder(),
        child: Container(
          width: 30,
          height: 30,
          decoration: BoxDecoration(
            color: color,
            shape: BoxShape.circle,
            border: Border.all(
              color: selected ? scheme.primary : scheme.outlineVariant,
              width: selected ? 3 : 1,
            ),
          ),
          child: color == null
              ? Icon(Icons.block, size: 16, color: scheme.onSurfaceVariant)
              : selected
                  ? Icon(Icons.check,
                      size: 16,
                      color: ThemeData.estimateBrightnessForColor(color!) == Brightness.dark
                          ? Colors.white
                          : Colors.black)
                  : null,
        ),
      ),
    );
  }
}

String _hex(Color c) =>
    '#${(c.toARGB32() & 0xFFFFFF).toRadixString(16).padLeft(6, '0').toUpperCase()}';

/// Any border color as #RRGGBB.
class _HexField extends StatefulWidget {
  const _HexField({super.key, required this.color, required this.onColor});
  final Color? color;
  final ValueChanged<Color> onColor;

  @override
  State<_HexField> createState() => _HexFieldState();
}

class _HexFieldState extends State<_HexField> {
  late final _ctrl =
      TextEditingController(text: widget.color == null ? '' : _hex(widget.color!).substring(1));

  @override
  void dispose() {
    _ctrl.dispose();
    super.dispose();
  }

  void _apply(String v) {
    final hex = v.replaceAll('#', '').trim();
    if (hex.length != 6) return;
    final n = int.tryParse(hex, radix: 16);
    if (n != null) widget.onColor(Color(0xFF000000 | n));
  }

  @override
  Widget build(BuildContext context) => SizedBox(
        width: 110,
        child: TextField(
          controller: _ctrl,
          maxLength: 6,
          inputFormatters: [FilteringTextInputFormatter.allow(RegExp('[0-9a-fA-F]'))],
          style: const TextStyle(fontSize: 13),
          decoration: const InputDecoration(
            isDense: true,
            counterText: '',
            prefixText: '#',
            hintText: 'RRGGBB',
            border: OutlineInputBorder(),
          ),
          onChanged: _apply,
          onSubmitted: _apply,
        ),
      );
}
