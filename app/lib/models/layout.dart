import 'dart:ui' show Rect, Offset;

import 'package:flutter/widgets.dart' show AxisDirection;

/// How a split arranges its two children.
/// [horizontal] = side by side (like `tmux split-window -h`), [vertical] = stacked.
enum SplitAxis { horizontal, vertical }

sealed class LayoutNode {
  Map<String, dynamic> toJson();

  static LayoutNode fromJson(Map<String, dynamic> j) => switch (j['type']) {
        'pane' => PaneNode(j['paneId'] as int),
        'split' => SplitNode(
            axis: SplitAxis.values.byName(j['axis'] as String),
            ratio: (j['ratio'] as num).toDouble(),
            a: LayoutNode.fromJson(j['a'] as Map<String, dynamic>),
            b: LayoutNode.fromJson(j['b'] as Map<String, dynamic>),
          ),
        _ => throw FormatException('unknown node type ${j['type']}'),
      };
}

class PaneNode extends LayoutNode {
  PaneNode(this.paneId);
  final int paneId;

  @override
  Map<String, dynamic> toJson() => {'type': 'pane', 'paneId': paneId};
}

class SplitNode extends LayoutNode {
  SplitNode({required this.axis, required this.a, required this.b, this.ratio = 0.5});
  final SplitAxis axis;
  double ratio;
  LayoutNode a;
  LayoutNode b;

  @override
  Map<String, dynamic> toJson() =>
      {'type': 'split', 'axis': axis.name, 'ratio': ratio, 'a': a.toJson(), 'b': b.toJson()};
}

/// A workspace: an independent binary split tree of panes.
class Workspace {
  Workspace({required this.id, required this.name, this.root, this.activePaneId});

  final int id;
  String name;
  LayoutNode? root;
  int? activePaneId;

  bool get isEmpty => root == null;

  /// Pane ids in visual order (left/top first).
  List<int> get paneIds {
    final out = <int>[];
    void walk(LayoutNode? n) {
      switch (n) {
        case PaneNode(:final paneId):
          out.add(paneId);
        case SplitNode(:final a, :final b):
          walk(a);
          walk(b);
        case null:
      }
    }

    walk(root);
    return out;
  }

  bool contains(int paneId) => paneIds.contains(paneId);

  /// Turns the leaf [target] into a split holding [target] and [newPane].
  void splitPane(int target, int newPane, SplitAxis axis) {
    LayoutNode visit(LayoutNode n) => switch (n) {
          PaneNode(:final paneId) when paneId == target =>
            SplitNode(axis: axis, a: n, b: PaneNode(newPane)),
          SplitNode() => n
            ..a = visit(n.a)
            ..b = visit(n.b),
          _ => n,
        };
    if (root == null) {
      root = PaneNode(newPane);
    } else {
      root = visit(root!);
    }
    activePaneId = newPane;
  }

  /// Removes a pane; its sibling takes the parent's place. Returns true if found.
  bool removePane(int id) {
    if (!contains(id)) return false;
    final order = paneIds;
    final idx = order.indexOf(id);

    LayoutNode? visit(LayoutNode n) {
      switch (n) {
        case PaneNode(:final paneId):
          return paneId == id ? null : n;
        case SplitNode():
          final a = visit(n.a);
          final b = visit(n.b);
          if (a == null) return b;
          if (b == null) return a;
          n
            ..a = a
            ..b = b;
          return n;
      }
    }

    root = visit(root!);
    if (activePaneId == id) {
      final rest = paneIds;
      activePaneId = rest.isEmpty ? null : rest[(idx - 1).clamp(0, rest.length - 1)];
    }
    return true;
  }

  /// Each pane's rectangle within the unit square.
  Map<int, Rect> paneRects() {
    final out = <int, Rect>{};
    void walk(LayoutNode? n, Rect r) {
      switch (n) {
        case PaneNode(:final paneId):
          out[paneId] = r;
        case SplitNode(:final axis, :final ratio, :final a, :final b):
          if (axis == SplitAxis.horizontal) {
            final x = r.left + r.width * ratio;
            walk(a, Rect.fromLTRB(r.left, r.top, x, r.bottom));
            walk(b, Rect.fromLTRB(x, r.top, r.right, r.bottom));
          } else {
            final y = r.top + r.height * ratio;
            walk(a, Rect.fromLTRB(r.left, r.top, r.right, y));
            walk(b, Rect.fromLTRB(r.left, y, r.right, r.bottom));
          }
        case null:
      }
    }

    walk(root, const Rect.fromLTWH(0, 0, 1, 1));
    return out;
  }

  /// The closest pane in [dir] from [from], or null if none.
  int? neighbor(int from, AxisDirection dir) {
    const eps = 1e-6;
    final rects = paneRects();
    final r = rects[from];
    if (r == null) return null;

    double overlap(double a0, double a1, double b0, double b1) =>
        (a1 < b1 ? a1 : b1) - (a0 > b0 ? a0 : b0);

    int? best;
    double bestDist = double.infinity, bestOverlap = -1;
    for (final MapEntry(key: id, value: c) in rects.entries) {
      if (id == from) continue;
      final (double dist, double ov) = switch (dir) {
        AxisDirection.right => (c.left - r.right, overlap(r.top, r.bottom, c.top, c.bottom)),
        AxisDirection.left => (r.left - c.right, overlap(r.top, r.bottom, c.top, c.bottom)),
        AxisDirection.down => (c.top - r.bottom, overlap(r.left, r.right, c.left, c.right)),
        AxisDirection.up => (r.top - c.bottom, overlap(r.left, r.right, c.left, c.right)),
      };
      if (dist < -eps || ov <= eps) continue;
      if (dist < bestDist - eps || ((dist - bestDist).abs() <= eps && ov > bestOverlap)) {
        best = id;
        bestDist = dist;
        bestOverlap = ov;
      }
    }
    return best;
  }

  /// Center of a pane, handy for tests/debugging.
  Offset? centerOf(int id) => paneRects()[id]?.center;
}
