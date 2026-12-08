/// What a library entry holds: one workspace, or every workspace (global space).
enum LibraryKind {
  workspace('workspace'),
  space('space');

  const LibraryKind(this.wire);
  final String wire;

  static LibraryKind parse(String? s) => s == 'space' ? space : workspace;
}

/// A saved workspace or global space: named layouts (splits, sizes, cwds, pane
/// names) that can be reopened with fresh shells.
class LibraryEntry {
  LibraryEntry({
    required this.id,
    required this.kind,
    required this.name,
    required this.workspaces,
    required this.activeIndex,
    required this.updatedAt,
  });

  final int id;
  final LibraryKind kind;
  final String name;

  /// `{name, layout}` maps, as saved by the live session.
  final List<Map<String, dynamic>> workspaces;
  final int activeIndex;
  final DateTime updatedAt;

  int get paneCount => workspaces.fold(0, (n, w) => n + _countPanes(w['layout']));

  static int _countPanes(Object? node) => switch (node) {
        {'type': 'pane'} => 1,
        {'type': 'split', 'a': final a, 'b': final b} => _countPanes(a) + _countPanes(b),
        _ => 0,
      };

  factory LibraryEntry.fromJson(Map<String, dynamic> j) => LibraryEntry(
        id: j['id'] as int,
        kind: LibraryKind.parse(j['kind'] as String?),
        name: j['name'] as String,
        workspaces: [for (final w in (j['workspaces'] as List? ?? const [])) w as Map<String, dynamic>],
        activeIndex: (j['activeIndex'] as int?) ?? 0,
        updatedAt: DateTime.fromMillisecondsSinceEpoch((j['updatedAt'] as int?) ?? 0),
      );
}
