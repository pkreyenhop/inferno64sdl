#!/usr/bin/env sh
set -eu

ROOT="$(cd "$(dirname "$0")" && pwd)"
export ROOT

case "$(uname -s)" in
    Darwin) SYSHOST="MacOSX" ;;
    Linux)  SYSHOST="Linux" ;;
    *)      SYSHOST="$(uname -s)" ;;
esac

case "$(uname -m)" in
    arm64|aarch64) objtype="arm64" ;;
    x86_64|amd64)  objtype="amd64" ;;
    *)             objtype="$(uname -m)" ;;
esac
export objtype

BIN_DIR="$ROOT/$SYSHOST/$objtype/bin"
EMU="$BIN_DIR/emu"
export PATH="$BIN_DIR:$PATH"

run_wm() {
    FS="$1"
    shift
    RESTART_FLAG="$ROOT/tmp/restart"
    mkdir -p "$ROOT/tmp" "$ROOT/usr/inferno"
    chmod 700 "$ROOT/tmp" "$ROOT/usr/inferno"
    while :; do
        rm -f "$RESTART_FLAG" "$ROOT"/tmp/*.addr "$ROOT"/tmp/launcher.open
        if INFERNO_FULLSCREEN="$FS" "$EMU" -pmain=128m -pheap=128m -pimage=256m -r "$ROOT" "$@" /dis/wm/wm.dis; then
            rc=0
        else
            rc=$?
        fi
        if [ -f "$RESTART_FLAG" ]; then
            rm -f "$RESTART_FLAG"
            continue
        fi
        exit "$rc"
    done
}

CLEAN=0
MODE="wm"
WINDOWED=0
ARGS=""

while [ $# -gt 0 ]; do
    case "$1" in
        --help|-h)
            cat <<EOF
Usage: $(basename "$0") [options] [emu args...]

By default, launches the Inferno window manager (wm/wm) in native SDL3 fullscreen.

Options:
  -c, --clean     Start with an empty desktop (clear saved wmsession & stale /tmp/*.addr)
  -w, --windowed  Launch wm/wm in a window instead of fullscreen
  -s, --shell     Start the interactive Inferno shell instead of wm/wm
  -h, --help      Show this help message

Examples:
  $(basename "$0")                                # Launch wm/wm in fullscreen
  $(basename "$0") --clean                        # Clean desktop (no restored windows)
  $(basename "$0") --clean -w -g1280x800          # Clean desktop in a 1280x800 window
  $(basename "$0") -w -g1280x800                  # Launch wm/wm in a 1280x800 window
  $(basename "$0") --shell                        # Start Inferno interactive shell
  $(basename "$0") --shell /dis/sh.dis -c 'ls'    # Run a command inside Inferno
EOF
            exit 0
            ;;
        --clean|-c)
            CLEAN=1
            shift
            ;;
        --windowed|-w)
            WINDOWED=1
            shift
            ;;
        --shell|-s)
            MODE="shell"
            shift
            break
            ;;
        *)
            break
            ;;
    esac
done

if [ ! -x "$EMU" ]; then
    echo "Error: Inferno emu binary not found at $EMU" >&2
    echo "Build it with ./build.sh" >&2
    exit 1
fi

if [ "$CLEAN" -eq 1 ]; then
    mkdir -p "$ROOT/usr/inferno/lib" "$ROOT/tmp"
    printf '# clean session\n' > "$ROOT/usr/inferno/lib/wmsession"
    rm -f "$ROOT"/tmp/*.addr "$ROOT"/tmp/*.tmp "$ROOT"/tmp/restart
    echo "==> Clean start: cleared saved session and stale /tmp/*.addr files"
fi

if [ "$MODE" = "shell" ]; then
    exec "$EMU" -r "$ROOT" "$@"
fi

if [ ! -f "$ROOT/dis/wm/wm.dis" ] || [ ! -f "$ROOT/dis/wm/improv.dis" ]; then
    echo "==> Required window manager applications are missing; building the Dis applications..."
    if ! "$ROOT/build.sh" --dis-only; then
        echo "Error: failed to build the window manager applications" >&2
        exit 1
    fi
    if [ ! -f "$ROOT/dis/wm/wm.dis" ]; then
        echo "Error: build completed but window manager module is still missing at $ROOT/dis/wm/wm.dis" >&2
        exit 1
    fi
    if [ ! -f "$ROOT/dis/wm/improv.dis" ]; then
        echo "Error: build completed but Improv is still missing at $ROOT/dis/wm/improv.dis" >&2
        exit 1
    fi
fi

HAS_GEOM=0
for arg in "$@"; do
    case "$arg" in
        -g*) HAS_GEOM=1 ;;
    esac
done

if [ "$WINDOWED" -eq 1 ] || [ "$HAS_GEOM" -eq 1 ]; then
    run_wm 0 "$@"
else
    run_wm 1 "$@"
fi
