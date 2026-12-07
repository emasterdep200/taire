import 'package:flutter/material.dart';
import 'package:xterm/xterm.dart';

import '../l10n.dart';
import '../fonts.dart';
import '../models/voice.dart';
import '../shortcuts.dart';
import '../state/app_state.dart';
import '../theme/themes.dart';
import 'inline_name_editor.dart';
import 'pane_look_dialog.dart';

final _termStyle = TerminalStyle(
  fontSize: 14,
  fontFamily: monoFont,
  fontFamilyFallback: monoFontFallback,
);

class TerminalPane extends StatelessWidget {
  const TerminalPane({super.key, required this.state, required this.session, required this.active});

  final AppState state;
  final PaneSession session;
  final bool active;

  @override
  Widget build(BuildContext context) {
    final own = session.themeId;
    final pane = Builder(builder: _build);
    // A pane with its own theme gets it for both its header and its terminal.
    return own == null ? pane : Theme(data: themeById(own).data, child: pane);
  }

  Widget _build(BuildContext context) {
    final scheme = Theme.of(context).colorScheme;
    final custom = session.borderColor;
    return Listener(
      onPointerDown: (_) => state.focusPane(session.id),
      child: DecoratedBox(
        // Painted over the pane: behind it, the header and terminal hide the border.
        position: DecorationPosition.foreground,
        decoration: BoxDecoration(
          border: Border.all(
            color: custom ??
                (active ? scheme.primary : scheme.outlineVariant.withValues(alpha: 0.4)),
            width: custom != null ? (active ? 3 : 2) : (active ? 1.5 : 1),
          ),
        ),
        child: Column(
          crossAxisAlignment: CrossAxisAlignment.stretch,
          children: [
            _Header(state: state, session: session, active: active),
            Expanded(
              // Tracks the pointer so wheel events reach full-screen apps at the right cell.
              child: Listener(
                onPointerHover: (e) => session.pointerGlobal = e.position,
                onPointerMove: (e) => session.pointerGlobal = e.position,
                onPointerSignal: (e) => session.pointerGlobal = e.position,
                onPointerPanZoomStart: (e) => session.pointerGlobal = e.position,
                child: TerminalView(
                  session.terminal,
                  key: session.terminalKey,
                  focusNode: session.focusNode,
                  textStyle: _termStyle,
                  theme: Theme.of(context).extension<TerminalColors>()?.theme ??
                      TerminalThemes.defaultTheme,
                  padding: const EdgeInsets.all(4),
                  shortcuts: terminalShortcuts,
                  hardwareKeyboardOnly: true,
                  onKeyEvent: (_, e) => handleGlobalKey(state, e),
                ),
              ),
            ),
          ],
        ),
      ),
    );
  }
}

/// The user's name for the pane (bold) and, beside it, the terminal title.
class _Title extends StatelessWidget {
  const _Title({required this.session});
  final PaneSession session;

  @override
  Widget build(BuildContext context) {
    final scheme = Theme.of(context).colorScheme;
    return ListenableBuilder(
      listenable: Listenable.merge([session.name, session.title]),
      builder: (_, _) {
        final name = session.name.value;
        final title = session.title.value;
        return Text.rich(
          TextSpan(children: [
            if (name != null)
              TextSpan(
                  text: name,
                  style: TextStyle(color: scheme.onSurface, fontWeight: FontWeight.w600)),
            if (name != null) const TextSpan(text: '  ·  '),
            TextSpan(text: title),
          ]),
          maxLines: 1,
          overflow: TextOverflow.ellipsis,
          style: TextStyle(fontSize: 11, color: scheme.onSurfaceVariant),
        );
      },
    );
  }
}

class _Header extends StatelessWidget {
  const _Header({required this.state, required this.session, required this.active});

  final AppState state;
  final PaneSession session;
  final bool active;

  Future<void> _menu(BuildContext context, Offset at) async {
    final choice = await showMenu<String>(
      context: context,
      position: RelativeRect.fromLTRB(at.dx, at.dy, at.dx, at.dy),
      items: [
        PopupMenuItem(value: 'rename', child: Text(tr('Renombrar panel'))),
        PopupMenuItem(value: 'look', child: Text(tr('Apariencia del panel…'))),
        if (session.name.value != null)
          PopupMenuItem(value: 'clear', child: Text(tr('Quitar nombre'))),
        PopupMenuItem(value: 'close', child: Text(tr('Cerrar panel'))),
      ],
    );
    switch (choice) {
      case 'rename':
        state.startRenamePane(session.id);
      case 'clear':
        state.startRenamePane(session.id);
        state.finishRenamePane('');
      case 'look':
        if (context.mounted) showPaneLookDialog(context, state, session);
      case 'close':
        state.daemon.close(session.id).catchError((_) {});
    }
  }

  @override
  Widget build(BuildContext context) {
    final scheme = Theme.of(context).colorScheme;
    final fg = active ? scheme.primary : scheme.onSurfaceVariant;
    return Container(
      height: 22,
      color: active ? scheme.primary.withValues(alpha: 0.10) : scheme.surfaceContainerHigh,
      padding: const EdgeInsets.symmetric(horizontal: 6),
      child: Row(
        children: [
          Text('#${session.id}',
              style: TextStyle(fontSize: 11, color: fg, fontWeight: FontWeight.w600)),
          const SizedBox(width: 6),
          Expanded(
            child: state.renamingPane == session.id
                ? Align(
                    alignment: Alignment.centerLeft,
                    child: InlineNameEditor(
                      initial: session.name.value ?? '',
                      hint: session.title.value,
                      width: 200,
                      onDone: state.finishRenamePane,
                    ),
                  )
                : GestureDetector(
                    behavior: HitTestBehavior.opaque,
                    onDoubleTap: () => state.startRenamePane(session.id),
                    onSecondaryTapUp: (d) => _menu(context, d.globalPosition),
                    child: Tooltip(
                      message: tr('Doble clic o Ctrl+Shift+L para renombrar el panel'),
                      waitDuration: const Duration(milliseconds: 800),
                      child: _Title(session: session),
                    ),
                  ),
          ),
          if (state.ttsOn) ...[
            Tooltip(
              message: session.ttsEnabled
                  ? tr('Leer este panel en voz alta (clic para silenciarlo)')
                  : tr('Panel silenciado (clic para leerlo)'),
              child: InkWell(
                onTap: () => state.togglePaneTts(session.id),
                child: Icon(
                  !session.ttsEnabled
                      ? Icons.volume_off
                      : state.ttsStatus.paneId == session.id && state.ttsStatus.state != TtsPlayback.idle
                          ? Icons.record_voice_over
                          : session.reader.active
                              ? Icons.volume_up
                              : Icons.volume_mute,
                  size: 14,
                  color: state.ttsStatus.paneId == session.id && state.ttsStatus.state != TtsPlayback.idle
                      ? scheme.tertiary
                      : scheme.onSurfaceVariant,
                ),
              ),
            ),
            const SizedBox(width: 6),
          ],
          Tooltip(
            message: tr('Apariencia del panel (tema y borde)'),
            child: InkWell(
              onTap: () => showPaneLookDialog(context, state, session),
              child: Icon(
                session.themeId != null || session.borderColor != null
                    ? Icons.palette
                    : Icons.palette_outlined,
                size: 14,
                color: session.borderColor ?? scheme.onSurfaceVariant,
              ),
            ),
          ),
          const SizedBox(width: 6),
          InkWell(
            onTap: () => state.daemon.close(session.id).catchError((_) {}),
            child: Icon(Icons.close, size: 14, color: scheme.onSurfaceVariant),
          ),
        ],
      ),
    );
  }
}
