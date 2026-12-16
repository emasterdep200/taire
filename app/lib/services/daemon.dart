import 'dart:async';
import 'dart:convert';
import 'dart:io';

import 'package:flutter/foundation.dart';
import 'package:path/path.dart' as p;
import 'package:web_socket_channel/io.dart';

import '../models/history.dart';
import '../models/library.dart';
import '../models/voice.dart';

class DaemonException implements Exception {
  DaemonException(this.message);
  final String message;
  @override
  String toString() => message;
}

/// Launches `termexd`, connects over WebSocket and speaks its protocol:
/// JSON RPC on text frames, `[uint32 paneId][bytes]` on binary frames.
class DaemonClient {
  DaemonClient({required this.onOutput, required this.onEvent, this.args = const []});

  /// Extra command-line flags for termexd (e.g. `-db path` in tests).
  final List<String> args;

  final void Function(int paneId, Uint8List data) onOutput;
  final void Function(Map<String, dynamic> event) onEvent;

  Process? _proc;
  IOWebSocketChannel? _ws;
  int _nextId = 0;
  final _pending = <int, Completer<Map<String, dynamic>>>{};

  /// Locates the daemon binary: $TERMEXD_PATH, next to the app executable
  /// (macOS: `Taire.app/Contents/MacOS`), or `backend/bin/termexd` in a parent
  /// of the working directory or of the executable (development).
  static String? findBinary() {
    final exe = Platform.isWindows ? 'termexd.exe' : 'termexd';
    final env = Platform.environment['TERMEXD_PATH'];
    if (env != null && File(env).existsSync()) return env;

    final exeDir = p.dirname(Platform.resolvedExecutable);
    final besideApp = p.join(exeDir, exe);
    if (File(besideApp).existsSync()) return besideApp;

    // A macOS app launched from Finder or `flutter run` has cwd "/", so also
    // walk up from the executable (app/build/macos/Build/Products/Debug/…).
    for (final start in [Directory.current.absolute, Directory(exeDir)]) {
      var dir = start;
      for (var i = 0; i < 10; i++) {
        final dev = p.join(dir.path, 'backend', 'bin', exe);
        if (File(dev).existsSync()) return dev;
        if (dir.parent.path == dir.path) break;
        dir = dir.parent;
      }
    }
    return null;
  }

  Future<void> start() async {
    final bin = findBinary();
    if (bin == null) {
      throw DaemonException(
          'termexd not found. Build it with `make backend` or set TERMEXD_PATH.');
    }
    // stdin stays open: the daemon exits (killing its shells) when we die.
    final proc = await Process.start(bin, args);
    _proc = proc;
    proc.stderr
        .transform(utf8.decoder)
        .transform(const LineSplitter())
        .listen((l) => debugPrint('[termexd] $l'));

    final first = await proc.stdout
        .transform(utf8.decoder)
        .transform(const LineSplitter())
        .first
        .timeout(const Duration(seconds: 10));
    final hs = jsonDecode(first) as Map<String, dynamic>;

    final uri = Uri.parse('ws://127.0.0.1:${hs['port']}/ws?token=${hs['token']}');
    final ws = IOWebSocketChannel.connect(uri);
    await ws.ready;
    _ws = ws;
    ws.stream.listen(_onFrame, onDone: () {
      for (final c in _pending.values) {
        c.completeError(DaemonException('daemon connection closed'));
      }
      _pending.clear();
      onEvent({'ev': 'disconnected'});
    });
  }

  void _onFrame(dynamic msg) {
    if (msg is String) {
      final m = jsonDecode(msg) as Map<String, dynamic>;
      final id = m['id'];
      if (id is int) {
        final c = _pending.remove(id);
        if (c == null) return;
        if (m['error'] != null) {
          c.completeError(DaemonException(m['error'] as String));
        } else {
          c.complete(m);
        }
      } else {
        onEvent(m);
      }
    } else if (msg is List<int>) {
      final bytes = msg is Uint8List ? msg : Uint8List.fromList(msg);
      if (bytes.length < 4) return;
      final id = ByteData.sublistView(bytes, 0, 4).getUint32(0);
      onOutput(id, Uint8List.sublistView(bytes, 4));
    }
  }

  Future<Map<String, dynamic>> call(String op, [Map<String, dynamic> args = const {}]) {
    final ws = _ws;
    if (ws == null) return Future.error(DaemonException('not connected'));
    final id = ++_nextId;
    final c = Completer<Map<String, dynamic>>();
    _pending[id] = c;
    ws.sink.add(jsonEncode({'id': id, 'op': op, ...args}));
    return c.future;
  }

  /// [fromPane] opens the shell in that pane's current folder (when [cwd] is null).
  Future<int> spawn({int cols = 80, int rows = 24, String? cwd, int? fromPane, int? workspaceId}) async {
    final r = await call('spawn', {
      'cols': cols,
      'rows': rows,
      'cwd': ?cwd,
      'fromPane': ?fromPane,
      'workspaceId': ?workspaceId,
    });
    return r['paneId'] as int;
  }

  Future<void> resize(int paneId, int cols, int rows) =>
      call('resize', {'paneId': paneId, 'cols': cols, 'rows': rows});

  /// Programs alive in each pane besides its shell; idle panes are left out.
  Future<Map<int, List<String>>> running() async {
    final r = await call('running');
    return (r['running'] as Map? ?? const {})
        .map((k, v) => MapEntry(int.parse(k as String), (v as List).cast<String>()));
  }

  Future<void> close(int paneId) => call('close', {'paneId': paneId});

  // ---- speech-to-text ----

  Future<SttInfo> sttStatus() async =>
      SttInfo.fromJson((await call('stt.status'))['stt'] as Map<String, dynamic>);

  Future<void> sttStart() => call('stt.start');

  /// Stops recording and waits for the transcription.
  Future<SttResult> sttStop({VoiceLang? lang}) async =>
      SttResult.fromJson(await call('stt.stop', {'language': ?lang?.name}));

  Future<void> sttCancel() => call('stt.cancel');

  // ---- text-to-speech ----

  Future<TtsInfo> ttsStatus() async =>
      TtsInfo.fromJson((await call('tts.status'))['tts'] as Map<String, dynamic>);

  Future<String?> ttsConfig({String? voice, double? rate, double? volume}) async {
    final r = await call('tts.config', {'voice': ?voice, 'rate': ?rate, 'volume': ?volume});
    return r['voice'] as String?;
  }

  /// Queues terminal text read from [paneId] (logged as tts_spoken once spoken).
  Future<void> ttsEnqueue(int paneId, String text) =>
      call('tts.enqueue', {'paneId': paneId, 'text': text});

  /// Speaks arbitrary text (e.g. replaying a history entry).
  Future<void> ttsSpeak(String text) => call('tts.speak', {'text': text});

  /// Stops everything, or only what came from [paneId].
  Future<void> ttsStop({int? paneId}) => call('tts.stop', {'paneId': ?paneId});

  Future<void> ttsSkip() => call('tts.skip');
  Future<void> ttsPause() => call('tts.pause');
  Future<void> ttsResume() => call('tts.resume');

  // ---- preferences ----

  Future<Map<String, String>> prefs() async {
    final r = await call('prefs.get');
    return (r['prefs'] as Map? ?? const {}).map((k, v) => MapEntry(k as String, v as String));
  }

  Future<void> setPref(String key, String value) =>
      call('prefs.set', {'key': key, 'value': value});

  /// Records user-originated text (composer, dictation) in the history.
  Future<void> log(int paneId, HistoryKind kind, String text) =>
      call('log', {'paneId': paneId, 'kind': kind.wire, 'text': text});

  Future<List<HistoryRow>> searchHistory(HistoryQuery q) async {
    final r = await call('history.search', {'query': q.toJson()});
    return [
      for (final row in (r['rows'] as List? ?? const []))
        HistoryRow.fromJson(row as Map<String, dynamic>)
    ];
  }

  Future<void> saveWorkspaces(List<Map<String, dynamic>> workspaces, int activeIndex) =>
      call('workspaces.save', {'workspaces': workspaces, 'activeIndex': activeIndex});

  /// First workspace id of an extra window; null in the main one, which owns the
  /// saved session. Known after [loadWorkspaces].
  int? idBase;

  /// Returns the saved workspaces (`{id, name, layout}`) and the active index.
  Future<(List<Map<String, dynamic>>, int)> loadWorkspaces() async {
    final r = await call('workspaces.load');
    idBase = r['idBase'] as int?;
    final ws = [for (final w in (r['workspaces'] as List? ?? const [])) w as Map<String, dynamic>];
    return (ws, (r['activeIndex'] as int?) ?? 0);
  }

  // ---- library: saved workspaces and global spaces ----

  /// Saves (or overwrites, by kind + name) a library entry; returns its id.
  Future<int> librarySave(LibraryKind kind, String name, List<Map<String, dynamic>> workspaces,
      {int activeIndex = 0}) async {
    final r = await call('library.save', {
      'kind': kind.wire,
      'name': name,
      'workspaces': workspaces,
      'activeIndex': activeIndex,
    });
    return r['entryId'] as int;
  }

  Future<List<LibraryEntry>> libraryList(LibraryKind kind) async {
    final r = await call('library.list', {'kind': kind.wire});
    return [
      for (final e in (r['entries'] as List? ?? const []))
        LibraryEntry.fromJson(e as Map<String, dynamic>)
    ];
  }

  Future<void> libraryDelete(int id) => call('library.delete', {'entryId': id});

  /// Sends keyboard bytes on the binary channel (ordered, no reply).
  void write(int paneId, String data) {
    final ws = _ws;
    if (ws == null) return;
    final payload = utf8.encode(data);
    final frame = Uint8List(4 + payload.length);
    ByteData.sublistView(frame).setUint32(0, paneId);
    frame.setRange(4, frame.length, payload);
    ws.sink.add(frame);
  }

  Future<void> dispose() async {
    await _ws?.sink.close();
    await _proc?.stdin.close();
    _proc = null;
    _ws = null;
  }
}
