# taire

Terminal multiplexora de escritorio (Linux y Windows) con splits, workspaces, historial buscable y voz 100% offline.

- **UI:** Flutter desktop + [`xterm`](https://pub.dev/packages/xterm) (`app/`)
- **Backend:** daemon Go `termexd` (`backend/`): PTYs aislados (Unix PTY / Windows ConPTY), WebSocket local, historial SQLite
- **Voz (en progreso):** STT con whisper.cpp, TTS con Piper, sin red

## Requisitos

- Go ≥ 1.22, Flutter ≥ 3.38
- Linux: `gtk3-devel`, `cmake`, `ninja`, y `clang` (si falta, el Makefile compila con `gcc`)
- Windows: Visual Studio con C++

## Uso

```sh
make run       # compila termexd y abre la app
make test      # tests de Go y Flutter
make release   # bundle en app/build/linux/x64/release/bundle (con termexd al lado)
```

## Atajos

| Atajo | Acción |
|---|---|
| `Ctrl+Shift+H` / `Ctrl+Shift+E` | Dividir lado a lado / arriba-abajo |
| `Ctrl+Shift+W` | Cerrar panel |
| `Ctrl+Shift+T` | Nuevo workspace (doble clic en la pestaña para renombrar) |
| `Ctrl+1..9` | Cambiar de workspace |
| `Alt+flechas` | Mover el foco entre paneles |
| `Ctrl+Shift+K` | Saltar entre composer y panel |
| `Ctrl+Shift+J` | Mostrar/ocultar composer |
| `Ctrl+Shift+F` | Historial |
| `Ctrl+Shift+C` / `Ctrl+Shift+V` | Copiar / pegar |

En el composer: `Enter` envía al panel activo, `Shift+Enter` inserta salto de línea.

## Arquitectura

```
Flutter app ──spawn──▶ termexd (Go)
     │   1ª línea stdout: {"port","token"}
     └── ws://127.0.0.1:PORT/ws?token=…
           texto  : RPC JSON {id, op, …} / eventos {ev, …}
           binario: [paneId uint32 BE][bytes]  (salida PTY ⇄ teclado)
```

El daemon termina cuando la app cierra su stdin, matando todos los shells.
Historial: `~/.local/share/terminal-ex/history.db` (Windows: `%LOCALAPPDATA%\terminal-ex`).
