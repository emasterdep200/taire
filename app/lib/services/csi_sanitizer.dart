/// Rewrites CSI sequences that xterm 4.0.0 misreads before they reach it.
///
/// The package's parser ignores private prefixes and colons, so:
///  * `CSI > 4 m` / `CSI > 4 ; 2 m` (modifyOtherKeys, sent by Claude Code and
///    Gemini CLI) or `CSI ? 4 m` became SGR underline / faint and stuck to
///    every later cell, drawing a line under the whole screen;
///  * colon sub-parameters (`CSI 4:3 m`, `CSI 38:2::r:g:b m`) were glued into
///    one number (`43` → yellow background);
///  * the unsupported underline colour (`CSI 58;2;r;g;b m`) let its arguments
///    be read as styles (2 faint, 3 italic, 4 underline…).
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
}
