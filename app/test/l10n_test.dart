import 'dart:io';

import 'package:flutter_test/flutter_test.dart';
import 'package:terminal_ex/l10n.dart';
import 'package:terminal_ex/l10n_en.dart';
import 'package:terminal_ex/theme/themes.dart';

/// Dart string literals in [src] (single-quoted, adjacent ones joined), with
/// the offset where each sequence starts.
List<(int, String)> literals(String src) {
  final out = <(int, String)>[];
  final lit = RegExp(r"'((?:[^'\\\n]|\\.)*)'");
  var i = 0;
  while (i < src.length) {
    final m = lit.matchAsPrefix(src, i);
    if (m == null) {
      // Skip comments so apostrophes in them are not read as strings.
      if (src.startsWith('//', i)) {
        final nl = src.indexOf('\n', i);
        i = nl < 0 ? src.length : nl;
      } else if (src[i] == '"') {
        final end = src.indexOf('"', i + 1);
        i = end < 0 ? src.length : end + 1;
      } else {
        i++;
      }
      continue;
    }
    final start = i;
    final buf = StringBuffer(_unescape(m.group(1)!));
    i = m.end;
    // Adjacent literals concatenate.
    while (true) {
      final ws = RegExp(r'\s*').matchAsPrefix(src, i)!;
      final next = lit.matchAsPrefix(src, ws.end);
      if (next == null) break;
      buf.write(_unescape(next.group(1)!));
      i = next.end;
    }
    out.add((start, buf.toString()));
  }
  return out;
}

String _unescape(String s) =>
    s.replaceAll(r"\'", "'").replaceAll(r'\n', '\n').replaceAll(r'\$', r'$').replaceAll(r'\\', r'\');

Set<String> placeholders(String s) => RegExp(r'\{(\w+)\}').allMatches(s).map((m) => m[1]!).toSet();

void main() {
  final files = Directory('lib')
      .listSync(recursive: true)
      .whereType<File>()
      .where((f) => f.path.endsWith('.dart') && !f.path.endsWith('l10n_en.dart'));

  test("every tr('…') has an English translation", () {
    final missing = <String>[];
    for (final f in files) {
      final src = f.readAsStringSync();
      for (final (pos, s) in literals(src)) {
        if (pos >= 3 && src.substring(pos - 3, pos) == 'tr(' && !enStrings.containsKey(s)) {
          missing.add('${f.path}: $s');
        }
      }
    }
    expect(missing, isEmpty, reason: 'add these to lib/l10n_en.dart');
  });

  test('strings translated at display time are in the dictionary', () {
    final missing = <String>[];
    void need(String s, String where) {
      if (!enStrings.containsKey(s)) missing.add('$where: $s');
    }

    for (final t in appThemes) {
      need(t.name, 'theme');
      need(t.group, 'theme group');
    }
    // Help: shortcut descriptions, section titles and topics.
    final help = File('lib/widgets/help_dialog.dart').readAsStringSync();
    final table = help.substring(help.indexOf('const _shortcuts'), help.indexOf('];', help.indexOf('const _shortcuts')));
    // Key combos ("Ctrl+Shift+H", "F1 · Ctrl+Shift+I") stay as they are.
    final keyLike = RegExp(r'^(F1|Esc|Esc Esc|Enter|Shift\+Enter|Ctrl\+.*|Alt\+.*|↑ / ↓)$');
    bool isKeys(String s) => s.split(' · ').every(keyLike.hasMatch) && s != 'Alt+flechas';
    for (final (_, s) in literals(table)) {
      if (!isKeys(s)) need(s, 'help shortcuts');
    }
    for (final m in RegExp(r'_Topic\(Icons\.\w+,').allMatches(help)) {
      // Title and body: the first two literal sequences after the icon.
      for (final (_, s) in literals(help.substring(m.end)).take(2)) {
        need(s, 'help topic');
      }
    }
    for (final m in RegExp(r"_Section\('").allMatches(help)) {
      need(literals(help.substring(m.end - 1))[0].$2, 'help section');
    }
    // History filters (enum labels).
    final hist = File('lib/widgets/history_drawer.dart').readAsStringSync();
    for (final m in RegExp(r"^\s+\w+\('([^']+)',", multiLine: true).allMatches(hist)) {
      if (!RegExp(r'^\d+ h$').hasMatch(m[1]!)) need(m[1]!, 'history filter');
    }
    expect(missing, isEmpty, reason: 'add these to lib/l10n_en.dart');
  });

  test('translations keep their placeholders', () {
    enStrings.forEach((es, en) {
      expect(placeholders(en), placeholders(es), reason: es);
    });
  });

  test('tr switches language and fills placeholders', () {
    addTearDown(() => currentLang.value = AppLang.es);
    currentLang.value = AppLang.es;
    expect(tr('Workspace guardado: {name}', {'name': 'Dev'}), 'Workspace guardado: Dev');
    currentLang.value = AppLang.en;
    expect(tr('Workspace guardado: {name}', {'name': 'Dev'}), 'Workspace saved: Dev');
    expect(tr('texto sin traducción'), 'texto sin traducción');
    expect(trReason('tts: not configured: piper not found (run ...)'), contains('make tts'));
    expect(AppLang.parse('en'), AppLang.en);
    expect(AppLang.parse('xx'), AppLang.system);
  });
}
