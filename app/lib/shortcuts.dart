import 'package:flutter/foundation.dart';
import 'package:flutter/services.dart';
import 'package:flutter/widgets.dart';
import 'package:xterm/xterm.dart' show Terminal;

import 'models/layout.dart';
import 'models/voice.dart';
import 'state/app_state.dart';

/// Terminal-local shortcuts: keep Ctrl+A/Ctrl+V for the shell.
/// On macOS Cmd+C / Cmd+V also copy and paste, as in Terminal.app.
final terminalShortcuts = <ShortcutActivator, Intent>{
  const SingleActivator(LogicalKeyboardKey.keyC, control: true, shift: true):
      CopySelectionTextIntent.copy,
  const SingleActivator(LogicalKeyboardKey.keyV, control: true, shift: true):
      const PasteTextIntent(SelectionChangedCause.keyboard),
  if (defaultTargetPlatform == TargetPlatform.macOS) ...{
    const SingleActivator(LogicalKeyboardKey.keyC, meta: true): CopySelectionTextIntent.copy,
    const SingleActivator(LogicalKeyboardKey.keyV, meta: true):
        const PasteTextIntent(SelectionChangedCause.keyboard),
  },
};

/// App-wide shortcuts. Wired into every focusable surface (terminals, composer,
/// root) so they win before the terminal turns the key into PTY input.
///
///   Ctrl+Shift+H / E   split side-by-side / stacked (Ctrl+Shift+V is paste)
///   Ctrl+Shift+W       close pane
///   Ctrl+Shift+T       new workspace · Ctrl+Shift+R rename it
///   Ctrl+Shift+L       rename the active pane
///   Ctrl+Shift+N       new separate window · Ctrl+Shift+D window magnet
///   Ctrl+Shift+G       put the windows side by side
///   Ctrl+Shift+O       library: open a saved workspace / global space
///   F1 / Ctrl+Shift+I  help
///   Ctrl+1..9          switch workspace
///   Alt+Arrows         move focus between panes
///   Ctrl+Shift+K       focus composer (or back to the pane)
///   Ctrl+Shift+J       show/hide composer
///   Ctrl+Shift+F       history search panel
///   Ctrl+Space         dictate: hold to talk, tap to start/stop
///   Esc                cancel dictation (while recording/transcribing)
///   Ctrl+Shift+S       read aloud on/off
///   Ctrl+Shift+P       pause/resume reading · Ctrl+Shift+M next sentence
///   Ctrl+Shift+X or Esc Esc   stop reading
KeyEventResult handleGlobalKey(AppState state, KeyEvent event) {
  final key = event.logicalKey;
  if (event is KeyUpEvent) {
    if (key == LogicalKeyboardKey.space && state.isPushToTalkHeld) {
      state.pushToTalkUp();
      return KeyEventResult.handled;
    }
    return KeyEventResult.ignored;
  }
  final kb = HardwareKeyboard.instance;
  final ctrl = kb.isControlPressed, shift = kb.isShiftPressed, alt = kb.isAltPressed;
  final repeat = event is KeyRepeatEvent;

  if (ctrl && !shift && !alt && key == LogicalKeyboardKey.space) {
    if (!repeat) state.pushToTalkDown();
    return KeyEventResult.handled;
  }
  if (key == LogicalKeyboardKey.escape && state.sttState != SttState.idle) {
    state.cancelDictation();
    return KeyEventResult.handled;
  }
  if (key == LogicalKeyboardKey.escape && !repeat && state.ttsStatus.state != TtsPlayback.idle) {
    // Double Esc stops reading; a single Esc still reaches the app (vim, etc.).
    final now = DateTime.now();
    final prev = _lastEsc;
    _lastEsc = now;
    if (prev != null && now.difference(prev) < const Duration(milliseconds: 400)) {
      _lastEsc = null;
      state.ttsStopAll();
      return KeyEventResult.handled;
    }
  }

  if (ctrl && shift && !alt) {
    if (repeat) return KeyEventResult.handled;
    final action = switch (key) {
      LogicalKeyboardKey.keyH => () => state.split(SplitAxis.horizontal),
      LogicalKeyboardKey.keyE => () => state.split(SplitAxis.vertical),
      LogicalKeyboardKey.keyW => state.closeActivePane,
      LogicalKeyboardKey.keyT => state.newWorkspace,
      LogicalKeyboardKey.keyR => state.startRenameWorkspace,
      LogicalKeyboardKey.keyL => state.startRenamePane,
      LogicalKeyboardKey.keyO => state.requestLibrary,
      LogicalKeyboardKey.keyI => state.requestHelp,
      LogicalKeyboardKey.keyK => () {
          if (state.composerFocus.hasFocus) {
            state.activeSession?.focusNode.requestFocus();
          } else {
            state.focusComposer();
          }
        },
      LogicalKeyboardKey.keyJ => state.toggleComposer,
      LogicalKeyboardKey.keyF => state.toggleHistory,
      LogicalKeyboardKey.keyS => state.toggleTts,
      LogicalKeyboardKey.keyX => state.ttsStopAll,
      LogicalKeyboardKey.keyM => state.ttsSkip,
      LogicalKeyboardKey.keyN => state.newWindow,
      LogicalKeyboardKey.keyD => state.toggleMagnet,
      LogicalKeyboardKey.keyG => state.joinWindows,
      LogicalKeyboardKey.keyP => state.ttsTogglePause,
      _ => null,
    };
    if (action != null) {
      action();
      return KeyEventResult.handled;
    }
  }

  if (key == LogicalKeyboardKey.f1 && !ctrl && !shift && !alt) {
    if (!repeat) state.requestHelp();
    return KeyEventResult.handled;
  }

  if (ctrl && !shift && !alt) {
    final digit = _digit(key);
    if (digit != null) {
      if (!repeat) state.switchWorkspace(digit - 1);
      return KeyEventResult.handled;
    }
  }

  if (alt && !ctrl && !shift) {
    final dir = switch (key) {
      LogicalKeyboardKey.arrowLeft => AxisDirection.left,
      LogicalKeyboardKey.arrowRight => AxisDirection.right,
      LogicalKeyboardKey.arrowUp => AxisDirection.up,
      LogicalKeyboardKey.arrowDown => AxisDirection.down,
      _ => null,
    };
    if (dir != null) {
      state.moveFocus(dir);
      return KeyEventResult.handled;
    }
  }
  return KeyEventResult.ignored;
}

DateTime? _lastEsc;

bool _isEnter(LogicalKeyboardKey key) =>
    key == LogicalKeyboardKey.enter || key == LogicalKeyboardKey.numpadEnter;

/// Alt/Ctrl (any mix, not Cmd) + Enter: the "insert a newline" chord.
bool isNewlineChord(KeyEvent event) {
  if (event is KeyUpEvent || !_isEnter(event.logicalKey)) return false;
  final kb = HardwareKeyboard.instance;
  return (kb.isAltPressed || kb.isControlPressed) && !kb.isMetaPressed;
}

/// Key handler for terminal panes: app shortcuts first, then Alt/Ctrl+Enter
/// as Meta+Enter (ESC CR), which CLIs (Claude Code, zsh, …) read as "newline".
/// xterm's keytab would otherwise send a plain CR, i.e. submit.
KeyEventResult handleTerminalKey(AppState state, Terminal terminal, KeyEvent event) {
  final global = handleGlobalKey(state, event);
  if (global == KeyEventResult.handled) return global;
  if (isNewlineChord(event)) {
    terminal.onOutput?.call('\x1b\r');
    return KeyEventResult.handled;
  }
  return KeyEventResult.ignored;
}

int? _digit(LogicalKeyboardKey key) {
  const keys = [
    LogicalKeyboardKey.digit1, LogicalKeyboardKey.digit2, LogicalKeyboardKey.digit3,
    LogicalKeyboardKey.digit4, LogicalKeyboardKey.digit5, LogicalKeyboardKey.digit6,
    LogicalKeyboardKey.digit7, LogicalKeyboardKey.digit8, LogicalKeyboardKey.digit9,
  ];
  final i = keys.indexOf(key);
  return i < 0 ? null : i + 1;
}
