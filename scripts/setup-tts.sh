#!/usr/bin/env bash
# Downloads the Piper TTS binary and a few voices for offline text-to-speech.
# Everything goes under the per-user data dir; no sudo.
#
#   VOICES="es_ES-davefx-medium es_MX-ald-medium en_US-lessac-medium" (default)
#   Browse more at https://huggingface.co/rhasspy/piper-voices
set -euo pipefail

PIPER_TAG="${PIPER_TAG:-2023.11.14-2}"
VOICES="${VOICES:-es_ES-davefx-medium es_MX-ald-medium en_US-lessac-medium}"
DATA="${XDG_DATA_HOME:-$HOME/.local/share}/terminal-ex"
PIPER_DIR="$DATA/piper"
VOICE_DIR="$PIPER_DIR/voices"

command -v curl >/dev/null || { echo "missing: curl" >&2; exit 1; }
mkdir -p "$PIPER_DIR" "$VOICE_DIR"

case "$(uname -s)-$(uname -m)" in
  Linux-x86_64)  asset=piper_linux_x86_64.tar.gz ;;
  Linux-aarch64) asset=piper_linux_aarch64.tar.gz ;;
  Darwin-arm64)  asset=piper_macos_aarch64.tar.gz ;;
  Darwin-x86_64) asset=piper_macos_x64.tar.gz ;;
  *) echo "unsupported platform; on Windows download piper_windows_amd64.zip into $PIPER_DIR" >&2; exit 1 ;;
esac

if [[ ! -x "$PIPER_DIR/bin/piper" ]]; then
  tmp="$(mktemp -d)"
  trap 'rm -rf "$tmp"' EXIT
  curl -fL --retry 3 -o "$tmp/piper.tgz" \
    "https://github.com/rhasspy/piper/releases/download/$PIPER_TAG/$asset"
  tar -xzf "$tmp/piper.tgz" -C "$tmp"
  rm -rf "$PIPER_DIR/bin"
  mv "$tmp/piper" "$PIPER_DIR/bin" # binary + libs + espeak-ng-data
fi

# The macOS Piper release ships without its dylibs and without an rpath: take
# them from the matching piper-phonemize release and point piper at its folder.
if [[ "$(uname -s)" == Darwin ]] && [[ ! -e "$PIPER_DIR/bin/libespeak-ng.1.dylib" ]]; then
  case "$(uname -m)" in
    arm64) phon=piper-phonemize_macos_aarch64.tar.gz ;;
    *)     phon=piper-phonemize_macos_x64.tar.gz ;;
  esac
  tmp2="$(mktemp -d)"
  curl -fL --retry 3 -o "$tmp2/phon.tgz" \
    "https://github.com/rhasspy/piper-phonemize/releases/download/${PHONEMIZE_TAG:-2023.11.14-4}/$phon"
  tar -xzf "$tmp2/phon.tgz" -C "$tmp2"
  cp -P "$tmp2"/piper-phonemize/lib/*.dylib "$PIPER_DIR/bin/"
  rm -rf "$tmp2"
  install_name_tool -add_rpath @executable_path "$PIPER_DIR/bin/piper" 2>/dev/null || true
  for f in "$PIPER_DIR/bin/piper" "$PIPER_DIR"/bin/*.dylib; do
    [[ -L "$f" ]] || codesign --force --sign - "$f"
  done
fi

for v in $VOICES; do
  # es_ES-davefx-medium → es/es_ES/davefx/medium/
  IFS=- read -r locale name quality <<<"$v"
  lang="${locale%%_*}"
  base="https://huggingface.co/rhasspy/piper-voices/resolve/main/$lang/$locale/$name/$quality/$v"
  for ext in onnx onnx.json; do
    f="$VOICE_DIR/$v.$ext"
    if [[ ! -s "$f" ]]; then
      echo "downloading $v.$ext"
      curl -fL --retry 3 -o "$f.part" "$base.$ext"
      mv "$f.part" "$f"
    fi
  done
done

echo
echo "piper:  $PIPER_DIR/bin/piper"
echo "voices: $(ls "$VOICE_DIR"/*.onnx | xargs -n1 basename | tr '\n' ' ')"
