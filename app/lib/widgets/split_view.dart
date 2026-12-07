import 'package:flutter/material.dart';

import '../models/layout.dart';
import '../state/app_state.dart';
import 'terminal_pane.dart';

const _dividerSize = 5.0;

/// Renders a workspace's split tree recursively.
class SplitView extends StatelessWidget {
  const SplitView({super.key, required this.state, required this.workspace, required this.node});

  final AppState state;
  final Workspace workspace;
  final LayoutNode node;

  @override
  Widget build(BuildContext context) {
    final n = node;
    switch (n) {
      case PaneNode(:final paneId):
        final session = state.sessions[paneId];
        if (session == null) return const SizedBox.shrink();
        return TerminalPane(
          key: session.viewKey,
          state: state,
          session: session,
          active: workspace.activePaneId == paneId,
        );
      case SplitNode(:final axis):
        final horizontal = axis == SplitAxis.horizontal;
        return LayoutBuilder(builder: (context, c) {
          final total = (horizontal ? c.maxWidth : c.maxHeight) - _dividerSize;
          final first = (total * n.ratio).clamp(0.0, total);
          final a = SplitView(state: state, workspace: workspace, node: n.a);
          final b = SplitView(state: state, workspace: workspace, node: n.b);
          final divider = _Divider(
            horizontal: horizontal,
            onDrag: (delta) => state.setRatio(n, n.ratio + delta / total),
          );
          return horizontal
              ? Row(children: [SizedBox(width: first, child: a), divider, Expanded(child: b)])
              : Column(children: [SizedBox(height: first, child: a), divider, Expanded(child: b)]);
        });
    }
  }
}

class _Divider extends StatefulWidget {
  const _Divider({required this.horizontal, required this.onDrag});
  final bool horizontal;
  final ValueChanged<double> onDrag;

  @override
  State<_Divider> createState() => _DividerState();
}

class _DividerState extends State<_Divider> {
  bool _hover = false;

  @override
  Widget build(BuildContext context) {
    final scheme = Theme.of(context).colorScheme;
    return MouseRegion(
      cursor: widget.horizontal ? SystemMouseCursors.resizeColumn : SystemMouseCursors.resizeRow,
      onEnter: (_) => setState(() => _hover = true),
      onExit: (_) => setState(() => _hover = false),
      child: GestureDetector(
        behavior: HitTestBehavior.opaque,
        onPanUpdate: (d) => widget.onDrag(widget.horizontal ? d.delta.dx : d.delta.dy),
        child: Container(
          width: widget.horizontal ? _dividerSize : null,
          height: widget.horizontal ? null : _dividerSize,
          color: _hover ? scheme.primary.withValues(alpha: 0.5) : scheme.surface,
        ),
      ),
    );
  }
}
