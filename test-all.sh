#!/usr/bin/env sh
# Unified local & CI verification script for inferno64sdl.
# Runs:
#   1. !App bundle -> compiled .dis verification
#   2. All headless -t self-tests (Finance Suite, PDF viewer, finance-init)
#   3. Cross-namespace /lib/wmapp 9P mount verification (wm/currency, wm/progress)
#   4. Clean wm/wm startup & shutdown smoke test
set -eu

ROOT="$(cd "$(dirname "$0")" && pwd)"
case "$(uname -s)" in
    Darwin) SYSHOST="MacOSX" ;;
    Linux)  SYSHOST="Linux" ;;
    *)      echo "Unsupported OS: $(uname -s)" >&2; exit 1 ;;
esac
case "$(uname -m)" in
    arm64|aarch64) OBJTYPE="arm64" ;;
    x86_64|amd64)  OBJTYPE="amd64" ;;
    *)             echo "Unsupported arch: $(uname -m)" >&2; exit 1 ;;
esac

EMU="$ROOT/$SYSHOST/$OBJTYPE/bin/emu"
if [ ! -x "$EMU" ]; then
    echo "Error: $EMU not found. Run ./build.sh first." >&2
    exit 1
fi

run_emu_timed() {
    secs="$1"
    shift
    out_file="$(mktemp /tmp/inferno_test.XXXXXX)"
    SDL_VIDEODRIVER=dummy INFERNO_FULLSCREEN=0 "$EMU" -r "$ROOT" "$@" >"$out_file" 2>&1 &
    pid=$!
    (
        sleep "$secs"
        kill "$pid" 2>/dev/null || true
    ) >/dev/null 2>&1 &
    wd=$!
    rc=0
    wait "$pid" || rc=$?
    kill "$wd" 2>/dev/null || true
    wait "$wd" 2>/dev/null || true
    cat "$out_file"
    rm -f "$out_file"
    return "$rc"
}

echo "==> [1/4] Verifying all Apps/!*/!Run targets have compiled .dis binaries..."
python3 - "$ROOT" <<'EOF'
import glob, os, re, sys
root = sys.argv[1]
missing = []
for p in sorted(glob.glob(os.path.join(root, "Apps/!*/!Run"))):
    for line in open(p):
        line = line.strip()
        if not line or line.startswith(("#", "load ", "if ", "mount ", "}", "sleep ", "/lib/wmapp")):
            continue
        m = re.match(r"wm/bsh -c (\S+)", line)
        cmd = m.group(1) if m else line.split()[0]
        dis = os.path.join(root, f"dis/{cmd}.dis")
        if not os.path.exists(dis):
            missing.append((os.path.relpath(p, root), cmd, os.path.relpath(dis, root)))
if missing:
    for p, cmd, dis in missing:
        print(f"MISSING: {p} -> {cmd} ({dis})", file=sys.stderr)
    sys.exit(1)
print("OK: all !App bundles have compiled .dis targets.")
EOF

echo "==> [2/4] Running headless -t self-test suite..."
OUT="$(run_emu_timed 20 /dis/sh.dis -c '
load std
wm/improv -t && wm/currency -t && wm/inflation -t && wm/networth -t && wm/property -t && wm/spend -t && wm/progress -t && wm/pdf -t && finance-init -t && echo ALL_SELFTESTS_PASSED
echo halt > /dev/sysctl
')"
echo "$OUT"
echo "$OUT" | grep -q "ALL_SELFTESTS_PASSED"

echo "==> [3/4] Running cross-namespace /lib/wmapp 9P mount check..."
OUT9P="$(run_emu_timed 15 /dis/sh.dis -c 'wm/wm /dis/sh.dis -c '\''/lib/wmapp /Apps/!Currency & /lib/wmapp /Apps/!Progress & sleep 2; caddr=`{cat /tmp/currency.addr}; mount -A $caddr /mnt/currency; paddr=`{cat /tmp/progress.addr}; mount -A $paddr /mnt/progress; echo CUR_BASE `{cat /mnt/currency/base}; ls /mnt/progress; echo halt > /dev/sysctl'\''')"
echo "$OUT9P"
echo "$OUT9P" | grep -q "CUR_BASE "
echo "$OUT9P" | grep -q "/mnt/progress/report.md"

echo "==> [4/4] Running wm/wm startup & clean halt smoke test..."
OUTWM="$(run_emu_timed 15 /dis/sh.dis -c 'wm/wm /dis/sh.dis -c '\''sleep 1; echo WM_SMOKE_OK; echo halt > /dev/sysctl'\''')"
echo "$OUTWM"
echo "$OUTWM" | grep -q "WM_SMOKE_OK"

echo "==> ALL TESTS PASSED!"
