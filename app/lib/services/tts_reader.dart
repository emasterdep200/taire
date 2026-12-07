import 'dart:async';

import 'package:xterm/xterm.dart';

/// Watches one terminal and hands new, *settled* text to [onText] for speech.
///
/// It reads the rendered buffer (not raw bytes), so colors, cursor tricks and
/// redraws are already resolved. A line is spoken only once it:
///  - is above the cursor (the cursor line may still be changing),
///  - has kept the same text across two consecutive checks (TUIs that redraw a
///    live region — spinners, status bars, AI CLIs — keep changing it),
///  - carries readable content (not borders, spinners, prompts or our own echo).
///
/// Position is tracked by the last spoken [BufferLine] object, which keeps its
/// identity when scrollback is trimmed, rather than by absolute index.
class TtsReader {
  TtsReader(this.terminal, this.onText, {this.quiet = const Duration(milliseconds: 400)});

  final Terminal terminal;
  final void Function(String text) onText;
  final Duration quiet;

  bool _active = false;
  BufferLine? _last; // last line already handled (spoken or skipped)
  bool _startAtCursor = true;
  final _seen = Expando<String>(); // text of each candidate at the previous check
  final _recent = <String>{}; // recently spoken lines, to skip redraw repeats
  Timer? _timer;

  /// Text the user just sent; its echo in the terminal is not read back.
  final _echoes = <String>[];

  bool get active => _active;

  /// Starts reading output produced from now on.
  void start() {
    if (_active) return;
    _active = true;
    _startAtCursor = true;
    terminal.addListener(_onChange);
  }

  void stop() {
    if (!_active) return;
    _active = false;
    _timer?.cancel();
    terminal.removeListener(_onChange);
  }

  /// Registers text the user sent so its echo is skipped.
  void ignoreEcho(String text) {
    for (final l in text.split('\n')) {
      final t = l.trim();
      if (t.isNotEmpty) _echoes.add(t);
    }
    while (_echoes.length > 20) {
      _echoes.removeAt(0);
    }
  }

  void _onChange() {
    _timer?.cancel();
    _timer = Timer(quiet, collect);
  }

  /// Checks the buffer now (public for tests).
  void collect() {
    if (!_active || terminal.isUsingAltBuffer) return; // full-screen apps aren't read
    final buf = terminal.mainBuffer;
    final lines = buf.lines;
    final cursor = buf.absoluteCursorY.clamp(0, lines.length);

    if (_startAtCursor) {
      _startAtCursor = false;
      _last = cursor > 0 ? lines[cursor - 1] : null;
      return;
    }

    var start = 0;
    final last = _last;
    if (last != null && last.attached) start = last.index + 1;
    if (start > cursor) {
      // Screen cleared / cursor moved up: resume from the cursor.
      _last = cursor > 0 ? lines[cursor - 1] : null;
      return;
    }

    // Record every candidate's text, and find how far the settled prefix goes.
    var stableEnd = start;
    var unstable = false;
    for (var i = start; i < cursor; i++) {
      final line = lines[i];
      final text = line.getText().trimRight();
      final prev = _seen[line];
      _seen[line] = text;
      if (prev != text) unstable = true;
      if (!unstable) stableEnd = i + 1;
    }
    final pendingUnstable = unstable;

    // Speak complete logical lines (soft-wrapped rows joined) within the prefix.
    final spoken = <String>[];
    var i = start;
    while (i < stableEnd) {
      var j = i + 1;
      while (j < lines.length && lines[j].isWrapped) {
        j++;
      }
      if (j > stableEnd) break; // its continuation hasn't settled yet
      // Keep each wrapped row's trailing spaces: they may be the gap between words.
      final text = [for (var k = i; k < j; k++) lines[k].getText()].join().trim();
      if (_shouldSpeak(text)) {
        spoken.add(text);
        _remember(text);
      }
      _last = lines[j - 1];
      i = j;
    }

    if (spoken.isNotEmpty) onText(spoken.join('\n'));
    if (pendingUnstable) {
      // Re-check soon even if no new output arrives.
      _timer?.cancel();
      _timer = Timer(quiet, collect);
    }
  }

  static final _promptRe = RegExp(r'^\S+@\S+[:\s].*[$#%>](\s|$)'); // user@host:~$ [cmd]
  static final _letterRe = RegExp(r'\p{L}', unicode: true);

  bool _shouldSpeak(String text) {
    final t = text.trim();
    if (t.isEmpty || !_letterRe.hasMatch(t)) return false; // borders, spinners, numbers
    if (_promptRe.hasMatch(t)) return false;
    for (final e in _echoes) {
      if (t == e || t.endsWith(' $e') || t.endsWith('>$e') || t.endsWith('\$$e')) return false;
    }
    if (_recent.contains(t)) return false;
    return true;
  }

  void _remember(String t) {
    _recent.add(t);
    if (_recent.length > 50) _recent.remove(_recent.first);
  }
}
