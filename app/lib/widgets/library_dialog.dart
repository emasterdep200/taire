import 'package:flutter/material.dart';

import '../l10n.dart';
import '../models/library.dart';
import '../state/app_state.dart';

String _kindLabel(LibraryKind k) => k == LibraryKind.space ? 'global space' : 'workspace';

/// Asks for a name and saves the active workspace or the global space,
/// confirming before overwriting an entry with the same name.
Future<void> showSaveToLibraryDialog(BuildContext context, AppState state, LibraryKind kind) async {
  final existing = await state.library(kind).catchError((_) => <LibraryEntry>[]);
  if (!context.mounted) return;
  final initial = kind == LibraryKind.space ? (state.currentSpace ?? '') : state.active.name;
  final name = await showDialog<String>(
    context: context,
    builder: (_) => _SaveDialog(kind: kind, initial: initial, existing: existing),
  );
  if (name == null) return;
  if (kind == LibraryKind.space) {
    await state.saveSpaceToLibrary(name);
  } else {
    await state.saveWorkspaceToLibrary(name);
  }
}

class _SaveDialog extends StatefulWidget {
  const _SaveDialog({required this.kind, required this.initial, required this.existing});
  final LibraryKind kind;
  final String initial;
  final List<LibraryEntry> existing;

  @override
  State<_SaveDialog> createState() => _SaveDialogState();
}

class _SaveDialogState extends State<_SaveDialog> {
  late final _ctrl = TextEditingController(text: widget.initial)
    ..selection = TextSelection(baseOffset: 0, extentOffset: widget.initial.length);

  @override
  void initState() {
    super.initState();
    _ctrl.addListener(() => setState(() {}));
  }

  @override
  void dispose() {
    _ctrl.dispose();
    super.dispose();
  }

  bool get _overwrites => widget.existing.any((e) => e.name == _ctrl.text.trim());

  void _submit() {
    if (_ctrl.text.trim().isEmpty) return;
    Navigator.pop(context, _ctrl.text.trim());
  }

  @override
  Widget build(BuildContext context) {
    final scheme = Theme.of(context).colorScheme;
    final space = widget.kind == LibraryKind.space;
    return AlertDialog(
      title: Text(space ? tr('Guardar global space') : tr('Guardar workspace')),
      content: SizedBox(
        width: 420,
        child: Column(
          mainAxisSize: MainAxisSize.min,
          crossAxisAlignment: CrossAxisAlignment.start,
          children: [
            Text(
              space
                  ? tr('Guarda todos los workspaces abiertos (paneles, tamaños, carpetas y nombres) '
                      'para volver a abrirlos juntos.')
                  : tr('Guarda el workspace activo (paneles, tamaños, carpetas y nombres) '
                      'para abrirlo después como una pestaña nueva.'),
              style: TextStyle(fontSize: 12, color: scheme.onSurfaceVariant),
            ),
            const SizedBox(height: 12),
            TextField(
              controller: _ctrl,
              autofocus: true,
              maxLength: 60,
              decoration: InputDecoration(labelText: tr('Nombre')),
              onSubmitted: (_) => _submit(),
            ),
            if (_overwrites)
              Text(tr('Ya existe: se reemplazará.'),
                  style: TextStyle(fontSize: 12, color: scheme.tertiary)),
          ],
        ),
      ),
      actions: [
        TextButton(onPressed: () => Navigator.pop(context), child: Text(tr('Cancelar'))),
        FilledButton(
          onPressed: _ctrl.text.trim().isEmpty ? null : _submit,
          child: Text(_overwrites ? tr('Reemplazar') : tr('Guardar')),
        ),
      ],
    );
  }
}

/// Lists saved workspaces and global spaces to open or delete.
Future<void> showLibraryDialog(BuildContext context, AppState state,
        {LibraryKind initial = LibraryKind.workspace}) =>
    showDialog<void>(
      context: context,
      builder: (_) => _LibraryDialog(state: state, initial: initial),
    );

class _LibraryDialog extends StatelessWidget {
  const _LibraryDialog({required this.state, required this.initial});
  final AppState state;
  final LibraryKind initial;

  @override
  Widget build(BuildContext context) {
    return Dialog(
      child: SizedBox(
        width: 560,
        height: 480,
        child: DefaultTabController(
          length: 2,
          initialIndex: initial == LibraryKind.space ? 1 : 0,
          child: Column(
            children: [
              const TabBar(tabs: [
                Tab(icon: Icon(Icons.tab_outlined, size: 18), text: 'Workspaces'),
                Tab(icon: Icon(Icons.dashboard_outlined, size: 18), text: 'Global spaces'),
              ]),
              Expanded(
                child: TabBarView(children: [
                  _EntryList(state: state, kind: LibraryKind.workspace),
                  _EntryList(state: state, kind: LibraryKind.space),
                ]),
              ),
              Padding(
                padding: const EdgeInsets.fromLTRB(16, 4, 12, 12),
                child: Row(
                  children: [
                    Expanded(
                      child: Text(tr('Ctrl+Shift+O abre esta ventana'),
                          style: TextStyle(
                              fontSize: 11, color: Theme.of(context).colorScheme.outline)),
                    ),
                    TextButton(onPressed: () => Navigator.pop(context), child: Text(tr('Cerrar'))),
                  ],
                ),
              ),
            ],
          ),
        ),
      ),
    );
  }
}

class _EntryList extends StatefulWidget {
  const _EntryList({required this.state, required this.kind});
  final AppState state;
  final LibraryKind kind;

  @override
  State<_EntryList> createState() => _EntryListState();
}

class _EntryListState extends State<_EntryList> {
  late Future<List<LibraryEntry>> _entries = widget.state.library(widget.kind);

  void _reload() => setState(() => _entries = widget.state.library(widget.kind));

  Future<void> _open(LibraryEntry e) async {
    final state = widget.state;
    if (e.kind == LibraryKind.space) {
      final ok = await showDialog<bool>(
        context: context,
        builder: (ctx) => AlertDialog(
          title: Text(tr('Abrir «{name}»', {'name': e.name})),
          content: Text(
              tr('Se cerrarán todos los workspaces abiertos y sus terminales (los procesos que '
                  'estén corriendo terminarán). Si quieres conservarlos, guárdalos antes como '
                  'global space.')),
          actions: [
            TextButton(onPressed: () => Navigator.pop(ctx, false), child: Text(tr('Cancelar'))),
            FilledButton(onPressed: () => Navigator.pop(ctx, true), child: Text(tr('Abrir'))),
          ],
        ),
      );
      if (ok != true || !mounted) return;
    }
    Navigator.of(context).pop();
    if (e.kind == LibraryKind.space) {
      await state.openSpaceEntry(e);
    } else {
      await state.openWorkspaceEntry(e);
    }
  }

  Future<void> _delete(LibraryEntry e) async {
    final ok = await showDialog<bool>(
      context: context,
      builder: (ctx) => AlertDialog(
        title: Text(tr('Borrar «{name}»', {'name': e.name})),
        content: Text(tr('Se borrará este {kind} guardado. Lo que tengas abierto no cambia.',
            {'kind': _kindLabel(e.kind)})),
        actions: [
          TextButton(onPressed: () => Navigator.pop(ctx, false), child: Text(tr('Cancelar'))),
          FilledButton(onPressed: () => Navigator.pop(ctx, true), child: Text(tr('Borrar'))),
        ],
      ),
    );
    if (ok != true) return;
    await widget.state.deleteLibraryEntry(e);
    _reload();
  }

  @override
  Widget build(BuildContext context) {
    final scheme = Theme.of(context).colorScheme;
    return FutureBuilder<List<LibraryEntry>>(
      future: _entries,
      builder: (context, snap) {
        if (snap.hasError) return Center(child: Text(tr('Error: {error}', {'error': snap.error})));
        if (!snap.hasData) return const Center(child: CircularProgressIndicator());
        final entries = snap.data!;
        if (entries.isEmpty) {
          return Center(
            child: Padding(
              padding: const EdgeInsets.all(24),
              child: Text(
                widget.kind == LibraryKind.space
                    ? tr('No hay global spaces guardados.\nUsa el menú Espacios › Guardar global space.')
                    : tr('No hay workspaces guardados.\nUsa el menú Espacios › Guardar workspace.'),
                textAlign: TextAlign.center,
                style: TextStyle(color: scheme.onSurfaceVariant),
              ),
            ),
          );
        }
        return ListView.separated(
          padding: const EdgeInsets.symmetric(vertical: 8),
          itemCount: entries.length,
          separatorBuilder: (_, _) => const Divider(height: 1),
          itemBuilder: (_, i) {
            final e = entries[i];
            final current =
                e.kind == LibraryKind.space && e.name == widget.state.currentSpace;
            final detail = e.kind == LibraryKind.space
                ? tr('{n} workspaces · {panes} paneles · {names}', {
                    'n': e.workspaces.length,
                    'panes': e.paneCount,
                    'names': e.workspaces.map((w) => w['name']).join(', '),
                  })
                : tr('{panes} paneles', {'panes': e.paneCount});
            return ListTile(
              leading: Icon(
                  e.kind == LibraryKind.space ? Icons.dashboard_outlined : Icons.tab_outlined),
              title: Row(children: [
                Flexible(child: Text(e.name, overflow: TextOverflow.ellipsis)),
                if (current) ...[
                  const SizedBox(width: 8),
                  Text(tr('actual'), style: TextStyle(fontSize: 11, color: scheme.primary)),
                ],
              ]),
              subtitle: Text('$detail\n${_date(e.updatedAt)}',
                  maxLines: 2, overflow: TextOverflow.ellipsis),
              isThreeLine: true,
              onTap: () => _open(e),
              trailing: Row(
                mainAxisSize: MainAxisSize.min,
                children: [
                  FilledButton.tonal(onPressed: () => _open(e), child: Text(tr('Abrir'))),
                  IconButton(
                    tooltip: tr('Borrar'),
                    onPressed: () => _delete(e),
                    icon: const Icon(Icons.delete_outline),
                  ),
                ],
              ),
            );
          },
        );
      },
    );
  }

  static String _date(DateTime d) {
    String two(int n) => n.toString().padLeft(2, '0');
    return tr('Guardado el {date}',
        {'date': '${two(d.day)}/${two(d.month)}/${d.year} ${two(d.hour)}:${two(d.minute)}'});
  }
}
