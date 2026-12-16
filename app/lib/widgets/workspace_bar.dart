import 'package:flutter/material.dart';

import '../l10n.dart';
import '../models/layout.dart';
import '../models/library.dart';
import '../state/app_state.dart';
import 'inline_name_editor.dart';
import 'help_dialog.dart';
import 'library_dialog.dart';
import 'theme_picker.dart';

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
                  tooltip: tr('Nuevo workspace (Ctrl+Shift+T)'),
                  iconSize: 18,
                  onPressed: state.newWorkspace,
                  icon: const Icon(Icons.add),
                ),
              ],
            ),
          ),
          _SpacesMenu(state: state),
          _WindowsMenu(state: state),
          _Action(Icons.vertical_split, tr('Dividir lado a lado (Ctrl+Shift+H)'),
              () => state.split(SplitAxis.horizontal)),
          _Action(Icons.horizontal_split, tr('Dividir arriba/abajo (Ctrl+Shift+E)'),
              () => state.split(SplitAxis.vertical)),
          _Action(Icons.close_fullscreen, tr('Cerrar panel (Ctrl+Shift+W)'), state.closeActivePane),
          _Action(Icons.manage_search, tr('Historial (Ctrl+Shift+F)'), state.toggleHistory),
          _Action(Icons.palette_outlined, tr('Temas'), () => showThemePicker(context, state)),
          _LangMenu(state: state),
          _Action(Icons.info_outline, tr('Ayuda: atajos y cómo funciona (F1)'),
              () => showHelpDialog(context, state)),
          _Action(state.composerVisible ? Icons.keyboard_hide : Icons.keyboard,
              tr('Mostrar/ocultar composer (Ctrl+Shift+J)'), state.toggleComposer),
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
    final renaming = state.renamingWorkspace == index;
    final fg = selected ? scheme.onPrimaryContainer : scheme.onSurfaceVariant;
    return Padding(
      padding: const EdgeInsets.symmetric(horizontal: 2, vertical: 4),
      child: Material(
        color: selected ? scheme.primaryContainer : Colors.transparent,
        borderRadius: BorderRadius.circular(6),
        child: InkWell(
          borderRadius: BorderRadius.circular(6),
          onTap: renaming ? null : () => state.switchWorkspace(index),
          onDoubleTap: renaming ? null : () => state.startRenameWorkspace(index),
          onSecondaryTapUp: renaming ? null : (d) => _menu(context, d.globalPosition),
          child: Tooltip(
            message: tr('Doble clic o Ctrl+Shift+R para renombrar · clic derecho para más'),
            waitDuration: const Duration(milliseconds: 800),
            child: Padding(
              padding: const EdgeInsets.only(left: 10, right: 4),
              child: Row(
                children: [
                  if (index < 9)
                    Text('${index + 1}  ', style: TextStyle(fontSize: 12, color: fg)),
                  if (renaming)
                    InlineNameEditor(initial: ws.name, onDone: state.finishRenameWorkspace)
                  else
                    Text(ws.name, style: TextStyle(fontSize: 12, color: fg)),
                  Text('  ${ws.paneIds.length}',
                      style: TextStyle(fontSize: 10, color: scheme.outline)),
                  IconButton(
                    tooltip: tr('Cerrar workspace'),
                    visualDensity: VisualDensity.compact,
                    iconSize: 14,
                    onPressed: () => state.closeWorkspace(index),
                    icon: Icon(Icons.close),
                  ),
                ],
              ),
            ),
          ),
        ),
      ),
    );
  }

  Future<void> _menu(BuildContext context, Offset at) async {
    final choice = await showMenu<String>(
      context: context,
      position: RelativeRect.fromLTRB(at.dx, at.dy, at.dx, at.dy),
      items: [
        PopupMenuItem(value: 'rename', child: Text(tr('Renombrar'))),
        PopupMenuItem(value: 'close', child: Text(tr('Cerrar workspace'))),
      ],
    );
    switch (choice) {
      case 'rename':
        state.startRenameWorkspace(index);
      case 'close':
        state.closeWorkspace(index);
    }
  }
}

class _SpacesMenu extends StatelessWidget {
  const _SpacesMenu({required this.state});
  final AppState state;

  @override
  Widget build(BuildContext context) {
    final scheme = Theme.of(context).colorScheme;
    final space = state.currentSpace;
    return PopupMenuButton<String>(
      tooltip: tr('Espacios: guardar y abrir workspaces y global spaces'),
      position: PopupMenuPosition.under,
      onSelected: (v) => switch (v) {
        'saveWs' => showSaveToLibraryDialog(context, state, LibraryKind.workspace),
        'saveSpace' => showSaveToLibraryDialog(context, state, LibraryKind.space),
        'openWs' => showLibraryDialog(context, state),
        'openSpace' => showLibraryDialog(context, state, initial: LibraryKind.space),
        _ => null,
      },
      itemBuilder: (_) => [
        PopupMenuItem(enabled: false, height: 28, child: Text('WORKSPACE', style: _section(scheme))),
        PopupMenuItem(
            value: 'saveWs',
            child: ListTile(
                dense: true, leading: Icon(Icons.save_outlined), title: Text(tr('Guardar workspace…')))),
        PopupMenuItem(
            value: 'openWs',
            child: ListTile(
                dense: true,
                leading: Icon(Icons.tab_outlined),
                title: Text(tr('Abrir workspace…')),
                trailing: Text('Ctrl+Shift+O'))),
        const PopupMenuDivider(),
        PopupMenuItem(enabled: false, height: 28, child: Text('GLOBAL SPACE', style: _section(scheme))),
        PopupMenuItem(
            value: 'saveSpace',
            child: ListTile(
                dense: true,
                leading: Icon(Icons.save_as_outlined),
                title: Text(tr('Guardar global space…')))),
        PopupMenuItem(
            value: 'openSpace',
            child: ListTile(
                dense: true, leading: Icon(Icons.dashboard_outlined), title: Text(tr('Abrir global space…')))),
      ],
      child: Padding(
        padding: const EdgeInsets.symmetric(horizontal: 8, vertical: 6),
        child: Row(children: [
          Icon(Icons.dashboard_customize_outlined, size: 18, color: scheme.onSurfaceVariant),
          const SizedBox(width: 6),
          ConstrainedBox(
            constraints: const BoxConstraints(maxWidth: 160),
            child: Text(space ?? tr('Espacios'),
                overflow: TextOverflow.ellipsis,
                style: TextStyle(fontSize: 12, color: scheme.onSurfaceVariant)),
          ),
          Icon(Icons.arrow_drop_down, size: 18, color: scheme.onSurfaceVariant),
        ]),
      ),
    );
  }

  static TextStyle _section(ColorScheme scheme) =>
      TextStyle(fontSize: 10, letterSpacing: 1.2, color: scheme.outline, fontWeight: FontWeight.w600);
}

/// Separate windows and the magnet between them.
class _WindowsMenu extends StatelessWidget {
  const _WindowsMenu({required this.state});
  final AppState state;

  @override
  Widget build(BuildContext context) {
    final scheme = Theme.of(context).colorScheme;
    final magnet = state.magnet;
    return PopupMenuButton<VoidCallback>(
      tooltip: tr('Ventanas: abrir otra e imán'),
      position: PopupMenuPosition.under,
      onSelected: (action) => action(),
      itemBuilder: (_) => [
        PopupMenuItem(
            value: state.newWindow,
            child: ListTile(
                dense: true,
                leading: const Icon(Icons.open_in_new),
                title: Text(tr('Nueva ventana en blanco')),
                trailing: const Text('Ctrl+Shift+N'))),
        if (magnet.supported.value) ...[
          const PopupMenuDivider(),
          PopupMenuItem(
              value: state.toggleMagnet,
              child: ListTile(
                  dense: true,
                  leading: Icon(magnet.enabled ? Icons.check_box : Icons.check_box_outline_blank),
                  title: Text(tr('Imán entre ventanas')),
                  trailing: const Text('Ctrl+Shift+D'))),
          PopupMenuItem(
              value: state.joinWindows,
              child: ListTile(
                  dense: true,
                  leading: const Icon(Icons.splitscreen),
                  title: Text(tr('Juntar lado a lado')),
                  trailing: const Text('Ctrl+Shift+G'))),
        ],
      ],
      child: Padding(
        padding: const EdgeInsets.symmetric(horizontal: 8, vertical: 6),
        child: Icon(Icons.open_in_new,
            size: 18, color: magnet.enabled ? scheme.primary : scheme.onSurfaceVariant),
      ),
    );
  }
}

/// Interface language: Español / English.
class _LangMenu extends StatelessWidget {
  const _LangMenu({required this.state});
  final AppState state;

  @override
  Widget build(BuildContext context) {
    final scheme = Theme.of(context).colorScheme;
    final lang = currentLang.value;
    return PopupMenuButton<AppLang>(
      tooltip: tr('Idioma de la interfaz'),
      position: PopupMenuPosition.under,
      onSelected: state.setLang,
      itemBuilder: (_) => [
        for (final l in AppLang.values)
          CheckedPopupMenuItem(value: l, checked: l == lang, child: Text(l.label)),
      ],
      child: Padding(
        padding: const EdgeInsets.symmetric(horizontal: 6, vertical: 6),
        child: Row(children: [
          Icon(Icons.translate, size: 18, color: scheme.onSurfaceVariant),
          const SizedBox(width: 3),
          Text(lang.name.toUpperCase(),
              style: TextStyle(fontSize: 11, color: scheme.onSurfaceVariant)),
        ]),
      ),
    );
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
