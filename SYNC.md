# Encrypted Multi-PC Sync (`SYNC.md`)

All personal configurations, financial histories, Bank/CC CSV exports, Improv workbooks (`.ss9` / `.ods`), and monthly progress reports live inside `usr/inferno/`, which is excluded from the public `inferno64sdl` repository via `.gitignore`.

[scripts/vault.sh](scripts/vault.sh) provides **end-to-end encrypted backup and multi-PC sync** of `usr/inferno/` using [`age`](https://github.com/FiloSottile/age) and a separate **private Git repository**.

---

## 1. Security Model

- **Zero plaintext in the cloud**: `usr/inferno/` is packed into a tarball in a `umask 077` temporary directory and encrypted locally with `age` into `vault.tar.gz.age` before `git commit` / `git push`.
- **Separate private repository**: Your encrypted vault lives in its own private Git repo (cloned outside `inferno64sdl` at `~/.local/share/inferno64-vault`), keeping `inferno64sdl` clean and public-safe.
- **Integrity & version history**: Every push writes a non-sensitive `manifest.txt` (`timestamp_utc`, `host`, `mode`, `file_count`, `sha256` of ciphertext) and creates a Git commit, giving you full point-in-time rollback.
- **Two encryption modes (both supported)**:
  - **Keyfile mode** *(recommended for frequent sync)*: Uses an `age` identity at `~/.config/inferno64-vault/key.txt` (`chmod 600`). Back up `key.txt` in your password manager (1Password, Bitwarden, Apple Passwords) and copy it once to each PC for passwordless `push`/`pull`.
  - **Passphrase mode**: Uses `age -p` with a strong passphrase stored in your password manager. Zero key files to copy between machines.

---

## 2. What Is Synced vs. Excluded

| Included in `vault.tar.gz.age` | Excluded by Default |
| :--- | :--- |
| `usr/inferno/lib/*` (Finance configs, `networth.tsv`, `property_history.tsv`, `spend_rules.json`, `fire.conf`, `improv_sync.tsv`, `currency.conf`, `ticker.conf`, `wmsession`, `bsh_history`, `reddit_auth`, `bookmarks.html`, etc.) | `usr/inferno/tmp/` |
| `usr/inferno/*.ss9`, `*.s9`, `*.ods`, `*.csv`, `.improv.last`, `namespace` | `usr/inferno/charon/`, `usr/inferno/keyring/` |
| `usr/inferno/reports/*.md` (monthly financial progress reports) | `.DS_Store` |
| *(Optional with `--include-media`)* `usr/inferno/books/` (`.epub`), `usr/inferno/zgames/` (`.z3`) | `usr/inferno/books/`, `usr/inferno/zgames/` (re-downloadable) |

---

## 3. Prerequisites

1. **Install `age`** on each PC:
   - **macOS**: `brew install age`
   - **Arch / Omarchy Linux**: `sudo pacman -S age`
   - **Debian / Ubuntu**: `sudo apt-get install age`
2. **Create an empty Private Git repository** (e.g. `git@github.com:<you>/inferno64-vault.git`).

---

## 4. First PC Setup

### Option A: Keyfile Mode (Recommended)

```sh
# 1. Generate an age keypair at ~/.config/inferno64-vault/key.txt (chmod 600)
./scripts/vault.sh keygen

# 2. Save a copy of ~/.config/inferno64-vault/key.txt in your password manager!

# 3. Link your private vault repo and push your first encrypted snapshot
./scripts/vault.sh init git@github.com:<you>/inferno64-vault.git --mode keyfile
./scripts/vault.sh push "Initial encrypted backup"
```

### Option B: Passphrase Mode

```sh
# Link your private vault repo and push (age -p will prompt for a passphrase)
./scripts/vault.sh init git@github.com:<you>/inferno64-vault.git --mode passphrase
./scripts/vault.sh push "Initial encrypted backup"
```

---

## 5. Second PC / Fresh Install Setup

```sh
# 1. Clone and build inferno64sdl
git clone https://github.com/pkreyenhop/inferno64sdl.git
cd inferno64sdl
./build.sh --deps

# 2. (Keyfile mode only) Restore your saved key.txt from your password manager
mkdir -p ~/.config/inferno64-vault && chmod 700 ~/.config/inferno64-vault
# paste your AGE-SECRET-KEY-... file into ~/.config/inferno64-vault/key.txt
chmod 600 ~/.config/inferno64-vault/key.txt

# 3. Initialize vault (auto-detects keyfile if key.txt exists, otherwise passphrase)
./scripts/vault.sh init git@github.com:<you>/inferno64-vault.git

# 4. Decrypt and restore usr/inferno/ (automatically validates via finance-init -c)
./scripts/vault.sh pull

# 5. Launch Inferno and continue your work
./start-inferno.sh
```

> **Tip for laptop + desktop monitors**: `wm/wm` automatically clamps restored `wmsession` windows to fit above the taskbar on smaller screens. If you prefer completely independent window layouts per PC, pull with `--skip-session`:
> ```sh
> ./scripts/vault.sh pull --skip-session
> ```

---

## 6. Daily Workflow & Safety Guards

```sh
# Check current vault config, last snapshot metadata, and remote ahead/behind status
./scripts/vault.sh status

# Before starting work on a PC
./scripts/vault.sh pull

# After finishing work on a PC
./scripts/vault.sh push "Updated Dec net worth & spending"

# Include EPUBs and Infocom games in a push
./scripts/vault.sh push --include-media
# Rotate your age keypair (e.g., if a device is lost/stolen) and re-encrypt & push immediately
./scripts/vault.sh rotate-key

# Delete all local pre-pull safety backups
./scripts/vault.sh clean-backups
```

### Built-In Protections
- **Safe config parsing**: `~/.config/inferno64-vault/config` is parsed as strict `KEY=VALUE` lines (never `source`d or `eval`ed), eliminating shell-injection risk.
- **Strict keyfile permissions**: In `keyfile` mode, `vault.sh` refuses to run if `key.txt` is group- or world-readable (must be `600` or `400`).
- **Tar-slip & symlink protection**: Before extracting on `pull`, `vault.sh` inspects every archive entry and aborts if any path escapes `usr/inferno/` (`..` or leading `/`) or contains symlinks, hardlinks, or special files.
- **No plaintext in `/tmp` & encrypted, auto-pruned backups**: Temporary tarballs are created under `chmod 700` `~/.config/inferno64-vault/` with `umask 077` and deleted immediately after encryption/extraction; pre-pull safety backups in `~/.config/inferno64-vault/backups/` are `age`-encrypted in keyfile mode, `chmod 600`, and automatically pruned to the last 3 (or cleared via `clean-backups`).
- **Multi-PC conflict guard**: Before `push`, `vault.sh` runs `git fetch` and **refuses to push** if another PC pushed newer commits since your last `pull`. Run `./scripts/vault.sh pull` first, or pass `--force` only if you intentionally want to overwrite remote.
- **Ciphertext verification**: `pull` verifies `vault.tar.gz.age`'s SHA-256 against `manifest.txt` before decrypting.
- **Config validation & least-privilege file modes**: After extracting, `pull` runs `finance-init -c` headlessly; `finance-init` and `spendrules` create personal files under `/usr/inferno/lib/` with `0600`/`0700` permissions.

---

## 7. Rolling Back to an Earlier Snapshot

Because the vault is a standard Git repository at `~/.local/share/inferno64-vault`:

```sh
# List past encrypted snapshots
git -C ~/.local/share/inferno64-vault log --oneline -n 10

# Check out an older commit temporarily, then decrypt it manually or inspect it
git -C ~/.local/share/inferno64-vault checkout <commit-hash>
age -d -i ~/.config/inferno64-vault/key.txt ~/.local/share/inferno64-vault/vault.tar.gz.age | tar -tzf -
# Return to latest
git -C ~/.local/share/inferno64-vault checkout main
```

---

## 8. Command Reference

See `man vault` inside Inferno ([man/1/vault](man/1/vault)) or run `./scripts/vault.sh --help`.
