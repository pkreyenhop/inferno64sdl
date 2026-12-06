# `ScenarioSheet` — Lotus Improv / Quantrix-Inspired Multi-Dimensional Spreadsheet

`ScenarioSheet` (`wm/scenariosheet`, source in [`appl/scenariosheet/`](appl/scenariosheet/)) is a multi-file native Limbo spreadsheet for **inferno64sdl** designed around a first-class **Scenario dimension**:

- **Shared Formulas, Sparse Overlays**: `Base` (Scenario 0) holds the canonical workbook structure and formulas. Each additional scenario (`Sell WLG First`, `Sell Dunedin First`, `Invest +1 Yr`, `Stop Earning Now`, …) stores only sparse input overrides. Editing a formula (`=...`) updates Base for all scenarios; editing a value inside a scenario overrides only that scenario.
- **Improv / Quantrix UI**:
  - **Dimension Tray & Scenario Pill Strip** right below the toolbar (`SCENARIOS` category tile + clickable scenario pills + `+ New`, `Clone`, `Manage`, `Compare`).
  - **Bottom Split Formula & Override Inspector** showing the active cell's shared formula (and Base value if overridden) alongside clickable chips for every override in the active scenario.
  - **Side-by-Side Quantrix Comparison Matrix** (`Compare`) evaluating all scenarios in one pass (`INPUTS (SCENARIO OVERRIDES)` + `KEY OUTPUTS & NAMED RANGES`) with blue diff highlighting.
- **ODS / CSV Import & Export + Flat `.ss9` Internal Format**: Import existing `.ods` (100% compatible with OpenFormula multi-sheet workbooks) or `.csv` files, build scenarios on top, and save/load in a diff-friendly flat tab-separated `.ss9` format (compatible with `.s9`).
- **Live Styx/9P Filesystem (`/mnt/scenariosheet`)**: Exposes `ctl`, `scenarios`, `event`, `index`, `apply`, `names/*`, and `sheets/*` locally and over loopback TCP (`/tmp/scenariosheet.addr`, ports `19910–19919`).

## Module Architecture (`appl/scenariosheet/`)

| File | Responsibility |
| :--- | :--- |
| `model.m` / `model.b` | Core ADTs (`Book`, `Sheet`, `Cell`, `Scenario`, `CellOverride`, `CmpRow`), coordinate/string helpers, Vera glyph sanitizer, formatting, and sparse Scenario overlay engine |
| `formula.m` / `formula.b` | OpenFormula / Excel recursive-descent evaluator (20+ functions), memoized `recalc()`, scenario switching, and multi-scenario `build_compare_matrix()` |
| `io.m` / `io.b` | Flat `.ss9`/`.s9` reader/writer, `.ods` ZIP/XML importer & ODF 1.2 exporter, `.csv` importer & exporter |
| `styxfs.m` / `styxfs.b` | Live 9P/Styx filesystem (`/mnt/scenariosheet`), dedicated `ev_loop`, loopback TCP listener, and `ctl` scenario commands |
| `ui.m` / `ui.b` | Neutral Modern Light Improv/Quantrix GUI renderer (Toolbar, Dimension Tray, Formula Bar, Grid, Formula/Override Inspector, Comparison Matrix, Modals) |
| `main.b` | Entry point (`/dis/wm/scenariosheet.dis`), CLI flags (`-t`, `-s`, `-m`), self-test suite, and `wmclient` event loop |
| `mkfile` | Inferno `mk` build file |

## Building & Self-Testing

```sh
mkdir -p dis/scenariosheet
for m in model formula io styxfs ui; do
  ./MacOSX/arm64/bin/limbo -I module -I appl/scenariosheet -g -o dis/scenariosheet/$m.dis appl/scenariosheet/$m.b
done
./MacOSX/arm64/bin/limbo -I module -I appl/scenariosheet -g -o dis/wm/scenariosheet.dis appl/scenariosheet/main.b
cp dis/wm/scenariosheet.dis dis/scenariosheet/main.dis
```

Run the self-test:
```sh
./MacOSX/arm64/bin/emu -r. -g800x600 /dis/sh.dis -c 'wm/scenariosheet -t; echo halt > /dev/sysctl'
```
