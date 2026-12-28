import 'dart:io' show Platform;

import 'package:flutter/material.dart';

import '../l10n.dart';
import '../fonts.dart';
import '../state/app_state.dart';
import '../theme/themes.dart';

/// Help: shortcuts, how each part works and where data lives.
Future<void> showHelpDialog(BuildContext context, AppState state) => showDialog<void>(
      context: context,
      builder: (_) => _HelpDialog(state: state),
    );

const _shortcuts = <(String, List<(String, String)>)>[
  ('Paneles y workspaces', [
    ('Ctrl+Shift+H', 'Dividir el panel lado a lado'),
    ('Ctrl+Shift+E', 'Dividir el panel arriba / abajo'),
    ('Ctrl+Shift+W', 'Cerrar el panel activo'),
    ('Alt+flechas', 'Mover el foco entre paneles'),
    ('Ctrl+Shift+L', 'Renombrar el panel activo'),
    ('Ctrl+Shift+T', 'Nuevo workspace (pestaña)'),
    ('Ctrl+Shift+R', 'Renombrar el workspace activo'),
    ('Ctrl+1 … 9', 'Ir al workspace 1 … 9'),
    ('Ctrl+Shift+O', 'Abrir un workspace o global space guardado'),
  ]),
  ('Ventanas', [
    ('Ctrl+Shift+N', 'Nueva ventana independiente, en blanco'),
    ('Ctrl+Shift+D', 'Imán entre ventanas: activar / desactivar'),
    ('Ctrl+Shift+G', 'Juntar las ventanas lado a lado'),
  ]),
  ('Composer e historial', [
    ('Ctrl+Shift+K', 'Saltar entre el composer y el panel'),
    ('Ctrl+Shift+J', 'Mostrar / ocultar el composer'),
    ('Enter', 'En el composer: enviar al panel activo'),
    ('Shift+Enter', 'En el composer: salto de línea'),
    ('Alt+Enter · Ctrl+Enter', 'Salto de línea (en la terminal y en el composer)'),
    ('↑ / ↓', 'En el composer: texto enviado anterior / siguiente'),
    ('Ctrl+Shift+F', 'Abrir / cerrar el historial'),
    ('Ctrl+Shift+C / V', 'Copiar / pegar en la terminal'),
  ]),
  ('Voz', [
    ('Ctrl+Space', 'Dictar: mantener para hablar, tocar para empezar y terminar'),
    ('Esc', 'Cancelar el dictado'),
    ('Ctrl+Shift+S', 'Lectura en voz alta: activar / desactivar'),
    ('Ctrl+Shift+P', 'Pausar / reanudar la lectura'),
    ('Ctrl+Shift+M', 'Saltar a la siguiente frase'),
    ('Ctrl+Shift+X · Esc Esc', 'Detener la lectura'),
  ]),
  ('Ayuda', [
    ('F1 · Ctrl+Shift+I', 'Abrir esta ayuda'),
  ]),
];

class _HelpDialog extends StatelessWidget {
  const _HelpDialog({required this.state});
  final AppState state;

  @override
  Widget build(BuildContext context) {
    final scheme = Theme.of(context).colorScheme;
    return Dialog(
      child: SizedBox(
        width: 760,
        height: 620,
        child: DefaultTabController(
          length: 3,
          child: Column(
            crossAxisAlignment: CrossAxisAlignment.stretch,
            children: [
              Padding(
                padding: const EdgeInsets.fromLTRB(20, 16, 12, 0),
                child: Row(children: [
                  Icon(Icons.info_outline, color: scheme.primary),
                  const SizedBox(width: 10),
                  Text(tr('Ayuda de Taire'), style: Theme.of(context).textTheme.titleLarge),
                  const Spacer(),
                  IconButton(
                      onPressed: () => Navigator.pop(context), icon: const Icon(Icons.close)),
                ]),
              ),
              TabBar(tabs: [
                Tab(text: tr('Atajos')),
                Tab(text: tr('Cómo funciona')),
                Tab(text: tr('Estado y archivos')),
              ]),
              Expanded(
                child: TabBarView(children: [
                  _ShortcutsTab(),
                  const _GuideTab(),
                  _StatusTab(state: state),
                ]),
              ),
            ],
          ),
        ),
      ),
    );
  }
}

class _ShortcutsTab extends StatelessWidget {
  @override
  Widget build(BuildContext context) {
    final scheme = Theme.of(context).colorScheme;
    return ListView(
      padding: const EdgeInsets.fromLTRB(20, 12, 20, 20),
      children: [
        for (final (title, rows) in _shortcuts) ...[
          _Section(title),
          for (final (keys, what) in rows)
            Padding(
              padding: const EdgeInsets.symmetric(vertical: 3),
              child: Row(children: [
                SizedBox(width: 210, child: _Keys(tr(keys))),
                Expanded(child: Text(tr(what), style: const TextStyle(fontSize: 13))),
              ]),
            ),
          const SizedBox(height: 8),
        ],
        if (Platform.isMacOS)
          Text(
            tr('En macOS los atajos usan Ctrl (no Cmd), salvo Cmd+C / Cmd+V, que también copian y '
            'pegan. Ctrl+Space es por defecto "Seleccionar fuente de entrada anterior": si tienes '
            'varios idiomas de teclado, desactívalo en Ajustes › Teclado › Funciones rápidas.'),
            style: TextStyle(fontSize: 12, color: scheme.onSurfaceVariant),
          ),
      ],
    );
  }
}

class _GuideTab extends StatelessWidget {
  const _GuideTab();

  @override
  Widget build(BuildContext context) {
    return ListView(
      padding: const EdgeInsets.fromLTRB(20, 12, 20, 20),
      children: const [
        _Topic(Icons.view_quilt_outlined, 'Paneles y workspaces',
            'Cada workspace es una pestaña con su propia división en paneles; cada panel es una '
                'terminal independiente. Arrastra la línea entre paneles para cambiar su tamaño. '
                'Doble clic en una pestaña o en la cabecera de un panel para renombrarlo (Enter '
                'guarda, Esc cancela); clic derecho para más opciones. Los workspaces que no ves '
                'siguen corriendo en segundo plano.'),
        _Topic(Icons.open_in_new, 'Ventanas e imán',
            'Ctrl+Shift+N abre otro Taire, separado y en blanco, con sus propios workspaces. La '
                'sesión que se reabre al iniciar es la de la primera ventana; para conservar lo de '
                'otra, guárdalo desde el menú Espacios. Con el imán activado, suelta una ventana '
                'junto a otra y quedan pegadas: al cambiar el tamaño de una, la otra se ajusta. '
                'Para separarlas, arrastra una lejos. El imán funciona en Linux.'),
        _Topic(Icons.edit_note, 'Composer',
            'La barra de abajo sirve para escribir o dictar comandos y prompts largos con '
                'comodidad. Enter los envía al panel activo (el de borde resaltado), como si los '
                'pegaras y pulsaras Enter.'),
        _Topic(Icons.dashboard_customize_outlined, 'Espacios',
            'La sesión se guarda sola y se reabre al iniciar. Desde el menú Espacios puedes '
                'guardar copias con nombre: un workspace (se abre como pestaña nueva) o un global '
                'space, con todos los workspaces (al abrirlo reemplaza los actuales, previa '
                'confirmación). Se guardan las divisiones, tamaños, carpetas, nombres, temas y '
                'bordes; al abrirlos se lanzan shells nuevas, no los procesos que estaban corriendo.'),
        _Topic(Icons.palette_outlined, 'Temas',
            'El botón de paleta de la barra cambia el tema de toda la app y de las terminales. '
                'Cada panel puede tener además su propio tema y un borde de color (icono de paleta '
                'en su cabecera), útil para distinguir secciones de un vistazo.'),
        _Topic(Icons.mic_none, 'Dictado (offline)',
            'Ctrl+Space o el micrófono del composer. El audio se transcribe en tu equipo con '
                'whisper.cpp; no sale a internet. En el composer eliges el idioma (ES / EN / Auto) y '
                'si el texto queda como borrador para revisarlo o se envía solo. Requiere '
                'instalarlo una vez con `make stt`.'),
        _Topic(Icons.record_voice_over_outlined, 'Lectura en voz alta (offline)',
            'El chip Leer lee la salida nueva del panel activo (o de todos, en ajustes) con Piper. '
                'Solo lee líneas ya estables: no lee spinners, pantallas completas como vim, bordes '
                'ni lo que tú envías. Cada panel tiene un altavoz en la cabecera para silenciarlo. '
                'Requiere `make tts`.'),
        _Topic(Icons.memory, 'Recursos de la voz',
            'El micrófono solo se abre mientras dictas. Whisper se carga al empezar a dictar y se '
                'apaga tras 10 min sin uso (configurable en los ajustes); Piper se carga al leer la '
                'primera frase y se apaga tras 2 min sin leer. Mientras no usas la voz no consumen '
                'CPU ni memoria; la salida de audio también se libera a los pocos segundos.'),
        _Topic(Icons.manage_search, 'Historial',
            'Ctrl+Shift+F abre el historial buscable de lo que enviaste, dictaste y de la salida de '
                'las terminales, filtrable por workspace y tipo. Desde una entrada puedes copiarla, '
                'cargarla en el composer o escucharla.'),
      ],
    );
  }
}

class _StatusTab extends StatelessWidget {
  const _StatusTab({required this.state});
  final AppState state;

  @override
  Widget build(BuildContext context) {
    final home = Platform.environment['HOME'] ?? '~';
    final data = Platform.isWindows
        ? r'%LOCALAPPDATA%\terminal-ex'
        : '${Platform.environment['XDG_DATA_HOME'] ?? '$home/.local/share'}/terminal-ex';
    final config = Platform.isWindows
        ? r'%APPDATA%\terminal-ex\config.json'
        : Platform.isMacOS
            ? '$home/Library/Application Support/terminal-ex/config.json'
            : '${Platform.environment['XDG_CONFIG_HOME'] ?? '$home/.config'}/terminal-ex/config.json';
    final stt = state.sttInfo;
    final tts = state.ttsInfo;
    return ListView(
      padding: const EdgeInsets.fromLTRB(20, 12, 20, 20),
      children: [
        const _Section('Estado'),
        _Status(
          tr('Dictado'),
          stt.available,
          stt.available
              ? tr('Listo · modelo {model} · idioma {lang}',
                  {'model': stt.model ?? '?', 'lang': state.voiceLang.name.toUpperCase()})
              : trReason(stt.reason),
        ),
        _Status(
          'Lectura en voz alta',
          tts.available,
          tts.available
              ? tr('Lista · voz {voice} · {state}',
                  {'voice': tts.voice ?? '?', 'state': state.ttsOn ? tr('activada') : tr('desactivada')})
              : trReason(tts.reason),
        ),
        _Status(tr('Tema'), true, tr(currentTheme.value.name)),
        _Status(tr('Global space actual'), state.currentSpace != null,
            state.currentSpace ?? tr('Ninguno (guarda uno desde el menú Espacios)')),
        _Status(tr('Sesión'), true,
            tr('{ws} workspaces · {panes} paneles abiertos',
                {'ws': state.workspaces.length, 'panes': state.sessions.length})),
        const SizedBox(height: 12),
        const _Section('Archivos'),
        _Path(tr('Ajustes (opcional)'), config),
        _Path(tr('Historial y sesión'), '$data/history.db'),
        _Path(tr('Dictado (whisper)'), '$data/whisper'),
        _Path(tr('Voces (Piper)'), '$data/piper'),
        const SizedBox(height: 12),
        Text(
          tr('Todo funciona sin conexión: la voz, el historial y los espacios se quedan en este '
          'equipo. Al cerrar Taire se cierran también sus terminales; si hay procesos en '
              'ejecución, pregunta antes.'),
          style: TextStyle(fontSize: 12, color: Theme.of(context).colorScheme.onSurfaceVariant),
        ),
      ],
    );
  }
}

// ---- small pieces ----

class _Section extends StatelessWidget {
  const _Section(this.title);
  final String title;

  @override
  Widget build(BuildContext context) => Padding(
        padding: const EdgeInsets.only(top: 8, bottom: 6),
        child: Text(tr(title).toUpperCase(),
            style: TextStyle(
                fontSize: 11,
                letterSpacing: 1.2,
                fontWeight: FontWeight.w600,
                color: Theme.of(context).colorScheme.outline)),
      );
}

/// Key combos rendered as keycaps.
class _Keys extends StatelessWidget {
  const _Keys(this.keys);
  final String keys;

  @override
  Widget build(BuildContext context) {
    final scheme = Theme.of(context).colorScheme;
    return Wrap(
      spacing: 4,
      runSpacing: 4,
      children: [
        for (final part in keys.split(' · '))
          Container(
            padding: const EdgeInsets.symmetric(horizontal: 6, vertical: 2),
            decoration: BoxDecoration(
              color: scheme.surfaceContainerHighest,
              borderRadius: BorderRadius.circular(4),
              border: Border.all(color: scheme.outlineVariant),
            ),
            child: Text(part,
                style: TextStyle(
                    fontFamily: monoFont,
                    fontFamilyFallback: monoFontFallback,
                    fontSize: 11,
                    color: scheme.onSurface)),
          ),
      ],
    );
  }
}

class _Topic extends StatelessWidget {
  const _Topic(this.icon, this.title, this.body);
  final IconData icon;
  final String title;
  final String body;

  @override
  Widget build(BuildContext context) {
    final scheme = Theme.of(context).colorScheme;
    return Padding(
      padding: const EdgeInsets.only(bottom: 14),
      child: Row(
        crossAxisAlignment: CrossAxisAlignment.start,
        children: [
          Icon(icon, size: 20, color: scheme.primary),
          const SizedBox(width: 12),
          Expanded(
            child: Column(
              crossAxisAlignment: CrossAxisAlignment.start,
              children: [
                Text(tr(title), style: const TextStyle(fontWeight: FontWeight.w600)),
                const SizedBox(height: 3),
                Text(tr(body),
                    style: TextStyle(fontSize: 13, height: 1.4, color: scheme.onSurfaceVariant)),
              ],
            ),
          ),
        ],
      ),
    );
  }
}

class _Status extends StatelessWidget {
  const _Status(this.label, this.ok, this.detail);
  final String label;
  final bool ok;
  final String detail;

  @override
  Widget build(BuildContext context) {
    final scheme = Theme.of(context).colorScheme;
    return Padding(
      padding: const EdgeInsets.symmetric(vertical: 4),
      child: Row(
        crossAxisAlignment: CrossAxisAlignment.start,
        children: [
          Icon(ok ? Icons.check_circle_outline : Icons.remove_circle_outline,
              size: 18, color: ok ? scheme.primary : scheme.outline),
          const SizedBox(width: 10),
          SizedBox(
              width: 170, child: Text(label, style: const TextStyle(fontWeight: FontWeight.w500))),
          Expanded(
              child: Text(detail, style: TextStyle(fontSize: 13, color: scheme.onSurfaceVariant))),
        ],
      ),
    );
  }
}

class _Path extends StatelessWidget {
  const _Path(this.label, this.path);
  final String label;
  final String path;

  @override
  Widget build(BuildContext context) => Padding(
        padding: const EdgeInsets.symmetric(vertical: 4),
        child: Row(
          crossAxisAlignment: CrossAxisAlignment.start,
          children: [
            const SizedBox(width: 28),
            SizedBox(width: 170, child: Text(label)),
            Expanded(
              child: SelectableText(path,
                  style: TextStyle(
                      fontFamily: monoFont, fontFamilyFallback: monoFontFallback, fontSize: 12)),
            ),
          ],
        ),
      );
}
