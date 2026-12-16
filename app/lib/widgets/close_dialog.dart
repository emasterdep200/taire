import 'package:flutter/material.dart';

import '../l10n.dart';

/// Programs alive in one pane: [where] is the workspace and pane, for the user.
typedef PaneJobs = ({String where, List<String> names});

/// Asks before closing a window whose [jobs] would end with it; null means they
/// could not be checked. True = close.
Future<bool> confirmCloseWindow(BuildContext context, List<PaneJobs>? jobs) async {
  final ok = await showDialog<bool>(
    context: context,
    builder: (ctx) => AlertDialog(
      title: Text(tr('¿Cerrar esta ventana?')),
      content: ConstrainedBox(
        constraints: const BoxConstraints(maxWidth: 460, maxHeight: 320),
        child: SingleChildScrollView(
          child: Column(
            mainAxisSize: MainAxisSize.min,
            crossAxisAlignment: CrossAxisAlignment.start,
            children: [
              Text(jobs == null
                  ? tr('No se pudo comprobar si hay procesos en ejecución. Si los hay, terminarán al cerrar.')
                  : tr('Hay procesos en ejecución que terminarán al cerrar:')),
              for (final j in jobs ?? const <PaneJobs>[])
                Padding(
                  padding: const EdgeInsets.only(top: 10),
                  child: Text.rich(TextSpan(children: [
                    TextSpan(
                        text: j.names.join(', '),
                        style: const TextStyle(fontWeight: FontWeight.w600)),
                    TextSpan(
                        text: '\n${j.where}',
                        style: TextStyle(fontSize: 12, color: Theme.of(ctx).colorScheme.outline)),
                  ])),
                ),
            ],
          ),
        ),
      ),
      actions: [
        // Focused: an Enter meant for the terminal must not end the processes.
        TextButton(
            autofocus: true,
            onPressed: () => Navigator.pop(ctx, false),
            child: Text(tr('Cancelar'))),
        FilledButton(onPressed: () => Navigator.pop(ctx, true), child: Text(tr('Cerrar ventana'))),
      ],
    ),
  );
  return ok ?? false;
}
