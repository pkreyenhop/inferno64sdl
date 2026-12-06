# Limbo Code Style Guide (`inferno64sdl`)

Idiomatic Limbo coding, formatting, concurrency, and architecture conventions for applications and libraries in **`inferno64sdl`**.

For UI/visual design standards, see [STYLE_GUIDE.md](STYLE_GUIDE.md). For language pitfalls and Inferno `sh` tips, see [Limbo.md](Limbo.md).

---

## 1. File & Module Layout

Structure every `.b` file in a consistent top-to-bottom order so any developer can navigate it quickly:

```limbo
implement MyApp;

# 1. Standard & library includes (module var + imports indented directly below)
include "sys.m";
	sys: Sys;
include "draw.m";
	draw: Draw;
	Display, Image, Font, Point, Rect: import draw;
include "wmclient.m";
	wmclient: Wmclient;
	Window: import wmclient;

# 2. Module interface
MyApp: module
{
	init: fn(ctxt: ref Draw->Context, argv: list of string);
};

# 3. Constants (layout, palette, protocol IDs)
HERO_H: con 72;
STAT_H: con 28;
C_BG:   con int 16rFFFFFFFF;

# 4. Data types (ADTs & pick unions)
Item: adt {
	name: string;
	val:  real;
};

# 5. Module-level state (display, fonts, colors, UI rects, app state)
display: ref Display;
f_ui, f_uibd, f_sm: ref Font;
c_bg, c_ink, c_blue: ref Image;
r_refresh: Rect;

# 6. Entry point: init() + main alt event loop
init(ctxt: ref Draw->Context, argv: list of string)
{
	...
}

# 7. Grouped sections: resources -> data/IO -> workers/9P -> input -> rendering -> self-test
```

### Module Header Files (`.m`)
- Put shared library interfaces in `module/<name>.m` with a `PATH: con "/dis/lib/<name>.dis";` constant.
- Keep public APIs minimal and explicit; prefer returning `(val, err: string)` tuples over sentinel values.

---

## 2. Naming Conventions

| Kind | Style | Examples |
| :--- | :--- | :--- |
| Modules, ADTs, `pick` variants | `PascalCase` | `WmBrowser`, `FsReq`, `EvMsg`, `Finished` |
| Constants & `iota` enums | `UPPER_SNAKE_CASE` | `HERO_H`, `ROW_H`, `C_BLUE`, `QROOT`, `FEED_TOP` |
| Functions, locals, globals | `snake_case` | `load_history`, `format_money`, `cur_sheet`, `scroll_y` |
| Cached `Draw->Image` colors | `c_` prefix | `c_bg`, `c_herobg`, `c_border`, `c_ink`, `c_blue` |
| Cached `Draw->Font` handles | `f_` prefix | `f_price`, `f_big`, `f_uibd`, `f_ui`, `f_sm`, `f_mono` |
| Hit-test `Draw->Rect` regions | `r_` prefix | `r_refresh`, `r_sync`, `r_table`, `r_dlg_ok` |
| Channels | `c` suffix | `reqc`, `navc`, `evc`, `fetchc`, `donec` |

---

## 3. Formatting & Indentation

Follow standard Bell Labs / Inferno Limbo formatting:

- **Indentation**: Use **tabs** (`\t`), not spaces.
- **Function & ADT braces**: Opening `{` on its own line (Allman style):
  ```limbo
  fit_text(f: ref Font, s: string, maxw: int): string
  {
  	if(f == nil || f.width(s) <= maxw)
  		return s;
  	...
  }
  ```
- **Control-flow braces**: Opening `{` on the same line (K&R style), no space after `if`/`for`/`while`/`case`:
  ```limbo
  if(err != nil){
  	status = "Error: " + err;
  	return;
  }else{
  	status = "OK";
  }
  ```
- **`case`, `pick`, and `alt` labels**: Flush with the `case`/`pick`/`alt` keyword (do not double-indent):
  ```limbo
  case k {
  'r' or 'R' =>
  	start_refresh();
  'q' or 'Q' or 17 =>
  	win.wmctl("exit");
  	exit;
  * =>
  	;
  }
  ```
- **Comments**: Use `#` for comments. Keep comments focused on *why* (concurrency invariants, protocol quirks, layout math) rather than restating obvious code.

---

## 4. Types, Data Structures & Safety

- **`ref adt` vs value `adt`**: Use `ref adt` for any mutable record or struct larger than a few fields; use value `adt` only for tiny immutable values (e.g. `Point`, `Rect`, `Val`).
- **Avoid `nil` surprises**:
  - Always check `if(l != nil)` before `hd l` or `tl l`.
  - Initialize sliceable collections to `array[0] of ref T` rather than `nil` when passed to loops/helpers.
  - Bounds-check string and array slices (`a >= 0 && b <= len s && a <= b`) before `s[a:b]`.
- **Runes vs UTF-8 bytes**:
  - `len s` is Unicode **runes**; `len array of byte s` is **UTF-8 bytes**. Always use byte lengths for HTTP `Content-Length`, Styx offsets/reads, and `sys->write`.
- **Explicit numeric casts**: Limbo has no implicit int/real promotion. Write `real n`, `int (x + 0.5)` for rounding positive reals, and `int real s` when parsing decimal strings to `int`.
- **Prefer `pick` ADTs** for tagged messages across channels instead of overloading fields with magic integers.
- **CSV / TSV parsing**: Do not use `sys->tokenize` when empty fields matter (it collapses consecutive delimiters). Write a small delimiter-index scanner instead.

---

## 5. Error Handling & Lifecycle

- **Return `(value, err: string)`**: Use `nil` (or `""`) for no error. Check and surface errors in the UI status bar or `stderr` (`sys->fildes(2)`).
- **Check `load` results**: Always verify critical modules (`draw`, `wmclient`, `httpget`, `json`) are non-nil after `load`, printing `%r` on failure.
- **Use `raise "fail:..."` sparingly**: Only for fatal startup errors (e.g. missing draw context) or failing `-t` self-tests—never inside GUI event handlers.
- **Clean shutdown**:
  1. Unblock any `sys->listen()` with a self-dial and wait for the listener proc to return.
  2. Stop/close any dedicated `ev_loop` and unmount 9P mountpoints.
  3. Call `win.wmctl("exit")` before `exit;` on **every** exit path (`ctl == "exit"`, `q`/`Q`, `Ctrl+Q`).

---

## 6. Concurrency & CSP Idioms

Limbo's strength is Communicating Sequential Processes (goroutines + typed channels). Follow these patterns to keep apps deadlock-free and responsive:

- **Single-owner mutable state**: The main `alt` loop owns all UI and model state. Background workers (network fetches, 9P peer syncs, tickers) compute immutable results and send them back over typed channels.
- **Always label loops around `pick`, `case`, and `alt`**: A bare `break;` only exits the `pick`/`case`/`alt`, **not** the enclosing `for(;;)` loop:
  ```limbo
  Drain:
  for(;;) alt {
  p2 := <-win.ctxt.ptr =>
  	...
  * =>
  	break Drain;
  }
  ```
- **Isolate process groups and namespaces**:
  - GUI apps: `sys->pctl(Sys->NEWPGRP, nil);`
  - GUI apps that mount 9P filesystems: `sys->pctl(Sys->NEWPGRP | Sys->FORKNS, nil);`
  - Long-lived helper daemons spawned after opening a window: `sys->pctl(Sys->NEWPGRP | Sys->NEWFD, 0 :: 1 :: 2 :: nil);` (prevents inheriting `win.ctxt.connfd` and leaving orphan white windows).
- **Separate Styx event waiters from the main goroutine**: Never send `Tmsg.Clunk`/`Tmsg.Flush` synchronously to the main GUI goroutine's `reqc` (calling `sys->unmount()` on close will deadlock). Own `event` waiters in a dedicated `ev_loop` goroutine and store `(srv, msg)` per waiter so replies always go to the originating `Styxserver`.
- **Never block startup**: Load cached disk data → paint frame 1 (`redraw(win)`) → enter `alt` loop → fetch network/9P data asynchronously.

---

## 7. GUI & Networking Idioms

- **Double-buffer custom `Draw` canvases**: Render into an off-screen `bufimg` (recreated only when `w` or `h` changes), blit once to `win.image`, and call `display.image.flush(Draw->Flushnow)`.
- **Guard `win.image == nil`** in every pointer handler (`if(win.pointer(*p) || win.image == nil) continue;`).
- **Store hit-test `Rect`s during `redraw()`**: Save button and pane rectangles as you draw them so click hit-testing never drifts out of sync with visual layout.
- **Coalesce rapid input**: Drain queued mouse-wheel, drag, and slider events before triggering a redraw or 9P write.
- **Use native `Httpget` (`module/httpget.m`)**: Never shell out to host `curl` via `/dis/os.dis`. Always run `httpget->get()` / `post()` in a background worker goroutine.
- **Inferno Tk**: Never use `-relief solid` (unsupported; use `-bd 1 -relief raised` for buttons and `-bd 1 -relief groove` for frames).

---

## 8. Self-Testing & Build Hygiene

- **Include `-t` CLI self-test** in every non-trivial app (`wm/<app> -t`): verify core math, parsing, formatting, and state transitions headlessly without requiring a display context.
- **Compile with debug symbols (`-g`)**:
  ```sh
  MacOSX/arm64/bin/limbo -I module -g -o dis/wm/<app>.dis appl/wm/<app>.b
  ```
- **Verify headlessly with `echo halt > /dev/sysctl`** (and a host timeout watchdog) whenever testing code that starts `ndb/cs` or `wm/wm`.
- **Register new apps** in `appl/wm/mkfile`, `Apps/!<App>/!Run`, `lib/wmsetup`, and [APPS.md](APPS.md).

---

### Related Guides
- [STYLE_GUIDE.md](STYLE_GUIDE.md) — Neutral Modern Light UI visual tokens, typography, layout grid, and UX standards.
- [Limbo.md](Limbo.md) — Practical Limbo snags, runtime gotchas, and Inferno `sh` cheatsheet.
- [FINANCE_APPS.md](FINANCE_APPS.md) — 9P/Styx mesh architecture, reserved ports, and the Seven Golden Rules.
