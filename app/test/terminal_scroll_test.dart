import 'package:flutter/gestures.dart';
import 'package:flutter/material.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:terminal_ex/state/app_state.dart';
import 'package:terminal_ex/widgets/terminal_pane.dart';
import 'package:xterm/xterm.dart';

/// Scrolling the real pane with a mouse wheel and with a macOS trackpad
/// (pan-zoom gestures), in the shell's scrollback and in full-screen apps.
void main() {
  Future<(PaneSession, List<String>)> pumpPane(WidgetTester tester) async {
    final state = AppState();
    final session = PaneSession(1, state.daemon);
    final out = <String>[];
    session.terminal
      ..onOutput = out.add
      ..onResize = null; // no daemon in tests
    await tester.pumpWidget(MaterialApp(
      home: Scaffold(
        body: SizedBox(width: 600, height: 300, child: TerminalPane(state: state, session: session, active: true)),
      ),
    ));
    for (var i = 0; i < 300; i++) {
      session.terminal.write('line $i\r\n');
    }
    await tester.pumpAndSettle();
    return (session, out);
  }

  ScrollPosition scrollback(WidgetTester tester) => tester
      .state<ScrollableState>(
          find.descendant(of: find.byType(TerminalView), matching: find.byType(Scrollable)).first)
      .position;

  Future<void> wheelUp(WidgetTester tester) async {
    final c = tester.getCenter(find.byType(TerminalView));
    tester.binding.handlePointerEvent(PointerScrollEvent(position: c, scrollDelta: const Offset(0, -200)));
    await tester.pumpAndSettle();
  }

  Future<void> trackpadUp(WidgetTester tester) async {
    final c = tester.getCenter(find.byType(TerminalView));
    final g = TestPointer(2, PointerDeviceKind.trackpad);
    tester.binding.handlePointerEvent(g.panZoomStart(c));
    await tester.pump();
    for (var i = 1; i <= 10; i++) {
      tester.binding.handlePointerEvent(g.panZoomUpdate(c, pan: Offset(0, 20.0 * i)));
      await tester.pump(const Duration(milliseconds: 16));
    }
    tester.binding.handlePointerEvent(g.panZoomEnd());
    await tester.pumpAndSettle();
  }

  testWidgets('wheel scrolls the shell scrollback', (tester) async {
    await pumpPane(tester);
    final before = scrollback(tester).pixels;
    await wheelUp(tester);
    expect(scrollback(tester).pixels, lessThan(before));
  });

  testWidgets('trackpad scrolls the shell scrollback and sends nothing', (tester) async {
    final (_, out) = await pumpPane(tester);
    final before = scrollback(tester).pixels;
    await trackpadUp(tester);
    expect(scrollback(tester).pixels, lessThan(before));
    expect(out, isEmpty);
  });

  testWidgets('wheel reaches a full-screen app that tracks the mouse', (tester) async {
    final (session, out) = await pumpPane(tester);
    session.terminal.write('\x1b[?1049h\x1b[?1000h\x1b[?1006h');
    await tester.pumpAndSettle();
    await wheelUp(tester);
    expect(out, isNotEmpty);
    expect(out.every((s) => s.startsWith('\x1b[<64;')), isTrue);
  });

  testWidgets('trackpad reaches a full-screen app that tracks the mouse', (tester) async {
    final (session, out) = await pumpPane(tester);
    session.terminal.write('\x1b[?1049h\x1b[?1000h\x1b[?1006h');
    await tester.pumpAndSettle();
    await trackpadUp(tester);
    expect(out, isNotEmpty);
    expect(out.every((s) => s.startsWith('\x1b[<64;')), isTrue);
  });

  testWidgets('trackpad sends arrows to a full-screen app without mouse (less)', (tester) async {
    final (session, out) = await pumpPane(tester);
    session.terminal.write('\x1b[?1049h');
    await tester.pumpAndSettle();
    await trackpadUp(tester);
    expect(out, isNotEmpty);
    expect(out.every((s) => s == '\x1b[A' || s == '\x1bOA'), isTrue);
  });

  testWidgets('wheel still reaches a full-screen app after its pane is moved', (tester) async {
    final (session, out) = await pumpPane(tester);
    session.terminal.write('\x1b[?1049h\x1b[?1000h\x1b[?1006h');
    await tester.pumpAndSettle();
    // Splitting reparents the pane: its scroll position is created anew.
    final state = tester.widget<TerminalPane>(find.byType(TerminalPane)).state;
    await tester.pumpWidget(MaterialApp(
      home: Scaffold(
        body: Row(children: [
          SizedBox(width: 500, height: 300, child: TerminalPane(state: state, session: session, active: true)),
        ]),
      ),
    ));
    await tester.pumpAndSettle();
    out.clear();
    await wheelUp(tester);
    expect(out, isNotEmpty);
    expect(out.every((s) => s.startsWith('\x1b[<64;')), isTrue);
  });

  testWidgets('wheel still reaches a full-screen app after the display scale changes', (tester) async {
    final (session, out) = await pumpPane(tester);
    session.terminal.write('\x1b[?1049h\x1b[?1000h\x1b[?1006h');
    await tester.pumpAndSettle();
    tester.view.devicePixelRatio = 2;
    addTearDown(tester.view.reset);
    await tester.pumpAndSettle();
    out.clear();
    await wheelUp(tester);
    expect(out, isNotEmpty);
  });

  testWidgets('each wheel event is sent once, and the scrollback works again on exit', (tester) async {
    final (session, out) = await pumpPane(tester);
    session.terminal.write('\x1b[?1049h\x1b[?1000h\x1b[?1006h');
    await tester.pumpAndSettle();
    final line = session.terminalKey.currentState!.renderTerminal.lineHeight;
    final c = tester.getCenter(find.byType(TerminalView));
    tester.binding.handlePointerEvent(PointerScrollEvent(position: c, scrollDelta: Offset(0, line * 3.5)));
    await tester.pumpAndSettle();
    expect(out.length, 3);
    expect(out.every((s) => s.startsWith('\x1b[<65;')), isTrue);
    out.clear();
    session.terminal.write('\x1b[?1000l\x1b[?1049l');
    await tester.pumpAndSettle();
    final before = scrollback(tester).pixels;
    await trackpadUp(tester);
    final mid = scrollback(tester).pixels;
    expect(mid, lessThan(before));
    await wheelUp(tester);
    expect(scrollback(tester).pixels, lessThan(mid));
    expect(out, isEmpty);
  });
}
