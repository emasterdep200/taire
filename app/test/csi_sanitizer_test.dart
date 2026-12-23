import 'package:flutter_test/flutter_test.dart';
import 'package:terminal_ex/services/csi_sanitizer.dart';
import 'package:xterm/xterm.dart';

void main() {
  String clean(String s) => CsiSanitizer().process(s);

  test('modifyOtherKeys and other prefixed SGR are dropped', () {
    expect(clean('a\x1b[>4mb\x1b[>4;2mc\x1b[?4md'), 'abcd');
  });

  test('prefixed sequences the package understands are kept', () {
    const s = '\x1b[?1049h\x1b[?25l\x1b[>c\x1b[?6n';
    expect(clean(s), s);
  });

  test('plain SGR passes through untouched', () {
    const s = '\x1b[38;2;255;153;51mhola\x1b[39m\x1b[0m\x1b[m';
    expect(clean(s), s);
  });

  test('colon sub-parameters become semicolon form', () {
    expect(clean('\x1b[4:3m'), '\x1b[4m');
    expect(clean('\x1b[4:0m'), '\x1b[24m');
    expect(clean('\x1b[38:2::10:20:30m'), '\x1b[38;2;10;20;30m');
    expect(clean('\x1b[48:2:10:20:30m'), '\x1b[48;2;10;20;30m');
    expect(clean('\x1b[1;38:5:208m'), '\x1b[1;38;5;208m');
  });

  test('underline colour is removed with its arguments', () {
    expect(clean('\x1b[58;2;3;4;2m'), '');
    expect(clean('\x1b[1;58;5;4;3m'), '\x1b[1;3m');
    expect(clean('\x1b[58:2::1:2:3;59m'), '');
    // An RGB value of 58 must not be taken for the underline colour.
    expect(clean('\x1b[38;2;58;2;3m'), '\x1b[38;2;58;2;3m');
  });

  test('sequences split across chunks are held until complete', () {
    final s = CsiSanitizer();
    expect(s.process('hola\x1b'), 'hola');
    expect(s.process('[>'), '');
    expect(s.process('4mmundo'), 'mundo');
    expect(s.process('\x1b[3'), '');
    expect(s.process('8;2;1;2;3mx'), '\x1b[38;2;1;2;3mx');
  });

  test('the terminal no longer underlines after CSI > 4 m', () {
    final t = Terminal();
    final s = CsiSanitizer();
    t.write(s.process('\x1b[>4;2m\x1b[58;2;3;3;3mtexto'));
    expect(t.cursor.isUnderline, isFalse);
    expect(t.cursor.isFaint, isFalse);
    expect(t.cursor.isItalis, isFalse);
  });

  // Redraws of Bubble Tea v2 apps (Antigravity CLI) move the cursor with these;
  // before, the next cells, typed text included, landed in the wrong place.
  group('cursor moves the package lacks', () {
    Terminal feed(String out, {int width = 40}) {
      final t = Terminal()..resize(width, 5);
      writeToTerminal(t, CsiSanitizer().process(out));
      return t;
    }

    String row(Terminal t, int y) {
      final line = t.buffer.lines[t.buffer.scrollBack + y];
      final b = StringBuffer();
      for (var x = 0; x < t.viewWidth; x++) {
        final cp = line.getCodePoint(x);
        b.writeCharCode(cp == 0 ? 0x20 : cp);
      }
      return b.toString().trimRight();
    }

    test('backward tab goes to the previous tab stops', () {
      final t = feed('hay ○ >        Ran Gemini    ⣿\x1b[2Z');
      expect(t.buffer.cursorX, 16);
      expect(feed('abcdefghij\x1b[Z').buffer.cursorX, 8);
      expect(feed('ab\x1b[3Z').buffer.cursorX, 0);
    });

    test('backward tab split across chunks', () {
      final t = Terminal()..resize(40, 5);
      final s = CsiSanitizer();
      for (final c in ['abcdefghij\x1b', '[', '2', 'Zx']) {
        writeToTerminal(t, s.process(c));
      }
      expect(row(t, 0), 'xbcdefghij');
    });

    test('a tab with no stop left stops at the last column', () {
      final t = feed('automatico\t\t\ta', width: 30);
      expect(row(t, 0), 'automatico                   a');
      expect(row(t, 1), '');
      // Tabs that do reach a stop are left to the package.
      expect(row(feed('a\tb'), 0), 'a       b');
    });

    test('forward tab, HPA, HPR and VPR move the cursor', () {
      expect(feed('ab\x1b[2I').buffer.cursorX, 16);
      expect(feed('ab\x1b[12`').buffer.cursorX, 11);
      expect(feed('ab\x1b[3a').buffer.cursorX, 5);
      expect(feed('ab\x1b[2e').buffer.cursorY, 2);
    });

    // Claude Code redraws rows with CSI n H; they all landed on the first one.
    test('cursor position with a parameter left out', () {
      (int, int) at(String seq) {
        final b = feed('abc\r\ndef$seq').buffer;
        return (b.cursorX, b.cursorY);
      }

      expect(at('\x1b[4H'), (0, 3));
      expect(at('\x1b[4;H'), (0, 3));
      expect(at('\x1b[4f'), (0, 3));
      expect(at('\x1b[;6H'), (5, 0));
      expect(at('\x1b[H'), (0, 0));
      expect(at('\x1b[3;7H'), (6, 2));
      final t = feed('uno\r\ndos\r\ntres\x1b[2HDOS\x1b[3HTRES');
      expect([row(t, 0), row(t, 1), row(t, 2)], ['uno', 'DOS', 'TRES']);
    });

    test('erase to cursor includes the cursor cell', () {
      expect(row(feed('abcdef\x1b[3D\x1b[1K'), 0), '    ef');
      final t = feed('abcdef\r\nxyz\x1b[D\x1b[1J');
      expect([row(t, 0), row(t, 1)], ['', '']);
    });
  });
}
