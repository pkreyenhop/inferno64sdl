# inferno64sdl

**inferno64sdl** is a fork of [caerwynj/inferno64](https://github.com/caerwynj/inferno64) (the 64-bit fork of Bell Labs' [Inferno](https://www.vitanuova.com/inferno/) distributed operating system) focused on running Inferno natively on **macOS (`arm64` Apple Silicon and `amd64` Intel)** and **Omarchy / Arch Linux (`amd64` / `arm64`)** with a shared native **SDL3** GUI backend (Metal on macOS, Wayland/X11 on Linux—no XQuartz or XWayland required)—alongside a modernized desktop, native Limbo developer tools (**Bsh** GUI shell, **Led** Zed-inspired Limbo IDE, **Limbo REPL**, **Cedar/Tioga Document & PDF Viewer**), a **9P/Styx Finance Suite** (`wm/improv`, `wm/fire`, `wm/currency`, `wm/vtstock`, `wm/inflation`, `wm/networth`, `wm/property`, `wm/spend`, `wm/progress`), and **NZ Weather Pleasantness** (`wm/pleasant` / `pleasant`).

---

## What Inferno Is

Inferno represents services, devices, network interfaces, and application state as a per-process hierarchy of files (a *name space*) accessed uniformly with `open`, `read`, `write`, and `close`. Applications are written in **Limbo**, a concurrent, memory-safe language compiled to portable 64-bit **Dis** bytecode, and can import or export resources across a network using the **9P (Styx)** protocol.

---

## What `inferno64sdl` Provides

### Native macOS Apple Silicon and Intel & SDL3 GUI
- **Native macOS targets**: Apple Silicon builds use `MacOSX/arm64`; Intel builds use `MacOSX/amd64`. Each has architecture-specific platform headers and mkfiles, floating-point control, atomic `_tas`, and 64-bit pthreads. `build.sh` detects the host OS and architecture and builds the matching target.
- **Native SDL3 display backend** (`emu/port/win-sdl3.c`): runs natively on macOS (Metal) and Linux (Wayland/X11) without XQuartz, supporting native fullscreen, high-DPI scaling, UTF-8 text input, custom cursors, scroll wheel, coalesced mouse-motion/frame presentation for smooth dragging, host clipboard integration (`Cmd/Alt+C` copy and `Cmd/Alt+V` paste in Shell, Acme, and Sheet), Option/Cmd click emulation for 3-button mouse, and `Cmd+Q` to quit.
- **Startup launcher (`./start-inferno.sh`)**: auto-detects OS/architecture, sets `ROOT`, `PATH`, and a 256 MB image pool (`-pimage=256m`) for high-resolution displays, supports in-place **Restart** from the Start menu, `--clean` (`-c`) for a fresh empty desktop, and launches `wm/wm` in native SDL3 fullscreen by default (with `--windowed` and `--shell` modes).

### Desktop, Modernized GUI & Window Manager (`wm/wm`)
- **Hosted `emu` runtime** and **Limbo compiler (`limbo`)**, `mk`, `iyacc`, `ndate`, and full Dis userland (`appl/` -> `dis/`).
- **Modern cryptography, TLS 1.3 & pure-Limbo HTTP/HTTPS**: thread-safe `$Tls` builtin (`release()`/`acquire()` around blocking TLS handshakes, X.509 certificate validity & RFC 6125 SAN/CN hostname verification, and locked PRNG backed by kernel `/dev/urandom`), pure-Limbo `Httpget` (`module/httpget.m`, `appl/lib/httpget.b`, `hget`) with `gzip` and early-stop support (zero `curl` dependencies across all apps), and **SQLite** builtin bindings (`$Sqlite`).
- **Neutral Modern Light GUI theme** (`libtk/colrs.c`, `libtk/utils.c`, `libtk/scale.c`, `appl/lib/titlebar.b`, `appl/lib/dialog.b`, `appl/lib/selectfile.b`, `appl/wm/toolbar.b`, `appl/wm/pinboard.b`, and all legacy `appl/wm/*.b` apps):
  - Clean 18 pt Bitstream Vera typography across widgets, menus, Shell, Acme, Sheet, and FIRE.
  - Flat 1 px hairline borders, high-contrast dark charcoal focused (`#27272a`) / slate unfocused (`#52525b`) title bars, slim `#2563eb` accent sliders, and crisp neutral white/grey surfaces.
  - Single-line taskbar buttons for minimized windows (`-`) with clean restore redraws.
- **Modern window management (`appl/wm/wm.b`)**:
  - **Direct corner & edge resizing**: grab any window corner or edge to sweep-resize directly.
  - **Maximize / restore toggle (`+`)**: remembers the window's bounds and expands to fill the screen above the taskbar; clicking `+` again restores the previous size and position.
  - **Automatic session persistence (`/usr/inferno/lib/wmsession`)**: automatically remembers open apps, exact window positions/sizes, and z-order across **Restart** and **Exit / reopen**, clamping restored windows cleanly inside the usable desktop above the taskbar when moving to a smaller display.
- **Pre-configured desktop (`lib/wmsetup`)**:
  - Restores your last session from `/usr/inferno/lib/wmsession` (or opens **Acme** and **Shell** on first boot)
  - **Charon** browser (Neutral Modern Light UI, Bitstream Vera `12–20 pt` page fonts, TLS 1.3, Gemini, Smart Omnibox with auto-HTTPS & DuckDuckGo Lite search, one-click Reader Mode, native **GitHub** & **Wikipedia** renderers, Bookmarks, HTML5 `#id` section jumping, `Ctrl+F` find-in-page, hover URL preview, and `/mnt/charon` 9P control reused by `wm/hn` & `wm/reddit`)
  - **Workspace Browser (`wm/browser` / `Apps/!Files`)**, **Filer**, **Brutus** markdown editor, **Pinboard**, and RISC OS-style `!App` bundles in `Apps/`
  - **Restart** and **Exit** options in the starter menu for in-place restarts and clean shutdown (`echo halt > /dev/sysctl`)

### Included Applications
See [APPS.md](APPS.md) for the complete catalog of all 40+ included sample apps, `!App` bundles, utilities, and games.
- **Limbo Apps**:
  - **App Starter (`wm/launcher`)**: Omarchy-style keyboard-first application launcher (`appl/wm/launcher.b`) triggered globally via **`Cmd+K`** (macOS) or **`Ctrl+Space`** (Linux). Discovers all apps from `/lib/wmsetup` and `/Apps/!*`, filters with prefix-first matching, auto-selects the top match so pressing `Enter` launches immediately, and supports `Up`/`Down`/`Tab` and `Esc`.
  - **Bsh (`wm/bsh` / `Apps/!Bsh`)**: native GUI shell (`appl/wm/bsh.b`) with persistent `Up`/`Down` command history (`/usr/inferno/lib/bsh_history`), dedicated per-child interactive history (so `limborepl` gets its own `Up`/`Down` history inside `bsh`), `Tab` command & filename completion, full line editing (`Ctrl+A/E/U/K/W/L/C/Q`, `Cmd/Alt+C/V`), `-c <cmd>` startup support, and mouse-wheel scrollback. Accessible from the starter menu (**Bsh**) or `/Apps/!Bsh`.
  - **Workspace Browser (`wm/browser` / `Apps/!Files`)**: NeXTSTEP Workspace Manager–inspired Miller-columns file manager (`appl/wm/browser.b`) with a top quick-jump Shelf (`/`, `Home`, `Apps`, `appl`, `mnt`, `doc`, `tmp`), multi-column directory browsing, right-hand Inspector & live text preview, smart file/`!App` launching, New Folder / Rename / Delete modals, and Copy Path (`/dev/snarf`). Accessible from **Start → Files** or **Apps**.
  - **Led (`wm/led` / `Apps/!Led`)**: lightweight Zed-inspired Limbo IDE (`appl/wm/led.b`) with directory tree sidebar, multi-tab editing, Limbo syntax highlighting, auto-indent, host clipboard (`Cmd/Alt+C/V/X`), `Ctrl+Q` quit, and integrated `/dis/limbo.dis` compilation (`Ctrl+B`) with clickable error diagnostics. Accessible from the starter menu (**Led**) or `/Apps/!Led`.
  - **Limbo REPL (`limborepl` / `Apps/!Repl`)**: interactive compiling Limbo REPL (`appl/cmd/limborepl.b`, launched via `wm/bsh -c limborepl` for full `Up`/`Down` history) using `/dis/limbo.dis` with preloaded `sys`/`math`/`str`, auto-printed expressions, persistent bindings & multi-line functions, safe redeclaration of functions/ADTs/constants, line-accurate error diagnostics with Limbo hints, `:fix` (auto-apply suggested fix or `:fix <line> <text>`), `:last` (single-line clipboard copy), `:use <mod>`, `:show`, and `:reset`. Accessible from the starter menu (**Limbo REPL**) or any shell via `limborepl`.
  - **Forth (`forth` / `Apps/!Forth`)**: native 64-bit threaded Forth interpreter written in Limbo (`appl/cmd/forth.b`, launched via `wm/bsh -c forth` for `Up`/`Down` history) supporting colon definitions, `IF/ELSE/THEN`, `BEGIN/UNTIL/WHILE/REPEAT`, `DO/LOOP/+LOOP`, `RECURSE`, `VARIABLE`/`CONSTANT`/`ALLOT`, `SEE`, `WORDS`, `INCLUDE`, `-e` scripting, and Inferno words (`MS`, `TIME`, `CAT`). Accessible from the starter menu (**Forth**) or any shell via `forth`.
  - **Lisp (`lisp` / `Apps/!Lisp`)**: native Scheme-flavored Lisp interpreter written in Limbo (`appl/cmd/lisp.b`, launched via `wm/bsh -c lisp` for `Up`/`Down` history) with lexical closures, proper tail-call optimization (TCO), `defmacro`, `let`/`let*`, `cond`, `map`/`filter`/`foldl`/`apply`, strings, math, `-e` scripting, and Inferno 9P file I/O (`read-file`, `write-file`, `load`). Accessible from the starter menu (**Lisp**) or any shell via `lisp`.
  - **Miranda (`mira` / `Apps/!Mira`)**: native lazy functional Miranda interpreter written in Limbo (`appl/cmd/mira.b`, launched via `wm/bsh -c mira` for `Up`/`Down` history) with call-by-need thunks, infinite lists (`take 10 [1..]`), currying, pattern-matching & guarded equations (`, if` / `, otherwise`), list comprehensions (`[ x*x | x <- [1..10]; x mod 2 = 0 ]`), `where` clauses, and `-e` / `/f` script loading. Accessible from the starter menu (**Miranda**) or any shell via `mira`.
  - **Document / PDF Viewer (`wm/pdf` / `Apps/!Pdf`)**: native pure-Limbo Xerox Cedar / Tioga-inspired viewer (`appl/wm/pdf.b`) for **PDF** (`FlateDecode` + 2D text/vector), **Markdown** (`.md`), **plain text** (`.txt`), **Inferno manual pages** (`/man/`), **Limbo source** (`.b`/`.m`), and **`mkfile`s** (with syntax highlighting & line numbers), featuring quick-jump `/doc`, `/man`, `/appl`, `/` sidebar pills, Tioga left scrollbar, zoom/fit-to-width, and `-t` CLI self-test. Accessible from the starter menu (**PDF**) or `/Apps/!Pdf`.
  - **EPUB Reader (`wm/epub` / `Apps/!EPub`)**: native pure-Limbo EPUB 2/3 e-book reader (`appl/wm/epub.b`) using `/dis/lib/zip.dis` with OPF/NCX/XHTML parsing, Paper/Sepia/Night reading themes, 4 font sizes (`12–18pt`), toggleable Chapters/Files/**Store** sidebar with a built-in **Standard Ebooks (`standardebooks.org`)** catalog browser, search (`/`), and one-click `.epub` downloader (`/usr/inferno/books/`). Accessible from the starter menu (**EPUB**) or `/Apps/!EPub`.
  - **Hacker News (`wm/hn` / `Apps/!HN`)**: native Limbo Hacker News browser, reader, and search app (`appl/wm/hn.b`) with split-pane story list & discussion view, Top/New/Ask/Show feeds, live Algolia full-text search (`/`), nested comment threads with depth bars, built-in Article Reader mode, and one-click Open in Charon. Accessible from the starter menu (**Hacker News**) or `/Apps/!HN`.
  - **Reddit (`wm/reddit` / `Apps/!Reddit`)**: native Limbo Reddit browser, reader, and search app (`appl/wm/reddit.b`) using Reddit's official OAuth2 API (`oauth.reddit.com` with credentials in `/usr/inferno/lib/reddit_auth`), featuring any `r/subreddit` browsing (Hot/New/Top), full-text search (`/`), nested comment threads with depth bars, built-in Article Reader mode, and one-click Open in Charon. Accessible from the starter menu (**Reddit**) or `/Apps/!Reddit`.
  - **Finance Suite (9P/Styx Mesh — Start → Finance → Launch All / `Apps/!Finance`, see [FINANCE_APPS.md](FINANCE_APPS.md))**:
    - **Improv (`wm/improv` / `Apps/!Improv`)**: modular 6-file Limbo spreadsheet (`appl/improv/`, see [IMPROV.md](IMPROV.md)) inspired by Lotus Improv and Quantrix Modeler, featuring 35+ financial/lookup functions, a dedicated `SCENARIOS` Dimension Tray & pill strip, bottom Formula & Override Inspector with clickable override chips, side-by-side Quantrix Comparison Matrix (`Delta`/`Values` toggle, `Pin KPI`, CSV export), auto-select-all on cell edit, `.ods`/`.csv` Import & Export, flat `.ss9` internal persistence, and a live 9P/Styx filesystem at `/mnt/improv` (`tcp!127.0.0.1!19900–19909`).
    - **FIRE Scenario Explorer (`wm/fire` / `Apps/!Fire`)**: interactive Limbo/Tk GUI (`appl/wm/fire.b`) that drives `wm/improv` live over 9P/Styx (`/mnt/improv`), auto-syncs live NZ CPI from `/mnt/inflation` (`Sync CPI` button + `0.1%` Inflation slider), presets, live outcome readouts, and spending (`$5k` steps)/growth/withdrawal sensitivity sweeps.
    - **Currency Exchange (`wm/currency` / `Apps/!Currency`)**: configurable ECB FX tracker (`appl/wm/currency.b`, `/usr/inferno/lib/currency.conf`, default `AUD`, `USD`, `EUR`, `CHF`, `GBP`/`UKP` against `NZD`) with clickable pair cards, `1W`–`All` (`YTD`, `10Y`, `All` since 1999) historical charts, `/usr/inferno/lib/fx_rates.tsv` cache, and `/mnt/currency` 9P FS (`19980–19989`) feeding `wm/networth` and `wm/improv`.
    - **Vanguard VT Tracker (`wm/vtstock` / `Apps/!VT`)**: live Vanguard Total World Stock ETF (`VT`) chart (`1D`/`1W`/`1M`/`3M`/`6M`/`YTD`/`1Y`/`2Y`/`5Y`/`10Y`/`All`) via Yahoo Finance plus live ECB `NZD → AUD/USD/EUR/GBP/CHF` FX rates cached to `/usr/inferno/lib/fx_rates.tsv` and served over 9P at `/mnt/vt` (`19910–19919`).
    - **NZ Inflation Tracker (`wm/inflation` / `Apps/!Inflation`)**: tracks official quarterly New Zealand CPI annual (% YoY) inflation from OECD / Stats NZ (`appl/wm/inflation.b`), renders an interactive `2Y`–`All` chart with the RBNZ 1%–3% target band, caches to `/usr/inferno/lib/nz_inflation.tsv`, serves `/mnt/inflation` (`19970–19979`), and feeds live inflation rates into `wm/improv` and `wm/fire` over 9P.
    - **Net Worth Tracker (`wm/networth` / `Apps/!NetWorth`)**: tracks 8 asset/liability components (including Savings Account and Credit Card with negative-balance support, backward-compatible with 6-account configs) in `/usr/inferno/lib/networth.tsv`, displays Investments vs Property breakdown and 7 milestones (`1M NZD`, `1M AUD`, `1M USD`, `1M EUR`, `2M NZD`, `1M CHF`, `1M GBP` showing NZD gap/surplus to goal), syncs live FX rates from `/mnt/currency/rates` (fallback `/mnt/vt/rates`) and live Home/Rental valuations from `/mnt/property/summary`, and serves `/mnt/networth` (`19920–19929`).
    - **Property Tracker (`wm/property` / `Apps/!Property`)**: live 3-portal valuation (`QV` + `Homes.co.nz` + `OneRoof`, weighted `0.40/0.35/0.25`) plus automatic ~20-year Council Valuation (CV) & Confirmed Sales timeline from Homes.co.nz, time-proportional `1Y`–`All` Valuation History chart, per-property condition adjustments (`adj_pct`, `adj_fixed`), confidence bands, longitudinal history in `/usr/inferno/lib/property_history.tsv`, and `/mnt/property` 9P FS (`19940–19949`).
    - **Spending & Savings Classifier (`wm/spend` / `Apps/!Spend`)**: auto-detects and merges Bank (7-col) and Credit Card (8-col) CSV exports with cross-file duplicate detection, classifies transactions via JSON rules (`/usr/inferno/lib/spend_rules.json` with [lib/spend_rules.json](lib/spend_rules.json) generic fallback), supports click-to-reclassify transaction rule learning and a **Rules** editor tab (priority reorder & keyword removal), provides 6 views (**Categories**, **Monthly**, **By Cat/Mo** matrix, **Yearly**, **Transactions**, **Rules**) with click-to-filter drill-down, exposes `/mnt/spend` (`19950–19959`), and supports two-way sync with `wm/improv`.
    - **Financial Progress Reporter (`wm/progress` / `Apps/!Progress`)**: aggregates all 8 Finance 9P peers (with offline `/usr/inferno/lib/*` TSV fallbacks), computes 1M and 12M nominal & Fisher inflation-adjusted (**real**) returns using live NZ CPI, renders Overview + Markdown Preview tabs, saves `/usr/inferno/reports/financial_progress_YYYY-MM.md` + `latest.md` (GUI, `wm/pdf` viewer launch, headless `wm/progress -o`, or monthly auto-report `wm/progress -m`), and serves `/mnt/progress` (`19990–19999`).
    - **Finance Setup Wizard (`finance-init`)**: CLI onboarding & diagnostics (`appl/cmd/finance-init.b`) that scaffolds missing `/usr/inferno/lib/*` templates from `/lib/finance/*.example`, validates JSON/TSV syntax, and checks live 9P mesh connectivity.
  - **NZ Weather Pleasantness (`wm/pleasant` / `Apps/!Pleasant` & `pleasant` CLI)**: native Limbo GUI (`appl/wm/pleasant.b`, **Misc → Weather**) and CLI (`appl/cmd/pleasant.b`: `day`/`month`/`year`/`winter`) that ranks 17 New Zealand cities by weather pleasantness using a single batch Open-Meteo request.
  - **Mandelbrot Viewer (`wm/mandelbrot`)**: interactive graphical fractal explorer (`appl/wm/mandelbrot.b`) with left/right-click zoom, `+`/`-` iteration control, `r` reset, and live resize.
  - **Go (`wm/go` / `Apps/!Go`)**: native Limbo Go (Weiqi/Baduk) game (`appl/wm/go.b`) with 9×9 / 13×13 / 19×19 kaya-wood goban, full capture/suicide/Ko rules, Chinese area scoring (6.5 komi) with territory overlay, Undo, and heuristic AI / 2-Player modes. Accessible from **Games → Go**.
  - **Game of Life (`wm/life` / `Apps/!Life`)**: native Limbo Conway's Game of Life (`appl/wm/life.b`) with click-and-drag painting, cell age color shading, Play/Pause/Step, adjustable speed & zoom, toroidal wrap toggle, and classic presets (Gosper Glider Gun, R-Pentomino, Pulsar, Acorn, Spaceships, Diehard). Accessible from **Games → Life**.
  - **Wordle (`wm/wordle` / `Apps/!Wordle`)**: native Limbo Wordle (`appl/wm/wordle.b`) with 6×5 tile grid, exact duplicate-letter scoring, clickable QWERTY keyboard, 8,500+ word dictionary (`/lib/wordle.words`), Daily & Random modes, optional Hard Mode, and session streak tracking. Accessible from **Games → Wordle**.
  - **Redactle (`wm/redactle` / `Apps/!Redactle`)**: native Limbo Redactle (`appl/wm/redactle.b`) that fetches real Wikipedia articles, blacks out content words (leaving prepositions and punctuation visible), supports plural/singular guess matching, click-for-letter-count bars, clickable guess history with match highlighting, and Daily/Random modes. Accessible from **Games → Redactle**.
  - **2048 (`wm/2048` / `Apps/!2048`)**: native Limbo 2048 puzzle (`appl/wm/2048.b`) with classic warm tile palette, Arrow/WASD/HJKL and mouse-swipe controls, Undo stack, persistent Best Score (`/usr/inferno/lib/2048_best`), and endless Keep Going mode. Accessible from **Games → 2048**.
  - **Mahjong Solitaire (`wm/mahjong` / `Apps/!Mahjong`)**: native Limbo 144-tile 3D Mahjong Solitaire (`appl/wm/mahjong.b`) with Turtle, Pyramid, and Arena layouts, guaranteed solvable deals, beveled ivory tiles on jade felt, Hint (`H`), Undo (`U`), and Shuffle (`S`). Accessible from **Games → Mahjong**.
  - **Castlevania: Tower of Styx (`wm/castle` / `Apps/!Castle`)**: native Limbo gothic action platformer (`appl/wm/castle.b`) with 3 scrolling stages, upgradeable Vampire Killer Whip, Sub-Weapons (Dagger, Axe, Holy Water), breakable torches, classic enemies (Zombies, Bats, Skeletons, Medusa Heads), and Count Dracula boss arena. Accessible from **Games → Castlevania**.
  - **Infocom Z-Machine (`wm/zmachine` / `Apps/!ZMachine`)**: native pure-Limbo Z-Machine (v3/v4/v5/v8) interpreter (`appl/wm/zmachine.b`) for playing classic Infocom text adventures (`.z3`/`.z5`/`.z8`, e.g. Zork, Hitchhiker's Guide, Planetfall) with Infocom status bar, Save/Restore, Parchment & Amber CRT themes, Story Picker, built-in **`eblong.com/infocom/` `.z3` catalog & downloader** (`/usr/inferno/zgames/`), and a built-in playable v3 adventure (`/lib/zmachine/inferno_quest.z3`). Accessible from **Games → Infocom**.
  - **HP-41CV (`wm/hp41cv` / `Apps/!HP41CV`)**: native Limbo HP-41CV RPN programmable scientific calculator (`appl/wm/hp41cv.b`) with classic charcoal/gold faceplate, green LCD + live stack strip (`T/Z/Y/LASTX`), 100 registers (`R00`–`R99`), full scientific & statistical suite, `XEQ` command runner, and `PRGM` keystroke programming (`LBL`/`GTO`/`RTN`/conditionals). Accessible from **Misc → HP-41CV**.
  - **HP-12C (`wm/hp12c` / `Apps/!HP12C`)**: native Limbo HP-12C Financial RPN calculator (`appl/wm/hp12c.b`) in the iconic horizontal brushed-gold Voyager layout with gold `f` & blue `g` shifts, full TVM solver (`n`, `i`, `PV`, `PMT`, `FV`, `12×`, `12÷`, `BEG`/`END`, `AMORT`), cash flows (`CF0`/`CFj`/`Nj`/`NPV`/`IRR`), depreciation (`SL`/`SOYD`/`DB`), percentages, and Gregorian date math (`ΔDYS`, `DATE`). Accessible from **Misc → HP-12C**.
  - **Recursive Fibonacci (`fib`)**: CLI Limbo example (`appl/cmd/fib.b`).
  - **Audio Test (`audiotest`)**: CLI Limbo audio-output check (`appl/cmd/audiotest.b`) that plays a two-second 400 Hz stereo PCM tone through `#A/audio`.

---

## Quick Start (macOS arm64 or Intel amd64)

```sh
git clone https://github.com/pkreyenhop/inferno64sdl.git
cd inferno64sdl

./start-inferno.sh                 # Launch wm/wm in native SDL3 fullscreen (restoring last session)
./start-inferno.sh --clean         # Start with a clean empty desktop (clears wmsession & stale /tmp/*.addr)
./start-inferno.sh -w -g1280x800   # Launch wm/wm in a 1280x800 window
./start-inferno.sh --shell         # Start interactive Inferno shell (headless)
./start-inferno.sh --shell /dis/sh.dis -c 'fib 20'
```

---

## Building from Source

### macOS (Apple Silicon or Intel)

Clone and run the automated build script (`--deps` installs `sdl3 pkg-config bison` via Homebrew):
```sh
git clone https://github.com/pkreyenhop/inferno64sdl.git
cd inferno64sdl

./build.sh --deps                  # Install Homebrew deps + full build
./start-inferno.sh                 # Native SDL3 fullscreen
```

The build script detects macOS/Linux and `arm64`/`amd64` automatically and writes binaries under `<OS>/<architecture>/bin/`. `start-inferno.sh` selects the matching binaries for the current host. After a `git pull`, rebuild with `./build.sh`; use `--dis-only` for Limbo application changes, `--emu-only` for emulator changes, or `--asan` to enable AddressSanitizer + UBSan (`-fstack-protector-strong` and `-Wformat-security` are enabled by default).

### Omarchy Linux / Arch Linux (`amd64` / `arm64` — Native SDL3 / Wayland)

Clone and run the automated build script (`--deps` installs `base-devel git sdl3 libpulse` via `pacman`, or `build-essential git libsdl3-dev libpulse-dev` on Debian/Ubuntu):
```sh
git clone https://github.com/pkreyenhop/inferno64sdl.git
cd inferno64sdl

./build.sh --deps                  # Install dependencies + full build
./start-inferno.sh                 # Native SDL3/Wayland fullscreen
./start-inferno.sh -w -g1280x800   # Windowed mode
```

After a `git pull`, rebuild quickly with `./build.sh` (use `--dis-only` for Limbo-only updates or `--emu-only` for emulator updates).

> **Omarchy / Hyprland notes**:
> - SDL3 runs natively on Wayland (crisp HiDPI scaling, no XWayland needed).
> - Use `Alt+C` / `Alt+V` for host <-> Inferno copy/paste (since Hyprland typically binds `Super`).
> - Place any personal `.ods` workbooks in `usr/inferno/` (gitignored) to open them with `wm/improv`.

### Debian / Ubuntu Linux (`amd64` / `arm64`)

```sh
./build.sh --deps
./start-inferno.sh
```

### Plan 9 / 9front (`amd64` — Experimental)

All Limbo apps use native `$Tls` (`appl/lib/httpget.b`) with zero `curl` or third-party C library dependencies. On 9front `amd64` (`rc`), build natively with `mk` and `6c`/`6a`/`6l` (no SDL3 needed — `emu/Plan9` uses `/dev/draw`, `/dev/snarf`, `/net`, and `/dev/random` directly):

```rc
./build-9front.rc
Plan9/amd64/bin/emu -r `{pwd} /dis/wm/wm.dis
```

### Encrypted Multi-PC Config & Data Sync (`scripts/vault.sh` — see [SYNC.md](SYNC.md))

All personal configs, financial TSVs/CSVs, Improv `.ss9`/`.ods` workbooks, and progress reports live in `usr/inferno/` (gitignored). Use [scripts/vault.sh](scripts/vault.sh) with [`age`](https://github.com/FiloSottile/age) (`brew install age` / `pacman -S age` / `apt install age`) and a **private Git repository** to encrypt and sync your data across PCs in either **passphrase** or **`age` keyfile** mode:

```sh
# First PC (keyfile mode — store ~/.config/inferno64-vault/key.txt in your password manager)
./scripts/vault.sh keygen
./scripts/vault.sh init git@github.com:<you>/inferno64-vault.git --mode keyfile
./scripts/vault.sh push

# Or passphrase mode (no keyfile to manage; prompted by age -p)
./scripts/vault.sh init git@github.com:<you>/inferno64-vault.git --mode passphrase
./scripts/vault.sh push

# Second PC
git clone https://github.com/pkreyenhop/inferno64sdl.git && cd inferno64sdl
./build.sh --deps
./scripts/vault.sh init git@github.com:<you>/inferno64-vault.git
./scripts/vault.sh pull        # backs up local usr/inferno/ to /tmp first & validates via finance-init -c
./start-inferno.sh
```

Supports `./scripts/vault.sh status`, conflict protection (refuses to overwrite if another PC pushed newer data unless `--force`), `--include-media` (for `books/` and `zgames/`), and `--skip-session` (to keep separate `wmsession` layouts per PC).

### Packaging & Prebuilt Releases

Build a standalone macOS `Inferno64.app` bundle (with bundled `libSDL3` and clean `/usr/inferno/`):
```sh
./scripts/package-macos-app.sh
open dist/Inferno64.app
```
Pushing a `v*` tag triggers [.github/workflows/release.yml](.github/workflows/release.yml) (SHA-pinned Actions), which builds, runs `./test-all.sh`, and publishes macOS (`arm64` `.app`) and Linux (`amd64`) release tarballs with `SHA256SUMS` checksums to GitHub Releases.

---

## Key Paths

| Path | Description |
| :--- | :--- |
| `start-inferno.sh` | Startup script (defaults to native SDL3 fullscreen `wm/wm`, `-pimage=256m`, `--clean`, restart loop) |
| `build.sh`, `build-9front.rc`, `test-all.sh`, `.github/workflows/{c-cpp,release}.yml` | Automated build scripts for macOS/Linux/9front, unified `./test-all.sh` verification suite, CI, and tagged GitHub Releases |
| `scripts/vault.sh`, `SYNC.md`, `scripts/package-macos-app.sh` | `age`-encrypted multi-PC `usr/inferno/` vault sync ([SYNC.md](SYNC.md)) and standalone macOS `Inferno64.app` packager |
| `emu/port/win-sdl3.c` | Shared native SDL3 display, input, cursor, and clipboard backend (macOS & Linux) |
| `module/httpget.m`, `appl/lib/httpget.b`, `appl/cmd/hget.b` | Pure-Limbo HTTP/HTTPS client (`$Tls` + `Dial` + `gzip`, CRLF/header-injection checks, blocks HTTPS→HTTP downgrade & cross-origin credential leaks) and `hget` CLI |
| `appl/wm/wm.b`, `appl/lib/titlebar.b`, `appl/wm/toolbar.b` | Window manager (corner/edge resize, `+` maximize toggle, session persistence), dark title bars, and taskbar |
| `libtk/colrs.c`, `libtk/utils.c`, `libtk/scale.c` | Neutral Modern Light Tk theme, 1 px hairline reliefs, 18 pt default font, and slim sliders |
| `appl/charon/{gui,layout,http,github,wiki,lex,build,charon}.b` | Modernized Charon browser (Vera typography, Smart Omnibox, Reader Mode, native GitHub & Wikipedia renderers, HTML5 `#id` jumps, `Ctrl+F`, `/mnt/charon` 9P control) |
| `appl/wm/browser.b`, `Apps/!Files/` | NeXTSTEP Miller-columns Workspace Browser (`wm/browser`) with Shelf, Inspector, and live preview |
| `appl/wm/bsh.b`, `Apps/!Bsh/` | Native GUI shell (`wm/bsh`) with `Up`/`Down` history, child REPL history, and `Tab` completion |
| `appl/wm/led.b`, `Apps/!Led/` | Lightweight Zed-inspired Limbo IDE (`wm/led`) with syntax highlighting, file tree, and compiler |
| `appl/cmd/limborepl.b`, `Apps/!Repl/` | Interactive compiling Limbo REPL (`limborepl`) with friendly hints, `:fix`, `:last`, and redeclaration |
| `appl/cmd/forth.b`, `Apps/!Forth/` | Native 64-bit threaded Forth interpreter (`forth`) written in Limbo |
| `appl/cmd/lisp.b`, `Apps/!Lisp/` | Native Scheme-flavored Lisp interpreter (`lisp`) with closures, TCO, and macros |
| `appl/cmd/mira.b`, `Apps/!Mira/` | Native lazy functional Miranda interpreter (`mira`) with thunks, comprehensions, and pattern matching |
| `appl/wm/pdf.b`, `Apps/!Pdf/` | Xerox Cedar / Tioga document viewer (`wm/pdf`) for PDF, Markdown, TXT, Man pages, Limbo, and mkfiles |
| `appl/wm/launcher.b` | Omarchy-style keyboard App Starter (`Cmd+K` / `Ctrl+Space`) |
| `appl/improv/`, `Apps/!Improv/` | Modular multi-file Improv/Quantrix-style spreadsheet (`wm/improv`) with Scenarios, Compare Matrix, flat `.ss9`, and `/mnt/improv` 9P FS |
| `appl/wm/fire.b`, `Apps/!Fire/` | FIRE Scenario Explorer GUI driving `wm/improv` over 9P/Styx, synced with `/mnt/inflation`, serving `/mnt/fire` |
| `appl/wm/currency.b`, `Apps/!Currency/` | Configurable ECB FX tracker (`AUD/USD/EUR/CHF/GBP` vs `NZD`, `1W`–`All`) serving `/mnt/currency` |
| `appl/wm/vtstock.b`, `Apps/!VT/` | Vanguard VT live stock chart (`1D`–`All`) & fallback ECB FX daemon serving `/mnt/vt` |
| `appl/wm/inflation.b`, `Apps/!Inflation/` | NZ CPI annual (% YoY) tracker (OECD / Stats NZ, RBNZ 1%–3% band) feeding `wm/improv` & `wm/fire` via `/mnt/inflation` |
| `appl/wm/networth.b`, `Apps/!NetWorth/` | Net Worth tracker (8 asset/liability components, 7 milestones `1M NZD/AUD/USD/EUR/CHF/GBP` & `2M NZD`, `/mnt/currency` + `/mnt/property` sync, `/mnt/networth`) |
| `appl/wm/property.b`, `Apps/!Property/` | NZ Property Tracker (3-portal blend + ~20Y Homes.co.nz CV/Sales timeline, `1Y`–`All`) serving `/mnt/property` |
| `appl/wm/spend.b`, `lib/spend_rules.json`, `Apps/!Spend/` | Bank & CC CSV classifier with cross-file duplicate detection, 6 views (**Categories**, **Monthly**, **By Cat/Mo**, **Yearly**, **Transactions**, **Rules** editor), click-to-reclassify rule learning, `/mnt/spend` 9P FS, and Improv sync |
| `appl/wm/progress.b`, `Apps/!Progress/` | Financial Progress Reporter aggregating all 8 Finance 9P peers, 1M/12M nominal & Fisher real returns, Markdown reports (`-o`, `-m` monthly auto-report), and `/mnt/progress` |
| `appl/cmd/finance-init.b` | Finance Suite onboarding & diagnostics CLI (`finance-init [-c\|-f\|-t]`) scaffolding templates, validating configs, and probing 9P peers |
| `Apps/!Finance/`, `FINANCE_APPS.md`, `appl/lib/{fin9p,finui,spendrules}.b` | **Finance → Launch All** launcher, shared 9P/Styx, UI, and spending-rules libraries, and developer guide |
| `Limbo.md`, `LIMBO_STYLE_GUIDE.md`, `STYLE_GUIDE.md` | Limbo snags/gotchas guide, Limbo code style guide, and Neutral Modern Light UI/UX style guide |
| `appl/wm/pleasant.b`, `appl/cmd/pleasant.b`, `Apps/!Pleasant/` | NZ Weather Pleasantness GUI (`wm/pleasant`) and CLI (`pleasant`) across 17 NZ cities |
| `appl/wm/mandelbrot.b` | Interactive graphical Mandelbrot viewer |
| `appl/cmd/fib.b`, `appl/cmd/audiotest.b` | Fibonacci CLI and hosted audio output test |
| `lib/wmsetup`, `lib/wmapp` | Desktop startup, session restore (`/usr/inferno/lib/wmsession`), `!App` launcher, and Start menu |
