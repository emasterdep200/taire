import 'dart:async';
import 'dart:convert';
import 'dart:io' show Platform, Process, ProcessStartMode;
import 'dart:typed_data';

import 'package:flutter/widgets.dart';
import 'package:xterm/xterm.dart';

import '../l10n.dart';
import '../models/history.dart';
import '../models/layout.dart';
import '../models/library.dart';
import '../models/voice.dart';
import '../services/daemon.dart';
import '../services/csi_sanitizer.dart';
import '../services/tts_reader.dart';
import '../theme/themes.dart';
import '../services/wheel_mouse_handler.dart';
import '../services/window_magnet.dart';
import '../widgets/close_dialog.dart' show PaneJobs;

const kScrollbackLines = 10000;

class _TerminalSink implements Sink<String> {
  _TerminalSink(this.terminal);
  final Terminal terminal;
  final _sanitizer = CsiSanitizer();
  @override
  void add(String data) {
    final clean = _sanitizer.process(data);
    if (clean.isNotEmpty) writeToTerminal(terminal, clean);
  }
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
    terminal.mouseHandler = WheelMouseHandler(pointerCell: _pointerCell);
    reader = TtsReader(terminal, (text) => daemon.ttsEnqueue(id, text).catchError((_) {}));
  }

  /// Reads this pane's new output aloud while active.
  late final TtsReader reader;

  /// Per-pane switch for reading aloud (the global switch must be on too).
  bool ttsEnabled = true;

  /// Theme for this pane only (header + terminal); null follows the app theme.
  String? themeId;

  /// Optional colored border to tell panes apart; null = no custom border.
  Color? borderColor;

  final int id;
  final Terminal terminal;
  final focusNode = FocusNode();

  /// Owns the selection. Kept here, not in the view: a TerminalView without a
  /// controller makes a new one on every rebuild, which drops the selection.
  final controller = TerminalController();

  /// Last working directory reported by the shell (OSC 7), if any.
  String? cwd;

  /// Keeps the TerminalView's state when the pane moves within the split tree.
  final viewKey = GlobalKey();

  /// The TerminalView itself, to map pointer positions to terminal cells.
  final terminalKey = GlobalKey<TerminalViewState>();

  /// Last pointer position over this pane, in global coordinates.
  Offset? pointerGlobal;

  CellOffset? _pointerCell() {
    final p = pointerGlobal;
    final view = terminalKey.currentState;
    if (p == null || view == null || !view.mounted) return null;
    final render = view.renderTerminal;
    return render.getCellOffset(render.globalToLocal(p));
  }
  late final ValueNotifier<String> title = ValueNotifier('Pane $id');

  /// Name given by the user; shown instead of [title] when set.
  final name = ValueNotifier<String?>(null);
  late final ByteConversionSink _decoder;

  void feed(Uint8List bytes) => _decoder.add(bytes);

  void dispose() {
    reader.stop();
    _decoder.close();
    focusNode.dispose();
    controller.dispose();
    title.dispose();
    name.dispose();
  }
}

/// Command-line flag (ours and termexd's) of an extra window.
const newWindowFlag = '--new-window';

/// Command-line option with the folder an extra window starts in.
const cwdOption = '--cwd=';

class AppState extends ChangeNotifier {
  AppState({this.extraWindow = false, this.startCwd});

  /// Opened with "new window": starts blank.
  final bool extraWindow;

  /// Folder of the first shell when there is no session to restore.
  final String? startCwd;

  late final DaemonClient daemon = DaemonClient(
      onOutput: _onOutput, onEvent: _onEvent, args: [if (extraWindow) newWindowFlag]);

  final magnet = WindowMagnet();

  final sessions = <int, PaneSession>{};
  final workspaces = <Workspace>[];
  int activeIndex = 0;
  int _workspaceCounter = 0;

  /// Subtracted from ids to name new workspaces (ids of extra windows are huge).
  int _idBase = 0;
  String? fatalError;
  bool composerVisible = true;
  bool historyOpen = false;

  /// Workspace whose tab is being renamed inline, if any.
  int? renamingWorkspace;

  /// Pane whose header is being renamed inline, if any.
  int? renamingPane;

  /// Name of the global space last saved or opened (the save dialog's default).
  String? currentSpace;

  /// Bumped to ask the UI to open the library (Ctrl+Shift+O has no context).
  final libraryRequests = ValueNotifier<int>(0);
  void requestLibrary() => libraryRequests.value++;

  /// Bumped to ask the UI to open the help (F1 / Ctrl+Shift+I).
  final helpRequests = ValueNotifier<int>(0);
  void requestHelp() => helpRequests.value++;
  final composerFocus = FocusNode();
  final composerController = TextEditingController();

  /// Texts sent from the composer, oldest first (Up/Down recall them there).
  final composerHistory = <String>[];
  Timer? _saveTimer;
  bool _ready = false;

  // ---- voice state ----
  SttInfo sttInfo = SttInfo.unknown;
  SttState sttState = SttState.idle;
  final micLevel = ValueNotifier<double>(0);
  DateTime? recordingSince;
  bool voiceAutoSend = false;
  VoiceLang voiceLang = VoiceLang.es;

  /// True while the composer text came from dictation (logged as user_voice).
  bool composerFromVoice = false;

  /// One-shot messages for the UI (shown as snack bars).
  final notice = ValueNotifier<String?>(null);

  // ---- text-to-speech state ----
  TtsInfo ttsInfo = TtsInfo.unknown;
  TtsStatus ttsStatus = const TtsStatus();
  bool ttsOn = false;
  bool ttsFocusOnly = true;

  // Push-to-talk: hold Ctrl+Space to talk; a short tap toggles instead.
  DateTime? _pttDownAt;
  bool _pttHeld = false;

  Workspace get active => workspaces[activeIndex];
  PaneSession? get activeSession => sessions[active.activePaneId];

  Future<void> init() async {
    try {
      await daemon.start();
      await _loadTheme();
      await _loadVoice();
      await _loadTts();
      await _restore();
      if (workspaces.isEmpty) await newWorkspace(cwd: startCwd);
      await magnet.start();
      if (extraWindow) await magnet.cascade();
      await syncMagnet();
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
    if (daemon.idBase case final base?) {
      _idBase = _workspaceCounter = base;
      return; // extra window: blank
    }
    for (final w in saved) {
      final id = w['id'] as int;
      if (id > _workspaceCounter) _workspaceCounter = id;
      final ws = await _buildWorkspace(w, id);
      if (ws != null) workspaces.add(ws);
    }
    activeIndex = workspaces.isEmpty ? 0 : savedActive.clamp(0, workspaces.length - 1);
    try {
      currentSpace = (await daemon.prefs())['space.current'];
    } catch (_) {}
  }

  /// Spawns the shells of a saved `{name, layout}` workspace under [id].
  Future<Workspace?> _buildWorkspace(Map<String, dynamic> w, int id) async {
    final layout = w['layout'];
    if (layout is! Map<String, dynamic>) return null;
    try {
      final root = await _respawn(layout, id);
      final ws = Workspace(id: id, name: (w['name'] as String?) ?? 'WS $id', root: root);
      ws.activePaneId = ws.paneIds.firstOrNull;
      return ws;
    } catch (e) {
      debugPrint('open workspace $id failed: $e');
      return null;
    }
  }

  /// The layout tree as JSON, with each pane's own settings (the daemon adds
  /// cwd and terminal title when saving).
  Map<String, dynamic> _layoutJson(LayoutNode node) => switch (node) {
        PaneNode(:final paneId) => {
            ...node.toJson(),
            'name': ?sessions[paneId]?.name.value,
            if (sessions[paneId]?.ttsEnabled == false) 'tts': false,
            'theme': ?sessions[paneId]?.themeId,
            'border': ?sessions[paneId]?.borderColor?.toARGB32(),
          },
        SplitNode(:final axis, :final ratio, :final a, :final b) => {
            'type': 'split',
            'axis': axis.name,
            'ratio': ratio,
            'a': _layoutJson(a),
            'b': _layoutJson(b),
          },
      };

  Map<String, dynamic> _workspaceJson(Workspace ws) =>
      {'id': ws.id, 'name': ws.name, 'layout': _layoutJson(ws.root!)};

  Future<LayoutNode> _respawn(Map<String, dynamic> j, int workspaceId) async {
    switch (j['type']) {
      case 'pane':
        final s = await _spawn(workspaceId, cwd: j['cwd'] as String?);
        if (j['title'] is String) s.title.value = j['title'] as String;
        if (j['name'] is String) s.name.value = j['name'] as String;
        if (j['tts'] == false) s.ttsEnabled = false;
        if (j['theme'] is String && themeExists(j['theme'] as String)) s.themeId = j['theme'] as String;
        if (j['border'] is int) s.borderColor = Color(j['border'] as int);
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
    if (!_ready) return; // still restoring: saving now would drop the session
    final data = [
      for (final ws in workspaces)
        if (ws.root != null) _workspaceJson(ws)
    ];
    try {
      await daemon.saveWorkspaces(data, activeIndex);
    } catch (e) {
      debugPrint('save workspaces: $e');
    }
  }

  // ---- windows ----

  /// What closing the window would end, by pane; null when it can't be told.
  Future<List<PaneJobs>?> runningJobs() async {
    if (fatalError != null) return const []; // no daemon, no shells
    try {
      final running = await daemon.running().timeout(const Duration(seconds: 3));
      return [
        for (final ws in workspaces)
          for (final id in ws.paneIds)
            if (running[id] case final names?)
              (
                where: '${ws.name} · ${sessions[id]?.name.value ?? sessions[id]?.title.value ?? id}',
                names: names,
              ),
      ];
    } catch (e) {
      debugPrint('running processes: $e');
      return null;
    }
  }

  /// Opens another Taire: a separate process with its own shells, blank, in the
  /// active pane's folder.
  Future<void> newWindow() async {
    final cwd = activeSessionOrNull?.cwd;
    try {
      await Process.start(
          Platform.resolvedExecutable, [newWindowFlag, if (cwd != null) '$cwdOption$cwd'],
          mode: ProcessStartMode.detached);
    } catch (e) {
      notice.value = tr('No se pudo abrir otra ventana: {error}', {'error': e});
    }
  }

  /// Picks up the magnet setting, which another window may have changed.
  Future<void> syncMagnet() async {
    try {
      final on = (await daemon.prefs())['ui.magnet'] == 'true';
      if (on == magnet.enabled) return;
      magnet.enabled = on;
      notifyListeners();
    } catch (_) {}
  }

  void _setMagnet(bool on) {
    magnet.enabled = on;
    notifyListeners();
    daemon.setPref('ui.magnet', '$on').catchError((_) {});
  }

  void toggleMagnet() {
    if (!_magnetSupported()) return;
    _setMagnet(!magnet.enabled);
    notice.value = magnet.enabled
        ? tr('Imán activado: suelta una ventana junto a otra para pegarlas')
        : tr('Imán desactivado');
  }

  /// Puts every window side by side, joined.
  Future<void> joinWindows() async {
    if (!_magnetSupported()) return;
    if (!await magnet.arrangeSideBySide()) {
      notice.value = tr('Abre otra ventana primero (Ctrl+Shift+N)');
    } else if (!magnet.enabled) {
      _setMagnet(true);
    }
  }

  bool _magnetSupported() {
    if (!magnet.supported.value) {
      notice.value = tr('El imán entre ventanas no está disponible en este sistema');
    }
    return magnet.supported.value;
  }

  // ---- theme ----

  Future<void> _loadTheme() async {
    try {
      final prefs = await daemon.prefs();
      currentTheme.value = themeById(prefs['ui.theme']);
      currentLang.value = AppLang.parse(prefs['ui.lang']);
    } catch (_) {}
  }

  /// Interface language (voice languages are separate: see the composer chips).
  void setLang(AppLang lang) {
    currentLang.value = lang;
    daemon.setPref('ui.lang', lang.name).catchError((_) {});
    notifyListeners(); // rebuild everything that called tr()
  }

  void setTheme(AppTheme theme) {
    currentTheme.value = theme;
    daemon.setPref('ui.theme', theme.id).catchError((_) {});
  }

  // ---- voice (speech-to-text) ----

  Future<void> _loadVoice() async {
    try {
      sttInfo = await daemon.sttStatus();
      final prefs = await daemon.prefs();
      voiceAutoSend = prefs['stt.autoSend'] == 'true';
      voiceLang = VoiceLang.parse(prefs['stt.lang'] ?? sttInfo.language);
    } catch (e) {
      sttInfo = SttInfo(available: false, reason: e.toString());
    }
    composerController.addListener(() {
      if (composerController.text.isEmpty) composerFromVoice = false;
    });
  }

  void setVoiceAutoSend(bool v) {
    voiceAutoSend = v;
    notifyListeners();
    daemon.setPref('stt.autoSend', '$v').catchError((_) {});
  }

  void cycleVoiceLang() {
    voiceLang = voiceLang.next;
    notifyListeners();
    daemon.setPref('stt.lang', voiceLang.name).catchError((_) {});
  }

  Future<void> startDictation() async {
    if (sttState != SttState.idle) return;
    if (!sttInfo.available) {
      notice.value = tr('Dictado no disponible: {reason}', {'reason': trReason(sttInfo.reason)});
      return;
    }
    try {
      await daemon.sttStart();
      recordingSince = DateTime.now();
    } catch (e) {
      notice.value = tr('No se pudo abrir el micrófono: {error}', {'error': e});
    }
  }

  Future<void> stopDictation() async {
    if (sttState != SttState.recording) return;
    final target = activeSession; // the pane focused when the user stopped talking
    try {
      final r = await daemon.sttStop(lang: voiceLang);
      if (r.text.isEmpty) {
        notice.value = switch (r.skipped) {
          'too_short' => tr('Grabación demasiado corta'),
          'silence' => tr('No se detectó voz'),
          'cancelled' => null,
          _ => tr('No se reconoció texto'),
        };
        return;
      }
      if (voiceAutoSend && target != null && sessions.containsKey(target.id)) {
        _sendTo(target, r.text, kind: HistoryKind.userVoice);
      } else {
        _insertDictation(r.text);
      }
    } catch (e) {
      notice.value = tr('Error de transcripción: {error}', {'error': e});
    }
  }

  Future<void> cancelDictation() async {
    if (sttState == SttState.idle) return;
    await daemon.sttCancel().catchError((_) {});
  }

  /// Mic button: start, or stop and transcribe.
  void toggleDictation() =>
      sttState == SttState.idle ? startDictation() : stopDictation();

  /// Ctrl+Space pressed: hold to talk, tap to toggle.
  void pushToTalkDown() {
    if (sttState == SttState.recording) {
      stopDictation(); // second tap in toggle mode
      return;
    }
    if (sttState != SttState.idle) return;
    _pttDownAt = DateTime.now();
    _pttHeld = true;
    startDictation();
  }

  /// Space released after Ctrl+Space.
  void pushToTalkUp() {
    if (!_pttHeld) return;
    _pttHeld = false;
    final down = _pttDownAt;
    _pttDownAt = null;
    // A quick tap (< 400 ms) leaves the mic open until the next tap.
    if (down != null && DateTime.now().difference(down) >= const Duration(milliseconds: 400)) {
      stopDictation();
    }
  }

  bool get isPushToTalkHeld => _pttHeld;

  void _insertDictation(String text) {
    final c = composerController;
    final current = c.text;
    final sel = c.selection;
    final at = sel.isValid ? sel.start : current.length;
    final before = current.substring(0, at);
    final after = current.substring(sel.isValid ? sel.end : at);
    final sep = before.isEmpty || before.endsWith(' ') || before.endsWith('\n') ? '' : ' ';
    final insert = '$sep$text';
    c.value = TextEditingValue(
      text: '$before$insert$after',
      selection: TextSelection.collapsed(offset: before.length + insert.length),
    );
    composerFromVoice = true;
    focusComposer();
  }

  // ---- text-to-speech ----

  Future<void> _loadTts() async {
    try {
      ttsInfo = await daemon.ttsStatus();
      final p = await daemon.prefs();
      ttsOn = p['tts.enabled'] == 'true';
      ttsFocusOnly = p['tts.focusOnly'] != 'false';
      final voice = p['tts.voice'];
      final rate = double.tryParse(p['tts.rate'] ?? '');
      final volume = double.tryParse(p['tts.volume'] ?? '');
      if (voice != null || rate != null || volume != null) {
        final v = await daemon.ttsConfig(voice: voice, rate: rate, volume: volume);
        ttsInfo = ttsInfo.copyWith(voice: v, rate: rate, volume: volume);
      }
    } catch (e) {
      ttsInfo = TtsInfo(available: false, reason: e.toString());
    }
  }

  bool _ttsEligible(PaneSession s) {
    if (!ttsOn || !ttsInfo.available || !s.ttsEnabled) return false;
    if (!ttsFocusOnly) return workspaces.any((w) => w.contains(s.id));
    return workspaces.isNotEmpty && active.activePaneId == s.id;
  }

  /// Starts/stops each pane's reader to match the current rules.
  void _syncReaders() {
    for (final s in sessions.values) {
      if (_ttsEligible(s)) {
        s.reader.start();
      } else if (s.reader.active) {
        s.reader.stop();
        daemon.ttsStop(paneId: s.id).catchError((_) {});
      }
    }
  }

  void toggleTts() {
    if (!ttsInfo.available) {
      notice.value = tr('Lectura en voz alta no disponible: {reason}', {'reason': trReason(ttsInfo.reason)});
      return;
    }
    ttsOn = !ttsOn;
    daemon.setPref('tts.enabled', '$ttsOn').catchError((_) {});
    if (!ttsOn) daemon.ttsStop().catchError((_) {});
    _syncReaders();
    notifyListeners();
  }

  void setTtsFocusOnly(bool v) {
    ttsFocusOnly = v;
    daemon.setPref('tts.focusOnly', '$v').catchError((_) {});
    _syncReaders();
    notifyListeners();
  }

  void togglePaneTts(int paneId) {
    final s = sessions[paneId];
    if (s == null) return;
    s.ttsEnabled = !s.ttsEnabled;
    _syncReaders();
    notifyListeners();
  }

  Future<void> setTtsVoice(String voiceId) async {
    try {
      final v = await daemon.ttsConfig(voice: voiceId);
      ttsInfo = ttsInfo.copyWith(voice: v);
      daemon.setPref('tts.voice', v ?? voiceId).catchError((_) {});
      notifyListeners();
    } catch (e) {
      notice.value = tr('No se pudo cambiar la voz: {error}', {'error': e});
    }
  }

  /// Updates the shown speed while dragging, without restarting Piper.
  void previewTtsRate(double rate) {
    ttsInfo = ttsInfo.copyWith(rate: rate);
    notifyListeners();
  }

  void setTtsRate(double rate) {
    ttsInfo = ttsInfo.copyWith(rate: rate);
    notifyListeners();
    daemon.ttsConfig(rate: rate).catchError((_) => null);
    daemon.setPref('tts.rate', rate.toStringAsFixed(2)).catchError((_) {});
  }

  void setTtsVolume(double volume) {
    ttsInfo = ttsInfo.copyWith(volume: volume);
    notifyListeners();
    daemon.ttsConfig(volume: volume).catchError((_) => null);
    daemon.setPref('tts.volume', volume.toStringAsFixed(2)).catchError((_) {});
  }

  void ttsStopAll() => daemon.ttsStop().catchError((_) {});
  void ttsSkip() => daemon.ttsSkip().catchError((_) {});
  void ttsTogglePause() => (ttsStatus.state == TtsPlayback.paused ? daemon.ttsResume() : daemon.ttsPause())
      .catchError((_) {});

  /// Reads a history entry aloud.
  void ttsReplay(String text) {
    if (!ttsInfo.available) {
      notice.value = tr('Lectura en voz alta no disponible: {reason}', {'reason': trReason(ttsInfo.reason)});
      return;
    }
    daemon.ttsSpeak(text).catchError((e) => notice.value = tr('No se pudo leer: {error}', {'error': e}));
  }

  // ---- panes & workspaces ----

  /// [fromPane] opens the shell in that pane's folder; the daemon reads it from
  /// the live process, since many shells never report it (OSC 7).
  Future<PaneSession> _spawn(int workspaceId, {String? cwd, int? fromPane}) async {
    final id = await daemon.spawn(workspaceId: workspaceId, cwd: cwd, fromPane: fromPane);
    final s = PaneSession(id, daemon)..cwd = cwd ?? sessions[fromPane]?.cwd;
    sessions[id] = s;
    return s;
  }

  Future<void> newWorkspace({String? cwd}) async {
    final wsId = ++_workspaceCounter;
    final s = await _spawn(wsId, cwd: cwd, fromPane: activeSessionOrNull?.id);
    workspaces.add(Workspace(
      id: wsId,
      name: 'WS ${wsId - _idBase}',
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

  /// Opens the inline editor on a tab (default: the active workspace).
  void startRenameWorkspace([int? index]) {
    final i = index ?? activeIndex;
    if (i < 0 || i >= workspaces.length) return;
    renamingWorkspace = i;
    notifyListeners();
  }

  /// Closes the inline editor; saves [name] unless null (cancelled) or blank.
  void finishRenameWorkspace(String? name) {
    final i = renamingWorkspace;
    if (i == null) return;
    renamingWorkspace = null;
    if (name != null) renameWorkspace(i, name);
    notifyListeners();
    activeSessionOrNull?.focusNode.requestFocus();
  }

  // ---- pane names ----

  /// Opens the inline editor on a pane header (default: the active pane).
  void startRenamePane([int? paneId]) {
    final id = paneId ?? activeSessionOrNull?.id;
    if (id == null || !sessions.containsKey(id)) return;
    renamingPane = id;
    notifyListeners();
  }

  /// Closes the pane editor. A blank name goes back to the terminal's title;
  /// null cancels.
  void finishRenamePane(String? name) {
    final id = renamingPane;
    if (id == null) return;
    renamingPane = null;
    final s = sessions[id];
    if (s != null && name != null) {
      final n = name.trim();
      s.name.value = n.isEmpty ? null : n;
      _scheduleSave();
    }
    notifyListeners();
    activeSessionOrNull?.focusNode.requestFocus();
  }

  // ---- per-pane look ----

  /// Sets a pane's own theme (null = the app theme) and border (null = none).
  void setPaneLook(int paneId, {required String? themeId, required Color? border}) {
    final s = sessions[paneId];
    if (s == null) return;
    s
      ..themeId = themeId
      ..borderColor = border;
    notifyListeners();
    _scheduleSave();
  }

  // ---- library: saved workspaces and global spaces ----

  Future<List<LibraryEntry>> library(LibraryKind kind) => daemon.libraryList(kind);

  /// Saves the active workspace (panes, sizes, cwds, names) under [name].
  Future<void> saveWorkspaceToLibrary(String name) async {
    final ws = activeSessionOrNull == null ? null : active;
    if (ws == null || ws.root == null) return;
    try {
      await daemon.librarySave(LibraryKind.workspace, name.trim(), [_workspaceJson(ws)]);
      await saveNow(); // the session too: reopening Taire must use these folders
      notice.value = tr('Workspace guardado: {name}', {'name': name.trim()});
    } catch (e) {
      notice.value = tr('No se pudo guardar el workspace: {error}', {'error': e});
    }
  }

  /// Saves every open workspace as the global space [name].
  Future<void> saveSpaceToLibrary(String name) async {
    final n = name.trim();
    try {
      await daemon.librarySave(
        LibraryKind.space,
        n,
        [for (final ws in workspaces) if (ws.root != null) _workspaceJson(ws)],
        activeIndex: activeIndex,
      );
      await saveNow();
      _setCurrentSpace(n);
      notice.value = tr('Global space guardado: {name}', {'name': n});
    } catch (e) {
      notice.value = tr('No se pudo guardar el global space: {error}', {'error': e});
    }
  }

  Future<void> deleteLibraryEntry(LibraryEntry e) async {
    try {
      await daemon.libraryDelete(e.id);
    } catch (err) {
      notice.value = tr('No se pudo borrar: {error}', {'error': err});
    }
  }

  /// Opens a saved workspace as a new tab, with fresh shells.
  Future<void> openWorkspaceEntry(LibraryEntry e) async {
    if (e.workspaces.isEmpty) return;
    final ws = await _buildWorkspace(e.workspaces.first, ++_workspaceCounter);
    if (ws == null) {
      notice.value = tr('No se pudo abrir el workspace {name}', {'name': e.name});
      return;
    }
    workspaces.add(ws);
    activeIndex = workspaces.length - 1;
    _changedAndFocus();
  }

  /// Replaces every open workspace (and its shells) with a saved global space.
  Future<void> openSpaceEntry(LibraryEntry e) async {
    final opened = <Workspace>[];
    for (final w in e.workspaces) {
      final ws = await _buildWorkspace(w, ++_workspaceCounter);
      if (ws != null) opened.add(ws);
    }
    if (opened.isEmpty) {
      notice.value = tr('No se pudo abrir el global space {name}', {'name': e.name});
      return;
    }
    final old = [for (final ws in workspaces) ...ws.paneIds];
    if (ttsStatus.state != TtsPlayback.idle) ttsStopAll();
    workspaces
      ..clear()
      ..addAll(opened);
    activeIndex = e.activeIndex.clamp(0, opened.length - 1);
    renamingWorkspace = null;
    renamingPane = null;
    _setCurrentSpace(e.name);
    _changedAndFocus();
    // Old panes are no longer in any workspace: their `exited` events only
    // dispose the sessions.
    for (final id in old) {
      daemon.close(id).catchError((_) {});
    }
  }

  void _setCurrentSpace(String name) {
    currentSpace = name;
    if (_idBase == 0) daemon.setPref('space.current', name).catchError((_) {});
    notifyListeners();
  }

  void switchWorkspace(int index) {
    if (index < 0 || index >= workspaces.length || index == activeIndex) return;
    activeIndex = index;
    if (ttsStatus.state != TtsPlayback.idle) ttsStopAll(); // leaving: stop reading it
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
    final s = await _spawn(ws.id, fromPane: target);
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
      _syncReaders();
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
  bool sendToActive(String text, {bool submit = true, HistoryKind? kind}) {
    final s = activeSession;
    if (s == null) return false;
    _sendTo(s, text,
        submit: submit,
        kind: kind ?? (composerFromVoice ? HistoryKind.userVoice : HistoryKind.userText));
    composerFromVoice = false;
    return true;
  }

  void _sendTo(PaneSession s, String text, {bool submit = true, required HistoryKind kind}) {
    s.reader.ignoreEcho(text); // don't read back what the user just sent
    if (text.isNotEmpty) s.terminal.paste(text);
    if (submit) s.terminal.textInput('\r');
    if (text.trim().isNotEmpty) daemon.log(s.id, kind, text).catchError((_) {});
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
      case 'stt_state':
        sttState = SttState.fromWire(ev['state'] as String?);
        if (sttState != SttState.recording) {
          micLevel.value = 0;
          recordingSince = null;
        }
        notifyListeners();
      case 'stt_level':
        micLevel.value = (ev['level'] as num).toDouble();
      case 'tts_state':
        ttsStatus = TtsStatus.fromJson(ev);
        notifyListeners();
      case 'tts_error':
        notice.value = tr('Error de voz: {error}', {'error': ev['error']});
      case 'stt_limit':
        notice.value = tr('Límite de grabación alcanzado');
        stopDictation();
      case 'disconnected':
        fatalError ??= 'Lost connection to termexd.';
        notifyListeners();
    }
  }

  Future<void> _removePane(int id) async {
    final wsIndex = workspaces.indexWhere((w) => w.contains(id));
    sessions.remove(id)?.dispose();
    if (renamingPane == id) renamingPane = null;
    if (wsIndex < 0) return;
    final ws = workspaces[wsIndex];
    ws.removePane(id);

    if (ws.isEmpty) {
      if (workspaces.length > 1) {
        workspaces.removeAt(wsIndex);
        renamingWorkspace = null; // indices shifted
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
    _syncReaders();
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
    magnet.dispose();
    for (final s in sessions.values) {
      s.dispose();
    }
    composerFocus.dispose();
    composerController.dispose();
    micLevel.dispose();
    notice.dispose();
    libraryRequests.dispose();
    helpRequests.dispose();
    daemon.dispose();
    super.dispose();
  }
}
