import 'package:flutter/services.dart';
import 'package:flutter/widgets.dart';

import 'models/layout.dart';
import 'state/app_state.dart';

/// Terminal-local shortcuts: keep Ctrl+A/Ctrl+V for the shell.
final terminalShortcuts = <ShortcutActivator, Intent>{
  const SingleActivator(LogicalKeyboardKey.keyC, control: true, shift: true):
      CopySelectionTextIntent.copy,
  const SingleActivator(LogicalKeyboardKey.keyV, control: true, shift: true):
      const PasteTextIntent(SelectionChangedCause.keyboard),
};

/// App-wide shortcuts. Wired into every focusable surface (terminals, composer,
/// root) so they win before the terminal turns the key into PTY input.
///
///   Ctrl+Shift+H / E   split side-by-side / stacked (Ctrl+Shift+V is paste)
///   Ctrl+Shift+W       close pane
///   Ctrl+Shift+T       new workspace
///   Ctrl+1..9          switch workspace
///   Alt+Arrows         move focus between panes
///   Ctrl+Shift+K       focus composer (or back to the pane)
///   Ctrl+Shift+J       show/hide composer
///   Ctrl+Shift+F       history search panel
KeyEventResult handleGlobalKey(AppState state, KeyEvent event) {
  if (event is KeyUpEvent) return KeyEventResult.ignored;
  final kb = HardwareKeyboard.instance;
  final key = event.logicalKey;
  final ctrl = kb.isControlPressed, shift = kb.isShiftPressed, alt = kb.isAltPressed;
  final repeat = event is KeyRepeatEvent;

  if (ctrl && shift && !alt) {
    if (repeat) return KeyEventResult.handled;
    final action = switch (key) {
      LogicalKeyboardKey.keyH => () => state.split(SplitAxis.horizontal),
      LogicalKeyboardKey.keyE => () => state.split(SplitAxis.vertical),
      LogicalKeyboardKey.keyW => state.closeActivePane,
      LogicalKeyboardKey.keyT => state.newWorkspace,
      LogicalKeyboardKey.keyK => () {
          if (state.composerFocus.hasFocus) {
            state.activeSession?.focusNode.requestFocus();
          } else {
            state.focusComposer();
          }
        },
      LogicalKeyboardKey.keyJ => state.toggleComposer,
      LogicalKeyboardKey.keyF => state.toggleHistory,
      _ => null,
    };
    if (action != null) {
      action();
      return KeyEventResult.handled;
    }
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

int? _digit(LogicalKeyboardKey key) {
  const keys = [
    LogicalKeyboardKey.digit1, LogicalKeyboardKey.digit2, LogicalKeyboardKey.digit3,
    LogicalKeyboardKey.digit4, LogicalKeyboardKey.digit5, LogicalKeyboardKey.digit6,
    LogicalKeyboardKey.digit7, LogicalKeyboardKey.digit8, LogicalKeyboardKey.digit9,
  ];
  final i = keys.indexOf(key);
  return i < 0 ? null : i + 1;
}
