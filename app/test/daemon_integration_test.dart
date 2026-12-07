import 'dart:async';
import 'dart:convert';
import 'dart:io';

import 'package:flutter_test/flutter_test.dart';
import 'package:terminal_ex/models/history.dart';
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
}
