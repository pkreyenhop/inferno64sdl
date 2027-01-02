# Sample Applications in `inferno64sdl`

`inferno64sdl` ships with both **custom applications built for this fork** (the 9P/Styx Finance Suite, native Limbo developer tools, document/e-book readers, games, calculators, and graphical/CLI Limbo examples) and the full suite of **Inferno desktop applications** packaged as RISC OS-style `!App` bundles in `Apps/`.

---

## How to Launch Applications

1. **App Starter (`Cmd+K` / `Ctrl+Space`)**: Press **`Cmd+K`** (macOS) or **`Ctrl+Space`** (Linux/Omarchy) from anywhere in `wm` to open `wm/launcher`, type a prefix (e.g. `a` for `Acme`, `i` for `Improv`), and press `Enter` to launch immediately.
2. **Start Menu**: Click the **Inferno** button in the bottom-left taskbar.
3. **Workspace Browser (`Apps`)**: Click **Inferno → Apps** (opens `wm/browser /Apps`, the NeXTSTEP-style Miller-columns file manager) and double-click any `!App` folder.
4. **Inferno Shell**:
   - Launch a `!App` bundle (sets up `$approot`, `!Boot` namespace, and session tracking):
     ```sh
     wmapp /Apps/!Improv
     ```
   - Or run a command directly:
     ```sh
     wm/mandelbrot
     fib 20
     ```
5. **Session Persistence**: Any app launched from the Start menu, App Starter, or `wmapp` / `wmrun` is automatically saved to `/usr/inferno/lib/wmsession` and restored at its exact position and size across **Restart** and **Exit / reopen**.

---

## Custom `inferno64sdl` Applications

| App | Launch | Source | Description |
| :--- | :--- | :--- | :--- |
| **App Starter (`wm/launcher`)** | **`Cmd+K`** (macOS) / **`Ctrl+Space`** (Linux), or `wm/launcher` | `appl/wm/launcher.b` | Omarchy-style keyboard-first app launcher: dynamically discovers all apps from `/lib/wmsetup` and `/Apps/!*`, filters with prefix-first matching, auto-selects the top match (instant launch on `Enter`), and supports `Up`/`Down`/`Tab` navigation and `Esc` dismiss. |
| **Bsh (`wm/bsh`)** | Start → **Bsh**, `wmapp /Apps/!Bsh`, or `wm/bsh [-c cmd]` | `appl/wm/bsh.b` | Native GUI shell with persistent `Up`/`Down` command history (`/usr/inferno/lib/bsh_history`), dedicated per-child interactive history (e.g. for `limborepl`), `Tab` completion for commands & filenames, full line editing (`Ctrl+A/E/U/K/W/L/C/Q`, `Cmd/Alt+C/V`), and mouse-wheel scrollback. |
| **Workspace Browser (`wm/browser`)** | Start → **Files** / **Apps**, `wmapp /Apps/!Files [dir]`, or `wm/browser [dir]` | `appl/wm/browser.b` | NeXTSTEP Workspace Manager–inspired Miller-columns file manager with a top quick-jump Shelf (`/`, `Home`, `Apps`, `appl`, `mnt`, `doc`, `tmp`), side-by-side scrollable columns, right-hand Inspector with live text preview, smart file/`!App` launching, New Folder / Rename / Delete modals, Copy Path to `/dev/snarf`, and full keyboard navigation. |
| **Led (`wm/led`)** | Start → **Led**, `wmapp /Apps/!Led`, or `wm/led [file\|dir]` | `appl/wm/led.b` | Lightweight Zed-inspired Limbo IDE with directory tree sidebar, multi-tab editing, Limbo syntax highlighting, auto-indent, clipboard (`Cmd/Alt+C/V/X`), `Ctrl+Q` quit, and integrated `/dis/limbo.dis` compilation (`Ctrl+B`) with clickable error diagnostics. |
| **Limbo REPL (`limborepl`)** | Start → **Limbo REPL**, `wmapp /Apps/!Repl`, or `limborepl` | `appl/cmd/limborepl.b` | Interactive compiling Limbo REPL (launched in `bsh` for `Up`/`Down` history) with preloaded `sys`/`math`/`str`, auto-printed expressions, safe function/ADT/const redeclaration, line-accurate error hints, `:fix` (auto-apply or `:fix <n> <text>`), `:last` (single-line clipboard copy), `:use <mod>`, `:show`, and `:reset`. |
| **Forth (`forth`)** | Start → **Forth**, `wmapp /Apps/!Forth`, or `forth [-e code\|file.fs]` | `appl/cmd/forth.b` | Native 64-bit threaded Forth interpreter written in Limbo (launched in `bsh` for `Up`/`Down` history) with colon compiler (`:` / `;`), `IF/ELSE/THEN`, `BEGIN/UNTIL/WHILE/REPEAT`, `DO/LOOP/+LOOP`, `RECURSE`, `VARIABLE`/`CONSTANT`/`ALLOT`, `SEE`, `WORDS`, `INCLUDE`, and Inferno words (`MS`, `TIME`, `CAT`). |
| **Lisp (`lisp`)** | Start → **Lisp**, `wmapp /Apps/!Lisp`, or `lisp [-e expr\|file.scm]` | `appl/cmd/lisp.b` | Native Scheme-flavored Lisp interpreter written in Limbo (launched in `bsh` for `Up`/`Down` history) with lexical closures, tail-call optimization (TCO), `defmacro`, `let`/`let*`, `cond`, `map`/`filter`/`foldl`/`apply`, strings, math, and Inferno 9P file I/O (`read-file`, `write-file`, `load`). |
| **Miranda (`mira`)** | Start → **Miranda**, `wmapp /Apps/!Mira`, or `mira [-e expr\|file.m]` | `appl/cmd/mira.b` | Native lazy functional Miranda interpreter written in Limbo (launched in `bsh` for `Up`/`Down` history) with call-by-need thunks, infinite lists (`[1..]`), currying, pattern-matching & guarded equations (`, if` / `, otherwise`), list comprehensions, `where` clauses, and prelude (`map`, `filter`, `foldr`, `foldl`, `take`, `zip`). |
| **Document / PDF Viewer (`wm/pdf`)** | Start → **PDF**, `wmapp /Apps/!Pdf`, or `wm/pdf [file\|dir]` | `appl/wm/pdf.b` | Native pure-Limbo Xerox Cedar / Tioga-inspired document viewer supporting **PDF** (`FlateDecode` + 2D text/vector), **Markdown** (`.md`), **plain text** (`.txt`), **Inferno manual pages** (`/man/`), **Limbo** (`.b`/`.m`), and **`mkfile`s** (syntax highlighted), with quick-jump `/doc`, `/man`, `/appl`, `/` sidebar, Tioga left scrollbar, zoom/fit-to-width, and `-t` CLI self-test. |
| **EPUB Reader (`wm/epub`)** | Start → **EPUB**, `wmapp /Apps/!EPub`, or `wm/epub [book.epub]` | `appl/wm/epub.b` | Native pure-Limbo EPUB 2/3 e-book reader (`/dis/lib/zip.dis` + OPF/NCX/XHTML parser) with Paper/Sepia/Night themes, 4 font sizes (`12–18pt`), toggleable Chapters/Files/**Store** sidebar featuring a built-in **Standard Ebooks (`standardebooks.org`)** catalog, search (`/`), and one-click `.epub` downloader (saves to `/usr/inferno/books/` and opens immediately). |
| **Finance Suite Launcher** | Start → **Finance → Launch All**, or `wmapp /Apps/!Finance` | `Apps/!Finance/!Run` | Launches all 9 Finance 9P/Styx apps in staggered dependency order (`wm/improv`, `wm/currency`, `wm/vtstock`, `wm/property`, `wm/spend`, `wm/inflation`, `wm/networth`, `wm/fire`, `wm/progress`). See [FINANCE_APPS.md](FINANCE_APPS.md). |
| **Improv (`wm/improv`)** | Start → **Finance → Improv**, `wmapp /Apps/!Improv`, or `wm/improv [file.ss9\|file.ods\|file.csv]` | `appl/improv/` | Modular 6-file Lotus Improv / Quantrix-inspired spreadsheet with 35+ financial/lookup functions, `SCENARIOS` Dimension Tray & pill strip, bottom Formula & Override Inspector, side-by-side Comparison Matrix (`Delta`/`Values` toggle, `Pin KPI`, CSV export), auto-select-all on cell edit, `.ods`/`.csv` Import & Export, flat `.ss9` format, and a live **9P/Styx filesystem at `/mnt/improv`** (`19900–19909`, `-s` server, `-t` self-test). See [IMPROV.md](IMPROV.md). |
| **FIRE Scenario Explorer (`wm/fire`)** | Start → **Finance → FIRE**, `wmapp /Apps/!Fire`, or `wm/fire` | `appl/wm/fire.b` | Interactive Limbo/Tk client that drives `wm/improv` live over 9P/Styx (`/mnt/improv`), auto-syncs live NZ CPI from `/mnt/inflation` (`Sync CPI` button + `0.1%` Inflation slider), presets, live outcome readouts, and sensitivity sweeps (`$5k` spending steps). |
| **Currency Exchange (`wm/currency`)** | Start → **Finance → Currency**, `wmapp /Apps/!Currency`, or `wm/currency [BASE [T1,T2,...]]` | `appl/wm/currency.b`, `/lib/finance/currency.conf.example` | Configurable ECB FX tracker (defaults to `AUD`, `USD`, `EUR`, `CHF`, `GBP`/`UKP` against `NZD` via `/usr/inferno/lib/currency.conf`) with clickable pair cards, `1W`–`All` (`YTD`, `10Y`, `All` since 1999) historical charts, `/usr/inferno/lib/fx_rates.tsv` cache, and `/mnt/currency` 9P FS (`19980–19989`) feeding `wm/networth` and `wm/improv`. |
| **Vanguard VT (`wm/vtstock`)** | Start → **Finance → Vanguard VT**, `wmapp /Apps/!VT`, or `wm/vtstock` | `appl/wm/vtstock.b` | Live Vanguard Total World Stock ETF (`VT`) price chart (`1D`/`1W`/`1M`/`3M`/`6M`/`YTD`/`1Y`/`2Y`/`5Y`/`10Y`/`All`) via Yahoo Finance plus live ECB `NZD → AUD/USD/EUR/GBP/CHF` FX rates cached to `/usr/inferno/lib/fx_rates.tsv` and served over 9P at `/mnt/vt`. |
| **NZ Inflation (`wm/inflation`)** | Start → **Finance → NZ Inflation**, `wmapp /Apps/!Inflation`, or `wm/inflation` | `appl/wm/inflation.b` | Tracks official quarterly NZ CPI annual (% YoY) inflation from OECD / Stats NZ with an interactive chart (`2Y`–`All`) and shaded RBNZ 1%–3% target band, caches to `/usr/inferno/lib/nz_inflation.tsv`, serves `/mnt/inflation` (`19970–19979`), and syncs live rates into `wm/improv` and `wm/fire` over 9P. |
| **Net Worth Tracker (`wm/networth`)** | Start → **Finance → Net Worth**, `wmapp /Apps/!NetWorth`, or `wm/networth` | `appl/wm/networth.b` | Tracks 8 asset/liability components (including Savings Account and Credit Card, backward-compatible with legacy 6-account configs) in `/usr/inferno/lib/networth.tsv`, Investments vs Property split, and 7 milestones (`1M NZD`, `1M AUD`, `1M USD`, `1M EUR`, `2M NZD`, `1M CHF`, `1M GBP` showing NZD gap/surplus), syncing live FX rates from `/mnt/currency/rates` (fallback `/mnt/vt/rates`) and Home/Rental valuations from `/mnt/property/summary`, and serving `/mnt/networth`. |
| **Property Tracker (`wm/property`)** | Start → **Finance → Property**, `wmapp /Apps/!Property`, or `wm/property` | `appl/wm/property.b`, `/lib/finance/properties.tsv.example` | Live 3-portal valuation (`QV` + `Homes.co.nz` + `OneRoof`, weighted `0.40/0.35/0.25`) plus automatic ~20-year Council Valuation (CV) & Confirmed Sales timeline from Homes.co.nz, time-proportional `1Y`/`2Y`/`5Y`/`10Y`/`20Y`/`All` chart, per-property adjustments (`adj_pct`, `adj_fixed`), confidence bands, longitudinal history (`/usr/inferno/lib/property_history.tsv`), and `/mnt/property` 9P FS. |
| **Spending & Savings (`wm/spend`)** | Start → **Finance → Spending**, `wmapp /Apps/!Spend`, or `wm/spend` | `appl/wm/spend.b`, `/lib/spend_rules.json` | Auto-detects Bank (7-col) & Credit Card (8-col) CSV exports with cross-file duplicate detection, classifies transactions via JSON rules (`/usr/inferno/lib/spend_rules.json`) with click-to-reclassify rule learning, offers 6 views (**Categories**, **Monthly**, **By Cat/Mo** matrix, **Yearly**, **Transactions**, **Rules** editor with priority reorder & keyword removal), exposes `/mnt/spend` 9P FS (`monthly`, `monthly_by_cat`, `yearly`), and syncs two-way with `wm/improv`. |
| **Financial Progress (`wm/progress`)** | Start → **Finance → Progress**, `wmapp /Apps/!Progress`, or `wm/progress [-o [path.md]\|-m\|-t]` | `appl/wm/progress.b` | Aggregates all 8 Finance 9P peers (with offline `/usr/inferno/lib/*` TSV fallbacks), computes 1M and 12M nominal & Fisher inflation-adjusted (**real**) returns using live NZ CPI, displays Overview + Markdown Preview tabs, exports `/usr/inferno/reports/financial_progress_YYYY-MM.md` + `latest.md` (with `-m` monthly auto-report and one-click open in `wm/pdf`), and serves `/mnt/progress` (`19990–19999`). |
| **Finance Setup Wizard (`finance-init`)** | `finance-init [-c\|-f\|-t]` | `appl/cmd/finance-init.b` | Scaffolds missing `/usr/inferno/lib/*` Finance configs from `/lib/finance/*.example`, validates JSON/TSV/KV syntax, and probes live 9P connectivity across all 9 Finance peers (`/tmp/*.addr`). |
| **Hacker News (`wm/hn`)** | Start → **Hacker News**, `wmapp /Apps/!HN`, or `wm/hn` | `appl/wm/hn.b` | Native Limbo Hacker News browser, reader, and search app: browse Top/New/Ask/Show feeds, full-text Algolia search (`/`), nested comment threads with colored depth bars, built-in Article Reader mode, and one-click Open in Charon. |
| **Reddit (`wm/reddit`)** | Start → **Reddit**, `wmapp /Apps/!Reddit`, or `wm/reddit` | `appl/wm/reddit.b` | Native Limbo Reddit browser, reader, and search app via Reddit's official OAuth2 API (`oauth.reddit.com`, credentials in `/usr/inferno/lib/reddit_auth`): browse any `r/subreddit` (Hot/New/Top), full-text search (`/`), nested comment threads, built-in Article Reader, and Open in Charon. |
| **Mandelbrot (`wm/mandelbrot`)** | `wm/mandelbrot` | `appl/wm/mandelbrot.b` | Interactive graphical Mandelbrot fractal explorer with left-click zoom in, right-click zoom out, `+`/`-` iteration control, `r` reset, and live window resize. |
| **Game of Life (`wm/life`)** | Start → **Games → Life**, `wmapp /Apps/!Life`, or `wm/life` | `appl/wm/life.b` | Native Limbo Conway's Game of Life (B3/S23) with click-and-drag painting, cell age color shading, Play/Pause/Step, 4 speeds, zoom, toroidal wrap toggle, and classic presets (Gosper Glider Gun, R-Pentomino, Pulsar, Acorn, Spaceships, Diehard). |
| **Wordle (`wm/wordle`)** | Start → **Games → Wordle**, `wmapp /Apps/!Wordle`, or `wm/wordle` | `appl/wm/wordle.b` | Native Limbo Wordle with 6×5 grid, exact duplicate-letter scoring, clickable QWERTY keyboard, 8,500+ word dictionary (`/lib/wordle.words`), Daily & Random modes, optional Hard Mode, and session streak tracking. |
| **Redactle (`wm/redactle`)** | Start → **Games → Redactle**, `wmapp /Apps/!Redactle`, or `wm/redactle` | `appl/wm/redactle.b` | Native Limbo Redactle: fetches real Wikipedia articles, blacks out content words while leaving prepositions & punctuation visible; guess words (with plural/singular matching) to reveal occurrences & deduce the title, click bars for letter counts, Daily & Random puzzles. |
| **2048 (`wm/2048`)** | Start → **Games → 2048**, `wmapp /Apps/!2048`, or `wm/2048` | `appl/wm/2048.b` | Native Limbo 2048 sliding-tile puzzle with Arrow/WASD/HJKL and mouse-swipe controls, Undo stack, persistent Best Score (`/usr/inferno/lib/2048_best`), and endless Keep Going mode. |
| **Mahjong Solitaire (`wm/mahjong`)** | Start → **Games → Mahjong**, `wmapp /Apps/!Mahjong`, or `wm/mahjong` | `appl/wm/mahjong.b` | Native Limbo 144-tile 3D Mahjong Solitaire with classic Turtle, Pyramid, and Arena layouts, guaranteed solvable deals, beveled ivory tiles on jade felt, Hint (`H`), Undo (`U`), and Shuffle (`S`). |
| **Castlevania: Tower of Styx (`wm/castle`)** | Start → **Games → Castlevania**, `wmapp /Apps/!Castle`, or `wm/castle` | `appl/wm/castle.b` | Native Limbo Castlevania-inspired gothic action platformer with 3 scrolling stages, upgradeable Vampire Killer Whip (Leather → Chain → Morning Star), Sub-Weapons (Dagger, Axe, Holy Water), breakable torches, Zombies/Bats/Skeletons/Medusa Heads, and Count Dracula boss fight. |
| **Infocom Z-Machine (`wm/zmachine`)** | Start → **Games → Infocom**, `wmapp /Apps/!ZMachine`, or `wm/zmachine [story.z3\|.z5\|.z8]` | `appl/wm/zmachine.b` | Native pure-Limbo Infocom Z-Machine (v3/v4/v5/v8) interpreter supporting classic Infocom adventures (Zork, Hitchhiker's Guide, Planetfall, etc.) with status line, ZSCII + abbreviations, v3/v5 object trees, Save/Restore, Parchment & Amber CRT themes, Story Picker, built-in **`eblong.com/infocom/` `.z3` downloader** (saves to `/usr/inferno/zgames/` and launches immediately), and `/lib/zmachine/inferno_quest.z3`. |
| **HP-41CV (`wm/hp41cv`)** | Start → **Misc → HP-41CV**, `wmapp /Apps/!HP41CV`, or `wm/hp41cv` | `appl/wm/hp41cv.b` | Native Limbo HP-41CV RPN programmable scientific calculator with 4-level stack (`X/Y/Z/T`) + `LASTX`, 100 registers (`R00`–`R99`), gold SHIFT functions, `FIX`/`SCI`/`ENG`, `DEG`/`RAD`/`GRAD`, stats (`Σ+`/`MEAN`/`SDEV`), `XEQ`, and `PRGM` mode (`LBL`/`GTO`/`RTN`/conditionals, with built-in `C` & `H` demos). |
| **HP-12C (`wm/hp12c`)** | Start → **Misc → HP-12C**, `wmapp /Apps/!HP12C`, or `wm/hp12c` | `appl/wm/hp12c.b` | Native Limbo HP-12C Financial RPN calculator in the classic horizontal brushed-gold Voyager layout with gold `f` & blue `g` shifts, full TVM (`n`, `i`, `PV`, `PMT`, `FV`, `12×`, `12÷`, `BEG`/`END`, `AMORT`), cash flows (`CF0`/`CFj`/`Nj`/`NPV`/`IRR`), depreciation (`SL`/`SOYD`/`DB`), percentages (`%`, `Δ%`, `%T`), and Gregorian date math (`ΔDYS`, `DATE`). |
| **NZ Weather Pleasantness (`wm/pleasant` / `pleasant`)** | Start → **Misc → Weather**, `wmapp /Apps/!Pleasant`, or `pleasant [day\|month\|year\|winter]` | `appl/wm/pleasant.b`, `appl/cmd/pleasant.b` | Ranks 17 New Zealand cities by weather pleasantness using a single batch Open-Meteo API request (GUI for today's live ranking; CLI for `day`, `month`, `year`, and `winter` modes). |
| **HTTP/HTTPS Client (`hget`)** | `hget [-o file] <url>` | `appl/cmd/hget.b`, `appl/lib/httpget.b` | Pure-Limbo HTTP/HTTPS CLI & library (`$Tls` + `Dial` + `gzip` + redirect support) used across all network apps with zero `curl` dependency. |
| **Fibonacci (`fib`)** | `fib <n>` | `appl/cmd/fib.b` | Minimal CLI Limbo recursive Fibonacci benchmark/example (e.g. `fib 20`). |
| **Audio Test (`audiotest`)** | `audiotest` | `appl/cmd/audiotest.b` | Plays a two-second 400 Hz stereo PCM tone through the emulator audio device (`#A/audio`) to check hosted audio output. |

---

## Core Desktop & Productivity

All built-in `wm/*` applications below share the Neutral Modern Light UI theme (Vera fonts, light surfaces, 1 px borders).

| App | Bundle | Command | Description |
| :--- | :--- | :--- | :--- |
| **Shell** | `Apps/!Shell` | `wm/sh` | Interactive Inferno `sh` terminal with host clipboard (`Cmd/Alt+C` / `Cmd/Alt+V`) and automatic `/mnt/improv` mounting when Improv is running. |
| **Acme** | `Apps/!Acme` | `acme` | Plan 9 / Inferno programmer's editor & shell environment with mouse chording, host clipboard (`Cmd/Alt+C` / `Cmd/Alt+V`), and automatic `/mnt/improv` mounting. |
| **Edit** | `Apps/!Edit` | `wm/edit` | Lightweight GUI text editor. |
| **Vixen** | `Apps/!Vixen` | `wm/vixen` | Vi-style modal text editor inside `wm`. |
| **Charon** | `Apps/!Web` | `charon` | Native Limbo Web & Gemini browser with Neutral Modern Light UI, Bitstream Vera `12–20 pt` page fonts, TLS 1.3, Smart Omnibox (auto-HTTPS + DuckDuckGo Lite search), one-click **Reader Mode**, native **GitHub** & **Wikipedia** renderers, Bookmarks (`/usr/inferno/lib/bookmarks.html`), HTML5 `#id` section jumps, `Ctrl+F` find-in-page, hover URL preview, deferred off-screen image relayouts, and `/mnt/charon` 9P control (`19960–19969`, `/tmp/charon.addr`) reused by `wm/hn` and `wm/reddit`. |
| **Filer** | `Apps/!Filer` | `wm/dir` / `wm/filer` | Classic Inferno graphical file & directory browser with `!App` bundle launching. |
| **Manual** | `Apps/!Manual` | `wm/man` | Graphical Inferno manual page browser. |
| **Mail** | `Apps/!Mail` | `wm/readmail` | Inferno email reader. |
| **View** | `Apps/!View` | `wm/view` | Image viewer (`.bit`, PNG, JPEG, GIF). |
| **Pinboard** | *(desktop)* | `wm/pinboard` | RISC OS-style desktop backdrop & icon surface serving `/chan/pinboard`. |

---

## System & Development Tools

| App | Bundle | Command | Description |
| :--- | :--- | :--- | :--- |
| **Debugger** | `Apps/!Debugger` | `wm/deb` | Graphical Limbo / Dis source-level debugger. |
| **Dis Manager** | `Apps/!DisManager` | `wm/rt` | Runtime Dis module & compilation manager (JIT / interpreter toggle). |
| **Task Manager** | `Apps/!TaskManager` | `wm/task` | Live process monitor & killer for running Dis threads. |
| **Memory Monitor** | `Apps/!Memory` | `wm/memory` | Real-time visualization of Inferno memory pools (`main`, `heap`, `image`). |
| **Chars** | `Apps/!Chars` | `wm/unibrowse` | Unicode character & font glyph browser. |
| **About** | `Apps/!About` | `wm/about` | System information dialog. |

---

## Utilities & Graphics Demos

| App | Bundle | Command | Description |
| :--- | :--- | :--- | :--- |
| **Calculator** | `Apps/!Calc` | `wm/hp41cv` | Desktop calculator (launches HP-41CV RPN scientific calculator). |
| **Calendar** | `Apps/!Calendar` | `wm/calendar` | Monthly calendar & schedule viewer. |
| **Clock** | `Apps/!Clock` | `wm/clock` | Analog desktop clock. |
| **Date** | `Apps/!Date` | `wm/date` | Digital date & time display. |
| **Stopwatch** | `Apps/!Stopwatch` | `wm/stopwatch` | Lap timer / stopwatch. |
| **Coffee** | `Apps/!Coffee` | `wm/coffee` | Classic animated coffee cup demo. |
| **Colours** | `Apps/!Colours` | `wm/colors` | Interactive RGB / Inferno colour palette explorer. |
| **Keyboard** | `Apps/!Keyboard` | `wm/keyboard` | On-screen virtual keyboard. |
| **Pen** | `Apps/!Pen` | `wm/pen` | Freehand drawing / scribble pad. |
| **Polyhedra** | `Apps/!Polyhedra` | `wm/polyhedra` | Interactive 3D rotating polyhedra viewer. |
| **Collide** | `Apps/!Collide` | `wm/collide` | 2D elastic particle collision physics demo. |
| **Mandelbrot (Classic)** | `Apps/!Mandelbrot` | `wm/mand` | Classic Inferno Mandelbrot fractal viewer. |

---

## Games

| App | Bundle | Command | Description |
| :--- | :--- | :--- | :--- |
| **Go (Weiqi/Baduk)** | `Apps/!Go` | `wm/go` | Native Limbo Go game (`appl/wm/go.b`) with 9×9, 13×13, and 19×19 boards, full rules (capture, suicide, Ko), Chinese area scoring (6.5 komi) with territory overlay, Undo, and heuristic AI / 2-Player modes. |
| **Tetris** | `Apps/!Tetris` | `wm/tetris` | Classic falling-blocks puzzle game. |
| **Snake** | `Apps/!Snake` | `wm/snake` | Classic arcade snake game. |
| **Mines** | `Apps/!Mines` | `wm/sweeper` | Minesweeper puzzle game. |
| **Reversi** | `Apps/!Reversi` | `wm/reversi` | Reversi / Othello board game. |
| **Connect 4** | `Apps/!Connect4` | `wm/c4` | Four-in-a-row strategy game. |
| **Bounce** | `Apps/!Bounce` | `wm/bounce` | Bouncing ball physics toy. |

---

## Structure of a `!App` Bundle

Each directory under `Apps/!<Name>/` follows the RISC OS application-folder convention invoked by `/lib/wmapp`:

```text
Apps/!MyApp/
├── !Boot                 # Optional Inferno namespace rules (nsbuild)
├── !Run                  # Executable #!/dis/sh.dis launch script
└── icons/
    ├── !MyApp.bit        # 28×28 icon bitmap
    └── !MyApp.mask       # 28×28 1-bit transparency mask
```
