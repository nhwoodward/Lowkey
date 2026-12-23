#!/bin/zsh
set -euo pipefail

# Install the latest prebuilt release without cloning or compiling Swift.
# Usage:
#   curl -fsSL https://raw.githubusercontent.com/nhwoodward/Lowkey/main/Scripts/install-release.sh | zsh

REPO="${LOWKEY_REPO:-nhwoodward/Lowkey}"
SUPPORT="${HOME}/Library/Application Support/Lowkey"
# Install Whisper locally. Lowkey manages the Parakeet download on Apple silicon.
MODEL="${SUPPORT}/models/ggml-small.en-q5_1.bin"
MODEL_URL="${LOWKEY_MODEL_URL:-https://huggingface.co/ggerganov/whisper.cpp/resolve/main/ggml-small.en-q5_1.bin}"
APP_URL="${LOWKEY_APP_URL:-https://github.com/${REPO}/releases/latest/download/Lowkey-$(uname -m).zip}"
MIN_MODEL_BYTES=100000000

info() { print -r -- "==> $*"; }
die() { print -r -- "error: $*" >&2; exit 1; }

if [[ "$(uname -s)" != Darwin ]]; then
    die "Lowkey is macOS only."
fi

ARCH="$(uname -m)"
case "$ARCH" in
    arm64|x86_64) ;;
    *) die "Unsupported Mac architecture: ${ARCH}" ;;
esac

if ! command -v brew >/dev/null 2>&1; then
    die "Homebrew is required. Install it from https://brew.sh and run this again."
fi

if ! xcode-select -p >/dev/null 2>&1; then
    xcode-select --install 2>/dev/null || true
    die "Install the Xcode Command Line Tools when macOS asks, then run this again."
fi

# Stage on the destination volume so installation and rollback are renames.
INSTALL="$HOME/Applications/Lowkey.app"
mkdir -p "$HOME/Applications"
if [[ -L "$INSTALL" || ( -e "$INSTALL" && ! -x "$INSTALL/Contents/MacOS/Lowkey" ) ]]; then
    die "An unexpected file or folder already exists at $INSTALL. Move it before installing."
fi
TMP="$(mktemp -d "$HOME/Applications/.lowkey-install.XXXXXX")"
ZIP="${TMP}/Lowkey-${ARCH}.zip"
APP="$TMP/unpacked/Lowkey.app"
PREVIOUS="$TMP/previous.app"
complete=0
cleanup() {
    if (( ! complete )) && [[ -d "$PREVIOUS" ]]; then
        if [[ -e "$INSTALL" ]] && ! mv "$INSTALL" "$TMP/failed.app"; then
            print -ru2 -- "The previous app is preserved at $PREVIOUS."
            return
        fi
        if ! mv "$PREVIOUS" "$INSTALL"; then
            print -ru2 -- "Restore the previous app from $PREVIOUS."
            return
        fi
        info "Restored the previous Lowkey.app."
    fi
    rm -rf "$TMP"
}
trap cleanup EXIT
trap 'exit 1' HUP INT TERM

info "Downloading the latest Lowkey release"
if ! curl -fL --progress-bar -o "$ZIP" "$APP_URL"; then
    die "Could not download the Lowkey release. Check your connection and try again."
fi

# Custom archives need not have a sidecar. Always verify the extracted code.
if [[ -z "${LOWKEY_APP_URL:-}" ]]; then
    info "Checking the release checksum"
    curl -fsSL -o "$ZIP.sha256" "$APP_URL.sha256" || die "Could not download the release checksum."
    # Compare against the archive we downloaded, never a path from the sidecar.
    expected="$(awk 'NR == 1 { print $1 }' "$ZIP.sha256")"
    actual="$(shasum -a 256 < "$ZIP" | awk '{ print $1 }')"
    [[ -n "$expected" && "${expected:l}" == "$actual" ]] || die "Release checksum mismatch. Download again."
fi

ditto -x -k "$ZIP" "$TMP/unpacked"
[[ ! -L "$APP" && -x "$APP/Contents/MacOS/Lowkey" ]] || die "The archive did not contain a usable Lowkey.app."
codesign --verify --deep --strict -R='identifier "app.lowkey.local"' "$APP" || die "Lowkey signature verification failed."

if ! command -v whisper-server >/dev/null 2>&1; then
    info "Installing whisper-cpp for local dictation"
    brew install whisper-cpp
fi

mkdir -p "${SUPPORT}/models"
chmod 700 "${SUPPORT}" 2>/dev/null || true

need_model=1
if [[ -f "${MODEL}" ]]; then
    bytes="$(stat -f %z "${MODEL}" 2>/dev/null || echo 0)"
    if (( bytes > MIN_MODEL_BYTES )); then
        need_model=0
    fi
fi

if (( need_model )); then
    info "Downloading the English Whisper model (~181 MB)"
    model_tmp="$(mktemp "${TMP}/lowkey-model.XXXXXX")"
    curl -fL --progress-bar -o "$model_tmp" "$MODEL_URL"
    bytes="$(stat -f %z "$model_tmp" 2>/dev/null || echo 0)"
    if (( bytes < MIN_MODEL_BYTES )); then
        die "Model download looks wrong (${bytes} bytes). Try again."
    fi
    mv "$model_tmp" "$MODEL"
fi

info "Installing Lowkey.app"
if [[ -d "$INSTALL" ]]; then
    for pid in $(pgrep -x -u "$UID" Lowkey || true); do
        [[ "$(ps -p "$pid" -o comm= 2>/dev/null || true)" == "$INSTALL/Contents/MacOS/Lowkey" ]] || continue
        kill -TERM "$pid" 2>/dev/null || true
        for attempt in {1..50}; do
            kill -0 "$pid" 2>/dev/null || break
            sleep 0.1
        done
        if kill -0 "$pid" 2>/dev/null; then
            die "Quit Lowkey and try again."
        fi
    done
    mv "$INSTALL" "$PREVIOUS" || die "Could not move the current app aside."
fi
mv "$APP" "$INSTALL" || die "Could not move the new app into place."
open "$INSTALL" || die "macOS could not open Lowkey.app."
complete=1

print -r -- ""
print -r -- "Lowkey is installed."
print -r -- "Choose a speech engine in Settings > Dictation."
if [[ "$ARCH" == arm64 ]]; then
    print -r -- "Parakeet downloads its model (~500 MB) the first time you use it."
fi
print -r -- "Grant Microphone and Accessibility when macOS asks."
print -r -- "When the engine is ready, hold Right Command, speak, then release."
