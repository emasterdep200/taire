import 'package:flutter_test/flutter_test.dart';
import 'package:terminal_ex/services/tts_reader.dart';
import 'package:xterm/xterm.dart';

void main() {
  late Terminal term;
  late List<String> spoken;
  late TtsReader reader;

  /// Two checks: the first sees new lines, the second confirms they settled.
  void settle() {
    reader.collect();
    reader.collect();
  }

  setUp(() {
    term = Terminal(maxLines: 50);
    term.resize(40, 10);
    spoken = [];
    reader = TtsReader(term, spoken.add, quiet: const Duration(days: 1)); // manual collect only
    term.write(r'old output before enabling' '\r\n' r'user@host:~$ ');
    reader.start();
    reader.collect(); // anchors at the cursor: old output is not read
  });

  tearDown(() => reader.stop());

  test('reads only new settled lines above the cursor, skipping noise and prompts', () {
    term.write('ls\r\n');
    reader.ignoreEcho('ls');
    term.write('La compilación terminó.\r\n───────────\r\n42%\r\nuser@host:~\$ ');
    settle();
    expect(spoken, ['La compilación terminó.']);
    expect(spoken.join(), isNot(contains('old output')));
  });

  test('waits while a line keeps changing (spinner / live region)', () {
    term.write('Pensando ⠋\r\n');
    reader.collect(); // first sight
    term.write('\x1b[1A\x1b[2KPensando ⠙\r\n'); // redraw the same row
    reader.collect(); // changed → not spoken yet
    expect(spoken, isEmpty);
    term.write('\x1b[1A\x1b[2KRespuesta final lista.\r\n');
    settle();
    expect(spoken, ['Respuesta final lista.']);
  });

  test('joins soft-wrapped lines into one sentence', () {
    term.write('\r\n${'palabra ' * 8}fin.\r\n'); // 68 chars in 40 columns → wraps
    settle();
    expect(spoken, hasLength(1));
    expect(spoken.single, endsWith('fin.'));
    expect(spoken.single, '${'palabra ' * 8}fin.');
  });

  test('survives scrollback trimming', () {
    for (var i = 0; i < 80; i++) {
      term.write('línea número $i\r\n');
      if (i % 5 == 0) settle();
    }
    settle();
    expect(spoken.join('\n'), contains('línea número 79'));
    // nothing spoken twice
    final all = spoken.expand((s) => s.split('\n')).toList();
    expect(all.toSet().length, all.length);
  });

  test('ignores full-screen apps', () {
    term.write('\x1b[?1049hhtop CPU Mem\r\nmás cosas\r\n');
    settle();
    expect(spoken, isEmpty);
    term.write('\x1b[?1049l\r\n');
    term.write('De vuelta en el shell.\r\n');
    settle();
    expect(spoken, ['De vuelta en el shell.']);
  });
}
