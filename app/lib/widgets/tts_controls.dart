import 'package:flutter/material.dart';

import '../l10n.dart';
import '../models/voice.dart';
import '../state/app_state.dart';

/// Read-aloud on/off + settings, for the composer's header row.
class TtsToggle extends StatelessWidget {
  const TtsToggle({super.key, required this.state});
  final AppState state;

  @override
  Widget build(BuildContext context) {
    final scheme = Theme.of(context).colorScheme;
    final info = state.ttsInfo;
    final on = state.ttsOn && info.available;
    return Row(
      mainAxisSize: MainAxisSize.min,
      children: [
        Tooltip(
          message: !info.available
              ? tr('Lectura en voz alta no disponible: {reason}', {'reason': trReason(info.reason)})
              : on
                  ? tr('Leer en voz alta: activado (Ctrl+Shift+S)')
                  : tr('Leer en voz alta: desactivado (Ctrl+Shift+S)'),
          child: InkWell(
            borderRadius: BorderRadius.circular(8),
            onTap: state.toggleTts,
            child: Container(
              padding: const EdgeInsets.symmetric(horizontal: 6, vertical: 1),
              decoration: BoxDecoration(
                borderRadius: BorderRadius.circular(8),
                color: on ? scheme.secondaryContainer : null,
                border: Border.all(color: scheme.outlineVariant),
              ),
              child: Row(
                mainAxisSize: MainAxisSize.min,
                children: [
                  Icon(on ? Icons.volume_up : Icons.volume_off,
                      size: 12, color: on ? scheme.onSecondaryContainer : scheme.onSurfaceVariant),
                  const SizedBox(width: 3),
                  Text(
                    on ? (state.ttsFocusOnly ? tr('Leer: foco') : tr('Leer: todos')) : tr('Leer'),
                    style: TextStyle(
                      fontSize: 10,
                      color: on ? scheme.onSecondaryContainer : scheme.onSurfaceVariant,
                    ),
                  ),
                ],
              ),
            ),
          ),
        ),
        IconButton(
          tooltip: tr('Voz, velocidad y volumen'),
          visualDensity: VisualDensity.compact,
          iconSize: 14,
          onPressed: info.available
              ? () => showDialog<void>(context: context, builder: (_) => TtsSettingsDialog(state: state))
              : null,
          icon: const Icon(Icons.tune),
        ),
      ],
    );
  }
}

/// Shows the sentence being read, with pause / next / stop buttons.
class TtsNowReading extends StatelessWidget {
  const TtsNowReading({super.key, required this.state});
  final AppState state;

  @override
  Widget build(BuildContext context) {
    final scheme = Theme.of(context).colorScheme;
    final st = state.ttsStatus;
    final paused = st.state == TtsPlayback.paused;
    return Container(
      margin: const EdgeInsets.only(top: 4, bottom: 2),
      padding: const EdgeInsets.only(left: 8),
      decoration: BoxDecoration(
        color: scheme.secondaryContainer.withValues(alpha: 0.5),
        borderRadius: BorderRadius.circular(8),
      ),
      child: Row(
        children: [
          Icon(paused ? Icons.pause_circle_outline : Icons.record_voice_over,
              size: 14, color: scheme.onSecondaryContainer),
          const SizedBox(width: 6),
          Expanded(
            child: Text(
              '${st.paneId != 0 ? '#${st.paneId} · ' : ''}'
              '${paused ? tr('En pausa') : tr('Leyendo')}: ${st.text.isEmpty ? '…' : st.text}'
              '${st.queued > 0 ? '  (+${st.queued})' : ''}',
              maxLines: 1,
              overflow: TextOverflow.ellipsis,
              style: TextStyle(fontSize: 11, color: scheme.onSecondaryContainer),
            ),
          ),
          _Btn(paused ? Icons.play_arrow : Icons.pause, paused ? tr('Reanudar (Ctrl+Shift+P)') : tr('Pausar (Ctrl+Shift+P)'),
              state.ttsTogglePause),
          _Btn(Icons.skip_next, tr('Siguiente frase (Ctrl+Shift+N)'), state.ttsSkip),
          _Btn(Icons.stop, tr('Detener y vaciar cola (Ctrl+Shift+X · Esc Esc)'), state.ttsStopAll),
        ],
      ),
    );
  }
}

class _Btn extends StatelessWidget {
  const _Btn(this.icon, this.tooltip, this.onPressed);
  final IconData icon;
  final String tooltip;
  final VoidCallback onPressed;

  @override
  Widget build(BuildContext context) => IconButton(
        tooltip: tooltip,
        visualDensity: VisualDensity.compact,
        iconSize: 16,
        onPressed: onPressed,
        icon: Icon(icon),
      );
}

class TtsSettingsDialog extends StatelessWidget {
  const TtsSettingsDialog({super.key, required this.state});
  final AppState state;

  @override
  Widget build(BuildContext context) {
    return ListenableBuilder(
      listenable: state,
      builder: (context, _) {
        final info = state.ttsInfo;
        final voices = info.voices;
        return AlertDialog(
          title: Text(tr('Lectura en voz alta')),
          content: SizedBox(
            width: 380,
            child: Column(
              mainAxisSize: MainAxisSize.min,
              crossAxisAlignment: CrossAxisAlignment.start,
              children: [
                Text(tr('Voz')),
                DropdownButton<String>(
                  isExpanded: true,
                  value: voices.any((v) => v.id == info.voice) ? info.voice : null,
                  items: [
                    for (final v in voices) DropdownMenuItem(value: v.id, child: Text(v.label)),
                  ],
                  onChanged: (id) {
                    if (id != null) state.setTtsVoice(id);
                  },
                ),
                const SizedBox(height: 12),
                Text(tr('Velocidad: {rate}×', {'rate': info.rate.toStringAsFixed(2)})),
                Slider(
                  min: 0.8,
                  max: 2.0,
                  divisions: 12,
                  value: info.rate.clamp(0.8, 2.0),
                  label: '${info.rate.toStringAsFixed(1)}×',
                  onChanged: state.previewTtsRate,
                  onChangeEnd: state.setTtsRate, // restarting Piper only once
                ),
                Text(tr('Volumen: {volume}%', {'volume': (info.volume * 100).round()})),
                Slider(
                  min: 0,
                  max: 1.5,
                  divisions: 15,
                  value: info.volume.clamp(0, 1.5),
                  onChanged: state.setTtsVolume,
                ),
                SwitchListTile(
                  contentPadding: EdgeInsets.zero,
                  title: Text(tr('Solo el panel enfocado')),
                  subtitle: Text(tr('Si se desactiva, se leen todos los paneles del workspace con lectura activa')),
                  value: state.ttsFocusOnly,
                  onChanged: state.setTtsFocusOnly,
                ),
                const SizedBox(height: 4),
                OutlinedButton.icon(
                  onPressed: () => state.ttsReplay(tr('Hola. Así suena esta voz a esta velocidad.')),
                  icon: const Icon(Icons.play_arrow, size: 16),
                  label: Text(tr('Probar')),
                ),
              ],
            ),
          ),
          actions: [
            TextButton(onPressed: () => Navigator.pop(context), child: Text(tr('Cerrar'))),
          ],
        );
      },
    );
  }
}
