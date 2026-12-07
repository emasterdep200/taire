import 'package:flutter/material.dart';
import 'package:flutter/services.dart';

import '../shortcuts.dart';
import '../state/app_state.dart';

/// The single chat-like input that targets the active pane.
/// Enter sends, Shift+Enter inserts a newline.
class FloatingComposer extends StatefulWidget {
  const FloatingComposer({super.key, required this.state});
  final AppState state;

  @override
  State<FloatingComposer> createState() => _FloatingComposerState();
}

class _FloatingComposerState extends State<FloatingComposer> {
  AppState get state => widget.state;
  TextEditingController get _controller => state.composerController;

  @override
  void initState() {
    super.initState();
    state.composerFocus.onKeyEvent = _onKey;
  }

  @override
  void dispose() {
    state.composerFocus.onKeyEvent = null;
    super.dispose();
  }

  KeyEventResult _onKey(FocusNode node, KeyEvent e) {
    final global = handleGlobalKey(state, e);
    if (global == KeyEventResult.handled) return global;
    if (e is KeyDownEvent &&
        (e.logicalKey == LogicalKeyboardKey.enter ||
            e.logicalKey == LogicalKeyboardKey.numpadEnter) &&
        !HardwareKeyboard.instance.isShiftPressed) {
      _send();
      return KeyEventResult.handled;
    }
    if (e is KeyDownEvent && e.logicalKey == LogicalKeyboardKey.escape) {
      state.activeSession?.focusNode.requestFocus();
      return KeyEventResult.handled;
    }
    return KeyEventResult.ignored;
  }

  void _send() {
    final text = _controller.text;
    if (state.sendToActive(text)) _controller.clear();
  }

  @override
  Widget build(BuildContext context) {
    final scheme = Theme.of(context).colorScheme;
    final ws = state.active;
    final session = state.activeSession;

    return Material(
      elevation: 8,
      color: scheme.surfaceContainerHigh,
      borderRadius: BorderRadius.circular(14),
      child: Padding(
        padding: const EdgeInsets.fromLTRB(10, 6, 6, 6),
        child: Column(
          mainAxisSize: MainAxisSize.min,
          crossAxisAlignment: CrossAxisAlignment.start,
          children: [
            Row(
              children: [
                Icon(Icons.subdirectory_arrow_right, size: 14, color: scheme.primary),
                const SizedBox(width: 4),
                if (session != null)
                  ValueListenableBuilder(
                    valueListenable: session.title,
                    builder: (_, title, _) => Text(
                      '${ws.name} · #${session.id} $title',
                      style: TextStyle(fontSize: 11, color: scheme.primary),
                      overflow: TextOverflow.ellipsis,
                    ),
                  )
                else
                  Text('Sin panel activo', style: TextStyle(fontSize: 11, color: scheme.error)),
                const Spacer(),
                Text('Enter envía · Shift+Enter nueva línea · Esc vuelve al panel',
                    style: TextStyle(fontSize: 10, color: scheme.outline)),
              ],
            ),
            Row(
              crossAxisAlignment: CrossAxisAlignment.end,
              children: [
                Expanded(
                  child: TextField(
                    controller: _controller,
                    focusNode: state.composerFocus,
                    minLines: 1,
                    maxLines: 6,
                    style: const TextStyle(fontFamily: 'monospace', fontSize: 14),
                    decoration: const InputDecoration(
                      isDense: true,
                      border: InputBorder.none,
                      hintText: 'Escribe un comando o prompt para el panel activo…',
                    ),
                  ),
                ),
                IconButton(
                  tooltip: 'Dictar (fase 3: STT offline)',
                  onPressed: null,
                  icon: const Icon(Icons.mic_none),
                ),
                IconButton.filled(
                  tooltip: 'Enviar (Enter)',
                  onPressed: _send,
                  icon: const Icon(Icons.send, size: 18),
                ),
              ],
            ),
          ],
        ),
      ),
    );
  }
}
