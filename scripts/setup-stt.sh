#!/usr/bin/env bash
# Builds whisper.cpp's `whisper-server` and downloads a multilingual model for
# offline speech-to-text. Everything goes under the per-user data dir; no sudo.
#
#   MODEL=small-q5_1 (default) | base-q5_1 | medium-q5_0 | large-v3-turbo-q5_0
#   WHISPER_TAG=v1.9.6   GPU=vulkan|cuda (optional)
set -euo pipefail

WHISPER_TAG="${WHISPER_TAG:-v1.9.6}"
MODEL="${MODEL:-small-q5_1}"
DATA="${XDG_DATA_HOME:-$HOME/.local/share}/terminal-ex"
SRC="${XDG_CACHE_HOME:-$HOME/.cache}/terminal-ex/whisper.cpp"
BIN_DIR="$DATA/whisper/bin"
MODEL_DIR="$DATA/whisper/models"

need() { command -v "$1" >/dev/null || { echo "missing: $1" >&2; exit 1; }; }
need git; need cmake; need curl
command -v c++ >/dev/null || command -v g++ >/dev/null || command -v clang++ >/dev/null || {
  echo "missing: a C++ compiler" >&2; exit 1; }

mkdir -p "$BIN_DIR" "$MODEL_DIR" "$(dirname "$SRC")"

if [[ ! -d "$SRC/.git" ]]; then
  git clone --depth 1 --branch "$WHISPER_TAG" https://github.com/ggml-org/whisper.cpp "$SRC"
else
  git -C "$SRC" fetch --depth 1 origin tag "$WHISPER_TAG"
  git -C "$SRC" checkout -q "$WHISPER_TAG"
fi

flags=(-DCMAKE_BUILD_TYPE=Release -DBUILD_SHARED_LIBS=OFF -DWHISPER_BUILD_TESTS=OFF)
case "${GPU:-}" in
  vulkan) flags+=(-DGGML_VULKAN=ON) ;;
  cuda)   flags+=(-DGGML_CUDA=ON) ;;
esac
# Use a matching C/C++ compiler pair. On some distros `cc` is GCC while `c++`
# points to clang++ (e.g. clang installed without g++): ggml then detects Clang
# and passes Clang-only warnings (-Wunreachable-code-break) to GCC, which fails.
if [[ -z "${CC:-}" && -z "${CXX:-}" ]]; then
  if command -v clang >/dev/null && command -v clang++ >/dev/null; then
    CC=clang; CXX=clang++
  elif command -v gcc >/dev/null && command -v g++ >/dev/null; then
    CC=gcc; CXX=g++
  fi
fi
if [[ -n "${CC:-}" && -n "${CXX:-}" ]]; then
  CC="$(command -v "$CC")"; CXX="$(command -v "$CXX")"
  flags+=(-DCMAKE_C_COMPILER="$CC" -DCMAKE_CXX_COMPILER="$CXX")
  # A cache configured with other compilers can't be switched in place.
  cache="$SRC/build/CMakeCache.txt"
  if [[ -f "$cache" ]] && ! { grep -qx "CMAKE_C_COMPILER:[A-Z]*=$CC" "$cache" &&
                               grep -qx "CMAKE_CXX_COMPILER:[A-Z]*=$CXX" "$cache"; }; then
    rm -rf "$SRC/build"
  fi
fi
cmake -S "$SRC" -B "$SRC/build" "${flags[@]}"
cmake --build "$SRC/build" -j"$(nproc 2>/dev/null || sysctl -n hw.ncpu 2>/dev/null || echo 4)" --target whisper-server
install -m 755 "$SRC/build/bin/whisper-server" "$BIN_DIR/whisper-server"

model_file="$MODEL_DIR/ggml-$MODEL.bin"
if [[ ! -s "$model_file" ]]; then
  url="https://huggingface.co/ggerganov/whisper.cpp/resolve/main/ggml-$MODEL.bin"
  echo "downloading $url"
  curl -fL --retry 3 -o "$model_file.part" "$url"
  mv "$model_file.part" "$model_file"
fi

echo
echo "whisper-server: $BIN_DIR/whisper-server"
echo "model:          $model_file"
