# Building 9P/Styx Finance Apps in `inferno64sdl`

This guide documents the architecture, conventions, and hard-won concurrency rules for creating and maintaining apps in the **Finance** group (`wm/sheet`, `wm/vtstock`, `wm/networth`, `wm/fire`, `wm/property`, `wm/spend`, and `Apps/!Finance` **Launch All**) so that cross-app 9P/Styx data sharing, session restore (`wmsession`), and shutdown/restart work cleanly without hangs or `emu` panics.

---

## 1. Architecture: The Finance 9P/Styx Mesh

Each Finance app is a self-contained Limbo GUI app that:
1. Serves its own synthetic 9P/Styx filesystem locally (via `sys->pipe` + `sys->mount`) **and** over loopback TCP (`tcp!127.0.0.1!<port>`) for sibling apps and shells.
2. Publishes its loopback address in `/tmp/<app>.addr` while running, and removes it on exit.
3. Consumes sibling apps by dialing `/tmp/<peer>.addr` and mounting it into its **own private namespace**.
4. Persists user data and cached external data (such as FX rates) as plain text TSV files in `/usr/inferno/lib/` so every app still works gracefully when peer apps or the internet are offline.

### Reserved Loopback Ports & Mountpoints

| App | Source | Mountpoint | Addr File | Port Range | Data / Cache |
| :--- | :--- | :--- | :--- | :--- | :--- |
| **Sheet** | `appl/wm/sheet.b` | `/mnt/sheet` | `/tmp/sheet.addr` | `19900–19909` | `.ods` / `.s9` workbooks |
| **Vanguard VT** | `appl/wm/vtstock.b` | `/mnt/vt` | `/tmp/vt.addr` | `19910–19919` | `/usr/inferno/lib/fx_rates.tsv` |
| **Net Worth** | `appl/wm/networth.b` | `/mnt/networth` | `/tmp/networth.addr` | `19920–19929` | `/usr/inferno/lib/networth.tsv` |
| **FIRE** | `appl/wm/fire.b` | `/mnt/fire` | `/tmp/fire.addr` | `19930–19939` | Reads `/mnt/sheet`, `/mnt/networth`, `/mnt/vt` |
| **Property** | `appl/wm/property.b` | `/mnt/property` | `/tmp/property.addr` | `19940–19949` | `/usr/inferno/lib/property_{history,adj}.tsv` |
| **Spending** | `appl/wm/spend.b` | `/mnt/spend` | `/tmp/spend.addr` | `19950–19959` | `/lib/spend_rules.json`, `/usr/inferno/lib/spend_files.txt` |
| *(Next app)* | `appl/wm/<app>.b` | `/mnt/<app>` | `/tmp/<app>.addr` | `19960–19969` | `/usr/inferno/lib/<app>.tsv` |

> **Single source of truth for market/FX data:** `wm/vtstock` is the market-data daemon—it fetches live `VT` quotes and ECB `NZD → USD/EUR/GBP` rates, exposes `/mnt/vt/price` and `/mnt/vt/rates`, and caches FX rates to `/usr/inferno/lib/fx_rates.tsv`. Other apps (like `wm/networth`) read `/mnt/vt/rates` over 9P and fall back to `/usr/inferno/lib/fx_rates.tsv` when `wm/vtstock` is closed.

### Cross-App 9P Data Flows

- **`wm/vtstock` (`/mnt/vt`) → `wm/networth`, `wm/fire`**: Live `VT` price (`/mnt/vt/price`) and ECB `NZD → USD/EUR/GBP` FX rates (`/mnt/vt/rates`, cached in `/usr/inferno/lib/fx_rates.tsv`).
- **`wm/property` (`/mnt/property`) → `wm/networth`, `wm/sheet` (`Playground!K5`)**: Live 3-portal (`QV` + `Homes.co.nz` + `OneRoof`, weighted `0.40/0.35/0.25`) realistic sale estimates (`/mnt/property/summary`) synced into the `Home` and `Investment Property` rows of Net Worth (preserving prior dated snapshots) and into `Playground!K5` (`home_realistic`) in `wm/sheet`.
- **`wm/networth` (`/mnt/networth`) → `wm/sheet` (`Playground!E4:G4`)**: Syncs `Investments` (`E4`), `Kiwisaver Peter` (`F4`), and `Kiwisaver Babette` (`G4`) automatically on `wm/sheet` startup (with `/usr/inferno/lib/networth.tsv` cache fallback), via the **Sync 9P** toolbar button, or via `echo sync > /mnt/sheet/ctl`, recalculating `Playground!L4` (`Total stocks`) and the full 60-year projection.
- **`wm/spend` (`/mnt/spend`) ↔ `wm/sheet` (`/mnt/sheet`)**: Westpac Bank & Credit Card CSV classification (`lib/spend_rules.json`), FIRE Annual/Monthly spend, Savings Rate, and per-category Last Month & Per Year totals; `wm/sheet` syncs `annual_spend` (`1!C15`) automatically on startup and via **Sync 9P** (or from `wm/spend`'s **Sync Sheet**).
- **`wm/sheet` (`/mnt/sheet`) ↔ `wm/fire`**: Live parameter sliders and sensitivity sweeps driving `wm/sheet` formulas over 9P; `wm/fire` watches `/mnt/sheet/event` and automatically refreshes its `Annual Spending` slider and outcomes whenever `wm/sheet` syncs or recalculates.
- **`Apps/!Finance` (**Finance → Launch All**)**: Launches the full Finance suite in one click.

---

## 2. The Six Golden Rules (Preventing Crashes & Hangs)

Every crash or hang we encountered while building the Finance suite came from violating one of these six Inferno64 rules. Follow all six in every new app:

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

### Rule 4 — Isolate external `curl` (`/dis/os.dis`) in ONE daemon spawned BEFORE `wm`/`styx` FDs
- Spawning multiple concurrent `curl` workers with `Sys->NEWFD` or `Sys->FORKFD` on a shared `fgrp` causes `panic: decref` in `emu/port/chan.c`.
- Calling `Sys->FORKFD` *after* opening `wmclient->window()` or `start_*fs()` copies `win.ctxt.connfd`, the Styx pipe, and `listen_cfd` into `os.dis`, which can trigger `panic: cclose` or leave empty white windows on quit.
- **Pattern:** Right after `sys->pctl(Sys->NEWPGRP | Sys->FORKNS, nil)`—and **before** `wmclient->window()` or `start_*fs()`—spawn a single long-lived `fetch_daemon` that immediately calls `sys->pctl(Sys->FORKFD, nil)` once and waits on a request channel:
  ```limbo
  fetchreqc = chan of FetchReq;
  fready := chan of int;
  spawn fetch_daemon(fready);
  <-fready;

  # Only NOW open wmclient window and start 9P/Styx server
  ```
- Better yet, if your app only needs market/FX data, don't call `curl` at all—read `/mnt/vt/rates` and `/mnt/vt/price` over 9P!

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

---

## 3. Step-by-Step Checklist for Adding a New Finance App

1. **Create the Limbo source** at `appl/wm/<app>.b`:
   - Follow Rules 1–6 above.
   - Support `-t` CLI self-test (`wm/<app> -t`) to verify math, serialization, and parsing headlessly.
   - Pick the next unused loopback port range (`19940–19949`, etc.) and `/tmp/<app>.addr`.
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
   - Add `"$ROOT/mnt/<app>"` to the `mkdir -p` line in both `build-macos.sh` and `build-linux.sh`.
6. **Compile**:
   ```sh
   MacOSX/arm64/bin/limbo -I module -g -o dis/wm/<app>.dis appl/wm/<app>.b
   ```

---

## 4. Required Verification Before Committing

Run all four checks in headless `emu` before committing:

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
