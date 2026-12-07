enum SttState {
  idle,
  recording,
  transcribing;

  static SttState fromWire(String? s) =>
      SttState.values.where((v) => v.name == s).firstOrNull ?? SttState.idle;
}

/// What the daemon reports about offline speech-to-text.
class SttInfo {
  const SttInfo({
    required this.available,
    this.reason,
    this.model,
    this.language,
    this.maxSeconds = 120,
  });

  factory SttInfo.fromJson(Map<String, dynamic> j) => SttInfo(
        available: j['available'] == true,
        reason: j['reason'] as String?,
        model: j['model'] as String?,
        language: j['language'] as String?,
        maxSeconds: (j['maxSeconds'] as int?) ?? 120,
      );

  static const unknown = SttInfo(available: false, reason: 'Conectando…');

  final bool available;
  final String? reason;
  final String? model;
  final String? language;
  final int maxSeconds;
}

class SttResult {
  const SttResult({required this.text, this.skipped, this.durationMs = 0, this.elapsedMs = 0});

  factory SttResult.fromJson(Map<String, dynamic> j) => SttResult(
        text: (j['text'] as String?) ?? '',
        skipped: j['skipped'] as String?,
        durationMs: (j['durationMs'] as int?) ?? 0,
        elapsedMs: (j['elapsedMs'] as int?) ?? 0,
      );

  final String text;

  /// `too_short`, `silence` or `cancelled` when nothing was transcribed.
  final String? skipped;
  final int durationMs;
  final int elapsedMs;
}

/// Language sent to Whisper. `auto` lets it detect the language.
enum VoiceLang {
  es('ES'),
  en('EN'),
  auto('Auto');

  const VoiceLang(this.label);
  final String label;

  VoiceLang get next => VoiceLang.values[(index + 1) % VoiceLang.values.length];

  static VoiceLang parse(String? s) =>
      VoiceLang.values.where((v) => v.name == s).firstOrNull ?? VoiceLang.es;
}
