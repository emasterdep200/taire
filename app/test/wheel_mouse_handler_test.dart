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
}
