import 'package:flutter/material.dart';
import 'package:flutter/services.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:terminal_ex/widgets/close_dialog.dart';

void main() {
  Future<Future<bool>> open(WidgetTester tester, List<PaneJobs>? jobs) async {
    late BuildContext context;
    await tester.pumpWidget(MaterialApp(
        home: Builder(builder: (c) {
      context = c;
      return const SizedBox();
    })));
    final answer = confirmCloseWindow(context, jobs);
    await tester.pumpAndSettle();
    return answer;
  }

  testWidgets('lists the processes and closes only when confirmed', (tester) async {
    final answer = await open(tester, [(where: 'WS 1 · api', names: ['node', 'sleep'])]);
    expect(find.textContaining('node, sleep', findRichText: true), findsOneWidget);
    expect(find.textContaining('WS 1 · api', findRichText: true), findsOneWidget);
    await tester.tap(find.byType(FilledButton));
    await tester.pumpAndSettle();
    expect(await answer, isTrue);
  });

  testWidgets('Enter and Esc keep the window open', (tester) async {
    for (final key in [LogicalKeyboardKey.enter, LogicalKeyboardKey.escape]) {
      final answer = await open(tester, null);
      await tester.sendKeyEvent(key);
      await tester.pumpAndSettle();
      expect(await answer, isFalse);
    }
  });
}
