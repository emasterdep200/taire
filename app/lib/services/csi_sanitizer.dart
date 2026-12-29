import 'package:xterm/xterm.dart';

/// Rewrites CSI sequences that xterm 4.0.0 misreads before they reach it.
///
/// The package's parser ignores private prefixes and colons, so:
///  * `CSI > 4 m` / `CSI > 4 ; 2 m` (modifyOtherKeys, sent by Claude Code and
///    Gemini CLI) or `CSI ? 4 m` became SGR underline / faint and stuck to
///    every later cell, drawing a line under the whole screen;
///  * colon sub-parameters (`CSI 4:3 m`, `CSI 38:2::r:g:b m`) were glued into
///    one number (`43` → yellow background);
///  * the unsupported underline colour (`CSI 58;2;r;g;b m`) let its arguments
///    be read as styles (2 faint, 3 italic, 4 underline…);
///  * cursor moves it lacks (CHT `CSI n I`, HPA ``CSI n ` ``, HPR `CSI n a`,
///    VPR `CSI n e`) were ignored, so whatever came next landed in the wrong
///    cell. They become tabs, CHA, CUF and CUD. Backward tab (CBT `CSI n Z`)
///    needs the cursor column, so [writeToTerminal] handles it;
///  * cursor position with a parameter left out (`CSI n H`, `CSI ; n H`, same
///    with `f`) went to the top-left corner: Claude Code redraws rows with
///    `CSI n H`, so tables ended up mixed with older text. Both are filled in;
///  * erasing up to the cursor (`CSI 1 K`, `CSI 1 J`) left the cursor's own
///    cell, so a stray character stayed behind: ECH erases it too.
///
/// Output is streamed, so a sequence split across chunks is held back until
/// it is complete.
class CsiSanitizer {
  String _pending = '';

  /// Longest incomplete sequence held back before giving up on it.
  static const _maxHold = 256;

  /// Prefixed CSI the package handles correctly; every other one is dropped.
  static const _allowedPrefixed = {
    '?': {'h', 'l', 'J', 'K', 'n', 'c'},
    '>': {'c'},
    '=': {'c'},
  };

  String process(String chunk) {
    final s = _pending.isEmpty ? chunk : _pending + chunk;
    _pending = '';
    StringBuffer? out;
    var last = 0; // start of text not yet copied to [out]
    var holdFrom = -1;
    var i = 0;
    while (true) {
      final esc = s.indexOf('\x1b', i);
      if (esc < 0) break;
      if (esc + 1 >= s.length) {
        holdFrom = esc;
        break;
      }
      if (s.codeUnitAt(esc + 1) != 0x5b /* [ */ ) {
        i = esc + 1;
        continue;
      }
      var j = esc + 2;
      var finalIdx = -1;
      while (j < s.length) {
        final c = s.codeUnitAt(j);
        if (c >= 0x40 && c <= 0x7e) {
          finalIdx = j;
          break;
        }
        if (c < 0x20 || c > 0x3f) break; // malformed: leave it to the parser
        j++;
      }
      if (finalIdx < 0) {
        if (j >= s.length && s.length - esc <= _maxHold) holdFrom = esc;
        if (j >= s.length) break;
        i = j;
        continue;
      }
      final rep = rewrite(s.substring(esc + 2, finalIdx), s[finalIdx]);
      if (rep != null) {
        (out ??= StringBuffer())
          ..write(s.substring(last, esc))
          ..write(rep);
        last = finalIdx + 1;
      }
      i = finalIdx + 1;
    }
    final end = holdFrom >= 0 ? holdFrom : s.length;
    if (holdFrom >= 0) _pending = s.substring(holdFrom);
    if (out == null) {
      return last == 0 && end == s.length ? s : s.substring(last, end);
    }
    out.write(s.substring(last, end));
    return out.toString();
  }

  /// Returns the replacement for `CSI [body] [fin]`, '' to drop it, or null
  /// to keep it as is.
  static String? rewrite(String body, String fin) {
    if (body.isNotEmpty && '<=>?'.contains(body[0])) {
      return (_allowedPrefixed[body[0]]?.contains(fin) ?? false) ? null : '';
    }
    switch (fin) {
      case 'I':
        return '\t' * _count(body);
      case '`':
        return '\x1b[${body}G';
      case 'a':
        return '\x1b[${body}C';
      case 'e':
        return '\x1b[${body}B';
      case 'H' || 'f' when body.isNotEmpty:
        final p = body.split(';');
        final row = p[0].isEmpty ? '1' : p[0];
        final col = p.length < 2 || p[1].isEmpty ? '1' : p[1];
        final full = '$row;$col';
        return full == body ? null : '\x1b[$full$fin';
      case 'K' || 'J' when body == '1':
        return '\x1b[1$fin\x1b[X';
    }
    if (fin != 'm' || body.isEmpty) return null;
    final params = _sgr(body);
    if (params == body) return null;
    return params.isEmpty ? '' : '\x1b[${params}m';
  }

  static String _sgr(String body) {
    final parts = body.split(';');
    final out = <String>[];
    for (var k = 0; k < parts.length; k++) {
      final p = parts[k];
      if (p.contains(':')) {
        final sub = p.split(':');
        switch (sub[0]) {
          case '4':
            out.add(sub.length > 1 && sub[1] == '0' ? '24' : '4');
          case '38' || '48':
            if (sub.length > 1 && sub[1] == '2') {
              var rgb = sub.sublist(2);
              if (rgb.length > 3) {
                rgb = rgb.sublist(rgb.length - 3); // colour-space id
              }
              if (rgb.length == 3) {
                out.add('${sub[0]};2;${rgb.map(_num).join(';')}');
              }
            } else if (sub.length > 2 && sub[1] == '5') {
              out.add('${sub[0]};5;${_num(sub[2])}');
            }
          case '58' || '59':
            break;
          default:
            if (sub[0].isNotEmpty) out.add(sub[0]);
        }
        continue;
      }
      switch (p) {
        case '38' || '48':
          // Copy the colour verbatim so its values aren't read as styles here.
          final n = _colorArgs(parts, k);
          out.addAll(parts.sublist(k, k + 1 + n));
          k += n;
        case '58':
          k += _colorArgs(parts, k);
        case '59':
          break;
        default:
          out.add(p);
      }
    }
    return out.join(';');
  }

  /// Number of arguments after the extended colour at [k] (`5;n` or `2;r;g;b`).
  static int _colorArgs(List<String> parts, int k) {
    final mode = k + 1 < parts.length ? parts[k + 1] : '';
    final n = switch (mode) {
      '5' => 2,
      '2' => 4,
      _ => 0,
    };
    return n.clamp(0, parts.length - 1 - k);
  }

  static String _num(String v) => v.isEmpty ? '0' : v;

  /// Repeat count of a cursor sequence: missing or 0 means 1.
  static int _count(String body) {
    final n = int.tryParse(body) ?? 1;
    return n < 1 ? 1 : n;
  }
}

final _cursorFixes = RegExp(r'\x1b\[(\d*)Z|\t');

/// Writes output already passed through [CsiSanitizer] to [terminal], fixing
/// two tab moves xterm 4.0.0 gets wrong. Bubble Tea v2 apps (Antigravity,
/// Crush…) use both to move the cursor while redrawing, so their next cells,
/// typed text included, landed in the wrong place until a full redraw:
///  * backward tab (CBT `CSI n Z`) was ignored;
///  * a tab with no stop left put the cursor past the last column, so the
///    next character wrapped to the line below instead of landing there.
/// Both become an absolute move (CHA). Tab stops are every 8 columns, the
/// default the package keeps and those apps set.
void writeToTerminal(Terminal terminal, String clean) {
  var last = 0;
  for (final m in _cursorFixes.allMatches(clean)) {
    // The cursor position is needed: flush what comes before.
    if (m.start > last) terminal.write(clean.substring(last, m.start));
    last = m.start;
    final x = terminal.buffer.cursorX;
    if (m[0] == '\t') {
      if (x ~/ 8 * 8 + 8 < terminal.viewWidth) continue; // the package is right
      terminal.write('\x1b[${terminal.viewWidth}G');
    } else {
      var to = x;
      for (var n = CsiSanitizer._count(m[1]!); n > 0 && to > 0; n--) {
        to = (to - 1) ~/ 8 * 8;
      }
      terminal.write('\x1b[${to + 1}G');
    }
    last = m.end;
  }
  if (last == 0) {
    terminal.write(clean);
  } else if (last < clean.length) {
    terminal.write(clean.substring(last));
  }
  _reattachLines(terminal.buffer);
}

/// Scrolling inside the screen (full-screen apps, scroll regions, deleted
/// lines) makes xterm 4.0.0 mark the lines it moved as no longer in the
/// buffer, although they are. Selections on them were void, so in Claude Code
/// nothing but the last row could be selected. Storing each one again in its
/// own place fixes the mark, and a selection made earlier moves with its text.
void _reattachLines(Buffer buffer) {
  final lines = buffer.lines;
  for (var i = buffer.scrollBack; i < lines.length; i++) {
    final line = lines[i];
    if (!line.attached) lines[i] = line;
  }
}
