import 'package:flutter/material.dart';
import 'package:xterm/xterm.dart';

import '../models/voice.dart';
import '../shortcuts.dart';
import '../state/app_state.dart';

const _termStyle = TerminalStyle(
  fontSize: 14,
  fontFamily: 'monospace',
  fontFamilyFallback: [
    'JetBrains Mono', 'DejaVu Sans Mono', 'Noto Sans Mono', 'Cascadia Mono', 'Consolas',
    'Liberation Mono', 'Noto Color Emoji',
  ],
);

class TerminalPane extends StatelessWidget {
  const TerminalPane({super.key, required this.state, required this.session, required this.active});

  final AppState state;
  final PaneSession session;
  final bool active;

  @override
  Widget build(BuildContext context) {
    final scheme = Theme.of(context).colorScheme;
    return Listener(
      onPointerDown: (_) => state.focusPane(session.id),
      child: DecoratedBox(
        decoration: BoxDecoration(
          border: Border.all(
            color: active ? scheme.primary : scheme.outlineVariant.withValues(alpha: 0.4),
            width: active ? 1.5 : 1,
          ),
        ),
        child: Column(
          crossAxisAlignment: CrossAxisAlignment.stretch,
          children: [
            _Header(state: state, session: session, active: active),
            Expanded(
              child: TerminalView(
                session.terminal,
                focusNode: session.focusNode,
                textStyle: _termStyle,
                padding: const EdgeInsets.all(4),
                shortcuts: terminalShortcuts,
                hardwareKeyboardOnly: true,
                onKeyEvent: (_, e) => handleGlobalKey(state, e),
              ),
            ),
          ],
        ),
      ),
    );
  }
}

class _Header extends StatelessWidget {
  const _Header({required this.state, required this.session, required this.active});

  final AppState state;
  final PaneSession session;
  final bool active;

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
            child: ValueListenableBuilder(
              valueListenable: session.title,
              builder: (_, t, _) => Text(t,
                  maxLines: 1,
                  overflow: TextOverflow.ellipsis,
                  style: TextStyle(fontSize: 11, color: scheme.onSurfaceVariant)),
            ),
          ),
          if (state.ttsOn) ...[
            Tooltip(
              message: session.ttsEnabled
                  ? 'Leer este panel en voz alta (clic para silenciarlo)'
                  : 'Panel silenciado (clic para leerlo)',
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
          InkWell(
            onTap: () => state.daemon.close(session.id).catchError((_) {}),
            child: Icon(Icons.close, size: 14, color: scheme.onSurfaceVariant),
          ),
        ],
      ),
    );
  }
}
