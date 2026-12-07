import 'dart:async';
import 'dart:convert';
import 'dart:io';

import 'package:flutter_test/flutter_test.dart';
import 'package:terminal_ex/models/history.dart';
import 'package:terminal_ex/models/voice.dart';
import 'package:terminal_ex/services/daemon.dart';

/// Talks to the real termexd (run `make backend` first; skipped if missing).
void main() {
  final bin = DaemonClient.findBinary();

  test('spawn, write, receive output and exit event', () async {
    final out = StringBuffer();
    final events = StreamController<Map<String, dynamic>>.broadcast();
    final gotOutput = Completer<void>();

    final client = DaemonClient(
      onOutput: (id, data) {
        out.write(utf8.decode(data, allowMalformed: true));
        if (out.toString().contains('dart-42') && !gotOutput.isCompleted) gotOutput.complete();
      },
      onEvent: events.add,
      args: ['-db', '${Directory.systemTemp.createTempSync('termex').path}/h.db'],
    );
    await client.start();
    addTearDown(client.dispose);

    final pane = await client.spawn(cols: 100, rows: 30, workspaceId: 7);
    await client.resize(pane, 120, 40);
    client.write(pane, 'echo dart-\$((40+2))\n');
    await gotOutput.future.timeout(const Duration(seconds: 5));

    // History: composer log + terminal output are searchable; layouts round-trip.
    await client.log(pane, HistoryKind.userText, 'echo dart-42');
    final rows = await client.searchHistory(const HistoryQuery(text: 'dart-42', workspaceId: 7));
    expect(rows.map((r) => r.kind), containsAll([HistoryKind.userText, HistoryKind.terminalOut]));
    await client.saveWorkspaces([
      {'id': 7, 'name': 'Dev', 'layout': {'type': 'pane', 'paneId': pane}}
    ], 0);
    final (saved, active) = await client.loadWorkspaces();
    expect(saved.single['name'], 'Dev');
    expect(active, 0);

    final exited = events.stream.firstWhere((e) => e['ev'] == 'exited');
    client.write(pane, 'exit\n');
    final ev = await exited.timeout(const Duration(seconds: 5));
    expect(ev['paneId'], pane);

    await expectLater(client.resize(pane, 80, 24), throwsA(isA<DaemonException>()));
  }, skip: bin == null ? 'termexd not built (make backend)' : false);

  test('preferences and speech-to-text over the real daemon', () async {
    final states = <String>[];
    final client = DaemonClient(
      onOutput: (_, _) {},
      onEvent: (e) {
        if (e['ev'] == 'stt_state') states.add(e['state'] as String);
      },
      args: ['-db', '${Directory.systemTemp.createTempSync('termex').path}/h.db'],
    );
    await client.start();
    addTearDown(client.dispose);

    await client.setPref('stt.lang', 'en');
    expect((await client.prefs())['stt.lang'], 'en');

    final info = await client.sttStatus();
    if (!info.available || Platform.environment['TERMEX_MIC'] != '1') {
      markTestSkipped('real mic test: needs scripts/setup-stt.sh and TERMEX_MIC=1 '
          '(available=${info.available}, reason=${info.reason})');
      return;
    }
    await client.sttStart();
    await Future<void>.delayed(const Duration(milliseconds: 1200));
    final r = await client.sttStop(lang: VoiceLang.es);
    // A quiet room yields "silence"; speech yields text. Either way the pipeline ran.
    expect(r.durationMs, greaterThan(1000));
    expect(r.text.isNotEmpty || r.skipped == 'silence', isTrue, reason: 'got ${r.skipped}');
    await Future<void>.delayed(const Duration(milliseconds: 100));
    expect(states, containsAllInOrder(['recording', 'transcribing', 'idle']));
  }, skip: bin == null ? 'termexd not built (make backend)' : false);

  test('text-to-speech with real piper (silent)', () async {
    final states = <String>[];
    final client = DaemonClient(
      onOutput: (_, _) {},
      onEvent: (e) {
        if (e['ev'] == 'tts_state') states.add(e['state'] as String);
      },
      args: ['-db', '${Directory.systemTemp.createTempSync('termex').path}/h.db'],
    );
    await client.start();
    addTearDown(client.dispose);
    final info = await client.ttsStatus();
    if (!info.available || Platform.environment['TERMEX_AUDIO'] != '1') {
      markTestSkipped('needs scripts/setup-tts.sh and TERMEX_AUDIO=1 (reason=${info.reason})');
      return;
    }
    expect(info.voices, isNotEmpty);
    await client.ttsConfig(volume: 0); // silent: exercises piper + output device only
    final pane = await client.spawn(workspaceId: 1);
    await client.ttsEnqueue(pane, 'Hola. Esta es una prueba.');
    final deadline = DateTime.now().add(const Duration(seconds: 20));
    while (!(states.contains('speaking') && states.last == 'idle') && DateTime.now().isBefore(deadline)) {
      await Future<void>.delayed(const Duration(milliseconds: 100));
    }
    expect(states, containsAllInOrder(['speaking', 'idle']));
    final rows = await client.searchHistory(const HistoryQuery(kinds: [HistoryKind.ttsSpoken]));
    expect(rows.map((r) => r.content), containsAll(['Hola.', 'Esta es una prueba.']));
  }, skip: bin == null ? 'termexd not built (make backend)' : false);
}
