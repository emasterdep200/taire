import 'package:flutter/gestures.dart';
import 'package:flutter/material.dart';
import 'package:flutter/services.dart';
import 'package:xterm/xterm.dart';

import '../l10n.dart';
import '../fonts.dart';
import '../models/voice.dart';
import '../services/wheel_mouse_handler.dart';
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
            Expanded(child: _TerminalBody(state: state, session: session)),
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

/// The terminal plus its selection menu: releasing a new selection shows a
/// small toolbar (copy / read aloud); right-click opens a context menu.
class _TerminalBody extends StatefulWidget {
  const _TerminalBody({required this.state, required this.session});

  final AppState state;
  final PaneSession session;

  @override
  State<_TerminalBody> createState() => _TerminalBodyState();
}

class _TerminalBodyState extends State<_TerminalBody> {
  TerminalController get _ctrl => widget.session.controller;
  Terminal get _term => widget.session.terminal;

  final _wheel = WheelSteps();

  /// Where the toolbar sits (local to this widget), or null when hidden.
  Offset? _menuAt;
  BufferRange? _selectionAtPress;

  @override
  void initState() {
    super.initState();
    _ctrl.addListener(_onSelection);
  }

  @override
  void didUpdateWidget(_TerminalBody old) {
    super.didUpdateWidget(old);
    if (old.session != widget.session) {
      old.session.controller.removeListener(_onSelection);
      _ctrl.addListener(_onSelection);
      _menuAt = null;
    }
  }

  @override
  void dispose() {
    _ctrl.removeListener(_onSelection);
    super.dispose();
  }

  void _onSelection() {
    if (_ctrl.selection == null && _menuAt != null) setState(() => _menuAt = null);
  }

  String? get _selectedText {
    final sel = _ctrl.selection;
    if (sel == null) return null;
    final text = _term.buffer.getText(sel).trimRight();
    return text.trim().isEmpty ? null : text;
  }

  void _panZoomStart(PointerPanZoomStartEvent e) {
    widget.session.pointerGlobal = e.position;
    _wheel.start();
  }

  void _panZoomUpdate(PointerPanZoomUpdateEvent e) =>
      _sendWheel(e.position, (lineHeight) => _wheel.update(e.pan.dy, lineHeight));

  void _pointerSignal(PointerSignalEvent e) {
    widget.session.pointerGlobal = e.position;
    if (e is! PointerScrollEvent) return;
    _sendWheel(e.position, (lineHeight) => _wheel.addWheel(e.scrollDelta.dy, lineHeight));
  }

  /// Sends wheel steps to a full-screen app. Outside the alternate screen
  /// xterm's own Scrollable moves the scrollback.
  void _sendWheel(Offset global, int Function(double lineHeight) stepsFor) {
    final view = widget.session.terminalKey.currentState;
    if (!_term.isUsingAltBuffer || view == null || !view.mounted) return;
    final render = view.renderTerminal;
    final steps = stepsFor(render.lineHeight);
    if (steps == 0) return;
    final at = render.getCellOffset(render.globalToLocal(global));
    for (var i = 0; i < steps.abs(); i++) {
      WheelSteps.send(_term, up: steps > 0, at: at);
    }
  }

  void _pointerDown(PointerDownEvent e) {
    widget.session.pointerGlobal = e.position;
    _selectionAtPress = _ctrl.selection;
    if (_menuAt != null) setState(() => _menuAt = null);
  }

  void _pointerUp(PointerUpEvent e) {
    final sel = _ctrl.selection;
    if (sel == null || sel == _selectionAtPress || _selectedText == null) return;
    setState(() => _menuAt = e.localPosition);
  }

  Future<void> _copy() async {
    final text = _selectedText;
    if (text == null) return;
    await Clipboard.setData(ClipboardData(text: text));
    _ctrl.clearSelection();
    widget.session.focusNode.requestFocus();
  }

  void _readAloud() {
    final text = _selectedText;
    if (text == null) return;
    widget.state.ttsReplay(text);
    setState(() => _menuAt = null);
    widget.session.focusNode.requestFocus();
  }

  Future<void> _paste() async {
    final text = (await Clipboard.getData(Clipboard.kTextPlain))?.text;
    if (text == null || text.isEmpty) return;
    _term.paste(text);
    _ctrl.clearSelection();
    widget.session.focusNode.requestFocus();
  }

  void _selectAll() {
    final buf = _term.buffer;
    _ctrl.setSelection(buf.createAnchor(0, 0), buf.createAnchor(_term.viewWidth, buf.height - 1));
  }

  Future<void> _contextMenu(TapUpDetails d) async {
    setState(() => _menuAt = null);
    final hasSel = _selectedText != null;
    final pos = d.globalPosition;
    final choice = await showMenu<VoidCallback>(
      context: context,
      position: RelativeRect.fromLTRB(pos.dx, pos.dy, pos.dx, pos.dy),
      items: [
        PopupMenuItem(enabled: hasSel, value: _copy, child: _MenuRow(Icons.copy, tr('Copiar'), 'Ctrl+Shift+C')),
        PopupMenuItem(value: _paste, child: _MenuRow(Icons.paste, tr('Pegar'), 'Ctrl+Shift+V')),
        PopupMenuItem(
            enabled: hasSel, value: _readAloud, child: _MenuRow(Icons.record_voice_over, tr('Leer en voz alta'))),
        const PopupMenuDivider(),
        PopupMenuItem(value: _selectAll, child: _MenuRow(Icons.select_all, tr('Seleccionar todo'))),
      ],
    );
    choice?.call();
  }

  @override
  Widget build(BuildContext context) {
    final session = widget.session;
    return LayoutBuilder(builder: (context, box) {
      return Stack(
        children: [
          Positioned.fill(
            // Tracks the pointer so wheel events reach full-screen apps at the right cell.
            child: Listener(
              onPointerDown: _pointerDown,
              onPointerUp: _pointerUp,
              onPointerHover: (e) => session.pointerGlobal = e.position,
              onPointerMove: (e) => session.pointerGlobal = e.position,
              onPointerSignal: _pointerSignal,
              onPointerPanZoomStart: _panZoomStart,
              onPointerPanZoomUpdate: _panZoomUpdate,
              child: ScrollConfiguration(
                behavior: TerminalScrollBehavior(session.terminal),
                child: TerminalView(
                  session.terminal,
                  key: session.terminalKey,
                  controller: session.controller,
                  focusNode: session.focusNode,
                  textStyle: _termStyle,
                  theme: Theme.of(context).extension<TerminalColors>()?.theme ??
                      TerminalThemes.defaultTheme,
                  padding: const EdgeInsets.all(4),
                  shortcuts: terminalShortcuts,
                  // Go through the OS text input so dead keys (US International:
                  // ' then space → ', ' then a → á) and IMEs compose; raw key
                  // events alone carry no character for a dead key.
                  hardwareKeyboardOnly: false,
                  onKeyEvent: (_, e) => handleTerminalKey(widget.state, _term, e),
                  onSecondaryTapUp: (d, _) => _contextMenu(d),
                ),
              ),
            ),
          ),
          if (_menuAt case final at?)
            Positioned(
              // Above the pointer when there is room, else below; kept inside the pane.
              left: (at.dx - _toolbarWidth / 2).clamp(4, (box.maxWidth - _toolbarWidth - 4).clamp(4, double.infinity)),
              top: at.dy > 52 ? at.dy - 46 : at.dy + 14,
              child: _SelectionToolbar(onCopy: _copy, onReadAloud: _readAloud),
            ),
        ],
      );
    });
  }
}

const _toolbarWidth = 290.0;

class _SelectionToolbar extends StatelessWidget {
  const _SelectionToolbar({required this.onCopy, required this.onReadAloud});

  final VoidCallback onCopy;
  final VoidCallback onReadAloud;

  @override
  Widget build(BuildContext context) {
    final scheme = Theme.of(context).colorScheme;
    final style = TextButton.styleFrom(
      foregroundColor: scheme.onSurface,
      visualDensity: VisualDensity.compact,
      padding: const EdgeInsets.symmetric(horizontal: 10),
    );
    return Material(
      elevation: 6,
      color: scheme.surfaceContainerHighest,
      borderRadius: BorderRadius.circular(8),
      child: SizedBox(
        width: _toolbarWidth,
        height: 36,
        child: Row(
          mainAxisAlignment: MainAxisAlignment.spaceEvenly,
          children: [
            TextButton.icon(
                style: style, onPressed: onCopy, icon: const Icon(Icons.copy, size: 16), label: Text(tr('Copiar'))),
            Container(width: 1, height: 20, color: scheme.outlineVariant),
            TextButton.icon(
                style: style,
                onPressed: onReadAloud,
                icon: const Icon(Icons.record_voice_over, size: 16),
                label: Text(tr('Leer en voz alta'))),
          ],
        ),
      ),
    );
  }
}

class _MenuRow extends StatelessWidget {
  const _MenuRow(this.icon, this.label, [this.shortcut]);

  final IconData icon;
  final String label;
  final String? shortcut;

  @override
  Widget build(BuildContext context) {
    final muted = Theme.of(context).colorScheme.onSurfaceVariant;
    return Row(
      children: [
        Icon(icon, size: 18),
        const SizedBox(width: 12),
        Expanded(child: Text(label)),
        if (shortcut != null) ...[
          const SizedBox(width: 24),
          Text(shortcut!, style: TextStyle(fontSize: 12, color: muted)),
        ],
      ],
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
