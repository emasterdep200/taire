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
}
