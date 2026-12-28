# taire

Terminal multiplexora de escritorio (Linux, macOS y Windows) con splits, workspaces, historial buscable y voz 100% offline.

- **UI:** Flutter desktop + [`xterm`](https://pub.dev/packages/xterm) (`app/`)
- **Backend:** daemon Go `termexd` (`backend/`): PTYs aislados (Unix PTY en Linux/macOS / Windows ConPTY), WebSocket local, historial SQLite
- **Voz offline:** dictado con whisper.cpp y lectura en voz alta con Piper

## Requisitos

- Go ≥ 1.22, Flutter ≥ 3.38
- Linux: `gtk3-devel`, `cmake`, `ninja`, y `clang` (si falta, el Makefile compila con `gcc`)
- macOS: Xcode (con las Command Line Tools); para `make stt` también `brew install cmake`
- Windows: Visual Studio con C++

## Uso

```sh
make run       # compila termexd y abre la app
make test      # tests de Go y Flutter
make release   # Linux: app/build/linux/x64/release/bundle · macOS: app/build/macos/Build/Products/Release/Taire.app
               #   (termexd va al lado del ejecutable; en macOS dentro de Taire.app/Contents/MacOS)
make desktop   # Linux: lanzador en el menú · macOS: copia Taire.app a ~/Applications
make stt       # compila whisper-server y descarga el modelo (una vez, ~190 MB)
make tts       # descarga Piper y voces es_ES, es_MX, en_US (una vez, ~210 MB)
```

### Dictado (STT offline)

`make stt` instala `whisper-server` y `ggml-small-q5_1.bin` en `~/.local/share/terminal-ex/whisper/`
(en PCs lentos: `MODEL=base-q5_1 make stt`; con GPU: `GPU=vulkan` o `GPU=cuda`; en macOS usa Metal sin opciones).

- `Ctrl+Space`: **mantener** para hablar y soltar para transcribir; **tocar** para empezar y terminar. `Esc` cancela.
- En el composer: chip de idioma (ES / EN / Auto) y modo **Borrador** (el texto queda para revisar) o **Auto-enviar**.
- El servidor de Whisper arranca al empezar a hablar (el modelo carga mientras hablas) y se apaga tras 10 min sin uso.

### Lectura en voz alta (TTS offline)

`make tts` instala Piper y voces en `~/.local/share/terminal-ex/piper/`
(otras voces: `VOICES="es_ES-sharvard-medium en_GB-alan-medium" make tts`, ver
[piper-voices](https://huggingface.co/rhasspy/piper-voices)).

- Chip **Leer** en el composer (`Ctrl+Shift+S`): lee la salida nueva del panel enfocado
  (o de todos, en ajustes). Cada panel tiene su altavoz en la cabecera para silenciarlo.
- Lee el texto ya renderizado por la terminal y solo líneas que se han estabilizado, así que
  los spinners y las zonas que se redibujan (CLIs de IA) no se leen a medias. No lee apps a
  pantalla completa (vim, htop), bordes, prompts ni el eco de lo que envías.
- Pausa `Ctrl+Shift+P` · siguiente frase `Ctrl+Shift+M` · detener `Ctrl+Shift+X` o `Esc Esc`.
  Cambiar de workspace detiene la lectura; mientras dictas se pausa (anti-eco).
- Botón de ajustes (⚙): voz, velocidad 0,8–2×, volumen. En el historial, 🔊 relee cualquier entrada.

### Espacios: workspaces y global spaces guardados

La sesión abierta se guarda sola y se reabre al iniciar. Además, el menú **Espacios** de la barra
permite guardar copias con nombre:

- **Guardar workspace**: el workspace activo (paneles, divisiones y tamaños, carpeta de cada
  terminal, nombres de los paneles y si se leen en voz alta). **Abrir workspace** lo añade como
  una pestaña nueva.
- **Guardar global space**: todos los workspaces abiertos y cuál está activo. **Abrir global space**
  reemplaza los workspaces abiertos (pide confirmación, porque cierra sus terminales). El nombre del
  global space actual se ve en la barra.

Al reabrir se lanzan shells nuevas en las carpetas guardadas (no se recuperan los procesos que
estaban corriendo). Guardar con un nombre que ya existe lo reemplaza.

### Temas

El botón 🎨 de la barra abre la galería de temas; el cambio se aplica al momento a la interfaz y
a los colores de la terminal, y se recuerda. Incluye variantes de Taire (Verde, Océano, Violeta,
Ámbar, Rosa, Claro) y clásicos de editor: Oscuro/Claro moderno (estilo VS Code), Monokai,
Dracula, One Dark, Nord, Solarized oscuro/claro y Alto contraste. Los temas están en
`app/lib/theme/themes.dart`: cada uno define la paleta de la interfaz y los 16 colores ANSI.

Cada panel puede tener además **su propia apariencia** (icono 🎨 de su cabecera o clic derecho ›
Apariencia del panel): un tema distinto al general (cabecera y terminal) y un **borde de color**
(por defecto no tiene; colores rápidos o cualquier `#RRGGBB`). Sirve para distinguir secciones de
un vistazo, y se guarda con la sesión, los workspaces y los global spaces.

### Idioma y ayuda

- **Idioma de la interfaz**: botón 🌐 (ES / EN) de la barra. Por defecto, el del sistema; la
  elección se recuerda. Es independiente del idioma del dictado (chip ES / EN / Auto del composer).
  Los textos en inglés están en `app/lib/l10n_en.dart` (`tr('texto en español')` en el código);
  `test/l10n_test.dart` falla si algún texto queda sin traducir.
- **Ayuda**: botón ⓘ de la barra, `F1` o `Ctrl+Shift+I`: atajos, cómo funciona cada parte, estado
  de la voz y rutas de los archivos.

### Varias ventanas e imán

- `Ctrl+Shift+N` (o el menú **Ventanas** de la barra) abre otro Taire: proceso, terminales y
  workspaces propios, en blanco. Comparten historial, ajustes y espacios guardados.
- La sesión que se reabre al iniciar es la de la primera ventana; las demás no la tocan. Para
  conservar lo de otra ventana, guárdalo como workspace o global space.
- Al cerrar una ventana con procesos en ejecución (en primer o segundo plano, en cualquiera de sus
  workspaces), Taire los lista y pregunta antes de cerrarla.
- **Imán** (`Ctrl+Shift+D`): al soltar una ventana junto a otra quedan pegadas y, al cambiar el
  tamaño de una, la otra se ajusta. Arrastra una lejos para separarlas. `Ctrl+Shift+G` las reparte
  lado a lado en la pantalla.
- El imán es solo para Linux. Wayland no deja a las apps colocar sus ventanas, así que Taire usa
  XWayland; con `GDK_BACKEND=wayland` se vuelve a Wayland nativo, sin imán.

### Consumo de recursos de la voz

Nada de la voz corre si no la usas:

- **Micrófono**: solo se abre mientras dictas (el indicador del sistema lo refleja).
- **Whisper (dictado)**: se arranca al empezar a dictar (el modelo carga mientras hablas) y se apaga
  tras 10 min sin uso (`stt.idleMinutes`).
- **Piper (lectura)**: se arranca con la primera frase a leer y se apaga tras 2 min sin leer.
- **Salida de audio**: se libera a los 3 s de silencio.

### Ajustes

Opcionales, en `~/.config/terminal-ex/config.json`
(macOS: `~/Library/Application Support/terminal-ex/config.json`):

```json
{
  "stt": { "language": "es", "threads": 4, "idleMinutes": 10, "maxSeconds": 120,
           "modelPath": "", "serverPath": "", "prompt": "vocabulario: git, docker, kubectl…",
           "beamSize": 5, "saveLastAudio": false },
  "tts": { "voice": "es_MX-ald-medium", "rate": 1.0, "volume": 1.0, "maxQueue": 200,
           "piperPath": "", "voicesDir": "" }
}
```

Voz, velocidad, volumen y modos elegidos en la app se recuerdan entre sesiones.

- `beamSize`: 5 (por defecto) transcribe mejor con ruido o micrófono bajo; 1 es algo más rápido en PCs lentos.
- `saveLastAudio`: guarda el último dictado en `~/.local/share/terminal-ex/whisper/last-dictation.wav`
  para escuchar qué captó el micrófono (útil si el dictado sale mal).
- El dictado normaliza el volumen y combina bien los micrófonos estéreo de portátil (incluidos los
  que tienen un canal invertido, frecuente en Linux). Aun así, revisa que el micrófono por defecto
  del sistema sea el correcto y que su ganancia no esté al mínimo. El modelo `small` (por defecto)
  entiende el español mucho mejor que `base`.

## Atajos

| Atajo | Acción |
|---|---|
| `Ctrl+Shift+H` / `Ctrl+Shift+E` | Dividir lado a lado / arriba-abajo |
| `Ctrl+Shift+W` | Cerrar panel |
| `Ctrl+Shift+T` | Nuevo workspace |
| `Ctrl+Shift+R` | Renombrar el workspace activo (o doble clic / clic derecho en la pestaña) · `Enter` guarda, `Esc` cancela |
| `Ctrl+Shift+L` | Renombrar el panel activo (o doble clic / clic derecho en su cabecera; vacío = quitar el nombre) |
| `Ctrl+Shift+O` | Abrir un workspace o global space guardado |
| `Ctrl+Shift+N` | Nueva ventana independiente, en blanco |
| `Ctrl+Shift+D` / `Ctrl+Shift+G` | Imán entre ventanas / juntarlas lado a lado |
| `F1` / `Ctrl+Shift+I` | Ayuda |
| `Ctrl+1..9` | Cambiar de workspace |
| `Alt+flechas` | Mover el foco entre paneles |
| `Ctrl+Shift+K` | Saltar entre composer y panel |
| `Ctrl+Shift+J` | Mostrar/ocultar composer |
| `Alt+Enter` | Salto de línea (terminal y composer) |
| `Ctrl+Shift+F` | Historial |
| `Ctrl+Space` | Dictar (mantener = hablar, tocar = alternar) · `Esc` cancela |
| `Ctrl+Shift+S` | Leer en voz alta: activar/desactivar |
| `Ctrl+Shift+P` / `Ctrl+Shift+M` | Pausar-reanudar / siguiente frase |
| `Ctrl+Shift+X` o `Esc Esc` | Detener la lectura |
| `Ctrl+Shift+C` / `Ctrl+Shift+V` | Copiar / pegar |

Al soltar una selección (arrastrar o doble clic) aparece una barra con **Copiar** y
**Leer en voz alta**; el clic derecho abre un menú con copiar, pegar, leer en voz alta
y seleccionar todo.

En el composer: `Enter` envía al panel activo, `Shift+Enter` (o `Alt/Ctrl+Enter`) inserta salto de línea.
En la terminal, `Alt/Ctrl+Enter` envía Meta+Enter (`ESC CR`), que CLIs como Claude Code o zsh
interpretan como salto de línea sin enviar.

## Arquitectura

```
Flutter app ──spawn──▶ termexd (Go)
     │   1ª línea stdout: {"port","token"}
     └── ws://127.0.0.1:PORT/ws?token=…
           texto  : RPC JSON {id, op, …} / eventos {ev, …}
           binario: [paneId uint32 BE][bytes]  (salida PTY ⇄ teclado)
```

El daemon termina cuando la app cierra su stdin, matando todos los shells.
Historial: `~/.local/share/terminal-ex/history.db` (también en macOS; Windows: `%LOCALAPPDATA%\terminal-ex`).

### macOS

- La app no usa App Sandbox (una terminal necesita acceso completo al disco y lanzar cualquier shell).
  Se firma ad-hoc al compilar: sirve en tu Mac; para distribuirla a otros hay que firmarla con un
  Developer ID y notarizarla.
- Shell: `$SHELL` como login shell (zsh por defecto). Si macOS no pasa locale, se usa `LANG=en_US.UTF-8`.
- El primer dictado pide permiso de micrófono para **Taire** (Ajustes del Sistema › Privacidad › Micrófono).
- Los atajos son los mismos (`Ctrl`, no `Cmd`), salvo que `Cmd+C` / `Cmd+V` también copian y pegan.
  `Ctrl+Space` es por defecto «Seleccionar fuente de entrada anterior» en macOS: si tienes varias
  fuentes de entrada, desactívalo en Ajustes › Teclado › Funciones rápidas › Fuentes de entrada.
