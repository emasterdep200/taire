import 'package:flutter/material.dart';
import 'package:flutter/services.dart';

import '../l10n.dart';
import '../fonts.dart';
import '../models/voice.dart';
import '../shortcuts.dart';
import '../state/app_state.dart';
import 'tts_controls.dart';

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
    if (isAltEnter(e)) {
      _insertNewline();
      return KeyEventResult.handled;
    }
    if (e is KeyDownEvent &&
        (e.logicalKey == LogicalKeyboardKey.enter ||
            e.logicalKey == LogicalKeyboardKey.numpadEnter) &&
        !HardwareKeyboard.instance.isShiftPressed) {
      _send();
      return KeyEventResult.handled;
    }
    if ((e is KeyDownEvent || e is KeyRepeatEvent) && _noModifiers()) {
      if (e.logicalKey == LogicalKeyboardKey.arrowUp && _recall(-1)) {
        return KeyEventResult.handled;
      }
      if (e.logicalKey == LogicalKeyboardKey.arrowDown && _recall(1)) {
        return KeyEventResult.handled;
      }
    }
    if (e is KeyDownEvent && e.logicalKey == LogicalKeyboardKey.escape) {
      // (Esc during dictation was already handled as "cancel" by handleGlobalKey.)
      state.activeSession?.focusNode.requestFocus();
      return KeyEventResult.handled;
    }
    return KeyEventResult.ignored;
  }

  void _insertNewline() {
    final v = _controller.value;
    final sel = v.selection.isValid ? v.selection : TextSelection.collapsed(offset: v.text.length);
    _controller.value = v.copyWith(
      text: '${sel.textBefore(v.text)}\n${sel.textAfter(v.text)}',
      selection: TextSelection.collapsed(offset: sel.start + 1),
      composing: TextRange.empty,
    );
  }

  // Position in state.composerHistory while browsing it with Up/Down
  // (== length: not browsing), and the unsent draft to restore at the end.
  int? _histPos;
  String _draft = '';

  bool _noModifiers() {
    final k = HardwareKeyboard.instance;
    return !k.isShiftPressed && !k.isControlPressed && !k.isAltPressed && !k.isMetaPressed;
  }

  /// Up (dir -1) / Down (dir 1) through sent texts, like a shell. In multi-line
  /// text it only kicks in from the first / last line, so the arrows still move
  /// the cursor between lines. Returns false to let the field handle the key.
  bool _recall(int dir) {
    final hist = state.composerHistory;
    final v = _controller.value;
    final sel = v.selection;
    if (sel.isValid) {
      if (!sel.isCollapsed) return false;
      final onFirst = !v.text.substring(0, sel.baseOffset).contains('\n');
      final onLast = !v.text.substring(sel.baseOffset).contains('\n');
      if (dir < 0 && !onFirst || dir > 0 && !onLast) return false;
    }
    var pos = _histPos ?? hist.length;
    // Edited a recalled entry (or the list changed): start over from the draft.
    if (pos > hist.length || pos < hist.length && hist[pos] != v.text) pos = hist.length;
    final next = pos + dir;
    if (next < 0 || next > hist.length) return hist.isNotEmpty; // swallow at the ends
    if (pos == hist.length) _draft = v.text;
    _histPos = next;
    final text = next == hist.length ? _draft : hist[next];
    _controller.value = TextEditingValue(
      text: text,
      selection: TextSelection.collapsed(offset: text.length),
    );
    return true;
  }

  void _send() {
    final text = _controller.text;
    if (!state.sendToActive(text)) return;
    final hist = state.composerHistory;
    if (text.trim().isNotEmpty && (hist.isEmpty || hist.last != text)) {
      hist.add(text);
      if (hist.length > 200) hist.removeAt(0);
    }
    _histPos = null;
    _draft = '';
    _controller.clear();
  }

  @override
  Widget build(BuildContext context) {
    final scheme = Theme.of(context).colorScheme;
    final ws = state.active;
    final session = state.activeSession;
    final stt = state.sttState;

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
                Flexible(
                  child: session != null
                      ? ValueListenableBuilder(
                          valueListenable: session.title,
                          builder: (_, title, _) => Text(
                            '${ws.name} · #${session.id} $title',
                            style: TextStyle(fontSize: 11, color: scheme.primary),
                            overflow: TextOverflow.ellipsis,
                          ),
                        )
                      : Text(tr('Sin panel activo'),
                          style: TextStyle(fontSize: 11, color: scheme.error)),
                ),
                const SizedBox(width: 8),
                if (stt == SttState.idle)
                  Expanded(
                    child: Text(
                      tr('Enter envía · Shift/Alt+Enter nueva línea · Ctrl+Space dictar'),
                      textAlign: TextAlign.right,
                      overflow: TextOverflow.ellipsis,
                      style: TextStyle(fontSize: 10, color: scheme.outline),
                    ),
                  )
                else
                  Expanded(child: _SttStatus(state: state)),
                const SizedBox(width: 6),
                TtsToggle(state: state),
                const SizedBox(width: 4),
                _Chip(
                  label: state.voiceLang.label,
                  tooltip: tr('Idioma del dictado (clic para cambiar)'),
                  onTap: state.cycleVoiceLang,
                ),
                const SizedBox(width: 4),
                _Chip(
                  label: state.voiceAutoSend ? tr('Auto-enviar') : tr('Borrador'),
                  tooltip: state.voiceAutoSend
                      ? tr('El dictado se envía directo al panel')
                      : tr('El dictado queda en el composer para revisarlo'),
                  highlighted: state.voiceAutoSend,
                  onTap: () => state.setVoiceAutoSend(!state.voiceAutoSend),
                ),
              ],
            ),
            if (state.ttsStatus.state != TtsPlayback.idle) TtsNowReading(state: state),
            Row(
              crossAxisAlignment: CrossAxisAlignment.end,
              children: [
                Expanded(
                  child: TextField(
                    controller: _controller,
                    focusNode: state.composerFocus,
                    minLines: 1,
                    maxLines: 6,
                    style: TextStyle(fontFamily: monoFont, fontFamilyFallback: monoFontFallback, fontSize: 14),
                    decoration: InputDecoration(
                      isDense: true,
                      border: InputBorder.none,
                      hintText: tr('Escribe o dicta un comando o prompt para el panel activo…'),
                    ),
                  ),
                ),
                _MicButton(state: state),
                const SizedBox(width: 4),
                IconButton.filled(
                  tooltip: tr('Enviar (Enter)'),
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

class _Chip extends StatelessWidget {
  const _Chip({required this.label, required this.tooltip, required this.onTap, this.highlighted = false});
  final String label;
  final String tooltip;
  final VoidCallback onTap;
  final bool highlighted;

  @override
  Widget build(BuildContext context) {
    final scheme = Theme.of(context).colorScheme;
    return Tooltip(
      message: tooltip,
      child: InkWell(
        borderRadius: BorderRadius.circular(8),
        onTap: onTap,
        child: Container(
          padding: const EdgeInsets.symmetric(horizontal: 7, vertical: 2),
          decoration: BoxDecoration(
            borderRadius: BorderRadius.circular(8),
            color: highlighted ? scheme.tertiaryContainer : null,
            border: Border.all(color: scheme.outlineVariant),
          ),
          child: Text(label,
              style: TextStyle(
                fontSize: 10,
                color: highlighted ? scheme.onTertiaryContainer : scheme.onSurfaceVariant,
              )),
        ),
      ),
    );
  }
}

/// "● Grabando 0:03 ▮▮▮▯▯ · Esc cancela" / "Transcribiendo…"
class _SttStatus extends StatelessWidget {
  const _SttStatus({required this.state});
  final AppState state;

  @override
  Widget build(BuildContext context) {
    final scheme = Theme.of(context).colorScheme;
    if (state.sttState == SttState.transcribing) {
      return Row(
        mainAxisAlignment: MainAxisAlignment.end,
        children: [
          const SizedBox.square(dimension: 10, child: CircularProgressIndicator(strokeWidth: 1.5)),
          const SizedBox(width: 6),
          Text(tr('Transcribiendo… · Esc cancela'),
              style: TextStyle(fontSize: 10, color: scheme.tertiary)),
        ],
      );
    }
    // Levels arrive every ~50 ms, which also ticks the timer.
    return ValueListenableBuilder<double>(
      valueListenable: state.micLevel,
      builder: (context, level, _) {
        final since = state.recordingSince;
        final secs = since == null ? 0 : DateTime.now().difference(since).inSeconds;
        final time = '${secs ~/ 60}:${(secs % 60).toString().padLeft(2, '0')}';
        return Row(
          mainAxisAlignment: MainAxisAlignment.end,
          children: [
            Icon(Icons.fiber_manual_record, size: 10, color: scheme.error),
            const SizedBox(width: 4),
            Text(tr('Grabando {time}', {'time': time}),
                style: TextStyle(fontSize: 10, color: scheme.error, fontFeatures: const [
                  FontFeature.tabularFigures(),
                ])),
            const SizedBox(width: 6),
            SizedBox(
              width: 60,
              height: 4,
              child: LinearProgressIndicator(
                // Speech RMS is mostly 0..0.3; stretch it for visibility.
                value: (level * 4).clamp(0.0, 1.0),
                color: scheme.error,
                backgroundColor: scheme.surfaceContainerHighest,
              ),
            ),
            const SizedBox(width: 6),
            Text(
              state.isPushToTalkHeld ? '· suelta para transcribir' : '· clic/Ctrl+Space para terminar · Esc cancela',
              overflow: TextOverflow.ellipsis,
              style: TextStyle(fontSize: 10, color: scheme.outline),
            ),
          ],
        );
      },
    );
  }
}

class _MicButton extends StatelessWidget {
  const _MicButton({required this.state});
  final AppState state;

  @override
  Widget build(BuildContext context) {
    final scheme = Theme.of(context).colorScheme;
    switch (state.sttState) {
      case SttState.transcribing:
        return const Padding(
          padding: EdgeInsets.all(12),
          child: SizedBox.square(dimension: 18, child: CircularProgressIndicator(strokeWidth: 2)),
        );
      case SttState.recording:
        return ValueListenableBuilder<double>(
          valueListenable: state.micLevel,
          builder: (_, level, _) => Container(
            decoration: BoxDecoration(
              shape: BoxShape.circle,
              boxShadow: [
                BoxShadow(
                  color: scheme.error.withValues(alpha: 0.45),
                  blurRadius: 4 + (level * 60).clamp(0, 14),
                  spreadRadius: (level * 20).clamp(0, 4),
                ),
              ],
            ),
            child: IconButton.filled(
              style: IconButton.styleFrom(backgroundColor: scheme.error),
              tooltip: tr('Terminar y transcribir'),
              onPressed: state.stopDictation,
              icon: Icon(Icons.stop, size: 18, color: scheme.onError),
            ),
          ),
        );
      case SttState.idle:
        final info = state.sttInfo;
        return IconButton(
          tooltip: info.available
              ? tr('Dictar ({model}) · Ctrl+Space: mantener = hablar, tocar = alternar', {'model': info.model ?? 'whisper'})
              : tr('Dictado no disponible: {reason}', {'reason': trReason(info.reason)}),
          onPressed: info.available ? state.startDictation : null,
          icon: const Icon(Icons.mic_none),
        );
    }
  }
}
