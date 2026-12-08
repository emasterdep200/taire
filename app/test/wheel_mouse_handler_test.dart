import 'package:flutter_test/flutter_test.dart';
import 'package:terminal_ex/services/wheel_mouse_handler.dart';
import 'package:xterm/xterm.dart';

void main() {
  String? wheel(Terminal t, TerminalMouseButton b) {
    String? out;
    t.onOutput = (d) => out = d;
    t.mouseInput(b, TerminalMouseButtonState.down, const CellOffset(4, 9));
    return out;
  }

  test('wheel uses standard codes 64/65 in SGR mode (Claude Code)', () {
    final t = Terminal()..mouseHandler = WheelMouseHandler();
    t.write('\x1b[?1049h\x1b[?1000h\x1b[?1002h\x1b[?1003h\x1b[?1006h');
    expect(wheel(t, TerminalMouseButton.wheelUp), '\x1b[<64;5;10M');
    expect(wheel(t, TerminalMouseButton.wheelDown), '\x1b[<65;5;10M');
  });

  test('pointerCell overrides the position xterm computed', () {
    final t = Terminal()
      ..mouseHandler = WheelMouseHandler(
        pointerCell: () => const CellOffset(0, 2),
      );
    t.write('\x1b[?1000h\x1b[?1006h');
    expect(wheel(t, TerminalMouseButton.wheelUp), '\x1b[<64;1;3M');
  });

  test('normal mode encodes the wheel without the extra row offset', () {
    final t = Terminal()..mouseHandler = WheelMouseHandler();
    t.write('\x1b[?1000h');
    expect(
      wheel(t, TerminalMouseButton.wheelDown),
      '\x1b[M${String.fromCharCode(32 + 65)}%*',
    );
  });

  test('nothing is reported when the app did not ask for the mouse', () {
    final t = Terminal()..mouseHandler = WheelMouseHandler();
    expect(wheel(t, TerminalMouseButton.wheelUp), isNull);
  });

  test('trackpad pan becomes one wheel step per line, signed', () {
    final w = TrackpadWheel()..start();
    expect(w.update(10, 17), 0); // less than a line
    expect(w.update(40, 17), 2); // cumulative pan: 2 lines up
    expect(w.update(40, 17), 0);
    expect(w.update(-20, 17), -3); // back past the start: 3 lines down
    w.start();
    expect(w.update(17, 17), 1);
    expect(w.update(50, 0), 0); // no layout yet
  });
}

