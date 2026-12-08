import 'package:flutter/material.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:terminal_ex/models/library.dart';
import 'package:terminal_ex/theme/themes.dart';

void main() {
  test('library entry parses and counts panes', () {
    final e = LibraryEntry.fromJson({
      'id': 7,
      'kind': 'space',
      'name': 'Proyecto',
      'activeIndex': 1,
      'updatedAt': 1700000000000,
      'workspaces': [
        {
          'name': 'Dev',
          'layout': {
            'type': 'split',
            'axis': 'horizontal',
            'ratio': 0.5,
            'a': {'type': 'pane', 'paneId': 1, 'name': 'api'},
            'b': {
              'type': 'split',
              'axis': 'vertical',
              'ratio': 0.3,
              'a': {'type': 'pane', 'paneId': 2},
              'b': {'type': 'pane', 'paneId': 3},
            },
          },
        },
        {
          'name': 'Logs',
          'layout': {'type': 'pane', 'paneId': 4},
        },
      ],
    });
    expect(e.kind, LibraryKind.space);
    expect(e.workspaces, hasLength(2));
    expect(e.paneCount, 4);
    expect(e.activeIndex, 1);
  });

  test('themes have unique ids and a safe fallback', () {
    final ids = appThemes.map((t) => t.id).toSet();
    expect(ids, hasLength(appThemes.length));
    expect(themeById('nope').id, 'taire-verde');
    expect(themeById('dracula').name, 'Dracula');
    for (final t in appThemes) {
      expect(t.data.extension<TerminalColors>()?.theme, same(t.terminal));
      // Text must stay readable on the terminal background.
      final fg = t.terminal.foreground.computeLuminance();
      final bg = t.terminal.background.computeLuminance();
      final contrast = (fg > bg ? fg + 0.05 : bg + 0.05) / (fg > bg ? bg + 0.05 : fg + 0.05);
      expect(contrast, greaterThan(4.5), reason: t.name);
      expect(t.data.brightness, t.isDark ? Brightness.dark : Brightness.light);
    }
  });
}
