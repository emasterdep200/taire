import 'package:flutter/gestures.dart';
import 'package:flutter/material.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:terminal_ex/models/layout.dart';
import 'package:terminal_ex/services/csi_sanitizer.dart';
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

  group('selecting in a full-screen app that tracks the mouse', () {
    Future<(PaneSession, List<String>, Offset Function(int, int))> pumpApp(WidgetTester tester) async {
      final (session, out) = await pumpPane(tester);
      final pane = tester.widget<TerminalPane>(find.byType(TerminalPane));
      pane.state.workspaces.add(Workspace(id: 1, name: 'w')); // clicks focus the pane
      final t = session.terminal;
      writeToTerminal(t, '\x1b[?1049h\x1b[?1000h\x1b[?1002h\x1b[?1003h\x1b[?1006h');
      for (var i = 1; i <= t.viewHeight; i++) {
        writeToTerminal(t, '\x1b[$i;1Hrow number $i');
      }
      writeToTerminal(t, '\x1b[${t.viewHeight};1H\n'); // scrolls one line
      await tester.pumpAndSettle();
      final render = session.terminalKey.currentState!.renderTerminal;
      return (session, out, (int x, int y) =>
          render.localToGlobal(render.getOffset(CellOffset(x, y)) + const Offset(3, 6)));
    }

    String? selected(PaneSession s) {
      final sel = s.controller.selection;
      return sel == null ? null : s.terminal.buffer.getText(sel).trim();
    }

    testWidgets('works after it scrolls, and follows the text', (tester) async {
      final (session, out, at) = await pumpApp(tester);
      final g = await tester.startGesture(at(0, 4), kind: PointerDeviceKind.mouse);
      await tester.pump(const Duration(milliseconds: 200)); // a slow press
      for (var x = 1; x <= 11; x++) {
        await g.moveTo(at(x, 4));
      }
      await g.up();
      await tester.pumpAndSettle();
      expect(selected(session), 'row number 6');
      expect(find.byIcon(Icons.copy), findsOneWidget);
      expect(out, isEmpty, reason: 'no press without its release');

      writeToTerminal(session.terminal, '\x1b[${session.terminal.viewHeight};1H\n');
      await tester.pumpAndSettle();
      expect(selected(session), 'row number 6');
    });

    testWidgets('a click still reaches the app, press and release', (tester) async {
      final (_, out, at) = await pumpApp(tester);
      await tester.tapAt(at(2, 4), kind: PointerDeviceKind.mouse);
      await tester.pump(const Duration(seconds: 1));
      expect(out.join(), '\x1b[<0;3;5M\x1b[<0;3;5m');
    });
  });
}
