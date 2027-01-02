# Building 9P/Styx Finance Apps in `inferno64sdl`

This guide documents the architecture, conventions, and hard-won concurrency rules for creating and maintaining apps in the **Finance** group (`wm/improv`, `wm/currency`, `wm/vtstock`, `wm/inflation`, `wm/networth`, `wm/fire`, `wm/property`, `wm/spend`, `wm/progress`, and `Apps/!Finance` **Launch All**) so that cross-app 9P/Styx data sharing, session restore (`wmsession`), and shutdown/restart work cleanly without hangs or `emu` panics.

---

## 1. Architecture: The Finance 9P/Styx Mesh

Each Finance app is a self-contained Limbo GUI app that:
1. Serves its own synthetic 9P/Styx filesystem locally (via `sys->pipe` + `sys->mount`) **and** over loopback TCP (`tcp!127.0.0.1!<port>`) for sibling apps and shells.
2. Publishes its loopback address in `/tmp/<app>.addr` (`0600` inside `0700` `$ROOT/tmp`) while running, and removes it on exit.
3. Consumes sibling apps by dialing `/tmp/<peer>.addr` and mounting it into its **own private namespace**.
4. Persists user data and cached external data (such as FX rates) as plain text TSV files in `/usr/inferno/lib/` so every app still works gracefully when peer apps or the internet are offline.

### Reserved Loopback Ports & Mountpoints

| App | Source | Mountpoint | Addr File | Port Range | Data / Cache |
| :--- | :--- | :--- | :--- | :--- | :--- |
| **Improv** | `appl/improv/` | `/mnt/improv` | `/tmp/improv.addr` | `19900–19909` | Multi-file Improv/Quantrix Scenarios + `.ss9` / `.ods` / `.csv` + `/usr/inferno/lib/improv_sync.tsv` |
| **Vanguard VT** | `appl/wm/vtstock.b` | `/mnt/vt` | `/tmp/vt.addr` | `19910–19919` | `/usr/inferno/lib/fx_rates.tsv`, `/usr/inferno/lib/ticker.conf` |
| **Net Worth** | `appl/wm/networth.b` | `/mnt/networth` | `/tmp/networth.addr` | `19920–19929` | `/usr/inferno/lib/networth.tsv`, `/usr/inferno/lib/networth_accounts.tsv` |
| **FIRE** | `appl/wm/fire.b` | `/mnt/fire` | `/tmp/fire.addr` | `19930–19939` | Reads `/mnt/improv`, `/mnt/inflation`, `/mnt/networth`, `/mnt/vt`; `/usr/inferno/lib/fire.conf` |
| **Property** | `appl/wm/property.b` | `/mnt/property` | `/tmp/property.addr` | `19940–19949` | `/usr/inferno/lib/properties.tsv`, `/usr/inferno/lib/property_{history,adj}.tsv` |
| **Spending** | `appl/wm/spend.b` | `/mnt/spend` | `/tmp/spend.addr` | `19950–19959` | `/usr/inferno/lib/spend_rules.json` (fallback `/lib/spend_rules.json`), `/usr/inferno/lib/spend_files.txt` |
| *(Charon)* | `appl/charon/` | `/mnt/charon` | `/tmp/charon.addr` | `19960–19969` | Browser 9P control |
| **NZ Inflation** | `appl/wm/inflation.b` | `/mnt/inflation` | `/tmp/inflation.addr` | `19970–19979` | `/usr/inferno/lib/nz_inflation.tsv` (live OECD / Stats NZ quarterly CPI YoY) |
| **Currency** | `appl/wm/currency.b` | `/mnt/currency` | `/tmp/currency.addr` | `19980–19989` | `/usr/inferno/lib/currency.conf`, `/usr/inferno/lib/fx_rates.tsv` (live ECB daily FX) |
| **Progress** | `appl/wm/progress.b` | `/mnt/progress` | `/tmp/progress.addr` | `19990–19999` | Aggregates all 8 Finance 9P peers (offline TSV fallbacks); writes `/usr/inferno/reports/financial_progress_YYYY-MM.md` + `latest.md` |

> **Single source of truth for FX & market data:** `wm/currency` is the configurable FX daemon—by default it tracks live and historical ECB `NZD → AUD/USD/EUR/CHF/GBP` rates (configurable via `/usr/inferno/lib/currency.conf`), exposes `/mnt/currency/{rates,summary,history,ctl,event}`, and caches rates to `/usr/inferno/lib/fx_rates.tsv`. `wm/networth` and `wm/improv` prefer `/mnt/currency/rates` over 9P and fall back to `/mnt/vt/rates` or `/usr/inferno/lib/fx_rates.tsv` when `wm/currency` is closed.

### Cross-App 9P Data Flows

- **`wm/currency` (`/mnt/currency`) → `wm/networth`, `wm/improv`**: Live configurable ECB FX rates (`/mnt/currency/rates`, default `NZD → AUD/USD/EUR/CHF/GBP`, cached in `/usr/inferno/lib/fx_rates.tsv`).
- **`wm/vtstock` (`/mnt/vt`) → `wm/networth`, `wm/fire`**: Live `VT` price (`/mnt/vt/price`) and fallback ECB FX rates (`/mnt/vt/rates`).
- **`wm/inflation` (`/mnt/inflation`) ↔ `wm/improv` (`/mnt/improv`), `wm/fire` (`/mnt/fire`)**: Live official quarterly NZ CPI annual (% YoY) inflation from OECD / Stats NZ (`/mnt/inflation/summary`, cached in `/usr/inferno/lib/nz_inflation.tsv`); pushes live rates directly to `/mnt/improv/names/inflation` and `/mnt/fire/ctl`, and is pulled by Improv's **Sync 9P** (`inflation	rate	*	inflation`) and FIRE's **Sync CPI**.
- **`wm/property` (`/mnt/property`) → `wm/networth`, `wm/improv`**: Live 3-portal (`QV` + `Homes.co.nz` + `OneRoof`, weighted `0.40/0.35/0.25`) realistic sale estimates (`/mnt/property/summary`) synced into the `Home` and `Investment Property` rows of Net Worth and into any cell mapped in `/usr/inferno/lib/improv_sync.tsv`.
- **`wm/networth` (`/mnt/networth`) → `wm/improv`**: Syncs configured accounts (`/usr/inferno/lib/networth_accounts.tsv`, with `/usr/inferno/lib/networth.tsv` cache fallback) into workbook cells defined in `/usr/inferno/lib/improv_sync.tsv` automatically on `wm/improv` startup or via the **Sync 9P** toolbar button.
- **`wm/spend` (`/mnt/spend`) ↔ `wm/improv` (`/mnt/improv`)**: Bank & Credit Card CSV classification (`/usr/inferno/lib/spend_rules.json`), FIRE Annual/Monthly spend, Savings Rate, and per-category Last Month & Per Year totals; `wm/improv` syncs `annual_spend` automatically on startup and via **Sync 9P** (or from `wm/spend`'s **Sync Improv**).
- **`wm/improv` (`/mnt/improv`) ↔ `wm/fire`**: Live parameter sliders and sensitivity sweeps driving `wm/improv` formulas over 9P; `wm/fire` watches `/mnt/improv/event` and automatically refreshes its `Annual Spending` slider and outcomes whenever `wm/improv` syncs or recalculates.
- **All 8 Finance peers → `wm/progress` (`/mnt/progress`)**: Aggregates live 9P feeds (with offline `/usr/inferno/lib/*.tsv` fallbacks), computes 1M and 12M nominal & Fisher inflation-adjusted (**real**) returns using live NZ CPI, renders an interactive Overview + Markdown Preview GUI, supports headless CLI generation (`wm/progress -o [path.md]`), and saves monthly reports to `/usr/inferno/reports/financial_progress_YYYY-MM.md` + `latest.md`.
- **`Apps/!Finance` (**Finance → Launch All**)**: Launches the full Finance suite in one click.

### Personal Configuration & Privacy (`/lib/finance/` → `/usr/inferno/lib/`)

All personal finance data and mappings live in `/usr/inferno/lib/` (excluded from git via `/usr/` in `.gitignore`). Run **`finance-init`** (or `finance-init -c` to validate without writing) to automatically scaffold any missing files from `/lib/finance/*.example`, validate JSON/TSV syntax, and check live 9P peer connectivity. To securely back up and sync `/usr/inferno/` across PCs using `age` encryption + a private Git repo, use `./scripts/vault.sh` (see [SYNC.md](SYNC.md)). Generic templates are tracked in `/lib/finance/`:

- `/lib/finance/properties.tsv.example` → `/usr/inferno/lib/properties.tsv` (1..N properties, types `home`/`rental`/`commercial`/`land`, portal URLs)
- `/lib/finance/networth_accounts.tsv.example` → `/usr/inferno/lib/networth_accounts.tsv` (account keys & labels)
- `/lib/finance/spend_rules.json.example` → `/usr/inferno/lib/spend_rules.json` (transaction classification rules)
- `/lib/finance/improv_sync.tsv.example` → `/usr/inferno/lib/improv_sync.tsv` (9P source/field → workbook sheet/cell or named range)
- `/lib/finance/fire.conf.example` → `/usr/inferno/lib/fire.conf` (FIRE slider inputs & output cell paths)
- `/lib/finance/ticker.conf.example` → `/usr/inferno/lib/ticker.conf` (ETF/stock ticker symbol & name)
- `/lib/finance/currency.conf.example` → `/usr/inferno/lib/currency.conf` (base & target currencies for `wm/currency`)

---

## 2. The Eight Golden Rules (Preventing Crashes & Hangs)

Every crash or hang we encountered while building the Finance suite came from violating one of these eight Inferno64 rules. Follow all eight in every new app:

### Rule 1 — Always call `sys->pctl(Sys->NEWPGRP | Sys->FORKNS, nil)` in `init()`
- **`NEWPGRP`** gives the app its own process group. Without it, `win.wmctl("exit")` (`killgrp`) kills the launching shell (`bsh` / `wm/sh`) and leaves orphan white windows.
- **`FORKNS`** gives the app its own private mount table (`pgrp`). Without it, multiple apps restoring simultaneously from `usr/inferno/lib/wmsession` call `sys->mount` concurrently on `wm/wm`'s shared `pgrp->mnthash`, causing `sysfault: bad address` in `walk + 124`.

### Rule 2 — Use loopback TCP + `/tmp/<app>.addr` for cross-app 9P sharing
- Apps launched from the Start menu or `wmsession` go through `/lib/wmapp` (`#!/dis/sh.dis`), and Inferno's `sh` automatically forks namespaces (`FORKNS`).
- Therefore, a local `sys->pipe` + `sys->mount` in App A is **not** visible to App B.
- Always expose your Styx server on a loopback TCP port (`127.0.0.1`) and write the bound address to `/tmp/<app>.addr`. Sibling apps (and interactive shells) dial `/tmp/<app>.addr` and mount it into their own namespace:
  ```sh
  mount -A `{cat /tmp/vt.addr} /mnt/vt
  cat /mnt/vt/rates
  ```

### Rule 3 — Unblock `sys->listen(c)` with a self-dial before exiting (prevents `panic: cclose`)
- On macOS `emu`, killing a process via `killgrp` while it is blocked inside `sys->listen(c)` triggers `panic: cclose` in `emu/port/chan.c`.
- Always shut down your TCP listener cleanly **before** calling `win.wmctl("exit")`:
  ```limbo
  shutdown_fs(mountpt: string)
  {
      fs_closing = 1;
      sys->remove(ADDR_FILE);
      if(bound_addr != ""){
          sys->dial(bound_addr, nil);   # unblocks sys->listen(c) cleanly
          if(listen_donec != nil)
              <-listen_donec;           # wait for listener proc to exit
          bound_addr = "";
      }
      if(listen_cfd != nil){
          sys->fprint(listen_cfd, "hangup");
          listen_cfd = nil;
      }
      for(l := tcp_cfds; l != nil; l = tl l)
          if(hd l != nil) sys->fprint(hd l, "hangup");
      tcp_cfds = nil;
      sys->unmount(nil, mountpt);
      sys->sleep(50);
  }
  ```
- Inside `listen_fs`, send `listen_donec <-= 1` on every return path when `lok < 0 || fs_closing`.

### Rule 4 — Use native Limbo `Httpget` (`$Tls`) instead of shelling out to `curl` (`/dis/os.dis`)
- Spawning host `curl` via `/dis/os.dis` with `FORKFD` after opening `wmclient`/`styx` FDs can trigger `panic: decref`/`panic: cclose` or leave orphan white windows on quit, and does not work on Plan 9 / 9front.
- Use `module/httpget.m` (`appl/lib/httpget.b`), which runs pure-Limbo HTTP/HTTPS over `$Tls` + `Dial` with `gzip`, redirects, chunked decoding, and early-stop support (`libinterp/tls.c` releases the Dis VM lock during blocking TLS handshakes, so concurrent HTTPS fetches across apps are safe).
- Always run HTTP fetches in a background worker goroutine so the GUI event loop never blocks.
- Better yet, if your app only needs market/FX data, don't hit the internet at all—read `/mnt/vt/rates` and `/mnt/vt/price` over 9P!

### Rule 5 — Never block startup on peer 9P mounts (prevents blank white windows on restore)
- On **Inferno → Restart**, `wmsession` launches all open apps concurrently. A peer app may still be loading its data or mounting its 9P endpoint.
- Always follow this startup order:
  1. Load local disk data / cache (instant, never blocks).
  2. Call `redraw(win)` immediately so the window renders its first frame right away.
  3. Start your own 9P/Styx server and enter the main `alt` loop immediately.
  4. Dial and mount peer `/tmp/<peer>.addr` endpoints **asynchronously** in a background worker with retries (e.g. `10–15 × 400 ms`), sending results back on a channel to the main `alt` loop.

### Rule 6 — Guard `win.image == nil` in pointer handlers (prevents `disfault: dereference of nil`)
- During window restore or reshape, pointer events can arrive while `win.image` is temporarily `nil`.
- Always guard before dereferencing `win.image.r`:
  ```limbo
  p := <-win.ctxt.ptr =>
      if(win.pointer(*p))
          continue;
      if(win.image == nil)
          continue;
      lx := p.xy.x - win.image.r.min.x;
      ly := p.xy.y - win.image.r.min.y;
  ```

### Rule 7 — Manage blocking `/mnt/<app>/event` waiters in a dedicated `ev_loop` goroutine (prevents `mnt: mismatch` and close deadlocks)
- **Per-client `Styxserver` routing**: A Finance app runs one `styx_loop` for the local pipe (`#|/data1`) and one `styx_loop` per loopback TCP client (`tsrv`). Always store `(srv: ref Styxserver, msg: ref Tmsg.Read)` for every blocked `event` reader and reply on **`w.srv`**, never on the local pipe `srv`. Replying to a TCP client's tag on the local pipe triggers `mnt: mismatch from #|/data1 ... T120 R117` and `[Styxservers] Broken: "write on closed pipe"`.
- **Never send `Tmsg.Clunk` / `Tmsg.Flush` synchronously to the main GUI goroutine**: On close, the main goroutine leaves its `alt` loop and calls `sys->unmount(nil, mountpt)`, which sends `Tclunk` on the local pipe and blocks until `Rclunk` returns. If `styx_loop` tries to send `Clunk`/`Flush` to `reqc` (read only by the main goroutine), the app **deadlocks permanently on close**.
- **Pattern** (see `ev_loop` in `appl/wm/improv.b` and `fire_ev_loop` in `appl/wm/fire.b`): Spawn a tiny dedicated `ev_loop` goroutine that owns `waiters` and `queue` and handles `Read`, `Flush`, `Clunk`, `Drop` (EOF), `Emit`, and `Close`. Because `ev_loop` never calls `sys->unmount()` or UI code, `styx_loop` can always clear flushed/clunked waiters without ever deadlocking with shutdown.

### Rule 8 — Handle non-`Read`/`Write` 9P messages and `Navigator` ops off the main GUI loop (prevents close & walk deadlocks)
- **Why forwarding all `Tmsg` to `reqc` deadlocks on close**: If `styx_loop` blindly sends every `Tmsg` to `reqc` (which is only drained by the main `alt` loop), then clicking Close (`X`) or pressing `Q` exits the `alt` loop and calls `sys->unmount(nil, mountpt)`. `sys->unmount` sends `Tclunk` on the local pipe and blocks waiting for `Rclunk`, while `styx_loop` blocks forever trying to send `Tclunk` to `reqc`.
- **Why `navc` must have its own `nav_loop` goroutine**: Calling `srv.default(gm)` for `Twalk`/`Tstat` synchronously sends a request to `navc` and waits for a reply. If `navc` is serviced in the same `alt` loop that calls `srv.default(gm)`, the app deadlocks on the very first walk.
- **Canonical pattern** (used in `wm/progress`, `wm/currency`, `wm/inflation`, `wm/networth`):
  ```limbo
  nav_loop(navc: chan of ref Navop)
  {
      while((nav := <-navc) != nil)
          handle_nav(nav);
  }

  styx_loop(tchan: chan of ref Tmsg, srv: ref Styxserver, reqc: chan of ref FsReq)
  {
      while((gm := <-tchan) != nil){
          pick m := gm {
          Readerror =>
              return;
          Read =>
              if(fs_closing){
                  srv.reply(ref Rmsg.Error(m.tag, "shutting down"));
                  continue;
              }
              reqc <-= ref FsReq(srv, gm);
          Write =>
              if(fs_closing){
                  srv.reply(ref Rmsg.Error(m.tag, "shutting down"));
                  continue;
              }
              reqc <-= ref FsReq(srv, gm);
          * =>
              srv.default(gm);
          }
      }
  }
  ```
- Only `Read` and `Write` ever touch `reqc` (and are immediately rejected once `fs_closing` is set); `Tclunk`, `Twalk`, `Tstat`, `Tflush`, and all other 9P messages are answered immediately on `styx_loop` + `nav_loop`, so `sys->unmount(nil, mountpt)` always returns cleanly.

---

## 3. Step-by-Step Checklist for Adding a New Finance App

> **Shared Finance Libraries**: Use `module/fin9p.m` (`appl/lib/fin9p.b`) to start a compliant local + loopback TCP 9P/Styx server (`fin9p->start(...)`, `fs.emit(...)`, `fs.shutdown()`, `fin9p->mount_peer(...)`) that automatically implements Rules 2, 3, 7, and 8 (used in `wm/currency`, `wm/inflation`, and `wm/progress`), `module/finui.m` (`appl/lib/finui.b`) for the Neutral Modern Light palette/fonts/helpers, and `module/spendrules.m` (`appl/lib/spendrules.b`) for JSON spending rule parsing, classification, keyword suggestion, and rule learning/reordering.

1. **Create the Limbo source** at `appl/wm/<app>.b`:
   - Follow Rules 1–8 above and the visual/UX standards in [STYLE_GUIDE.md](STYLE_GUIDE.md).
   - Support `-t` CLI self-test (`wm/<app> -t`) to verify math, serialization, and parsing headlessly.
   - Pick the next unused loopback port range (`19960–19969`, etc.) and `/tmp/<app>.addr`.
2. **Register in `appl/wm/mkfile`**:
   - Add `<app>.dis\` alphabetically under `TARG=`.
3. **Create the `!App` bundle** in `Apps/!<App>/`:
   - `Apps/!<App>/!Boot`:
     ```sh
     #!/dis/sh.dis
     # Boot script for <App>
     ```
   - `Apps/!<App>/!Run` (`chmod +x`):
     ```sh
     #!/dis/sh.dis
     wm/<app>
     ```
4. **Add to the Finance menu** in `lib/wmsetup` and to `Apps/!Finance/!Run`:
   ```sh
   menu Finance			'<Display Name>'	{wmapp /Apps/!<App>}
   ```
5. **Create the mountpoint directory**:
   - Run `mkdir -p mnt/<app>`.
   - Add `"$ROOT/mnt/<app>"` to the `mkdir -p` line in `build.sh`.
6. **Compile**:
   ```sh
   MacOSX/arm64/bin/limbo -I module -g -o dis/wm/<app>.dis appl/wm/<app>.b
   ```

---

## 4. Required Verification Before Committing

Run `./test-all.sh` to execute the automated verification suite (compiled `!App` check, all 9 headless `-t` self-tests, cross-namespace `/lib/wmapp` 9P mounts, and `wm/wm` smoke test with timeout watchdogs), or run individual checks manually:

```sh
# 1. Self-test
SDL_VIDEODRIVER=dummy INFERNO_FULLSCREEN=0 MacOSX/arm64/bin/emu -r "$PWD" /dis/sh.dis -c \
  'wm/<app> -t; echo halt > /dev/sysctl'

# 2. Cross-namespace 9P test via /lib/wmapp (exact Start menu / wmsession path)
SDL_VIDEODRIVER=dummy INFERNO_FULLSCREEN=0 MacOSX/arm64/bin/emu -r "$PWD" /dis/sh.dis -c \
  'wm/wm /dis/sh.dis -c '\''/lib/wmapp /Apps/!<App> & sleep 3; addr=`{cat /tmp/<app>.addr}; mount -A $addr /mnt/<app>; ls /mnt/<app>; echo halt > /dev/sysctl'\'''

# 3. Clean exit test (no panic: cclose, no orphan windows)
# Open the app, close with x or Q, and confirm zero panics in terminal.

# 4. Multi-app restore stress test (all Finance apps open at once)
for run in 1 2 3; do
  echo "=== RUN $run ==="
  SDL_VIDEODRIVER=dummy INFERNO_FULLSCREEN=0 MacOSX/arm64/bin/emu -r "$PWD" /dis/sh.dis -c \
    'wm/wm & sleep 4; echo halt > /dev/sysctl'
done
```
