import 'package:flutter/widgets.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:terminal_ex/models/layout.dart';

void main() {
  Workspace fourPanes() {
    // ┌───┬───┐
    // │ 1 │ 2 │
    // ├───┼───┤
    // │ 3 │ 4 │
    // └───┴───┘
    final ws = Workspace(id: 1, name: 'A', root: PaneNode(1), activePaneId: 1);
    ws.splitPane(1, 2, SplitAxis.horizontal);
    ws.splitPane(1, 3, SplitAxis.vertical);
    ws.splitPane(2, 4, SplitAxis.vertical);
    return ws;
  }

  test('split creates panes in visual order and focuses the new one', () {
    final ws = fourPanes();
    expect(ws.paneIds, [1, 3, 2, 4]);
    expect(ws.activePaneId, 4);
  });

  test('neighbor navigation follows geometry', () {
    final ws = fourPanes();
    expect(ws.neighbor(1, AxisDirection.right), 2);
    expect(ws.neighbor(1, AxisDirection.down), 3);
    expect(ws.neighbor(4, AxisDirection.up), 2);
    expect(ws.neighbor(4, AxisDirection.left), 3);
    expect(ws.neighbor(1, AxisDirection.left), isNull);
  });

  test('removing a pane collapses its parent and moves focus', () {
    final ws = fourPanes();
    ws.activePaneId = 3;
    expect(ws.removePane(3), isTrue);
    expect(ws.paneIds, [1, 2, 4]);
    expect(ws.activePaneId, 1);
    expect(ws.paneRects()[1], const Rect.fromLTWH(0, 0, 0.5, 1));

    ws.removePane(1);
    ws.removePane(2);
    ws.removePane(4);
    expect(ws.isEmpty, isTrue);
    expect(ws.activePaneId, isNull);
    expect(ws.removePane(99), isFalse);
  });

  test('json round trip', () {
    final ws = fourPanes();
    (ws.root as SplitNode).ratio = 0.3;
    final copy = LayoutNode.fromJson(ws.root!.toJson());
    final ws2 = Workspace(id: 2, name: 'B', root: copy);
    expect(ws2.paneIds, ws.paneIds);
    expect(ws2.paneRects(), ws.paneRects());
  });
}
