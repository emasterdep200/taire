import 'package:flutter/material.dart';
import 'package:flutter/services.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:terminal_ex/models/window_frame.dart';
import 'package:terminal_ex/services/window_magnet.dart';
import 'package:terminal_ex/state/app_state.dart';
import 'package:terminal_ex/widgets/workspace_bar.dart';

const area = WindowFrame(0, 0, 0, 1920, 1040);

void expectFrame(WindowFrame? f, int l, int t, int r, int b) =>
    expect([f?.left, f?.top, f?.right, f?.bottom], [l, t, r, b]);

void main() {
  TestWidgetsFlutterBinding.ensureInitialized();
  const a = WindowFrame(1, 0, 0, 900, 800);
  const b = WindowFrame(2, 900, 0, 1800, 800);

  group('followResize', () {
    test('the shared border moves in both windows', () {
      expectFrame(followResize(a, a.withEdges(right: 700), [b]).single, 700, 0, 1800, 800);
      expectFrame(followResize(b, b.withEdges(left: 1000), [a]).single, 0, 0, 1000, 800);
    });

    test('aligned heights stay aligned, also through a third window', () {
      const c = WindowFrame(3, 1800, 0, 2400, 800);
      final out = followResize(a, a.withEdges(bottom: 600), [c, b]);
      expect(out.map((f) => (f.id, f.bottom)), unorderedEquals([(2, 600), (3, 600)]));
    });

    test('the outer border and separate windows are left alone', () {
      expect(followResize(b, b.withEdges(right: 1700), [a]), isEmpty);
      const far = WindowFrame(3, 950, 0, 1800, 800);
      expect(followResize(a, a.withEdges(right: 700, bottom: 500), [far]), isEmpty);
    });

    test('stacked windows', () {
      const below = WindowFrame(3, 0, 800, 900, 1040);
      expectFrame(followResize(a, a.withEdges(bottom: 700, right: 850), [below]).single, 0, 700, 850, 1040);
    });

    test('never below the minimum size, and still joined', () {
      final f = followResize(a, a.withEdges(right: 1700), [b]).single;
      expectFrame(f, 1700, 0, 1700 + minWindowWidth, 800);
    });
  });

  group('snapToPeers', () {
    test('joins the close side and matches the height', () {
      expectFrame(snapToPeers(const WindowFrame(2, 915, 90, 1500, 600), [a], area), 900, 0, 1485, 800);
    });
    test('below, matching the width', () {
      expectFrame(
          snapToPeers(const WindowFrame(2, 100, 790, 700, 1030), [a], area), 0, 800, 900, 1040);
    });
    test('far away or without room: nothing', () {
      expect(snapToPeers(const WindowFrame(2, 960, 90, 1500, 600), [a], area), isNull);
      const wide = WindowFrame(1, 0, 0, 1800, 800);
      expect(snapToPeers(const WindowFrame(2, 1805, 0, 2400, 600), [wide], area), isNull);
    });
  });

  test('sideBySide fills the area keeping the order', () {
    final out = sideBySide([b, a], area);
    expect(out.map((f) => f.id), [1, 2]);
    expectFrame(out[0], 0, 0, 960, 1040);
    expectFrame(out[1], 960, 0, 1920, 1040);
  });

  group('WindowMagnet', () {
    final messenger = TestDefaultBinaryMessengerBinding.instance.defaultBinaryMessenger;
    const channel = MethodChannel('taire/window');
    late List<WindowFrame> sent;
    late WindowMagnet magnet;

    Map<String, Object> wire(WindowFrame f, {bool active = true, bool normal = true}) =>
        {...f.toMap(), 'active': active, 'normal': normal};
    Future<void> changed(WidgetTester t, WindowFrame f, {bool active = true, bool normal = true}) async {
      await messenger.handlePlatformMessage(
          channel.name,
          channel.codec.encodeMethodCall(MethodCall('changed', wire(f, active: active, normal: normal))),
          (_) {});
      await t.pump();
    }

    Future<void> setUpMagnet() async {
      sent = [];
      messenger.setMockMethodCallHandler(channel, (call) async {
        switch (call.method) {
          case 'self':
            return wire(a);
          case 'peers':
            return [wire(b, active: false)];
          case 'workArea':
            return wire(area);
          case 'setFrame':
            sent.add(WindowFrame.fromMap(call.arguments as Map));
        }
        return null;
      });
      magnet = WindowMagnet()..enabled = true;
      await magnet.start();
    }

    testWidgets('resizing the active window moves the joined one, and back', (t) async {
      await setUpMagnet();
      await changed(t, a.withEdges(right: 700));
      expectFrame(sent.last, 700, 0, 1800, 800);
      await changed(t, a);
      expectFrame(sent.last, 900, 0, 1800, 800);
      await t.pump(const Duration(seconds: 1));
      magnet.dispose();
    });

    testWidgets('only the active, unmaximized window acts, and only if enabled', (t) async {
      await setUpMagnet();
      await changed(t, a.withEdges(right: 700), active: false);
      await changed(t, area, normal: false);
      await changed(t, a); // unmaximized
      magnet.enabled = false;
      await changed(t, a.withEdges(right: 600));
      await t.pump(const Duration(seconds: 1));
      expect(sent, isEmpty);
      magnet.dispose();
    });

    testWidgets('a dropped window snaps, retrying while it is still held', (t) async {
      await setUpMagnet();
      const dropped = WindowFrame(1, 10, 50, 910, 850);
      await changed(t, dropped);
      expect(sent, isEmpty); // moving never drags the others
      await t.pump(const Duration(milliseconds: 200));
      expectFrame(sent.single, 0, 0, 900, 800);
      await t.pump(const Duration(milliseconds: 300));
      expect(sent, hasLength(2));
      await changed(t, sent.last);
      await t.pump(const Duration(seconds: 1));
      expect(sent, hasLength(2));
      magnet.dispose();
    });
  });

  testWidgets('windows menu: the magnet shows only where it works', (t) async {
    final state = AppState();
    await t.pumpWidget(MaterialApp(home: Scaffold(body: WorkspaceBar(state: state))));
    Future<void> open() async {
      await t.tap(find.byIcon(Icons.open_in_new).first);
      await t.pumpAndSettle();
      expect(find.text('Ctrl+Shift+N'), findsOneWidget);
    }

    await open();
    expect(find.text('Ctrl+Shift+D'), findsNothing);
    await t.tapAt(const Offset(5, 500));
    await t.pumpAndSettle();
    state.magnet.supported.value = true;
    await open();
    expect(find.text('Ctrl+Shift+D'), findsOneWidget);
    expect(find.text('Ctrl+Shift+G'), findsOneWidget);
    expect(t.takeException(), isNull);
  });
}
