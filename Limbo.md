# Limbo & Inferno64 Practical Guide (Snags, Gotchas & Tips)

A field guide to the real Limbo language quirks, Inferno64 runtime gotchas, and GUI/9P concurrency patterns encountered while building the applications in `inferno64sdl`.

---

## 1. Control Flow & Language Snags

### `break` inside `pick`, `case`, or `alt` does NOT exit the enclosing loop
This is the #1 Limbo bug. Just like `case` in C, `break` inside `pick`, `case`, or `alt` only breaks out of that statement—**not** the surrounding `for(;;)` or `while` loop.

```limbo
# BUG: "break;" exits the pick, NOT the for loop -> blocks forever on <-rq!
for(;;){
    pick m := <-rq {
    Finished =>
        break;          # <-- WRONG! Loops right back to <-rq!
    }
}

# FIX: Always label the loop and break to the label (or return directly)
Inflate:
for(;;){
    pick m := <-rq {
    Finished =>
        break Inflate;  # <-- Exits the for loop cleanly
    }
}
```
The same rule applies when draining a channel inside an `alt`:
```limbo
Drain:
for(;;) alt {
m2 := <-cmdc =>
    msg = m2;
* =>
    break Drain;
}
```

### Strings are Rune sequences, not byte arrays
- `len s` returns the number of **Unicode runes**, not UTF-8 bytes.
- `len array of byte s` returns the UTF-8 byte length (required for `Content-Length`, Styx read/write offsets, and file I/O).
- Appending a single rune: `s[len s] = c` works, as does `s += "abc"`.
- Slicing `s[a:b]` is half-open `[a, b)` and raises a runtime bounds fault if `a < 0`, `b > len s`, or `a > b`. Always bounds-check before slicing.

### `nil` vs empty arrays & lists
- Calling `hd l` or `tl l` on a `nil` list causes a runtime fault. Always check `if(l != nil)`.
- `len nil` is `0` for arrays, lists, and strings, which is safe—but indexing `a[0]` on `nil` faults.
- Prefer initializing state arrays to `array[0] of ref T` rather than leaving them `nil` when passing them around.

### Numeric conversions & rounding
- Limbo has **no implicit int/real promotion**: write `real n`, `1.0 + real i`, etc.
- `int x` truncates toward zero. For nearest-integer rounding of positive values, use `int (x + 0.5)`.
- Converting a decimal string like `"90331.40"` to `int`: `int "90331.40"` stops at `.` (okay), whereas `int real s` handles scientific notation and whitespace safely.
- Tuple discards use `nil`: `(nil, err) := httpget->get_file(url, path, nil, 1024);`.

### `0`-based vs `1`-based coordinates & `iota`
- `iota` resets to `0` in each `con` declaration block:
  ```limbo
  FEED_TOP, FEED_NEW, FEED_ASK: con iota;   # 0, 1, 2
  ```
- In `sys->tokenize(s, sep)`, empty fields between consecutive delimiters are **skipped** (unlike CSV). For CSV/TSV with empty columns, write a simple index scanner instead of `sys->tokenize`.

---

## 2. Concurrency, Process Groups & File Descriptors (`sys->pctl`)

### Always isolate GUI apps with `Sys->NEWPGRP`
Call `sys->pctl(Sys->NEWPGRP, nil)` (or `Sys->NEWPGRP | Sys->FORKNS` if the app mounts 9P filesystems) near the top of `init()`:
- Without `NEWPGRP`, `win.wmctl("exit")` sends `killgrp` to the parent shell's process group, killing the launching terminal or leaving orphan windows.
- Without `FORKNS`, multiple apps restoring simultaneously from `/usr/inferno/lib/wmsession` call `sys->mount` concurrently on `wm/wm`'s shared mount table, causing `sysfault: bad address` in `walk`.

### Always call `win.wmctl("exit")` before `exit`
Never close a `wmclient` app with a bare `exit;`:
```limbo
# BUG: Leaves wmclient's kbd/ptr threads alive -> empty white window!
if(ctl == "exit")
    exit;

# FIX:
if(ctl == "exit"){
    win.wmctl("exit");
    exit;
}
```
Do the same in keyboard shortcuts (`'q'`, `Ctrl+Q`).

### Never spawn a daemon with `NEWPGRP` without `NEWFD` after opening a window
If a GUI app spawns a long-lived helper (like `ndb/cs`) *after* calling `wmclient->window()`, that child inherits `win.ctxt.connfd`. If the child moves into `NEWPGRP` without closing inherited FDs, closing the app kills the titlebar while the child keeps `connfd` open—leaving a **titlebar-less empty white window** stuck on screen forever!

```limbo
# FIX: Drop all inherited FDs except stdin/stdout/stderr
start_daemon(done: chan of int)
{
    sys->pctl(Sys->NEWPGRP | Sys->NEWFD, 0 :: 1 :: 2 :: nil);
    ...
    done <-= 1;
}
```

### Cleanly unblock `sys->listen()` before exiting (prevents `panic: cclose`)
On macOS `emu`, killing a process via `killgrp` while it is blocked in `sys->listen(ac)` triggers `panic: cclose`. Always self-dial your own bound TCP address and wait for the listener proc to return before calling `win.wmctl("exit")`. See [FINANCE_APPS.md](FINANCE_APPS.md) Rule 3 for the exact shutdown pattern.

### Never send `Tmsg.Clunk` / `Tmsg.Flush` from `styx_loop` to the main GUI goroutine (prevents close deadlocks)
When an app exposes a 9P/Styx filesystem with a blocking `event` file:
1. Always store `(srv: ref Styxserver, msg: ref Tmsg.Read)` per waiter and reply on **`w.srv`** (never on the local pipe `srv`, or TCP client replies will collide on `#|/data1` with `mnt: mismatch ... T120 R117`).
2. Handle `Read`, `Flush`, `Clunk`, `Drop` (EOF), and `Emit` in a **dedicated `ev_loop` goroutine** separate from the main GUI goroutine. If `styx_loop` sends `Clunk`/`Flush` synchronously to the main goroutine's `reqc`, calling `sys->unmount()` on close will deadlock waiting for `Rclunk`. See [FINANCE_APPS.md](FINANCE_APPS.md) Rule 7.

---

## 3. GUI (`Draw` / `Wmclient` / `Tk`) Tips

### Guard `win.image == nil` in pointer handlers
During window restore or reshape, pointer events can arrive while `win.image` is temporarily `nil`:
```limbo
p := <-win.ctxt.ptr =>
    if(win.pointer(*p) || win.image == nil)
        continue;
    lx := p.xy.x - win.image.r.min.x;
    ly := p.xy.y - win.image.r.min.y;
```

### Double-buffer custom `Draw` UIs
Allocate an off-screen `bufimg := display.newimage(Rect((0,0), (w,h)), win.image.chans, 0, Draw->White)` (recreating only when `w`/`h` changes), render everything into `bufimg`, blit once to `win.image.draw(...)`, and call `display.image.flush(Draw->Flushnow)`.

### Never block startup on network or peer 9P mounts
1. Load cached data from disk (instant).
2. Render the first frame with `redraw(win)` immediately.
3. Start your 9P server (if any) and enter the main `alt` loop.
4. Spawn background workers for HTTP fetches or peer `/tmp/<peer>.addr` dials and send results back over channels.

### Coalesce rapid wheel & drag events
Mouse-wheel bursts and slider drags can queue dozens of pointer events. Drain consecutive events of the same type inside the handler and redraw **once** at the end.

### Inferno Tk `-relief` values (no `solid`!)
Inferno Tk only accepts `raised`, `sunken`, `flat`, `ridge`, and `groove` for `-relief`. Passing `-relief solid` (valid in Tcl/Tk on Linux/macOS) fails in Inferno Tk with `!bad value`, preventing the widget from being created and causing subsequent `pack` commands to fail with `!bad window path`. Use `-bd 1 -relief raised` for buttons and `-bd 1 -relief groove` for frames.

---

## 4. Networking (`Httpget` / `$Tls` / `Dial`)

- **Use native Limbo [httpget.b](appl/lib/httpget.b)** (`module/httpget.m`) instead of shelling out to host `curl` via `/dis/os.dis`:
  - Works identically on macOS, Linux, and Plan 9 / 9front.
  - Supports HTTPS (TLS 1.3 via `$Tls`), HTTP/1.1 redirects, chunked transfer encoding, `gzip` (`Filter->INFLATE`), custom headers, `GET`, `POST`, and `get_file`.
  - Avoids `/dis/os.dis` + `FORKFD` FD-table races (`panic: decref`).
- **DNS & TLS device prerequisites**:
  - `sys->dial()` requires numeric IPs; always use `Dial->dial(dial->netmkaddr(host, "tcp", port), nil)` which resolves hostnames via `/net/cs` (`ndb/cs`).
  - `$Tls` requires `#T` bound onto `/dev` (`bind -a '#T' /dev`). `lib/wmsetup` starts both at boot, and `httpget->init()` auto-initializes them for headless CLI runs.
- **Stop reading early on `Content-Length` or `0\r\n\r\n`**: Many HTTPS servers ignore `Connection: close` for 1–3 seconds before sending TCP FIN. Parsing headers on the fly and stopping once the full body arrives makes requests feel instant.
- **C-builtin concurrency rule (`libinterp/*.c`)**: Any C builtin that performs blocking kernel/network I/O (such as `Tls_tlsclient` in `libinterp/tls.c`) **must** copy GC-managed strings into C stack buffers, `destroy()` previous return slots, and wrap the blocking call in `release(); ... acquire();`. Holding the Dis VM lock across blocking I/O corrupts VM/GC state when multiple apps make concurrent calls (`sysfault`, `illegal dis instruction`). Shared C state like `libsec/genrandom.c` must also be mutex/spinlock-guarded.

---

## 5. Compiling, Testing & Inferno `sh` Cheatsheet

### Compile a single Limbo file
```sh
MacOSX/arm64/bin/limbo -I module -g -o dis/wm/myapp.dis appl/wm/myapp.b
```
*(Or `./build.sh --dis-only` to rebuild all Limbo/Dis apps.)*

### Run headless `-t` self-tests in `emu`
```sh
SDL_VIDEODRIVER=dummy INFERNO_FULLSCREEN=0 MacOSX/arm64/bin/emu \
  -r "$PWD" /dis/sh.dis -c 'wm/myapp -t; echo halt > /dev/sysctl'
```
> **Tip:** If your script starts `ndb/cs` (or uses `httpget`), `ndb/cs` stays resident and prevents `emu` from exiting on its own—always end with `echo halt > /dev/sysctl` and wrap automated test invocations in a host timeout watchdog.

### Inferno `sh` syntax differences from POSIX `sh`
| Task | POSIX `sh` | Inferno `sh` (`/dis/sh.dis`) |
| :--- | :--- | :--- |
| Quoting strings & URLs (`&`) | `"hello world"` or `'hello'` | `'hello world'` (single quotes only; `''` escapes `'`; always quote URLs with `&`) |
| `for` loops | `for x in a b; do ...; done` | `load std; for x in a b { ... }` (`load std` required!) |
| Command substitution | `$(cat /tmp/foo)` | `` `{cat /tmp/foo} `` |
| Redirect stderr | `2>/dev/null` | `>[2] /dev/null` |
| Redirect stderr to stdout | `2>&1` | `>[2=1]` |
| Negated condition | `if ! test -f f; then` | `if {! ftest -f f} { ... }` |
| String concatenation | `"$a/$b"` | `$a^/^$b` |

### Related Docs
- [LIMBO_STYLE_GUIDE.md](LIMBO_STYLE_GUIDE.md) — Idiomatic Limbo code style, formatting, naming, and CSP concurrency conventions.
- [STYLE_GUIDE.md](STYLE_GUIDE.md) — Neutral Modern Light color palette, Vera typography, layout grid, components, and usability standards for `wm` apps.
- [FINANCE_APPS.md](FINANCE_APPS.md) — 9P/Styx mesh architecture, reserved loopback ports, and the Seven Golden Rules for Finance apps.
- [IMPROV.md](IMPROV.md) — `wm/improv` formula engine and `/mnt/improv` 9P protocol.
- [APPS.md](APPS.md) — Catalog of all included applications and `!App` bundles.
