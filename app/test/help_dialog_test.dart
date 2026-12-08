import 'package:flutter/material.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:terminal_ex/l10n.dart';
import 'package:terminal_ex/state/app_state.dart';
import 'package:terminal_ex/widgets/help_dialog.dart';

void main() {
  setUp(() => currentLang.value = AppLang.es);
  tearDown(() => currentLang.value = AppLang.es);

  testWidgets('help dialog renders every tab without layout errors', (tester) async {
    tester.view.physicalSize = const Size(1200, 900);
    tester.view.devicePixelRatio = 1;
    addTearDown(tester.view.reset);

    final state = AppState(); // not started: voice shows as not configured
    await tester.pumpWidget(MaterialApp(
      home: Builder(
        builder: (context) => TextButton(
          onPressed: () => showHelpDialog(context, state),
          child: const Text('open'),
        ),
      ),
    ));
    await tester.tap(find.text('open'));
    await tester.pumpAndSettle();

    expect(find.text('Ayuda de Taire'), findsOneWidget);
    expect(find.text('Dividir el panel lado a lado'), findsOneWidget);

    await tester.tap(find.text('Cómo funciona'));
    await tester.pumpAndSettle();
    expect(find.text('Espacios'), findsOneWidget);

    await tester.tap(find.text('Estado y archivos'));
    await tester.pumpAndSettle();
    expect(find.text('Dictado'), findsOneWidget);
    expect(find.textContaining('history.db'), findsOneWidget);

    expect(tester.takeException(), isNull);
  });

  testWidgets('help dialog in English', (tester) async {
    tester.view.physicalSize = const Size(1200, 900);
    tester.view.devicePixelRatio = 1;
    addTearDown(tester.view.reset);
    currentLang.value = AppLang.en;

    final state = AppState();
    await tester.pumpWidget(MaterialApp(
      home: Builder(
        builder: (context) => TextButton(
          onPressed: () => showHelpDialog(context, state),
          child: const Text('open'),
        ),
      ),
    ));
    await tester.tap(find.text('open'));
    await tester.pumpAndSettle();
    expect(find.text('Taire help'), findsOneWidget);
    expect(find.text('Split the pane side by side'), findsOneWidget);
    await tester.tap(find.text('How it works'));
    await tester.pumpAndSettle();
    expect(find.text('Panes and workspaces'), findsOneWidget);
    expect(tester.takeException(), isNull);
  });
}
