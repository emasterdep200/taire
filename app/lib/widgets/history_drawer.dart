import 'dart:async';

import 'package:flutter/material.dart';
import 'package:flutter/services.dart';

import '../l10n.dart';
import '../fonts.dart';
import '../models/history.dart';
import '../state/app_state.dart';

enum _Scope { workspace, all }

enum _KindFilter {
  all('Todo', []),
  input('Entradas', [HistoryKind.userText, HistoryKind.userVoice]),
  output('Salida', [HistoryKind.terminalOut]),
  spoken('Leído (TTS)', [HistoryKind.ttsSpoken]);

  const _KindFilter(this.label, this.kinds);
  final String label;
  final List<HistoryKind> kinds;
}

enum _Range {
  hour('1 h', Duration(hours: 1)),
  day('24 h', Duration(days: 1)),
  week('7 días', Duration(days: 7)),
  all('Todo', null);

  const _Range(this.label, this.duration);
  final String label;
  final Duration? duration;
}

/// Side panel to search everything typed, dictated or shown in any pane.
class HistoryDrawer extends StatefulWidget {
  const HistoryDrawer({super.key, required this.state});
  final AppState state;

  @override
  State<HistoryDrawer> createState() => _HistoryDrawerState();
}

class _HistoryDrawerState extends State<HistoryDrawer> {
  static const _pageSize = 60;

  final _search = TextEditingController();
  final _searchFocus = FocusNode();
  Timer? _debounce;
  _Scope _scope = _Scope.workspace;
  _KindFilter _kind = _KindFilter.all;
  _Range _range = _Range.day;

  final _rows = <HistoryRow>[];
  bool _loading = false;
  bool _hasMore = false;
  String? _error;
  int _generation = 0;

  AppState get state => widget.state;

  @override
  void initState() {
    super.initState();
    _searchFocus.requestFocus();
    _reload();
  }

  @override
  void dispose() {
    _debounce?.cancel();
    _search.dispose();
    _searchFocus.dispose();
    super.dispose();
  }

  HistoryQuery _query({int? beforeId}) => HistoryQuery(
        text: _search.text,
        workspaceId: _scope == _Scope.workspace ? state.active.id : null,
        kinds: _kind.kinds,
        since: _range.duration == null ? null : DateTime.now().subtract(_range.duration!),
        beforeId: beforeId,
        limit: _pageSize,
      );

  Future<void> _reload({bool more = false}) async {
    final gen = more ? _generation : ++_generation;
    setState(() {
      _loading = true;
      _error = null;
      if (!more) _rows.clear();
    });
    try {
      final rows = await state.searchHistory(_query(beforeId: more ? _rows.lastOrNull?.id : null));
      if (!mounted || gen != _generation) return; // a newer search superseded this one
      setState(() {
        _rows.addAll(rows);
        _hasMore = rows.length == _pageSize;
      });
    } catch (e) {
      if (mounted && gen == _generation) setState(() => _error = e.toString());
    } finally {
      if (mounted && gen == _generation) setState(() => _loading = false);
    }
  }

  void _onSearchChanged(String _) {
    _debounce?.cancel();
    _debounce = Timer(const Duration(milliseconds: 250), _reload);
  }

  @override
  Widget build(BuildContext context) {
    final scheme = Theme.of(context).colorScheme;
    return Material(
      elevation: 12,
      color: scheme.surfaceContainerLow,
      child: CallbackShortcuts(
        bindings: {
          const SingleActivator(LogicalKeyboardKey.escape): state.toggleHistory,
          const SingleActivator(LogicalKeyboardKey.keyF, control: true, shift: true):
              state.toggleHistory,
        },
        child: Column(
          crossAxisAlignment: CrossAxisAlignment.stretch,
          children: [
            Padding(
              padding: const EdgeInsets.fromLTRB(12, 8, 4, 0),
              child: Row(
                children: [
                  Text(tr('Historial'), style: Theme.of(context).textTheme.titleSmall),
                  const Spacer(),
                  IconButton(
                    tooltip: tr('Actualizar'),
                    iconSize: 18,
                    onPressed: _reload,
                    icon: const Icon(Icons.refresh),
                  ),
                  IconButton(
                    tooltip: tr('Cerrar (Esc)'),
                    iconSize: 18,
                    onPressed: state.toggleHistory,
                    icon: const Icon(Icons.close),
                  ),
                ],
              ),
            ),
            Padding(
              padding: const EdgeInsets.symmetric(horizontal: 12),
              child: TextField(
                controller: _search,
                focusNode: _searchFocus,
                onChanged: _onSearchChanged,
                decoration: InputDecoration(
                  isDense: true,
                  prefixIcon: Icon(Icons.search, size: 18),
                  hintText: tr('Buscar (sin acentos, por prefijo)…'),
                ),
              ),
            ),
            Padding(
              padding: const EdgeInsets.fromLTRB(12, 6, 12, 6),
              child: Wrap(
                spacing: 8,
                runSpacing: 4,
                children: [
                  _Picker<_Scope>(
                    value: _scope,
                    values: _Scope.values,
                    label: (v) => v == _Scope.workspace ? tr('Este workspace') : tr('Todos'),
                    onChanged: (v) {
                      setState(() => _scope = v);
                      _reload();
                    },
                  ),
                  _Picker<_KindFilter>(
                    value: _kind,
                    values: _KindFilter.values,
                    label: (v) => tr(v.label),
                    onChanged: (v) {
                      setState(() => _kind = v);
                      _reload();
                    },
                  ),
                  _Picker<_Range>(
                    value: _range,
                    values: _Range.values,
                    label: (v) => tr(v.label),
                    onChanged: (v) {
                      setState(() => _range = v);
                      _reload();
                    },
                  ),
                ],
              ),
            ),
            const Divider(height: 1),
            if (_error != null)
              Padding(
                padding: const EdgeInsets.all(12),
                child: Text(_error!, style: TextStyle(color: scheme.error)),
              ),
            Expanded(
              child: _rows.isEmpty && !_loading
                  ? Center(
                      child: Text(tr('Sin resultados'), style: TextStyle(color: scheme.outline)))
                  : ListView.separated(
                      padding: const EdgeInsets.only(bottom: 12),
                      itemCount: _rows.length + 1,
                      separatorBuilder: (_, _) => const Divider(height: 1),
                      itemBuilder: (context, i) {
                        if (i == _rows.length) {
                          if (_loading) {
                            return const Padding(
                              padding: EdgeInsets.all(12),
                              child: Center(child: CircularProgressIndicator(strokeWidth: 2)),
                            );
                          }
                          return _hasMore
                              ? TextButton(
                                  onPressed: () => _reload(more: true),
                                  child: Text(tr('Cargar más')))
                              : const SizedBox.shrink();
                        }
                        return _HistoryTile(row: _rows[i], state: state);
                      },
                    ),
            ),
          ],
        ),
      ),
    );
  }
}

class _Picker<T> extends StatelessWidget {
  const _Picker({
    required this.value,
    required this.values,
    required this.label,
    required this.onChanged,
  });

  final T value;
  final List<T> values;
  final String Function(T) label;
  final ValueChanged<T> onChanged;

  @override
  Widget build(BuildContext context) => DropdownButton<T>(
        value: value,
        isDense: true,
        underline: const SizedBox.shrink(),
        style: Theme.of(context).textTheme.bodySmall,
        items: [for (final v in values) DropdownMenuItem(value: v, child: Text(label(v)))],
        onChanged: (v) {
          if (v != null) onChanged(v);
        },
      );
}

class _HistoryTile extends StatefulWidget {
  const _HistoryTile({required this.row, required this.state});
  final HistoryRow row;
  final AppState state;

  @override
  State<_HistoryTile> createState() => _HistoryTileState();
}

class _HistoryTileState extends State<_HistoryTile> {
  bool _expanded = false;

  static String _two(int n) => n.toString().padLeft(2, '0');

  String _when(DateTime t) {
    final now = DateTime.now();
    final time = '${_two(t.hour)}:${_two(t.minute)}:${_two(t.second)}';
    final sameDay = t.year == now.year && t.month == now.month && t.day == now.day;
    return sameDay ? time : '${_two(t.day)}/${_two(t.month)} $time';
  }

  @override
  Widget build(BuildContext context) {
    final scheme = Theme.of(context).colorScheme;
    final r = widget.row;
    final (icon, color, label) = switch (r.kind) {
      HistoryKind.userText => (Icons.keyboard, scheme.primary, tr('Escrito')),
      HistoryKind.userVoice => (Icons.mic, scheme.tertiary, tr('Dictado')),
      HistoryKind.terminalOut => (Icons.terminal, scheme.onSurfaceVariant, 'Salida'),
      HistoryKind.ttsSpoken => (Icons.volume_up, scheme.secondary, tr('Leído')),
    };
    final isInput = r.kind == HistoryKind.userText || r.kind == HistoryKind.userVoice;
    final ws = r.workspaceName.isEmpty ? 'WS ${r.workspaceId}' : r.workspaceName;

    return InkWell(
      onTap: () => setState(() => _expanded = !_expanded),
      child: Padding(
        padding: const EdgeInsets.fromLTRB(12, 8, 4, 8),
        child: Column(
          crossAxisAlignment: CrossAxisAlignment.start,
          children: [
            Row(
              children: [
                Icon(icon, size: 14, color: color),
                const SizedBox(width: 6),
                Expanded(
                  child: Text(
                    '$label · $ws · #${r.ptyId}${r.paneTitle.isEmpty ? '' : ' ${r.paneTitle}'}',
                    maxLines: 1,
                    overflow: TextOverflow.ellipsis,
                    style: TextStyle(fontSize: 11, color: color),
                  ),
                ),
                Text(_when(r.createdAt), style: TextStyle(fontSize: 10, color: scheme.outline)),
                _TileAction(Icons.copy, tr('Copiar'), () {
                  Clipboard.setData(ClipboardData(text: r.content));
                  ScaffoldMessenger.of(context)
                      .showSnackBar(SnackBar(content: Text(tr('Copiado')), duration: const Duration(seconds: 1)));
                }),
                _TileAction(Icons.edit_note, tr('Llevar al composer'),
                    () => widget.state.loadIntoComposer(r.content)),
                _TileAction(Icons.volume_up_outlined, tr('Escuchar'), () => widget.state.ttsReplay(r.content)),
              ],
            ),
            const SizedBox(height: 2),
            Text(
              r.content,
              maxLines: _expanded ? null : (isInput ? 3 : 6),
              overflow: _expanded ? null : TextOverflow.ellipsis,
              style: TextStyle(fontFamily: monoFont, fontFamilyFallback: monoFontFallback, fontSize: 12),
            ),
          ],
        ),
      ),
    );
  }
}

class _TileAction extends StatelessWidget {
  const _TileAction(this.icon, this.tooltip, this.onPressed);
  final IconData icon;
  final String tooltip;
  final VoidCallback? onPressed;

  @override
  Widget build(BuildContext context) => IconButton(
        tooltip: tooltip,
        visualDensity: VisualDensity.compact,
        iconSize: 16,
        onPressed: onPressed,
        icon: Icon(icon),
      );
}
