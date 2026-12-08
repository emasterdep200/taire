import 'dart:io' show Platform;

import 'package:flutter/foundation.dart';

import 'l10n_en.dart';

/// UI languages. Spanish is the source text; English comes from [enStrings].
enum AppLang {
  es('Español'),
  en('English');

  const AppLang(this.label);
  final String label;

  static AppLang parse(String? s) => switch (s) {
        'es' => es,
        'en' => en,
        _ => system,
      };

  /// The OS language when it is Spanish, otherwise English.
  static AppLang get system {
    try {
      return Platform.localeName.toLowerCase().startsWith('es') ? es : en;
    } catch (_) {
      return es;
    }
  }
}

/// The language in use. Lives outside AppState because MaterialApp sits above it.
final currentLang = ValueNotifier<AppLang>(AppLang.system);

/// Translates a Spanish UI string to the current language. `{name}`
/// placeholders are filled from [args] after translating.
String tr(String es, [Map<String, Object?> args = const {}]) {
  var s = currentLang.value == AppLang.en ? (enStrings[es] ?? es) : es;
  args.forEach((k, v) => s = s.replaceAll('{$k}', '$v'));
  return s;
}

/// Turns the daemon's (English, technical) "why unavailable" text into a
/// friendly message in the current language.
String trReason(String? reason) {
  final r = reason ?? '';
  if (r.contains('piper not found')) return tr('Falta instalar Piper: ejecuta «make tts» en la carpeta de Taire');
  if (r.contains('no voices installed')) return tr('No hay voces instaladas: ejecuta «make tts» en la carpeta de Taire');
  if (r.contains('whisper-server not found')) {
    return tr('Falta instalar Whisper: ejecuta «make stt» en la carpeta de Taire');
  }
  if (r.contains('no ggml model')) return tr('Falta el modelo de Whisper: ejecuta «make stt» en la carpeta de Taire');
  if (r.isEmpty) return tr('sin configurar');
  return tr(r);
}
