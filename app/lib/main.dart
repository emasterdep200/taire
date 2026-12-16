import 'package:flutter/material.dart';
import 'dart:ui' show AppExitResponse;

import 'l10n.dart';
import 'shortcuts.dart';
import 'state/app_state.dart';
import 'theme/themes.dart';
import 'widgets/close_dialog.dart';
import 'widgets/floating_composer.dart';
import 'widgets/help_dialog.dart';
import 'widgets/history_drawer.dart';
import 'widgets/library_dialog.dart';
import 'widgets/split_view.dart';
import 'widgets/workspace_bar.dart';

void main(List<String> args) => runApp(TermExApp(
      extraWindow: args.contains(newWindowFlag),
      startCwd: args.where((a) => a.startsWith(cwdOption)).firstOrNull?.substring(cwdOption.length),
    ));

class TermExApp extends StatelessWidget {
  const TermExApp({super.key, this.extraWindow = false, this.startCwd});
  final bool extraWindow;
  final String? startCwd;

  @override
  Widget build(BuildContext context) {
    return ListenableBuilder(
      listenable: Listenable.merge([currentTheme, currentLang]),
      builder: (_, home) => MaterialApp(
        title: 'Taire',
        debugShowCheckedModeBanner: false,
        theme: currentTheme.value.data,
        locale: Locale(currentLang.value.name),
        home: home,
      ),
      child: HomePage(extraWindow: extraWindow, startCwd: startCwd),
    );
  }
}

class HomePage extends StatefulWidget {
  const HomePage({super.key, this.extraWindow = false, this.startCwd});
  final bool extraWindow;
  final String? startCwd;

  @override
  State<HomePage> createState() => _HomePageState();
}

class _HomePageState extends State<HomePage> {
  late final state = AppState(extraWindow: widget.extraWindow, startCwd: widget.startCwd);

  /// Asks first if something is running, then saves the session with each
  /// shell's live folder: many shells never report a cd, so nothing else would.
  late final _lifecycle = AppLifecycleListener(
    onResume: state.syncMagnet,
    onExitRequested: () async {
      if (!await _confirmClose()) return AppExitResponse.cancel;
      await state.saveNow().timeout(const Duration(seconds: 2), onTimeout: () {});
      return AppExitResponse.exit;
    },
  );

  bool _closing = false;

  Future<bool> _confirmClose() async {
    if (_closing) return false; // already asking
    _closing = true;
    try {
      final jobs = await state.runningJobs();
      if (!mounted || (jobs != null && jobs.isEmpty)) return true;
      return await confirmCloseWindow(context, jobs);
    } finally {
      _closing = false;
    }
  }

  @override
  void initState() {
    super.initState();
    _lifecycle;
    state.notice.addListener(_showNotice);
    state.libraryRequests.addListener(_openLibrary);
    state.helpRequests.addListener(_openHelp);
    state.init();
  }

  void _showNotice() {
    final msg = state.notice.value;
    if (msg == null || !mounted) return;
    state.notice.value = null;
    ScaffoldMessenger.of(context)
      ..hideCurrentSnackBar()
      ..showSnackBar(SnackBar(
        content: Text(msg),
        duration: const Duration(seconds: 3),
        behavior: SnackBarBehavior.floating,
        width: 520,
      ));
  }

  bool _libraryOpen = false;

  Future<void> _openLibrary() async {
    if (_libraryOpen || !mounted) return;
    _libraryOpen = true;
    await showLibraryDialog(context, state);
    _libraryOpen = false;
  }

  bool _helpOpen = false;

  Future<void> _openHelp() async {
    if (_helpOpen || !mounted) return;
    _helpOpen = true;
    await showHelpDialog(context, state);
    _helpOpen = false;
  }

  @override
  void dispose() {
    _lifecycle.dispose();
    state.notice.removeListener(_showNotice);
    state.helpRequests.removeListener(_openHelp);
    state.libraryRequests.removeListener(_openLibrary);
    state.dispose();
    super.dispose();
  }

  @override
  Widget build(BuildContext context) {
    return Scaffold(
      body: ListenableBuilder(
        listenable: state,
        builder: (context, _) {
          if (state.fatalError != null) return _ErrorView(message: state.fatalError!);
          if (state.workspaces.isEmpty) return const Center(child: CircularProgressIndicator());

          // Root Focus catches global shortcuts when nothing more specific has focus.
          return Focus(
            autofocus: true,
            onKeyEvent: (_, e) => handleGlobalKey(state, e),
            child: Stack(
              children: [
                Column(
                  children: [
                    WorkspaceBar(state: state),
                    Expanded(
                      child: Padding(
                        // Reserve room so the floating composer never hides the prompt.
                        padding: EdgeInsets.only(bottom: state.composerVisible ? 84 : 0),
                        child: IndexedStack(
                          // Inactive workspaces stay mounted: their PTYs and scrollback live on.
                          index: state.activeIndex,
                          sizing: StackFit.expand,
                          children: [
                            for (final ws in state.workspaces)
                              KeyedSubtree(
                                key: ValueKey(ws.id),
                                child: ws.root == null
                                    ? const SizedBox.shrink()
                                    : SplitView(state: state, workspace: ws, node: ws.root!),
                              ),
                          ],
                        ),
                      ),
                    ),
                  ],
                ),
                if (state.composerVisible)
                  Positioned(
                    left: 16,
                    right: 16,
                    bottom: 10,
                    child: Center(
                      child: ConstrainedBox(
                        constraints: const BoxConstraints(maxWidth: 900),
                        child: FloatingComposer(state: state),
                      ),
                    ),
                  ),
                // Last child = on top: the history covers the composer, not the reverse.
                if (state.historyOpen)
                  Positioned(
                    top: 34,
                    right: 0,
                    bottom: 0,
                    width: 460,
                    child: HistoryDrawer(state: state),
                  ),
              ],
            ),
          );
        },
      ),
    );
  }
}

class _ErrorView extends StatelessWidget {
  const _ErrorView({required this.message});
  final String message;

  @override
  Widget build(BuildContext context) => Center(
        child: Padding(
          padding: const EdgeInsets.all(24),
          child: Column(
            mainAxisSize: MainAxisSize.min,
            children: [
              Icon(Icons.error_outline, size: 40, color: Theme.of(context).colorScheme.error),
              const SizedBox(height: 12),
              SelectableText(message, textAlign: TextAlign.center),
            ],
          ),
        ),
      );
}
