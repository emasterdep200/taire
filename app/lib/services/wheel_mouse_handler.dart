import 'package:flutter/material.dart';
import 'package:xterm/xterm.dart';

/// Reports mouse-wheel events with the codes real terminals use.
///
/// xterm 4.0.0 encodes the wheel as button 64+4 / 64+5 (68/69), which in the
/// xterm protocol means "wheel + Shift". Full-screen TUIs that track the mouse
/// (Claude Code, opencode…) ignore those, so the wheel did nothing on them.
/// The correct codes are 64 (up), 65 (down), 66 (left) and 67 (right).
///
/// The package also computes the wheel position from *global* coordinates, so
/// [pointerCell] supplies the cell under the pointer when the pane knows it.
///
/// A left click is reported whole, press and release together, once it is
/// known to be a click. The package sent the press at once and nothing else if
/// it became a drag (a text selection here) or a double click, so the app was
/// left believing the button was still down.
///
/// Every other event goes to xterm's own [defaultMouseHandler].
class WheelMouseHandler implements TerminalMouseHandler {
  WheelMouseHandler({this.pointerCell});

  CellOffset? Function()? pointerCell;

  static int? _wheelCode(TerminalMouseButton b) => switch (b) {
    TerminalMouseButton.wheelUp => 64,
    TerminalMouseButton.wheelDown => 65,
    TerminalMouseButton.wheelLeft => 66,
    TerminalMouseButton.wheelRight => 67,
    _ => null,
  };

  @override
  String? call(TerminalMouseEvent event) {
    final code = _wheelCode(event.button);
    if (code == null) return _button(event);
    // Wheels only ever report the press, and only when the app asked for it.
    if (event.buttonState != TerminalMouseButtonState.down) return null;
    if (!event.state.mouseMode.reportScroll) return null;

    final pos = pointerCell?.call() ?? event.position;
    return encode(code, pos.x + 1, pos.y + 1, event.state.mouseReportMode);
  }

  static String? _button(TerminalMouseEvent event) {
    // reportScroll: the modes that report releases too, not only presses.
    if (event.button != TerminalMouseButton.left || !event.state.mouseMode.reportScroll) {
      return defaultMouseHandler(event);
    }
    if (event.buttonState == TerminalMouseButtonState.down) return null;
    final press = defaultMouseHandler(TerminalMouseEvent(
      button: event.button,
      buttonState: TerminalMouseButtonState.down,
      position: event.position,
      state: event.state,
      platform: event.platform,
    ));
    return '${press ?? ''}${defaultMouseHandler(event) ?? ''}';
  }

  /// Encodes a press of [code] at 1-based column [x], row [y].
  static String? encode(int code, int x, int y, MouseReportMode mode) {
    switch (mode) {
      case MouseReportMode.sgr:
        return '\x1b[<$code;$x;${y}M';
      case MouseReportMode.urxvt:
        return '\x1b[${32 + code};$x;${y}M';
      case MouseReportMode.normal:
      case MouseReportMode.utf:
        final limit = mode == MouseReportMode.normal ? 223 : 2015;
        String coord(int v) => v > limit ? '\x00' : String.fromCharCode(32 + v);
        return '\x1b[M${String.fromCharCode(32 + code)}${coord(x)}${coord(y)}';
    }
  }
}

/// Keeps xterm's own scrollables out of the alternate screen, where the pane
/// sends the wheel itself (see [WheelSteps]).
///
/// xterm 4.0.0 reports the wheel through an "infinite" scroll view that stops
/// listening for good once its scroll position is replaced, which happens when
/// the pane is moved (split, closed neighbour) or the display scale changes:
/// full-screen apps in that pane could no longer be scrolled with the mouse.
class TerminalScrollBehavior extends MaterialScrollBehavior {
  const TerminalScrollBehavior(this.terminal);

  final Terminal terminal;

  @override
  ScrollPhysics getScrollPhysics(BuildContext context) =>
      _MainScreenPhysics(terminal, parent: super.getScrollPhysics(context));

  @override
  bool shouldNotify(TerminalScrollBehavior oldDelegate) => oldDelegate.terminal != terminal;
}

class _MainScreenPhysics extends ScrollPhysics {
  const _MainScreenPhysics(this.terminal, {super.parent});

  final Terminal terminal;

  @override
  _MainScreenPhysics applyTo(ScrollPhysics? ancestor) =>
      _MainScreenPhysics(terminal, parent: buildParent(ancestor));

  @override
  bool shouldAcceptUserOffset(ScrollMetrics position) =>
      !terminal.isUsingAltBuffer && super.shouldAcceptUserOffset(position);
}

/// Turns pixel scrolling (mouse wheel or macOS trackpad) into wheel steps for
/// full-screen apps.
///
/// On macOS a two-finger scroll arrives as a pan-zoom gesture, not as wheel
/// events. In the alternate screen xterm's scrollback [Scrollable] (empty
/// there) wins that gesture over the one that reports the wheel, so the
/// gesture was lost and Claude Code, vim, less… could not be scrolled.
class WheelSteps {
  var _sent = 0;
  var _wheel = 0.0;

  /// A new gesture starts; [update] then receives its cumulative pan.
  void start() => _sent = 0;

  /// Wheel steps still to send for a cumulative vertical pan of [panDy]
  /// pixels: positive scrolls up (towards older output), negative down.
  int update(double panDy, double lineHeight) {
    if (lineHeight <= 0) return 0;
    final lines = (panDy / lineHeight).truncate();
    final delta = lines - _sent;
    _sent = lines;
    return delta;
  }

  /// Wheel steps for one mouse-wheel event of [dy] pixels (positive is down),
  /// signed as in [update]. Fractions of a line add up across events.
  int addWheel(double dy, double lineHeight) {
    if (lineHeight <= 0) return 0;
    _wheel -= dy / lineHeight;
    final steps = _wheel.truncate();
    _wheel -= steps;
    return steps;
  }

  /// Sends one wheel step to [terminal]: as a mouse report when the app tracks
  /// the mouse, otherwise as an arrow key, like xterm's own wheel handling.
  static void send(Terminal terminal, {required bool up, required CellOffset at}) {
    final handled = terminal.mouseInput(
      up ? TerminalMouseButton.wheelUp : TerminalMouseButton.wheelDown,
      TerminalMouseButtonState.down,
      at,
    );
    if (!handled) terminal.keyInput(up ? TerminalKey.arrowUp : TerminalKey.arrowDown);
  }
}
