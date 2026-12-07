enum HistoryKind {
  userText('user_text'),
  userVoice('user_voice'),
  terminalOut('terminal_out'),
  ttsSpoken('tts_spoken');

  const HistoryKind(this.wire);
  final String wire;

  static HistoryKind? fromWire(String s) =>
      HistoryKind.values.where((k) => k.wire == s).firstOrNull;
}

class HistoryQuery {
  const HistoryQuery({
    this.text = '',
    this.workspaceId,
    this.kinds = const [],
    this.since,
    this.beforeId,
    this.limit = 100,
  });

  final String text;
  final int? workspaceId;
  final List<HistoryKind> kinds;
  final DateTime? since;
  final int? beforeId;
  final int limit;

  HistoryQuery copyWith({int? beforeId}) => HistoryQuery(
        text: text,
        workspaceId: workspaceId,
        kinds: kinds,
        since: since,
        beforeId: beforeId ?? this.beforeId,
        limit: limit,
      );

  Map<String, dynamic> toJson() => {
        if (text.trim().isNotEmpty) 'text': text.trim(),
        'workspaceId': ?workspaceId,
        if (kinds.isNotEmpty) 'kinds': [for (final k in kinds) k.wire],
        if (since != null) 'since': since!.millisecondsSinceEpoch,
        'beforeId': ?beforeId,
        'limit': limit,
      };
}

class HistoryRow {
  HistoryRow({
    required this.id,
    required this.workspaceId,
    required this.workspaceName,
    required this.ptyId,
    required this.paneTitle,
    required this.kind,
    required this.content,
    required this.createdAt,
  });

  factory HistoryRow.fromJson(Map<String, dynamic> j) => HistoryRow(
        id: j['id'] as int,
        workspaceId: j['workspaceId'] as int,
        workspaceName: j['workspaceName'] as String? ?? '',
        ptyId: j['ptyId'] as int,
        paneTitle: j['paneTitle'] as String? ?? '',
        kind: HistoryKind.fromWire(j['kind'] as String) ?? HistoryKind.terminalOut,
        content: j['content'] as String,
        createdAt: DateTime.fromMillisecondsSinceEpoch(j['createdAt'] as int),
      );

  final int id;
  final int workspaceId;
  final String workspaceName;
  final int ptyId;
  final String paneTitle;
  final HistoryKind kind;
  final String content;
  final DateTime createdAt;
}
