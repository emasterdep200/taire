import 'dart:async';

import 'package:flutter/foundation.dart';
import 'package:flutter/services.dart';

import '../models/window_frame.dart';

/// Keeps separate Taire windows (each its own process) joined: dropping one next
/// to another snaps it, and resizing one resizes those joined to it.
///
/// There is no channel between the processes: the window the user is handling
/// (the active one) places the others through the window manager, and the others
/// do nothing.
class WindowMagnet {
  WindowMagnet({this.channel = const MethodChannel('taire/window')});

  final MethodChannel channel;

  /// Whether this platform lets us place windows (Linux with X11/XWayland).
  final supported = ValueNotifier<bool>(false);
  bool enabled = false;

  static const _quiet = Duration(milliseconds: 180);
  static const _snapRetry = Duration(milliseconds: 250);
  static const _maxSnapTries = 40; // ~10 s holding the button without moving

  WindowFrame? _last;

  // Gesture in progress: the frame it started from and the windows around it.
  WindowFrame? _from;
  List<WindowFrame>? _peers;
  final _adjusted = <int>{};
  bool _applying = false;
  Timer? _quietTimer;

  /// Frame we asked for ourselves: reaching it is not a user gesture.
  WindowFrame? _expected;
  Timer? _expectedTimer;
  Timer? _snapTimer;
  Timer? _cascadeTimer;

  Future<void> start() async {
    channel.setMethodCallHandler((call) async {
      if (call.method == 'changed') _onChanged(WindowFrame.fromMap(call.arguments as Map));
    });
    try {
      final own = await channel.invokeMapMethod<Object?, Object?>('self');
      if (own == null) return;
      _last ??= WindowFrame.fromMap(own);
      supported.value = true;
    } on MissingPluginException {
      // Wayland without XWayland, macOS, Windows, tests.
    }
  }

  void _onChanged(WindowFrame now) {
    final before = _last;
    _last = now;
    final expected = _expected;
    if (expected != null) {
      if (now.sameRect(expected, tolerance: joinTolerance)) _clearExpected();
      return;
    }
    if (before == null || now.sameRect(before)) return;
    _snapTimer?.cancel();
    // Not ours to react to: a joined window moved us, or (un)maximizing.
    if (!enabled || !now.active || !now.normal || !before.normal) {
      _endGesture();
      return;
    }
    if (_from == null) {
      _from = before;
      _loadPeers(before);
    }
    _quietTimer?.cancel();
    _quietTimer = Timer(_quiet, _gestureQuiet);
    _follow();
  }

  Future<void> _loadPeers(WindowFrame gesture) async {
    final found = await peers();
    if (!identical(_from, gesture)) return;
    _peers = [for (final p in found) if (p.normal) p];
    await _follow();
  }

  /// Applies the gesture so far; changes arriving meanwhile are merged.
  Future<void> _follow() async {
    if (_applying) return;
    _applying = true;
    try {
      WindowFrame? done;
      while (true) {
        final from = _from, around = _peers, now = _last;
        if (from == null || around == null || now == null || identical(now, done)) return;
        done = now;
        if (now.sameSize(from) && !now.sameRect(from)) continue; // a move: they stay
        final next = {for (final f in followResize(from, now, around)) f.id: f};
        for (final p in around) {
          if (next[p.id] case final f?) {
            _adjusted.add(p.id);
            await _setFrame(f);
          } else if (_adjusted.remove(p.id)) {
            await _setFrame(p); // resized back to where the gesture started
          }
        }
      }
    } finally {
      _applying = false;
    }
  }

  void _endGesture() {
    _quietTimer?.cancel();
    _from = null;
    _peers = null;
    _adjusted.clear();
  }

  Future<void> _gestureQuiet() async {
    final from = _from, now = _last;
    await _follow();
    _endGesture();
    if (from != null && now != null && now.sameSize(from)) await _trySnap(now, 0);
  }

  /// Joins the window to a close one. The window manager ignores us while the
  /// user still holds the window, and nothing tells when it is dropped: retry.
  Future<void> _trySnap(WindowFrame dropped, int tries) async {
    final around = [for (final p in await peers()) if (p.normal) p];
    final area = await _workArea();
    if (area == null || !identical(_last, dropped) || !enabled) return;
    final target = snapToPeers(dropped, around, area);
    if (target == null || target.sameRect(dropped, tolerance: joinTolerance)) return;
    _expect(target);
    await _setFrame(target);
    _snapTimer?.cancel();
    _snapTimer = Timer(_snapRetry, () {
      _clearExpected();
      if (identical(_last, dropped) && tries < _maxSnapTries) _trySnap(dropped, tries + 1);
    });
  }

  /// Moves this window off another one it exactly covers (desktops that center
  /// new windows), so opening it is noticeable. Keeps looking for a moment, in
  /// the background: the desktop places the window some time after we start.
  Future<void> cascade() async {
    if (supported.value) unawaited(_cascade(20));
  }

  Future<void> _cascade(int tries) async {
    final own = await channel.invokeMapMethod<Object?, Object?>('self');
    final others = await peers();
    if (own == null || others.isEmpty) return;
    final me = WindowFrame.fromMap(own);
    if (me.normal && others.any((p) => p.sameRect(me, tolerance: joinTolerance))) {
      const step = 48;
      final target = me.withEdges(
          left: me.left + step, top: me.top + step, right: me.right + step, bottom: me.bottom + step);
      _expect(target);
      await _setFrame(target);
    }
    if (tries > 1) _cascadeTimer = Timer(const Duration(milliseconds: 100), () => _cascade(tries - 1));
  }

  /// Puts every Taire window of this desktop in equal columns. False if this is
  /// the only one.
  Future<bool> arrangeSideBySide() async {
    final own = await channel.invokeMapMethod<Object?, Object?>('self');
    final area = await _workArea();
    final others = await peers();
    if (own == null || area == null || others.isEmpty) return false;
    final me = WindowFrame.fromMap(own);
    for (final f in sideBySide([me, ...others], area)) {
      if (f.id == me.id) _expect(f);
      await _setFrame(f);
    }
    return true;
  }

  void _expect(WindowFrame target) {
    _endGesture();
    _expected = target;
    _expectedTimer?.cancel();
    _expectedTimer = Timer(const Duration(milliseconds: 600), _clearExpected);
  }

  void _clearExpected() {
    _expectedTimer?.cancel();
    _expected = null;
  }

  Future<List<WindowFrame>> peers() async => [
        for (final m in await channel.invokeListMethod<Object?>('peers') ?? const [])
          WindowFrame.fromMap(m as Map)
      ];

  Future<WindowFrame?> _workArea() async {
    final m = await channel.invokeMapMethod<Object?, Object?>('workArea');
    return m == null ? null : WindowFrame.fromMap(m);
  }

  Future<void> _setFrame(WindowFrame f) => channel.invokeMethod('setFrame', f.toMap());

  void dispose() {
    _quietTimer?.cancel();
    _expectedTimer?.cancel();
    _snapTimer?.cancel();
    _cascadeTimer?.cancel();
    channel.setMethodCallHandler(null);
    supported.dispose();
  }
}
