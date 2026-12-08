# `inferno64sdl` UI Style & Usability Guide

A design system and usability standard for building native Limbo GUI applications (`appl/wm/*.b`) in **`inferno64sdl`**. Every Finance app (`wm/improv`, `wm/vtstock`, `wm/property`, `wm/networth`, `wm/spend`, `wm/fire`), Workspace Browser (`wm/browser`), Reader (`wm/hn`, `wm/reddit`, `wm/pdf`, `wm/epub`), and Dev Tool (`wm/bsh`, `wm/led`) follows these visual tokens and interaction patterns so the entire desktop looks and behaves like one cohesive OS.

---

## 1. Design Philosophy — *Neutral Modern Light*

- **Content first, quiet chrome**: Use pure white (`#ffffff`) for primary reading, tables, and charts; reserve soft zinc/slate greys (`#f8fafc`, `#f4f4f5`, `#f1f5f9`) for headers, toolbars, and status bars.
- **Flat 1 px geometry**: Avoid 3D bevels, heavy drop shadows, and saturated backgrounds. Separate regions with crisp 1 px hairline borders (`#d4d4d8`) and subtle row hairlines (`#e4e4e7`).
- **One primary accent**: Use **Blue (`#2563eb`)** with its soft tint (`#dbeafe`) for primary actions, active tabs, selected items, and focus rings.
- **Semantic color with restraint**: Use Green, Amber, Red, and Purple strictly to communicate meaning (gains/live, cached/warnings, losses/destructive actions, categories/secondary series)—never for decoration.
- **Instant feedback, zero stalls**: Paint cached or initial state on frame 1; fetch network or 9P peer data asynchronously with a clear inline status pill (`Fetching...`, `cached`, `synced`).

---

## 2. Choosing Your UI Stack (`Draw` vs `Tk`)

| Stack | When to Use | Reference Apps |
| :--- | :--- | :--- |
| **Custom `Draw` (`wmclient` + off-screen `bufimg`)** | Dashboards, tables, charts, split-panes, Miller columns, readers, editors, games—anything needing crisp custom typography, smooth scrolling, or dense layouts. | `wm/spend`, `wm/property`, `wm/networth`, `wm/vtstock`, `wm/improv`, `wm/browser`, `wm/hn`, `wm/led` |
| **`Tk` Widgets (`tkclient` + `tk`)** | Compact control panels, forms, sliders, dialogs, and small desktop utilities. | `wm/fire`, `wm/calendar`, `wm/about` |

### Window Chrome & Initial Sizing
- Always use `Wmclient->Appl` (provides titlebar, minimize `-`, maximize `+`, close `x`, and direct corner/edge resize).
- Size the default window comfortably for 1440p/1080p screens while clamping to `display.image.r`:
  - **Dashboards / Split-pane / Tables**: `960–1120 × 640–720` (clamped with `ww = min(default_w, sr.dx() - 80)`, `wh = min(default_h, sr.dy() - 100)`).
  - **Compact tools / Control panels**: `480–640 × 440–580`.
- Window title format: `App Name — Context` (e.g. `Spending & Savings Classifier — /mnt/spend`, `Workspace Browser — /appl/wm`).

---

## 3. Color Palette

All custom `Draw` apps should copy these standard `con int` RGBA tokens (Tailwind Zinc/Slate + Blue/Green/Amber/Red/Purple):

```limbo
# Surfaces & Borders
C_BG:       con int 16rFFFFFFFF;  # #ffffff  Main content canvas
C_HEROBG:   con int 16rF8FAFCFF;  # #f8fafc  Hero / top summary band
C_BARBG:    con int 16rF4F4F5FF;  # #f4f4f5  Toolbars, shelves, status bar
C_HDRBG:    con int 16rF1F5F9FF;  # #f1f5f9  Table column headers
C_ALTROW:   con int 16rFAFAFAFF;  # #fafafa  Alternating table/list rows
C_BORDER:   con int 16rD4D4D8FF;  # #d4d4d8  1 px structural borders & dividers
C_GRID:     con int 16rE4E4E7FF;  # #e4e4e7  Subtle row/chart gridlines & tracks

# Typography
C_INK:      con int 16r09090BFF;  # #09090b  Primary headings, KPIs, emphasis
C_BODY:     con int 16r27272AFF;  # #27272a  Primary body text & table values
C_MUTED:    con int 16r71717AFF;  # #71717a  Secondary labels, metadata, hints

# Primary Accent & Selection
C_BLUE:     con int 16r2563EBFF;  # #2563eb  Primary buttons, active border/fill, links
C_BLUEBG:   con int 16rDBEAFEFF;  # #dbeafe  Selected row / active pill background
C_ANCBG:    con int 16rE4E4E7FF;  # #e4e4e7  Inactive/ancestor selection highlight

# Semantic Status & Data Series
C_GREEN:    con int 16r15803DFF;  # #15803d  Positive delta, live, savings, achieved
C_GREENBG:  con int 16rDCFCE7FF;  # #dcfce7  Positive pill/badge fill
C_AMBER:    con int 16rB45309FF;  # #b45309  Cached, caution, folders/warnings
C_AMBERBG:  con int 16rFEF3C7FF;  # #fef3c7  Caution/cached badge fill
C_RED:      con int 16rDC2626FF;  # #dc2626  Negative delta, errors, destructive actions
C_REDBG:    con int 16rFEE2E2FF;  # #fee2e2  Error/destructive badge fill
C_PURPLE:   con int 16r7C3AEDFF;  # #7c3aed  Secondary accent / media / 3rd series
C_PURPLEBG: con int 16rEDE9FEFF;  # #ede9fe  Purple badge fill
C_TEAL:     con int 16r0D9488FF;  # #0d9488  4th chart series / secondary highlight

# Charts & Overlays
C_BANDFIL:  con int 16rE0F2FEFF;  # #e0f2fe  Confidence band / area fill
C_CROSS:    con int 16r94A3B8FF;  # #94a3b8  Chart hover crosshair
C_TIPBG:    con int 16r18181BFF;  # #18181b  Dark hover tooltip background (white text)
```

> **Window Manager & Tk Parity (`libtk/colrs.c`, `appl/lib/titlebar.b`):**
> Focused titlebars use `#27272a`, unfocused titlebars use `#52525b`, Tk default chrome is `#f4f4f5`, Tk foreground is `#09090b`, and Tk selection/accent is `#2563eb`. Matching these tokens keeps `Draw` and `Tk` apps visually seamless side by side.

---

## 4. Typography (Bitstream Vera)

Never hardcode bitmap `pelm` fonts as primary UI fonts; always load **Bitstream Vera** with a safe fallback helper:

```limbo
load_font(path: string): ref Font
{
    f := Font.open(display, path);
    if(f == nil)
        f = Font.open(display, "/fonts/pelm/unicode.8.font");
    return f;
}
```

### Standard Type Scale
| Role | Variable | Font Path | Usage |
| :--- | :--- | :--- | :--- |
| **Hero KPI** | `f_price` | `/fonts/vera/verabd/verabd.24.font` | Primary headline number (e.g. Net Worth, ETF price, Annual Spend) |
| **App / Card Title** | `f_big` | `/fonts/vera/verabd/verabd.18.font` | Top-bar title, large KPIs, modal titles |
| **Section Header** | `f_title` | `/fonts/vera/verabd/verabd.16.font` | Card headers, pane titles, article headings |
| **Primary UI Bold** | `f_uibd` | `/fonts/vera/verabd/verabd.14.font` | Buttons, active tabs, selected rows, table totals |
| **Primary UI Body** | `f_ui` | `/fonts/vera/vera/vera.14.font` | List rows, table cells, labels, form inputs |
| **Compact Bold** | `f_smbd` | `/fonts/vera/verabd/verabd.12.font` | Table column headers, badges, chevrons, axis labels |
| **Compact / Meta** | `f_sm` | `/fonts/vera/vera/vera.12.font` | Status bar, subtitles, timestamps, key hints |
| **Monospace** | `f_mono` | `/fonts/vera/veramono/veramono.12.font` | File paths, code previews, 9P endpoints, numeric IDs |

*(For dense full-screen reading or terminals like `wm/improv`, `wm/bsh`, `wm/led`, use `16–18 pt` Vera / Vera Mono.)*

---

## 5. Standard Window Anatomy & Spatial Grid

Structure custom `Draw` apps into **four predictable vertical bands** separated by 1 px `C_BORDER` dividers:

```text
+----------------------------------------------------------------------+
| HERO / HEADER BAR (HERO_H = 68..78, C_HEROBG #f8fafc)                |
|  Title / Primary KPI + Status Pill          [Secondary] [Primary]    |
|  Subtitle / period / summary metadata                                |
+----------------------------------------------------------------------+
| SUB-BAR / TABS / PATH (TBAR_H = 34..38, C_BARBG #f4f4f5 or C_BG)     |
|  [Active Tab] [Tab 2] [Filter]            Right-aligned helper hint  |
+----------------------------------------------------------------------+
|                                                                      |
| MAIN CONTENT AREA (C_BG #ffffff)                                     |
|  • Cards (10–14 px gutter, 1 px C_BORDER, 2 px C_BLUE when selected) |
|  • Tables (HDR_H = 26..28, ROW_H = 26..28, C_ALTROW striping)        |
|  • Charts (C_GRID gridlines, C_BANDFIL fills, C_TIPBG tooltips)      |
|  • Split Panes / Miller Columns (1 px C_BORDER vertical dividers)    |
|                                                                      |
+----------------------------------------------------------------------+
| STATUS BAR (STAT_H = 26..28, C_BARBG #f4f4f5, 1 px top C_BORDER)     |
|  /mnt/app · status · item count        R: Refresh  /: Filter  Q: Quit|
+----------------------------------------------------------------------+
```

### Standard Metrics
- **Outer padding**: `12–16 px` horizontal, `10–12 px` vertical.
- **Header / Hero bar**: `HERO_H = 68–78 px` (or `40–44 px` for compact toolbar-only apps like `wm/improv`).
- **Tab / Sub-toolbar**: `TBAR_H = 34–38 px`.
- **Table header**: `HDR_H = 26–28 px`.
- **List / Table row**: `ROW_H = 26–28 px` (always vertically center text with `ty := ry0 + (ROW_H - f.height) / 2`).
- **Status bar**: `STAT_H = 26–28 px`.
- **Scrollbar width**: `SB_W = 8–10 px`.
- **Button dimensions**: height `26–28 px`, horizontal padding `10–12 px` on each side of `font.width(label)`, `8 px` gap between sibling buttons.

---

## 6. Component Recipes

### Buttons
Draw buttons with crisp 1 px borders (`draw_rect_border`) and store their `Rect` in a global or list during `redraw()` so hit-testing never drifts out of sync with layout:
- **Primary action** (1 per toolbar, e.g. `+ Load CSV`, `Sync 9P`, `Save`): Fill `C_BLUE`, border `C_BLUE`, text `C_BG` (`f_uibd`).
- **Secondary action** (e.g. `Refresh`, `Clear`, `Edit`, `Adjust`): Fill `C_BG`, border `C_BORDER`, text `C_INK` (`f_uibd` or `f_smbd`).
- **Toggled / Active pill** (e.g. active timeframe `1Y`, active tab `Categories`): Fill `C_BLUEBG`, border `C_BLUE`, text `C_BLUE` (`f_uibd`).
- **Destructive action** (e.g. `Delete`): Fill `C_REDBG`, border `C_RED`, text `C_RED` (`f_uibd`).
- **Busy state**: Swap label to `"Fetching..."` / `"Syncing..."` with `C_BLUEBG` fill and `C_BLUE` text so the user knows work is in flight.

### Status Badges / Pills
Small inline indicators (`18–20 px` tall, `6 px` horizontal padding, `f_smbd`):
- `live` / `synced` / `ACHIEVED`: `C_GREENBG` fill + `C_GREEN` text.
- `cached` / `offline`: `C_AMBERBG` fill + `C_AMBER` text.
- `error` / `stale`: `C_REDBG` fill + `C_RED` text.

### Tables & Lists
- **Header row**: `C_HDRBG` fill, 1 px bottom `C_BORDER`, `f_smbd` in `C_MUTED` or `C_BODY`.
- **Zebra striping**: Odd rows `C_ALTROW` (`#fafafa`), even rows `C_BG` (`#ffffff`), 1 px bottom `C_GRID`.
- **Selection**:
  - Active/focused list row: `C_BLUEBG` fill + `C_INK` text (or `C_BLUE` fill + `C_BG` text in multi-column browsers where ancestor columns use `C_ANCBG`).
- **Alignment**: Left-align text/categories/dates; **right-align all numbers, currency, and percentages** (`x_right - f.width(s)`). Format large whole numbers with thousands separators (`$1,267,813`).
- **Truncation**: Always clip long strings to column width with `fit_text(f, s, maxw)` appending `"..."` so text never bleeds into adjacent columns.

### Scrollbars
- Width `8–10 px` along the right edge of the scrollable region.
- Track: `C_BARBG` (`#f4f4f5`) with 1 px left `C_GRID` divider.
- Thumb: `C_BORDER` (`#d4d4d8`) inset by `1–2 px`, minimum thumb height `24 px`.
- Hide or render as quiet track when `content_h <= viewport_h`.
- Mouse wheel scrolls `3 * ROW_H` per notch and **coalesces** consecutive wheel events before redrawing.

### Charts & Data Visualizations
- Subtle horizontal gridlines (`C_GRID`), muted axis labels (`f_sm`, `C_MUTED`) formatted cleanly (`$1.2M`, `$850K`).
- Primary series: 2 px line in `C_BLUE` (or `C_GREEN` for positive ETF performance, `C_RED` for negative).
- Confidence/range bands: `C_BANDFIL` (`#e0f2fe`) drawn underneath series lines.
- Interactive hover: 1 px vertical `C_CROSS` crosshair + compact `C_TIPBG` (`#18181b`) tooltip with white `f_sm` text, clamped inside the chart bounds so it never clips off-edge.

### Modals & Inline Prompts
- Never shell out or block the `alt` loop for user input.
- Draw a centered modal card (`380–460 px` wide) over the canvas with `C_BG` fill, 2 px `C_BLUE` border, `f_big` title, 1 px bordered input box with visible cursor, and explicit `Cancel (Esc)` / `OK (Enter)` buttons.
- While a modal is open, route all keyboard and pointer events exclusively to the modal until `Enter` or `Esc` closes it.

---

## 7. Interaction & Usability Standards

### Standard Keyboard Shortcuts
Every `wm` app should support the applicable subset of these bindings and display the 3–5 most useful ones on the right side of the status bar:

| Key | Standard Action |
| :--- | :--- |
| `q` / `Q` / `Ctrl+Q` | Cleanly shut down 9P/timers, call `win.wmctl("exit")`, and exit (when not typing in a text input) |
| `r` / `R` | Refresh / re-fetch data or re-read directory |
| `Up` / `Down` (and `k` / `j`) | Move selection or scroll up/down one row |
| `Left` / `Right` (and `h` / `l`) | Switch column/tab/pane or navigate parent/child |
| `PgUp` / `PgDn` | Scroll one page |
| `Home` / `End` | Jump to top / bottom |
| `Enter` | Open selected item, drill down, or commit edit |
| `Esc` | Cancel modal, clear search/filter, or exit edit mode |
| `/` | Focus search or filter bar (where applicable) |
| `Cmd+C` / `Alt+C` & `Cmd+V` / `Alt+V` | Copy / paste via `/dev/snarf` |

### Mouse & Trackpad Conventions
- **Button 1 (Left click)**: Select row/card/tab, activate button, or focus input.
- **Double-click** (`now - last_click_ms < 400` on same item): Open file, launch `!App`, or drill into detail view.
- **Wheel up/down** (`p.buttons & 8` / `p.buttons & 16`): Smoothly scroll whichever pane/column the cursor is hovering over (not just the focused pane).
- **Hover (`p.buttons == 0`)**: Update chart crosshairs/tooltips cleanly without stealing focus.

### Tk Widget App Conventions (`tkclient`)
When building a Tk-based app (like `wm/fire`):
- Rely on `libtk/colrs.c` defaults (`#f4f4f5` chrome, `#09090b` text, `#2563eb` accent) and explicitly style content frames/canvases `-bg #ffffff`.
- Use `-font /fonts/vera/vera/vera.14.font` for controls/labels and `verabd.14.font` / `verabd.16.font` for section headers.
- Prefer `-bd 1 -relief raised` (buttons) / `-bd 1 -relief groove` (cards) / `-relief flat` (labels) — Inferno Tk does **not** support `-relief solid`, and `libtk` already renders `-bd 1` as crisp 1 px hairline borders.
- Add `4–8 px` `-padx`/`-pady` breathing room around packed widgets and frames.

---

## 8. Pre-Ship UI & Runtime Checklist

Before adding a new `wm` app to `lib/wmsetup` and `Apps/`:

1. **Isolation**: Calls `sys->pctl(Sys->NEWPGRP | Sys->FORKNS, nil)` (or `NEWPGRP`) at the start of `init()`.
2. **Clean Exit**: Calls `win.wmctl("exit")` on `x`, `q`/`Ctrl+Q`, and `"exit"` ctl (after unblocking any `sys->listen()`).
3. **Double-Buffered**: Renders into off-screen `bufimg`, blits once to `win.image`, and calls `display.image.flush(Draw->Flushnow)`.
4. **Nil-Safe Pointer**: Guards `if(win.pointer(*p) || win.image == nil) continue;` in the main `alt` loop.
5. **Non-Blocking Startup**: Paints frame 1 from cache/initial state immediately; runs `Httpget` (`$Tls`) and 9P peer dials in background goroutines.
6. **Resize-Ready**: Recomputes layout dynamically from `win.image.r.dx()` / `dy()` (works cleanly at default size, half-screen, and maximized `+`).
7. **Consistent Tokens**: Uses the Neutral Modern Light palette, Bitstream Vera scale, 1 px borders, right-aligned numbers, and status bar with key hints.
8. **Self-Test**: Supports `-t` headless self-test (`wm/<app> -t`) and passes under headless `emu` with `echo halt > /dev/sysctl`.
9. **Bundle & Menu**: Includes `Apps/!<App>/!Run` (+ optional `!Boot`), registered in `appl/wm/mkfile` and `lib/wmsetup`.
10. **Documentation**: Added to [APPS.md](APPS.md) (and [FINANCE_APPS.md](FINANCE_APPS.md) if part of the 9P Finance mesh).

---

### Related Guides
- [LIMBO_STYLE_GUIDE.md](LIMBO_STYLE_GUIDE.md) — Idiomatic Limbo code style, formatting, naming, and CSP concurrency conventions.
- [Limbo.md](Limbo.md) — Limbo language snags, `pctl`/`wmclient` gotchas, `Httpget`, and Inferno `sh` tips.
- [FINANCE_APPS.md](FINANCE_APPS.md) — 9P/Styx mesh architecture, reserved ports, and the Seven Golden Rules.
- [APPS.md](APPS.md) — Complete catalog of applications and `!App` bundle structure.
