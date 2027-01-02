#!/usr/bin/env sh
# Package inferno64sdl into a standalone macOS Inferno64.app bundle under dist/.
# Never copies personal data from /usr/inferno/.
set -eu

ROOT="$(cd "$(dirname "$0")/.." && pwd)"
ARCH="$(uname -m)"
case "$ARCH" in
    arm64|aarch64) OBJTYPE="arm64" ;;
    x86_64|amd64)  OBJTYPE="amd64" ;;
    *)             echo "Unsupported macOS arch: $ARCH" >&2; exit 1 ;;
esac

EMU_SRC="$ROOT/MacOSX/$OBJTYPE/bin/emu"
if [ ! -x "$EMU_SRC" ]; then
    echo "Error: $EMU_SRC not found. Run ./build.sh first." >&2
    exit 1
fi

VERSION="${1:-0.1.0}"
OUT_DIR="$ROOT/dist"
APP="$OUT_DIR/Inferno64.app"
RES="$APP/Contents/Resources/inferno"

echo "==> Packaging $APP (macOS/$OBJTYPE, v$VERSION)..."
rm -rf "$APP"
mkdir -p "$APP/Contents/MacOS" "$APP/Contents/Frameworks" "$RES/MacOSX/$OBJTYPE/bin" \
         "$RES/mnt/improv" "$RES/mnt/networth" "$RES/mnt/vt" "$RES/mnt/fire" \
         "$RES/mnt/property" "$RES/mnt/spend" "$RES/mnt/charon" "$RES/mnt/currency" \
         "$RES/mnt/inflation" "$RES/mnt/progress" "$RES/tmp" "$RES/usr/inferno/lib" \
         "$RES/usr/inferno/reports"

cp "$EMU_SRC" "$RES/MacOSX/$OBJTYPE/bin/emu"
cp "$ROOT/start-inferno.sh" "$RES/start-inferno.sh"
chmod +x "$RES/start-inferno.sh"

for dir in Apps dis fonts icons lib man module services; do
    if [ -d "$ROOT/$dir" ]; then
        cp -R "$ROOT/$dir" "$RES/$dir"
    fi
done

# Bundle libSDL3 if available from Homebrew so the .app runs on Macs without Homebrew SDL3
SDL_DYLIB=""
for p in /opt/homebrew/lib/libSDL3.0.dylib /opt/homebrew/lib/libSDL3.dylib /usr/local/lib/libSDL3.0.dylib /usr/local/lib/libSDL3.dylib; do
    if [ -f "$p" ]; then
        SDL_DYLIB="$p"
        break
    fi
done
if [ -n "$SDL_DYLIB" ]; then
    cp -L "$SDL_DYLIB" "$APP/Contents/Frameworks/libSDL3.0.dylib"
    chmod 644 "$APP/Contents/Frameworks/libSDL3.0.dylib"
    install_name_tool -id "@executable_path/../Frameworks/libSDL3.0.dylib" \
        "$APP/Contents/Frameworks/libSDL3.0.dylib" 2>/dev/null || true
    OLD_SDL="$(otool -L "$RES/MacOSX/$OBJTYPE/bin/emu" | awk '/libSDL3/ {print $1; exit}')"
    if [ -n "$OLD_SDL" ]; then
        install_name_tool -change "$OLD_SDL" "@executable_path/../../../../../Frameworks/libSDL3.0.dylib" \
            "$RES/MacOSX/$OBJTYPE/bin/emu" 2>/dev/null || true
    fi
    if command -v codesign >/dev/null 2>&1; then
        codesign --force --sign - "$APP/Contents/Frameworks/libSDL3.0.dylib" 2>/dev/null || true
        codesign --force --sign - "$RES/MacOSX/$OBJTYPE/bin/emu" 2>/dev/null || true
    fi
fi

cat > "$APP/Contents/MacOS/Inferno64" <<'EOF'
#!/usr/bin/env sh
APP_DIR="$(cd "$(dirname "$0")/.." && pwd)"
exec "$APP_DIR/Resources/inferno/start-inferno.sh" "$@"
EOF
chmod +x "$APP/Contents/MacOS/Inferno64"

cat > "$APP/Contents/Info.plist" <<EOF
<?xml version="1.0" encoding="UTF-8"?>
<!DOCTYPE plist PUBLIC "-//Apple//DTD PLIST 1.0//EN" "http://www.apple.com/DTDs/PropertyList-1.0.dtd">
<plist version="1.0">
<dict>
    <key>CFBundleName</key>
    <string>Inferno64</string>
    <key>CFBundleDisplayName</key>
    <string>Inferno64</string>
    <key>CFBundleIdentifier</key>
    <string>org.inferno64sdl.Inferno64</string>
    <key>CFBundleVersion</key>
    <string>${VERSION}</string>
    <key>CFBundleShortVersionString</key>
    <string>${VERSION}</string>
    <key>CFBundlePackageType</key>
    <string>APPL</string>
    <key>CFBundleExecutable</key>
    <string>Inferno64</string>
    <key>NSHighResolutionCapable</key>
    <true/>
</dict>
</plist>
EOF

echo "==> Packaged $APP successfully!"
