# `Improv` — Lotus Improv / Quantrix-Inspired Multi-Dimensional Spreadsheet

`Improv` (`wm/improv`, source in [`appl/improv/`](appl/improv/)) is a multi-file native Limbo spreadsheet for **inferno64sdl** designed around a first-class **Scenario dimension**:

- **Shared Formulas, Sparse Overlays**: `Base` (Scenario 0) holds the canonical workbook structure and formulas. Each additional scenario (`Sell WLG First`, `Sell Dunedin First`, `Invest +1 Yr`, `Stop Earning Now`, …) stores only sparse input overrides. Editing a formula (`=...`) updates Base for all scenarios; editing a value inside a scenario overrides only that scenario.
- **Improv / Quantrix UI**:
  - **Dimension Tray & Scenario Pill Strip** right below the toolbar (`SCENARIOS` category tile + clickable scenario pills + `+ New`, `Clone`, `Manage`, `Compare`).
  - **Bottom Split Formula & Override Inspector** showing the active cell's shared formula (and Base value if overridden) alongside clickable chips for every override in the active scenario.
  - **Side-by-Side Quantrix Comparison Matrix** (`Compare`) evaluating all scenarios in one pass (`INPUTS (SCENARIO OVERRIDES)` + `KEY OUTPUTS, PINNED & NAMED RANGES`) with blue diff highlighting, **`Delta` / `Values` toggle** (`Δ vs Base` with `%Δ` / `pp`), **Pin KPI** (`Ctrl+K` or `Pin KPI` button), **Compare CSV export** (`CSV` button), horizontal column scrolling (`Left`/`Right`), and click-row-to-jump.
- **Financial & Modeling Engine**:
  - 35+ OpenFormula / Excel functions: `SUM`, `AVERAGE`, `MIN`, `MAX`, `COUNT`, `COUNTA`, `SUMIF`, `COUNTIF`, `ABS`, `ROUND`, `SQRT`, `LN`, `EXP`, `LOG`, `INT`, `FLOOR`, `CEILING`, `MOD`, `IF`, `IFNA`, `IFERROR`, `AND`, `OR`, `NOT`, `ISBLANK`, `TRUE`, `FALSE`, `MATCH` (types `1`/`0`/`-1`), `INDEX`, `VLOOKUP`, `HLOOKUP`, `PMT`, `FV`, `PV`, `NPV`, `IRR`, `NPER`, `RATE`.
  - Strict error propagation (`#DIV/0!`, `#VALUE!`, `#NUM!`, `#REF!`, `#NAME?`, `#N/A`), Excel-style cross-sheet references (`Sheet2!A1`, `'Cash Flow'!A1:A10`), multi-cell Named Ranges, scenario-scoped Undo/Redo (`Ctrl+Z`/`Ctrl+Y`), unsaved-changes guard (`*` indicator + confirmation prompt), and automatic reopening of the last loaded/saved file (`/usr/inferno/.improv.last`).
  - Modeling shortcuts: `F2` / `Enter` / formula-bar click (edit with whole cell value auto-selected in blue so typing overwrites immediately; `Left`/`Right`/`Home`/`End` deselects for character editing; `Ctrl+A` selects all; `Ctrl+U` clears), `Ctrl+S` (quick save), `Ctrl+K` (Pin KPI), `Ctrl+D` (Fill Down with formula shifting), `Ctrl+E` (Fill Right), `Ctrl+L` (Insert Row), `Ctrl+W` (Delete Row), `Ctrl+N` (Define Name), `Ctrl+P` (Scenario Manager), `Ctrl+]` (next scenario), `Ctrl+R` (revert override to Base).
- **ODS / CSV Import & Export + Flat `.ss9` Internal Format**: Import existing `.ods` (100% compatible with OpenFormula multi-sheet workbooks) or `.csv` files, build scenarios on top, and save/load in a diff-friendly flat tab-separated `.ss9` format (compatible with `.s9`).
- **Live Styx/9P Filesystem (`/mnt/improv`) & `Sync 9P`**: Exposes `ctl`, `scenarios`, `event`, `index`, `apply`, `names/*`, and `sheets/*` locally and over loopback TCP (`/tmp/improv.addr`, ports `19900–19909`), and syncs live data from `/mnt/networth`, `/mnt/property`, `/mnt/spend`, `/mnt/inflation`, and `/mnt/currency` via `/usr/inferno/lib/improv_sync.tsv`.

## Module Architecture (`appl/improv/`)

| File | Responsibility |
| :--- | :--- |
| `model.m` / `model.b` | Core ADTs (`Book`, `Sheet`, `Cell`, `Scenario`, `CellOverride`, `CmpRow`), coordinate/string helpers, Vera glyph sanitizer, formatting, and sparse Scenario overlay engine |
| `formula.m` / `formula.b` | OpenFormula / Excel recursive-descent evaluator (35+ financial/math/lookup functions), memoized `recalc()`, scenario switching, and multi-scenario `build_compare_matrix()` |
| `io.m` / `io.b` | Flat `.ss9`/`.s9` reader/writer (including pinned KPIs & multi-cell named ranges), `.ods` ZIP/XML importer & ODF 1.2 exporter, `.csv` & Compare Matrix CSV exporter |
| `styxfs.m` / `styxfs.b` | Live 9P/Styx filesystem (`/mnt/improv`), dedicated `ev_loop`, loopback TCP listener (`19900–19909`), `ctl` scenario commands, and config-driven `Sync 9P` worker |
| `ui.m` / `ui.b` | Neutral Modern Light Improv/Quantrix GUI renderer (Toolbar, Dimension Tray, Formula Bar, Grid, Formula/Override Inspector, Comparison Matrix, Modals) |
| `main.b` | Entry point (`/dis/wm/improv.dis`), CLI flags (`-t`, `-s`, `-m`), self-test suite, and `wmclient` event loop |
| `mkfile` | Inferno `mk` build file |

## Building & Self-Testing

```sh
mkdir -p dis/improv
for m in model formula io styxfs ui; do
  ./MacOSX/arm64/bin/limbo -I module -I appl/improv -g -o dis/improv/$m.dis appl/improv/$m.b
done
./MacOSX/arm64/bin/limbo -I module -I appl/improv -g -o dis/wm/improv.dis appl/improv/main.b
cp dis/wm/improv.dis dis/improv/main.dis
```

Run the self-test:
```sh
./MacOSX/arm64/bin/emu -r. -g800x600 /dis/sh.dis -c 'wm/improv -t; echo halt > /dev/sysctl'
```

## Practical Scenario Walkthrough (House Sales, Salaries & FIRE Timing)

1. **Import your base model**: Click **Import** and select your `.ods` workbook (loaded as **Base**, Scenario 0).
2. **Create scenarios**: Click **`+ New`** (from Base) or **`Clone`** (from the active scenario) on the `SCENARIOS` strip and name them, e.g.:
   - `Sell WLG @ 850k`
   - `Sell WLG @ 780k`
   - `Sell Dunedin First`
   - `Work +1 Yr`
   - `Stop Earning Now`
3. **Override inputs per scenario**:
   - **Different house sale prices or timing**: edit the sale proceeds cell in the target year (and set the original year's sale cell to `0` if moving the sale).
   - **Different salaries or stopping work**: enter revised salary values or `0` starting in the year earned income stops.
   - **Formula vs. value edits**: typing a constant value (e.g. `0`, `850000`, `110000`) while inside a scenario records a **sparse override** for that scenario only—even if Base has a formula in that cell—leaving Base and all other scenarios untouched. Typing a formula (`=...`) updates the **shared Base formula** across all scenarios.
   - Overridden cells are highlighted in amber with a top-right corner marker and listed as clickable chips in the bottom **Active Overrides** inspector. Press `Ctrl+R` to revert any selected cell(s) back to Base.
4. **Compare side by side**: Click **`Compare`** to evaluate every scenario in one pass and view all overridden inputs (house prices, salaries, etc.) alongside all Quick Look Outputs & Named Ranges with blue diff highlighting. Click any scenario column header to activate it and return to the grid.
5. **Save & script via 9P**: Click **Save** to persist Base + all scenarios in one flat `.ss9` file, or drive scenarios from the shell via `/mnt/improv`:
   ```sh
   cat /mnt/improv/scenarios
   echo 'newscenario Sell WLG @ 850k' > /mnt/improv/ctl
   echo 95000 > /mnt/improv/names/annual_spend
   echo 'scenario 0' > /mnt/improv/ctl
   ```
