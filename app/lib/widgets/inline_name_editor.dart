import 'package:flutter/material.dart';
import 'package:flutter/services.dart';

/// Inline name field for tabs and pane headers: Enter or clicking elsewhere
/// calls [onDone] with the text, Esc calls it with null (cancel).
class InlineNameEditor extends StatefulWidget {
  const InlineNameEditor({
    super.key,
    required this.initial,
    required this.onDone,
    this.width = 140,
    this.hint,
  });

  final String initial;
  final ValueChanged<String?> onDone;
  final double width;
  final String? hint;

  @override
  State<InlineNameEditor> createState() => _InlineNameEditorState();
}

class _InlineNameEditorState extends State<InlineNameEditor> {
  late final _ctrl = TextEditingController(text: widget.initial)
    ..selection = TextSelection(baseOffset: 0, extentOffset: widget.initial.length);
  final _focus = FocusNode();
  bool _done = false;

  @override
  void initState() {
    super.initState();
    _focus.addListener(() {
      if (!_focus.hasFocus) _finish(_ctrl.text);
    });
    WidgetsBinding.instance.addPostFrameCallback((_) => _focus.requestFocus());
  }

  void _finish(String? text) {
    if (_done) return;
    _done = true;
    widget.onDone(text);
  }

  @override
  void dispose() {
    _ctrl.dispose();
    _focus.dispose();
    super.dispose();
  }

  @override
  Widget build(BuildContext context) {
    final scheme = Theme.of(context).colorScheme;
    return SizedBox(
      width: widget.width,
      child: CallbackShortcuts(
        bindings: {
          const SingleActivator(LogicalKeyboardKey.escape): () => _finish(null),
        },
        child: TextField(
          controller: _ctrl,
          focusNode: _focus,
          maxLength: 40,
          style: TextStyle(fontSize: 12, color: scheme.onSurface),
          cursorHeight: 13,
          decoration: InputDecoration(
            isDense: true,
            counterText: '',
            hintText: widget.hint,
            contentPadding: const EdgeInsets.symmetric(horizontal: 4, vertical: 3),
            border: const OutlineInputBorder(),
          ),
          onSubmitted: _finish,
        ),
      ),
    );
  }
}
