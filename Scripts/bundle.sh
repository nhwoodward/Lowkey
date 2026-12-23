#!/bin/zsh
set -euo pipefail

ROOT="$(cd "$(dirname "$0")/.." && pwd)"
cd "$ROOT"
INSTALL="$HOME/Applications/Lowkey.app"
MODE="${1:-install}"
ARCH="${LOWKEY_ARCH:-$(uname -m)}"
case "$ARCH" in arm64|x86_64) ;; *) echo "Unsupported architecture $ARCH" >&2; exit 1 ;; esac
case "$MODE" in
    install|--build-only) APP="$ROOT/dist/Lowkey.app" ;;
    --archive) APP="$ROOT/dist/archive-$ARCH/Lowkey.app" ;;
    *) echo "Usage: bundle.sh [--build-only|--archive]" >&2; exit 2 ;;
esac

swift build -c release --arch "$ARCH" --product Lowkey
BIN="$(swift build -c release --arch "$ARCH" --show-bin-path)/Lowkey"
lipo -verify_arch "$ARCH" "$BIN"
rm -rf "$APP"
mkdir -p "$APP/Contents/MacOS" "$APP/Contents/Resources"
cp "$BIN" "$APP/Contents/MacOS/Lowkey"
cp "$ROOT/Info.plist" "$APP/Contents/Info.plist"
cp "$ROOT/Resources/AppIcon.icns" "$APP/Contents/Resources/"
"$ROOT/Scripts/stamp-sdk.sh" "$APP/Contents/MacOS/Lowkey"

IDENT="${LOWKEY_SIGNING_IDENTITY:-}"
if [[ -z "$IDENT" && "$MODE" != --archive ]]; then
    # Keep the existing identity across rebuilds. Switching the certificate
    # invalidates macOS microphone and Accessibility grants.
    if [[ -d "$INSTALL" ]]; then
        IDENT="$(codesign -dv --verbose=2 "$INSTALL" 2>&1 | awk -F= '/^Authority=/{print $2; exit}' || true)"
    fi
    if [[ -z "$IDENT" ]]; then
        IDENT="$(security find-identity -v -p codesigning | awk -F'"' '/Developer ID Application/{print $2; exit}')"
    fi
    if [[ -z "$IDENT" || "$IDENT" == "Lowkey Local" ]]; then
        "$ROOT/Scripts/ensure-identity.sh"
        IDENT="Lowkey Local"
    fi
fi
TIMESTAMP=(--timestamp=none)
if [[ "$IDENT" == "Developer ID Application:"* || ( "$MODE" == --archive && -n "$IDENT" && "$IDENT" != "-" ) ]]; then
    TIMESTAMP=(--timestamp)
fi
codesign --force --options runtime --sign "${IDENT:--}" --identifier app.lowkey.local \
    --entitlements "$ROOT/Lowkey.entitlements" "${TIMESTAMP[@]}" "$APP"
codesign --verify --deep --strict -R='identifier "app.lowkey.local"' "$APP"
echo "Built $APP"
if [[ "$MODE" != install ]]; then exit 0; fi

mkdir -p "$HOME/Applications"
if [[ -L "$INSTALL" || ( -e "$INSTALL" && ! -x "$INSTALL/Contents/MacOS/Lowkey" ) ]]; then
    echo "Unexpected file at $INSTALL. Existing files left untouched." >&2
    exit 1
fi
STAGE="$(mktemp -d "$HOME/Applications/.lowkey-build.XXXXXX")"
trap 'if [[ -d "$STAGE/previous.app" && ! -e "$INSTALL" ]]; then mv "$STAGE/previous.app" "$INSTALL" || exit 1; fi; rm -rf "$STAGE"' EXIT
trap 'exit 1' HUP INT TERM
ditto "$APP" "$STAGE/Lowkey.app"
codesign --verify --deep --strict "$STAGE/Lowkey.app"
if [[ -d "$INSTALL" ]]; then
    for pid in $(pgrep -x -u "$UID" Lowkey || true); do
        [[ "$(ps -p "$pid" -o comm= 2>/dev/null || true)" == "$INSTALL/Contents/MacOS/Lowkey" ]] || continue
        kill -TERM "$pid" 2>/dev/null || true
        for attempt in {1..50}; do
            kill -0 "$pid" 2>/dev/null || break
            sleep 0.1
        done
        if kill -0 "$pid" 2>/dev/null; then
            echo "Quit Lowkey and try again." >&2
            exit 1
        fi
    done
    mv "$INSTALL" "$STAGE/previous.app" || exit 1
fi
mv "$STAGE/Lowkey.app" "$INSTALL" || exit 1
echo "Installed $INSTALL"
