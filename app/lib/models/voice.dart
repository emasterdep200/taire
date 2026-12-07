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

class TtsVoice {
  const TtsVoice({required this.id, required this.language, required this.name});

  factory TtsVoice.fromJson(Map<String, dynamic> j) => TtsVoice(
        id: j['id'] as String,
        language: (j['language'] as String?) ?? '',
        name: (j['name'] as String?) ?? j['id'] as String,
      );

  final String id;
  final String language;
  final String name;

  String get label => '$language · $name';
}

/// What the daemon reports about offline text-to-speech.
class TtsInfo {
  const TtsInfo({
    required this.available,
    this.reason,
    this.voices = const [],
    this.voice,
    this.rate = 1,
    this.volume = 1,
  });

  factory TtsInfo.fromJson(Map<String, dynamic> j) => TtsInfo(
        available: j['available'] == true,
        reason: j['reason'] as String?,
        voices: [
          for (final v in (j['voices'] as List? ?? const []))
            TtsVoice.fromJson(v as Map<String, dynamic>)
        ],
        voice: j['voice'] as String?,
        rate: (j['rate'] as num?)?.toDouble() ?? 1,
        volume: (j['volume'] as num?)?.toDouble() ?? 1,
      );

  static const unknown = TtsInfo(available: false, reason: 'Conectando…');

  final bool available;
  final String? reason;
  final List<TtsVoice> voices;
  final String? voice;
  final double rate;
  final double volume;
}

enum TtsPlayback {
  idle,
  speaking,
  paused;

  static TtsPlayback fromWire(String? s) =>
      TtsPlayback.values.where((v) => v.name == s).firstOrNull ?? TtsPlayback.idle;
}

/// Live speaker state from `tts_state` events.
class TtsStatus {
  const TtsStatus({this.state = TtsPlayback.idle, this.paneId = 0, this.text = '', this.queued = 0});

  factory TtsStatus.fromJson(Map<String, dynamic> j) => TtsStatus(
        state: TtsPlayback.fromWire(j['state'] as String?),
        paneId: (j['paneId'] as int?) ?? 0,
        text: (j['text'] as String?) ?? '',
        queued: (j['queued'] as int?) ?? 0,
      );

  final TtsPlayback state;
  final int paneId;
  final String text;
  final int queued;
}

extension TtsInfoCopy on TtsInfo {
  TtsInfo copyWith({String? voice, double? rate, double? volume}) => TtsInfo(
        available: available,
        reason: reason,
        voices: voices,
        voice: voice ?? this.voice,
        rate: rate ?? this.rate,
        volume: volume ?? this.volume,
      );
}
