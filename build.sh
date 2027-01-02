#!/usr/bin/env sh
set -eu

ROOT="$(cd "$(dirname "$0")" && pwd)"
export ROOT

case "$(uname -s)" in
    Darwin) SYSHOST="MacOSX" ;;
    Linux)  SYSHOST="Linux" ;;
    *)
        echo "Error: unsupported OS: $(uname -s) (expected Darwin or Linux)" >&2
        exit 1
        ;;
esac
export SYSHOST

case "$(uname -m)" in
    arm64|aarch64) objtype="arm64" ;;
    x86_64|amd64)  objtype="amd64" ;;
    *)
        echo "Error: unsupported architecture: $(uname -m) (expected arm64 or amd64)" >&2
        exit 1
        ;;
esac
export objtype

if [ "$SYSHOST" = "MacOSX" ]; then
    if command -v brew >/dev/null 2>&1; then
        HOMEBREW_PREFIX="$(brew --prefix)"
    elif [ "$objtype" = "amd64" ]; then
        HOMEBREW_PREFIX="/usr/local"
    else
        HOMEBREW_PREFIX="/opt/homebrew"
    fi
    export HOMEBREW_PREFIX
fi

INSTALL_DEPS=0
DIS_ONLY=0
EMU_ONLY=0
FORCE_MK=0
ASAN=0

for arg in "$@"; do
    case "$arg" in
        --deps)     INSTALL_DEPS=1 ;;
        --dis-only) DIS_ONLY=1 ;;
        --emu-only) EMU_ONLY=1 ;;
        --clean-mk) FORCE_MK=1 ;;
        --asan)     ASAN=1 ;;
        --help|-h)
            cat <<EOF
Usage: $(basename "$0") [options]

Automates building inferno64sdl on macOS (Apple Silicon / Intel) and
Linux (Omarchy/Arch, Debian/Ubuntu) with native SDL3.

Options:
  --deps      Install required system packages (brew, pacman, or apt-get)
  --dis-only  Rebuild only Limbo/Dis apps (including Improv)
  --emu-only  Rebuild only emu ($SYSHOST/$objtype)
  --clean-mk  Force re-bootstrapping mk via ./makemk.sh
  --asan      Enable AddressSanitizer + UndefinedBehaviorSanitizer in C builds
  -h, --help  Show this help message
EOF
            exit 0
            ;;
        *)
            echo "Unknown option: $arg (use --help)" >&2
            exit 1
            ;;
    esac
done

if [ "$INSTALL_DEPS" -eq 1 ]; then
    if [ "$SYSHOST" = "MacOSX" ]; then
        if ! command -v brew >/dev/null 2>&1; then
            echo "Error: Homebrew (brew) not found. Install it from https://brew.sh first." >&2
            exit 1
        fi
        echo "==> Installing dependencies via Homebrew..."
        brew install sdl3 pkg-config bison
    else
        if command -v pacman >/dev/null 2>&1; then
            echo "==> Installing dependencies via pacman..."
            sudo pacman -S --needed base-devel git sdl3 libpulse
        elif command -v apt-get >/dev/null 2>&1; then
            echo "==> Installing dependencies via apt-get..."
            sudo apt-get update
            sudo apt-get install -y build-essential git libsdl3-dev libpulse-dev
        else
            echo "Error: unsupported package manager; install gcc, make, SDL3, and libpulse manually." >&2
            exit 1
        fi
    fi
fi

# Ensure mkconfig targets the current host OS
if ! grep -q "^SYSHOST=$SYSHOST\([[:space:]#]\|\$\)" "$ROOT/mkconfig"; then
    echo "==> Setting SYSHOST=$SYSHOST in mkconfig..."
    sed "s/^SYSHOST=[^[:space:]#]*/SYSHOST=$SYSHOST/" "$ROOT/mkconfig" > "$ROOT/mkconfig.tmp"
    mv "$ROOT/mkconfig.tmp" "$ROOT/mkconfig"
fi

BIN_DIR="$ROOT/$SYSHOST/$objtype/bin"
export PATH="$BIN_DIR:$PATH"

EXTRA_CFLAGS="${EXTRA_CFLAGS:-}"
EXTRA_LDFLAGS="${EXTRA_LDFLAGS:-}"
if [ "$ASAN" -eq 1 ]; then
    echo "==> Enabling AddressSanitizer + UBSan..."
    EXTRA_CFLAGS="$EXTRA_CFLAGS -fsanitize=address,undefined -fno-omit-frame-pointer"
    EXTRA_LDFLAGS="$EXTRA_LDFLAGS -fsanitize=address,undefined"
fi
export EXTRA_CFLAGS EXTRA_LDFLAGS

mkdir -p "$ROOT/mnt/improv" "$ROOT/mnt/networth" "$ROOT/mnt/vt" "$ROOT/mnt/fire" "$ROOT/mnt/property" "$ROOT/mnt/spend" "$ROOT/mnt/charon" "$ROOT/mnt/currency" "$ROOT/mnt/inflation" "$ROOT/mnt/progress" "$ROOT/dis/improv" "$ROOT/dis/sedit" "$ROOT/tmp"

if [ "$SYSHOST" = "MacOSX" ]; then
    # The legacy mk process-substitution path uses a temporary shell file that
    # fails on current macOS. Materialize the generated device/module variables.
    (cd "$ROOT/emu/MacOSX" && AWK=awk O=o /bin/sh ../port/mkdevlist emu > mkdevlist.vars)
fi

if [ "$FORCE_MK" -eq 1 ] || [ ! -x "$BIN_DIR/mk" ]; then
    echo "==> Bootstrapping mk for $SYSHOST/$objtype..."
    (cd "$ROOT" && ./makemk.sh)
fi

if [ "$SYSHOST" = "MacOSX" ] && [ "$DIS_ONLY" -eq 0 ]; then
    echo "==> Building ndate for the emulator build..."
    (cd "$ROOT/utils/ndate" && mk ROOT="$ROOT" SYSHOST="$SYSHOST" OBJTYPE="$objtype" install)
fi

if [ "$DIS_ONLY" -eq 1 ]; then
    echo "==> Rebuilding Limbo/Dis targets ($SYSHOST/$objtype)..."
    (cd "$ROOT" && mk mkdirs)
    mkdir -p "$ROOT/dis/sedit" "$ROOT/dis/improv"
    (cd "$ROOT/appl/lib" && mk ROOT="$ROOT" SYSHOST="$SYSHOST" OBJTYPE="$objtype" install)
    (cd "$ROOT/appl/sedit" && mk ROOT="$ROOT" SYSHOST="$SYSHOST" OBJTYPE="$objtype" install)
    cp "$ROOT/appl/sedit/sedit.m" "$ROOT/module/sedit.m"
    (cd "$ROOT/appl/improv" && mk ROOT="$ROOT" SYSHOST="$SYSHOST" OBJTYPE="$objtype" install)
    (cd "$ROOT/appl/cmd" && mk ROOT="$ROOT" SYSHOST="$SYSHOST" OBJTYPE="$objtype" install)
    (cd "$ROOT/appl/wm" && mk ROOT="$ROOT" SYSHOST="$SYSHOST" OBJTYPE="$objtype" install)
    (cd "$ROOT/appl/acme" && mk ROOT="$ROOT" SYSHOST="$SYSHOST" OBJTYPE="$objtype" install)
elif [ "$EMU_ONLY" -eq 1 ]; then
    echo "==> Rebuilding emu/$SYSHOST ($objtype)..."
    rm -f "$ROOT/emu/$SYSHOST/o.emu"
    (cd "$ROOT/emu/$SYSHOST" && mk ROOT="$ROOT" SYSHOST="$SYSHOST" OBJTYPE="$objtype" install)
else
    echo "==> Creating build directories and building full Inferno tree ($SYSHOST/$objtype)..."
    rm -f "$ROOT/emu/$SYSHOST/o.emu"
    (cd "$ROOT" && mk mkdirs && mk install)
fi

echo "==> Build complete! Launch with: ./start-inferno.sh"
