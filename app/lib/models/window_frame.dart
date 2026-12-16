import 'dart:math' as math;

/// Where a window is on screen, in physical pixels (what the user sees, without
/// invisible shadows).
class WindowFrame {
  const WindowFrame(this.id, this.left, this.top, this.right, this.bottom,
      {this.normal = true, this.active = false});

  factory WindowFrame.fromMap(Map<Object?, Object?> m) {
    final x = m['x'] as int, y = m['y'] as int;
    return WindowFrame(m['id'] as int? ?? 0, x, y, x + (m['w'] as int), y + (m['h'] as int),
        normal: m['normal'] as bool? ?? true, active: m['active'] as bool? ?? false);
  }

  final int id;
  final int left, top, right, bottom;

  /// Neither maximized, tiled by the desktop nor full screen.
  final bool normal;
  final bool active;

  int get width => right - left;
  int get height => bottom - top;

  WindowFrame withEdges({int? left, int? top, int? right, int? bottom}) => WindowFrame(
      id, left ?? this.left, top ?? this.top, right ?? this.right, bottom ?? this.bottom,
      normal: normal, active: active);

  bool sameRect(WindowFrame o, {int tolerance = 0}) =>
      _near(left, o.left, tolerance) &&
      _near(top, o.top, tolerance) &&
      _near(right, o.right, tolerance) &&
      _near(bottom, o.bottom, tolerance);

  bool sameSize(WindowFrame o) => width == o.width && height == o.height;

  Map<String, int> toMap() => {'id': id, 'x': left, 'y': top, 'w': width, 'h': height};

  @override
  String toString() => 'WindowFrame($id: $left,$top → $right,$bottom)';
}

bool _near(int a, int b, int tolerance) => (a - b).abs() <= tolerance;

/// Edges this close count as joined.
const joinTolerance = 3;

/// Dropping a window this close to another one joins them.
const snapDistance = 28;

/// The magnet never makes a window smaller than this.
const minWindowWidth = 320, minWindowHeight = 200;

int _overlap(int a1, int a2, int b1, int b2) => math.min(a2, b2) - math.max(a1, b1);

/// Whether two windows share a border.
bool touching(WindowFrame a, WindowFrame b) {
  final sideBySide =
      _near(a.right, b.left, joinTolerance) || _near(b.right, a.left, joinTolerance);
  final stacked = _near(a.bottom, b.top, joinTolerance) || _near(b.bottom, a.top, joinTolerance);
  return (sideBySide && _overlap(a.top, a.bottom, b.top, b.bottom) > joinTolerance) ||
      (stacked && _overlap(a.left, a.right, b.left, b.right) > joinTolerance);
}

/// The user resized a window [from] → [to]: new frames for the windows joined to
/// it, directly or through others. Every border lying on a moved edge follows
/// it, so the windows behave like the panes of a split.
List<WindowFrame> followResize(WindowFrame from, WindowFrame to, List<WindowFrame> peers) {
  final group = <WindowFrame>[from];
  final rest = [...peers];
  for (var i = 0; i < group.length; i++) {
    rest.removeWhere((p) {
      if (!touching(group[i], p)) return false;
      group.add(p);
      return true;
    });
  }

  int moved(int edge, int from1, int to1, int from2, int to2) {
    if (from1 != to1 && _near(edge, from1, joinTolerance)) return to1;
    if (from2 != to2 && _near(edge, from2, joinTolerance)) return to2;
    return edge;
  }

  final out = <WindowFrame>[];
  for (final p in group.skip(1)) {
    var l = moved(p.left, from.left, to.left, from.right, to.right);
    var r = moved(p.right, from.right, to.right, from.left, to.left);
    var t = moved(p.top, from.top, to.top, from.bottom, to.bottom);
    var b = moved(p.bottom, from.bottom, to.bottom, from.top, to.top);
    // Too small: push the far border, so the shared one stays joined.
    if (r - l < minWindowWidth) l != p.left ? r = l + minWindowWidth : l = r - minWindowWidth;
    if (b - t < minWindowHeight) t != p.top ? b = t + minWindowHeight : t = b - minWindowHeight;
    final next = p.withEdges(left: l, top: t, right: r, bottom: b);
    if (!next.sameRect(p)) out.add(next);
  }
  return out;
}

/// Where a window dropped at [moved] should go: next to the closest window
/// within [snapDistance], matching its height (or width, if stacked). Null when
/// nothing is close enough or it would not fit in [area].
WindowFrame? snapToPeers(WindowFrame moved, List<WindowFrame> peers, WindowFrame area) {
  WindowFrame? best;
  var bestDistance = snapDistance + 1;
  void consider(int distance, WindowFrame target) {
    if (distance.abs() >= bestDistance) return;
    final fitted = target.withEdges(
      left: math.max(target.left, area.left),
      top: math.max(target.top, area.top),
      right: math.min(target.right, area.right),
      bottom: math.min(target.bottom, area.bottom),
    );
    if (fitted.width < minWindowWidth || fitted.height < minWindowHeight) return;
    bestDistance = distance.abs();
    best = fitted;
  }

  for (final p in peers) {
    if (_overlap(moved.top, moved.bottom, p.top, p.bottom) > 0) {
      consider(moved.left - p.right,
          moved.withEdges(left: p.right, right: p.right + moved.width, top: p.top, bottom: p.bottom));
      consider(moved.right - p.left,
          moved.withEdges(left: p.left - moved.width, right: p.left, top: p.top, bottom: p.bottom));
    }
    if (_overlap(moved.left, moved.right, p.left, p.right) > 0) {
      consider(moved.top - p.bottom,
          moved.withEdges(top: p.bottom, bottom: p.bottom + moved.height, left: p.left, right: p.right));
      consider(moved.bottom - p.top,
          moved.withEdges(top: p.top - moved.height, bottom: p.top, left: p.left, right: p.right));
    }
  }
  return best;
}

/// [windows] as equal columns filling [area], keeping their left-to-right order.
List<WindowFrame> sideBySide(List<WindowFrame> windows, WindowFrame area) {
  final sorted = [...windows]..sort((a, b) => a.left.compareTo(b.left));
  final n = sorted.length;
  return [
    for (var i = 0; i < n; i++)
      sorted[i].withEdges(
        left: area.left + area.width * i ~/ n,
        right: area.left + area.width * (i + 1) ~/ n,
        top: area.top,
        bottom: area.bottom,
      ),
  ];
}
