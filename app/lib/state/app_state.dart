import 'dart:async';
import 'dart:convert';
import 'dart:typed_data';

import 'package:flutter/widgets.dart';
import 'package:xterm/xterm.dart';

import '../models/history.dart';
import '../models/layout.dart';
import '../services/daemon.dart';

const kScrollbackLines = 10000;

class _TerminalSink implements Sink<String> {
  _TerminalSink(this.terminal);
  final Terminal terminal;
  @override
  void add(String data) => terminal.write(data);
  @override
  void close() {}
}

/// Client-side state of one PTY: its emulator, focus and title.
class PaneSession {
  PaneSession(this.id, DaemonClient daemon) : terminal = Terminal(maxLines: kScrollbackLines) {
    // Chunked decoding keeps multi-byte UTF-8 sequences split across frames intact.
    _decoder = const Utf8Decoder(allowMalformed: true)
        .startChunkedConversion(_TerminalSink(terminal));
    terminal.onOutput = (data) => daemon.write(id, data);
    terminal.onResize = (w, h, _, _) {
      if (w > 0 && h > 0) daemon.resize(id, w, h).catchError((_) {});
    };
    terminal.onTitleChange = (t) => title.value = t;
  }

  final int id;
  final Terminal terminal;
  final focusNode = FocusNode();

  /// Last working directory reported by the shell (OSC 7), if any.
  String? cwd;

  /// Keeps the TerminalView's state when the pane moves within the split tree.
  final viewKey = GlobalKey();
  late final ValueNotifier<String> title = ValueNotifier('Pane $id');
  late final ByteConversionSink _decoder;

  void feed(Uint8List bytes) => _decoder.add(bytes);

  void dispose() {
    _decoder.close();
    focusNode.dispose();
    title.dispose();
  }
}

class AppState extends ChangeNotifier {
  late final DaemonClient daemon = DaemonClient(onOutput: _onOutput, onEvent: _onEvent);

  final sessions = <int, PaneSession>{};
  final workspaces = <Workspace>[];
  int activeIndex = 0;
  int _workspaceCounter = 0;
  String? fatalError;
  bool composerVisible = true;
  bool historyOpen = false;
  final composerFocus = FocusNode();
  final composerController = TextEditingController();
  Timer? _saveTimer;
  bool _ready = false;

  Workspace get active => workspaces[activeIndex];
  PaneSession? get activeSession => sessions[active.activePaneId];

  Future<void> init() async {
    try {
      await daemon.start();
      await _restore();
      if (workspaces.isEmpty) await newWorkspace();
      _ready = true;
      _changedAndFocus();
    } catch (e) {
      fatalError = e.toString();
      notifyListeners();
    }
  }

  // ---- persistence ----

  /// Reopens the saved workspaces with fresh shells in their last directories.
  Future<void> _restore() async {
    final List<Map<String, dynamic>> saved;
    final int savedActive;
    try {
      (saved, savedActive) = await daemon.loadWorkspaces();
    } on DaemonException {
      return; // history disabled
    }
    for (final w in saved) {
      final id = w['id'] as int;
      final layout = w['layout'];
      if (layout is! Map<String, dynamic>) continue;
      try {
        final root = await _respawn(layout, id);
        final ws = Workspace(id: id, name: w['name'] as String, root: root);
        ws.activePaneId = ws.paneIds.firstOrNull;
        workspaces.add(ws);
        if (id > _workspaceCounter) _workspaceCounter = id;
      } catch (e) {
        debugPrint('restore workspace $id failed: $e');
      }
    }
    activeIndex = workspaces.isEmpty ? 0 : savedActive.clamp(0, workspaces.length - 1);
  }

  Future<LayoutNode> _respawn(Map<String, dynamic> j, int workspaceId) async {
    switch (j['type']) {
      case 'pane':
        final s = await _spawn(workspaceId, cwd: j['cwd'] as String?);
        if (j['title'] is String) s.title.value = j['title'] as String;
        return PaneNode(s.id);
      case 'split':
        return SplitNode(
          axis: SplitAxis.values.byName(j['axis'] as String),
          ratio: (j['ratio'] as num).toDouble(),
          a: await _respawn(j['a'] as Map<String, dynamic>, workspaceId),
          b: await _respawn(j['b'] as Map<String, dynamic>, workspaceId),
        );
      default:
        throw FormatException('bad layout node ${j['type']}');
    }
  }

  void _scheduleSave() {
    if (!_ready) return;
    _saveTimer?.cancel();
    _saveTimer = Timer(const Duration(milliseconds: 500), saveNow);
  }

  Future<void> saveNow() async {
    _saveTimer?.cancel();
    final data = [
      for (final ws in workspaces)
        if (ws.root != null) {'id': ws.id, 'name': ws.name, 'layout': ws.root!.toJson()}
    ];
    try {
      await daemon.saveWorkspaces(data, activeIndex);
    } catch (e) {
      debugPrint('save workspaces: $e');
    }
  }

  // ---- panes & workspaces ----

  Future<PaneSession> _spawn(int workspaceId, {String? cwd}) async {
    final id = await daemon.spawn(workspaceId: workspaceId, cwd: cwd);
    final s = PaneSession(id, daemon)..cwd = cwd;
    sessions[id] = s;
    return s;
  }

  Future<void> newWorkspace() async {
    final wsId = ++_workspaceCounter;
    final s = await _spawn(wsId, cwd: activeSessionOrNull?.cwd);
    workspaces.add(Workspace(
      id: wsId,
      name: 'WS $wsId',
      root: PaneNode(s.id),
      activePaneId: s.id,
    ));
    activeIndex = workspaces.length - 1;
    _changedAndFocus();
  }

  PaneSession? get activeSessionOrNull => workspaces.isEmpty ? null : activeSession;

  void renameWorkspace(int index, String name) {
    final n = name.trim();
    if (n.isEmpty || index < 0 || index >= workspaces.length) return;
    workspaces[index].name = n;
    notifyListeners();
    _scheduleSave();
  }

  void switchWorkspace(int index) {
    if (index < 0 || index >= workspaces.length || index == activeIndex) return;
    activeIndex = index;
    _changedAndFocus();
  }

  Future<void> closeWorkspace(int index) async {
    if (index < 0 || index >= workspaces.length) return;
    // Panes are removed as their `exited` events arrive.
    await Future.wait(workspaces[index].paneIds.map((id) => daemon.close(id).catchError((_) {})));
  }

  Future<void> split(SplitAxis axis) async {
    final ws = active;
    final target = ws.activePaneId;
    if (target == null) return;
    // New panes open where the current one is.
    final s = await _spawn(ws.id, cwd: sessions[target]?.cwd);
    ws.splitPane(target, s.id, axis);
    _changedAndFocus();
  }

  Future<void> closeActivePane() async {
    final id = active.activePaneId;
    if (id != null) await daemon.close(id).catchError((_) {});
  }

  void focusPane(int id, {bool requestFocus = true}) {
    final ws = active;
    if (!ws.contains(id)) return;
    if (ws.activePaneId != id) {
      ws.activePaneId = id;
      notifyListeners();
    }
    if (requestFocus) sessions[id]?.focusNode.requestFocus();
  }

  void moveFocus(AxisDirection dir) {
    final from = active.activePaneId;
    if (from == null) return;
    final to = active.neighbor(from, dir);
    if (to != null) focusPane(to);
  }

  void setRatio(SplitNode node, double ratio) {
    node.ratio = ratio.clamp(0.1, 0.9);
    notifyListeners();
    _scheduleSave();
  }

  // ---- composer ----

  /// Sends composer text to the active pane as if pasted, then presses Enter.
  /// Bracketed paste (when the program enables it) keeps multi-line prompts intact.
  bool sendToActive(String text, {bool submit = true, HistoryKind kind = HistoryKind.userText}) {
    final s = activeSession;
    if (s == null) return false;
    if (text.isNotEmpty) s.terminal.paste(text);
    if (submit) s.terminal.textInput('\r');
    if (text.trim().isNotEmpty) daemon.log(s.id, kind, text).catchError((_) {});
    return true;
  }

  void toggleComposer() {
    composerVisible = !composerVisible;
    notifyListeners();
    if (composerVisible) {
      WidgetsBinding.instance.addPostFrameCallback((_) => composerFocus.requestFocus());
    } else {
      activeSession?.focusNode.requestFocus();
    }
  }

  void focusComposer() {
    if (!composerVisible) {
      toggleComposer();
    } else {
      composerFocus.requestFocus();
    }
  }

  /// Puts text in the composer for editing (e.g. reusing a history entry).
  void loadIntoComposer(String text) {
    composerController.text = text;
    composerController.selection = TextSelection.collapsed(offset: text.length);
    focusComposer();
  }

  // ---- history ----

  void toggleHistory() {
    historyOpen = !historyOpen;
    notifyListeners();
    if (!historyOpen) activeSession?.focusNode.requestFocus();
  }

  Future<List<HistoryRow>> searchHistory(HistoryQuery q) => daemon.searchHistory(q);

  // ---- daemon events ----

  void _onOutput(int paneId, Uint8List data) => sessions[paneId]?.feed(data);

  void _onEvent(Map<String, dynamic> ev) {
    switch (ev['ev']) {
      case 'exited':
        _removePane(ev['paneId'] as int);
      case 'pane_meta':
        final s = sessions[ev['paneId'] as int];
        final cwd = ev['cwd'] as String?;
        if (s != null && cwd != null && cwd.isNotEmpty && cwd != s.cwd) {
          s.cwd = cwd;
          _scheduleSave(); // so a restart reopens the shell here
        }
      case 'disconnected':
        fatalError ??= 'Lost connection to termexd.';
        notifyListeners();
    }
  }

  Future<void> _removePane(int id) async {
    final wsIndex = workspaces.indexWhere((w) => w.contains(id));
    sessions.remove(id)?.dispose();
    if (wsIndex < 0) return;
    final ws = workspaces[wsIndex];
    ws.removePane(id);

    if (ws.isEmpty) {
      if (workspaces.length > 1) {
        workspaces.removeAt(wsIndex);
        if (activeIndex > wsIndex || activeIndex >= workspaces.length) activeIndex--;
        activeIndex = activeIndex.clamp(0, workspaces.length - 1);
      } else {
        // Never leave the app without a shell.
        final s = await _spawn(ws.id);
        ws
          ..root = PaneNode(s.id)
          ..activePaneId = s.id;
      }
    }
    _changedAndFocus();
  }

  void _changedAndFocus() {
    notifyListeners();
    _scheduleSave();
    WidgetsBinding.instance.addPostFrameCallback((_) {
      if (composerFocus.hasFocus || historyOpen) return;
      activeSession?.focusNode.requestFocus();
    });
  }

  @override
  void dispose() {
    _saveTimer?.cancel();
    for (final s in sessions.values) {
      s.dispose();
    }
    composerFocus.dispose();
    composerController.dispose();
    daemon.dispose();
    super.dispose();
  }
}
