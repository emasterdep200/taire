import 'package:flutter/material.dart';

import '../models/layout.dart';
import '../state/app_state.dart';

class WorkspaceBar extends StatelessWidget {
  const WorkspaceBar({super.key, required this.state});
  final AppState state;

  @override
  Widget build(BuildContext context) {
    final scheme = Theme.of(context).colorScheme;
    return Container(
      height: 34,
      color: scheme.surfaceContainer,
      padding: const EdgeInsets.symmetric(horizontal: 6),
      child: Row(
        children: [
          Expanded(
            child: ListView(
              scrollDirection: Axis.horizontal,
              children: [
                for (var i = 0; i < state.workspaces.length; i++)
                  _Tab(state: state, index: i, selected: i == state.activeIndex),
                IconButton(
                  tooltip: 'Nuevo workspace (Ctrl+Shift+T)',
                  iconSize: 18,
                  onPressed: state.newWorkspace,
                  icon: const Icon(Icons.add),
                ),
              ],
            ),
          ),
          _Action(Icons.vertical_split, 'Dividir lado a lado (Ctrl+Shift+H)',
              () => state.split(SplitAxis.horizontal)),
          _Action(Icons.horizontal_split, 'Dividir arriba/abajo (Ctrl+Shift+E)',
              () => state.split(SplitAxis.vertical)),
          _Action(Icons.close_fullscreen, 'Cerrar panel (Ctrl+Shift+W)', state.closeActivePane),
          _Action(Icons.manage_search, 'Historial (Ctrl+Shift+F)', state.toggleHistory),
          _Action(state.composerVisible ? Icons.keyboard_hide : Icons.keyboard,
              'Mostrar/ocultar composer (Ctrl+Shift+J)', state.toggleComposer),
        ],
      ),
    );
  }
}

class _Tab extends StatelessWidget {
  const _Tab({required this.state, required this.index, required this.selected});
  final AppState state;
  final int index;
  final bool selected;

  @override
  Widget build(BuildContext context) {
    final scheme = Theme.of(context).colorScheme;
    final ws = state.workspaces[index];
    return Padding(
      padding: const EdgeInsets.symmetric(horizontal: 2, vertical: 4),
      child: Material(
        color: selected ? scheme.primaryContainer : Colors.transparent,
        borderRadius: BorderRadius.circular(6),
        child: InkWell(
          borderRadius: BorderRadius.circular(6),
          onTap: () => state.switchWorkspace(index),
          onDoubleTap: () => _rename(context),
          child: Padding(
            padding: const EdgeInsets.only(left: 10, right: 4),
            child: Row(
              children: [
                Text(
                  index < 9 ? '${index + 1}  ${ws.name}' : ws.name,
                  style: TextStyle(
                    fontSize: 12,
                    color: selected ? scheme.onPrimaryContainer : scheme.onSurfaceVariant,
                  ),
                ),
                Text('  ${ws.paneIds.length}',
                    style: TextStyle(fontSize: 10, color: scheme.outline)),
                IconButton(
                  tooltip: 'Cerrar workspace',
                  visualDensity: VisualDensity.compact,
                  iconSize: 14,
                  onPressed: () => state.closeWorkspace(index),
                  icon: const Icon(Icons.close),
                ),
              ],
            ),
          ),
        ),
      ),
    );
  }
}

extension on _Tab {
  Future<void> _rename(BuildContext context) async {
    final ctrl = TextEditingController(text: state.workspaces[index].name);
    final name = await showDialog<String>(
      context: context,
      builder: (ctx) => AlertDialog(
        title: const Text('Renombrar workspace'),
        content: TextField(
          controller: ctrl,
          autofocus: true,
          onSubmitted: (v) => Navigator.pop(ctx, v),
        ),
        actions: [
          TextButton(onPressed: () => Navigator.pop(ctx), child: const Text('Cancelar')),
          FilledButton(onPressed: () => Navigator.pop(ctx, ctrl.text), child: const Text('Guardar')),
        ],
      ),
    );
    ctrl.dispose();
    if (name != null) state.renameWorkspace(index, name);
  }
}

class _Action extends StatelessWidget {
  const _Action(this.icon, this.tooltip, this.onPressed);
  final IconData icon;
  final String tooltip;
  final VoidCallback onPressed;

  @override
  Widget build(BuildContext context) =>
      IconButton(tooltip: tooltip, iconSize: 18, onPressed: onPressed, icon: Icon(icon));
}
