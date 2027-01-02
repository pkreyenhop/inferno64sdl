#!/usr/bin/env sh
# scripts/vault.sh — End-to-end encrypted backup & multi-PC sync for usr/inferno/
# Uses `age` (keyfile or passphrase mode) + a private Git repository.
set -eu

ROOT="$(cd "$(dirname "$0")/.." && pwd)"
USR_DIR="$ROOT/usr/inferno"
CFG_DIR="${INFERNO_VAULT_CONFIG_DIR:-${XDG_CONFIG_HOME:-$HOME/.config}/inferno64-vault}"
CFG_FILE="$CFG_DIR/config"
BACKUP_DIR="$CFG_DIR/backups"
DEFAULT_VAULT_DIR="${INFERNO_VAULT_DIR:-${XDG_DATA_HOME:-$HOME/.local/share}/inferno64-vault}"
DEFAULT_KEYFILE="$CFG_DIR/key.txt"
AGE_BIN="${VAULT_AGE_BIN:-age}"
AGE_KEYGEN_BIN="${VAULT_AGE_KEYGEN_BIN:-age-keygen}"

usage() {
    cat <<EOF
Usage: $(basename "$0") <command> [options]

End-to-end encrypted sync of usr/inferno/ configs & financial data via age + private Git repo.

Commands:
  init <repo-url> [--mode keyfile|passphrase] [--keyfile <path>]
      Configure private vault repo and encryption mode (supports both keyfile and passphrase).
  keygen [--keyfile <path>]
      Generate an age keypair at ~/.config/inferno64-vault/key.txt (chmod 600) and enable keyfile mode.
  push [message] [--force] [--include-media]
      Encrypt usr/inferno/ -> vault.tar.gz.age, commit, and push to the private vault repo.
      Refuses to overwrite if another PC pushed newer commits unless --force is given.
  pull [--skip-session]
      Pull latest vault.tar.gz.age, verify SHA-256 & archive paths, back up current usr/inferno/
      to ~/.config/inferno64-vault/backups/ (encrypted in keyfile mode, auto-pruned to last 3),
      decrypt, extract, and validate.
  rotate-key
      Generate a new age keypair, archive the old key, and immediately re-encrypt & push the vault.
  clean-backups
      Remove all local pre-pull safety backups under ~/.config/inferno64-vault/backups/.
  status
      Show vault repo, encryption mode, last sync metadata, and remote sync state.
EOF
}

require_age() {
    if ! command -v "$AGE_BIN" >/dev/null 2>&1; then
        cat >&2 <<EOF
Error: '$AGE_BIN' is not installed.
Install age first:
  macOS:         brew install age
  Arch/Omarchy:  sudo pacman -S age
  Debian/Ubuntu: sudo apt-get install age
EOF
        exit 1
    fi
}

sha256_file() {
    if command -v shasum >/dev/null 2>&1; then
        shasum -a 256 "$1" | awk '{print $1}'
    elif command -v sha256sum >/dev/null 2>&1; then
        sha256sum "$1" | awk '{print $1}'
    else
        echo "unavailable"
    fi
}

file_mode_octal() {
    if stat -f '%Lp' "$1" >/dev/null 2>&1; then
        stat -f '%Lp' "$1"
    else
        stat -c '%a' "$1"
    fi
}

check_keyfile_perms() {
    kf="$1"
    if [ ! -f "$kf" ]; then
        echo "Error: keyfile $kf not found. Run './scripts/vault.sh keygen' or copy from password manager." >&2
        exit 1
    fi
    perm="$(file_mode_octal "$kf")"
    case "$perm" in
        600|400) ;;
        *)
            echo "Error: keyfile $kf has overly open permissions ($perm); must be 600 or 400." >&2
            echo "Fix with: chmod 600 \"$kf\"" >&2
            exit 1
            ;;
    esac
}

validate_no_newline() {
    if [ "$(printf '%s' "$1" | tr -d '\n\r')" != "$1" ]; then
        echo "Error: invalid control character in config value." >&2
        exit 1
    fi
}

# Safe key=value parser (never executes or sources the config file)
load_config() {
    if [ ! -f "$CFG_FILE" ]; then
        echo "Error: vault not initialized. Run: ./scripts/vault.sh init <private-git-url>" >&2
        exit 1
    fi
    VAULT_REPO=""
    VAULT_DIR=""
    VAULT_MODE=""
    VAULT_KEYFILE=""
    while IFS= read -r line || [ -n "$line" ]; do
        case "$line" in
            ''|'#'*) continue ;;
            VAULT_REPO=*)    VAULT_REPO="${line#VAULT_REPO=}" ;;
            VAULT_DIR=*)     VAULT_DIR="${line#VAULT_DIR=}" ;;
            VAULT_MODE=*)    VAULT_MODE="${line#VAULT_MODE=}" ;;
            VAULT_KEYFILE=*) VAULT_KEYFILE="${line#VAULT_KEYFILE=}" ;;
        esac
    done < "$CFG_FILE"
    if [ -z "$VAULT_REPO" ]; then
        echo "Error: VAULT_REPO missing in $CFG_FILE" >&2
        exit 1
    fi
    VAULT_DIR="${VAULT_DIR:-$DEFAULT_VAULT_DIR}"
    VAULT_KEYFILE="${VAULT_KEYFILE:-$DEFAULT_KEYFILE}"
    VAULT_MODE="${VAULT_MODE:-passphrase}"
}

save_config() {
    validate_no_newline "$VAULT_REPO"
    validate_no_newline "$VAULT_DIR"
    validate_no_newline "$VAULT_MODE"
    validate_no_newline "$VAULT_KEYFILE"
    mkdir -p "$CFG_DIR"
    chmod 700 "$CFG_DIR"
    umask 077
    printf 'VAULT_REPO=%s\nVAULT_DIR=%s\nVAULT_MODE=%s\nVAULT_KEYFILE=%s\n' \
        "$VAULT_REPO" "$VAULT_DIR" "$VAULT_MODE" "$VAULT_KEYFILE" > "$CFG_FILE"
    chmod 600 "$CFG_FILE"
}

# Verify archive contains ONLY safe relative paths under usr/inferno/ with no symlinks/hardlinks
verify_tar_safety() {
    tf="$1"
    bad="$(tar -tvzf "$tf" | awk '
        {
            mode = $1
            path = $NF
            # Reject symlinks, hardlinks, device nodes, FIFOs
            t = substr(mode, 1, 1)
            if (t != "-" && t != "d") { print "DISALLOWED_TYPE:" mode ":" $0; exit 1 }
            # Strip leading ./ if present
            sub(/^\.\//, "", path)
            if (path ~ /^\// || path ~ /(^|\/)\.\.(\/|$)/) { print "PATH_TRAVERSAL:" path; exit 1 }
            if (path != "usr/inferno" && path !~ /^usr\/inferno\//) { print "OUTSIDE_PREFIX:" path; exit 1 }
        }
    ' 2>&1)" || {
        echo "Error: unsafe archive entry detected — aborting extraction ($bad)" >&2
        exit 1
    }
}

detect_emu() {
    case "$(uname -s)" in
        Darwin) shost="MacOSX" ;;
        Linux)  shost="Linux" ;;
        *)      return 1 ;;
    esac
    case "$(uname -m)" in
        arm64|aarch64) otype="arm64" ;;
        x86_64|amd64)  otype="amd64" ;;
        *)             return 1 ;;
    esac
    cand="$ROOT/$shost/$otype/bin/emu"
    [ -x "$cand" ] && echo "$cand"
}

cmd_keygen() {
    if ! command -v "$AGE_KEYGEN_BIN" >/dev/null 2>&1; then
        echo "Error: '$AGE_KEYGEN_BIN' not found. Install age (brew install age / pacman -S age / apt install age)." >&2
        exit 1
    fi
    kf="$DEFAULT_KEYFILE"
    while [ $# -gt 0 ]; do
        case "$1" in
            --keyfile) kf="$2"; shift 2 ;;
            *) echo "Unknown option: $1" >&2; exit 1 ;;
        esac
    done
    mkdir -p "$(dirname "$kf")"
    chmod 700 "$(dirname "$kf")"
    if [ -f "$kf" ]; then
        check_keyfile_perms "$kf"
        echo "Keyfile already exists at $kf (not overwriting)."
        pub="$(awk '/^# public key:/ {print $4}' "$kf")"
        echo "Public key: $pub"
    else
        umask 077
        "$AGE_KEYGEN_BIN" -o "$kf"
        chmod 600 "$kf"
        pub="$(awk '/^# public key:/ {print $4}' "$kf")"
        echo ""
        echo "Created age keypair at: $kf (chmod 600)"
        echo "Public key: $pub"
        echo "IMPORTANT: Store a copy of $kf in your password manager so you can unlock on other PCs."
    fi
    if [ -f "$CFG_FILE" ]; then
        load_config
        VAULT_MODE="keyfile"
        VAULT_KEYFILE="$kf"
        save_config
        echo "Updated $CFG_FILE -> VAULT_MODE=keyfile"
    fi
}

cmd_init() {
    if [ $# -lt 1 ]; then
        echo "Error: missing <private-git-url>" >&2
        usage >&2
        exit 1
    fi
    repo="$1"
    shift
    mode=""
    kf="$DEFAULT_KEYFILE"
    vdir="$DEFAULT_VAULT_DIR"
    while [ $# -gt 0 ]; do
        case "$1" in
            --mode)    mode="$2"; shift 2 ;;
            --keyfile) kf="$2"; shift 2 ;;
            --dir)     vdir="$2"; shift 2 ;;
            *) echo "Unknown option: $1" >&2; exit 1 ;;
        esac
    done
    if [ -z "$mode" ]; then
        if [ -f "$kf" ]; then
            mode="keyfile"
        else
            mode="passphrase"
        fi
    fi
    if [ "$mode" != "keyfile" ] && [ "$mode" != "passphrase" ]; then
        echo "Error: --mode must be 'keyfile' or 'passphrase'" >&2
        exit 1
    fi

    if [ -d "$vdir/.git" ]; then
        echo "==> Updating existing vault clone at $vdir..."
        git -C "$vdir" remote set-url origin "$repo"
        git -C "$vdir" fetch origin || true
    else
        echo "==> Cloning vault repository into $vdir..."
        mkdir -p "$(dirname "$vdir")"
        umask 077
        git clone "$repo" "$vdir"
    fi
    chmod 700 "$vdir"

    VAULT_REPO="$repo"
    VAULT_DIR="$vdir"
    VAULT_MODE="$mode"
    VAULT_KEYFILE="$kf"
    save_config

    echo "==> Vault initialized!"
    echo "    Repo:    $VAULT_REPO"
    echo "    Local:   $VAULT_DIR"
    echo "    Mode:    $VAULT_MODE"
    if [ "$VAULT_MODE" = "keyfile" ]; then
        echo "    Keyfile: $VAULT_KEYFILE"
        if [ ! -f "$VAULT_KEYFILE" ]; then
            echo "    Note: $VAULT_KEYFILE does not exist yet. Copy it from your password manager or run:"
            echo "          ./scripts/vault.sh keygen"
        fi
    else
        echo "    Tip: Run './scripts/vault.sh keygen' anytime to switch to passwordless age keyfile mode."
    fi
}

cmd_push() {
    require_age
    load_config
    force=0
    include_media=0
    msg=""
    while [ $# -gt 0 ]; do
        case "$1" in
            --force)         force=1; shift ;;
            --include-media) include_media=1; shift ;;
            -*)              echo "Unknown option: $1" >&2; exit 1 ;;
            *)               msg="$1"; shift ;;
        esac
    done

    if [ ! -d "$USR_DIR" ]; then
        echo "Error: $USR_DIR does not exist." >&2
        exit 1
    fi

    # Conflict guard: check if another PC pushed newer commits
    git -C "$VAULT_DIR" fetch origin >/dev/null 2>&1 || true
    upstream="$(git -C "$VAULT_DIR" rev-parse --abbrev-ref --symbolic-full-name '@{u}' 2>/dev/null || true)"
    if [ -n "$upstream" ]; then
        behind="$(git -C "$VAULT_DIR" rev-list --count "HEAD..$upstream" 2>/dev/null || echo 0)"
        if [ "$behind" -gt 0 ] && [ "$force" -eq 0 ]; then
            echo "Error: vault remote is $behind commit(s) ahead (another PC pushed newer data)." >&2
            echo "Run './scripts/vault.sh pull' first, or pass '--force' to overwrite." >&2
            exit 1
        fi
    fi

    umask 077
    mkdir -p "$CFG_DIR"
    chmod 700 "$CFG_DIR"
    tmp_dir="$(mktemp -d "$CFG_DIR/push.XXXXXX")"
    trap 'rm -rf "$tmp_dir"' EXIT INT TERM

    tar_file="$tmp_dir/vault.tar.gz"
    enc_file="$tmp_dir/vault.tar.gz.age"

    # Build exclusion list
    set -- \
        --exclude='usr/inferno/tmp' \
        --exclude='usr/inferno/tmp/*' \
        --exclude='usr/inferno/charon' \
        --exclude='usr/inferno/charon/*' \
        --exclude='usr/inferno/keyring' \
        --exclude='usr/inferno/keyring/*' \
        --exclude='.DS_Store' \
        --exclude='*/.DS_Store'
    if [ "$include_media" -eq 0 ]; then
        set -- "$@" \
            --exclude='usr/inferno/books' \
            --exclude='usr/inferno/books/*' \
            --exclude='usr/inferno/zgames' \
            --exclude='usr/inferno/zgames/*'
    fi

    tar -C "$ROOT" -czf "$tar_file" "$@" usr/inferno
    fcount="$(tar -tzf "$tar_file" | grep -cv '/$' || true)"

    if [ "$VAULT_MODE" = "keyfile" ]; then
        check_keyfile_perms "$VAULT_KEYFILE"
        pub="$(awk '/^# public key:/ {print $4}' "$VAULT_KEYFILE")"
        if [ -z "$pub" ]; then
            echo "Error: could not read public key from $VAULT_KEYFILE" >&2
            exit 1
        fi
        "$AGE_BIN" -r "$pub" -o "$enc_file" "$tar_file"
    else
        echo "==> Encrypting vault with passphrase (age -p)..."
        "$AGE_BIN" -p -o "$enc_file" "$tar_file"
    fi
    # Delete plaintext tarball immediately after encryption
    rm -f "$tar_file"

    digest="$(sha256_file "$enc_file")"
    ts="$(date -u '+%Y-%m-%dT%H:%M:%SZ')"
    host="$(hostname -s 2>/dev/null || hostname)"

    mv "$enc_file" "$VAULT_DIR/vault.tar.gz.age"
    cat > "$VAULT_DIR/manifest.txt" <<EOF
timestamp_utc=$ts
host=$host
mode=$VAULT_MODE
file_count=$fcount
include_media=$include_media
sha256=$digest
EOF

    git -C "$VAULT_DIR" add vault.tar.gz.age manifest.txt
    if [ -z "$msg" ]; then
        msg="vault: sync from $host ($ts, $fcount files)"
    fi
    git -C "$VAULT_DIR" commit -m "$msg"
    if [ "$force" -eq 1 ]; then
        git -C "$VAULT_DIR" push --force-with-lease origin HEAD
    else
        git -C "$VAULT_DIR" push origin HEAD
    fi

    echo "==> Pushed encrypted vault ($fcount files, mode=$VAULT_MODE, sha256=${digest})"
}

cmd_pull() {
    require_age
    load_config
    skip_session=0
    while [ $# -gt 0 ]; do
        case "$1" in
            --skip-session) skip_session=1; shift ;;
            *) echo "Unknown option: $1" >&2; exit 1 ;;
        esac
    done

    echo "==> Pulling latest encrypted vault from $VAULT_REPO..."
    git -C "$VAULT_DIR" pull --ff-only

    enc_file="$VAULT_DIR/vault.tar.gz.age"
    if [ ! -f "$enc_file" ]; then
        echo "Error: $enc_file not found in vault repository." >&2
        exit 1
    fi

    # Verify ciphertext SHA-256 against manifest if present
    if [ -f "$VAULT_DIR/manifest.txt" ]; then
        expected="$(awk -F= '/^sha256=/ {print $2}' "$VAULT_DIR/manifest.txt")"
        actual="$(sha256_file "$enc_file")"
        if [ -n "$expected" ] && [ "$actual" != "unavailable" ] && [ "$expected" != "$actual" ]; then
            echo "Error: SHA-256 mismatch on vault.tar.gz.age (expected $expected, got $actual)!" >&2
            exit 1
        fi
    fi

    umask 077
    mkdir -p "$CFG_DIR"
    chmod 700 "$CFG_DIR"
    tmp_dir="$(mktemp -d "$CFG_DIR/pull.XXXXXX")"
    trap 'rm -rf "$tmp_dir"' EXIT INT TERM
    tar_file="$tmp_dir/vault.tar.gz"

    if [ "$VAULT_MODE" = "keyfile" ]; then
        check_keyfile_perms "$VAULT_KEYFILE"
        "$AGE_BIN" -d -i "$VAULT_KEYFILE" -o "$tar_file" "$enc_file"
    else
        echo "==> Decrypting vault with passphrase..."
        "$AGE_BIN" -d -o "$tar_file" "$enc_file"
    fi

    # Verify archive paths & types before touching local usr/inferno/
    verify_tar_safety "$tar_file"

    # Private safety backup of existing local usr/inferno/ (encrypted in keyfile mode, auto-pruned to last 3)
    if [ -d "$USR_DIR" ]; then
        mkdir -p "$BACKUP_DIR"
        chmod 700 "$BACKUP_DIR"
        bkp_raw="$tmp_dir/pre_pull.tar.gz"
        tar -C "$ROOT" -czf "$bkp_raw" usr/inferno
        if [ "$VAULT_MODE" = "keyfile" ]; then
            pub="$(awk '/^# public key:/ {print $4}' "$VAULT_KEYFILE")"
            bkp="$(mktemp "$BACKUP_DIR/pre_pull_$(date '+%Y%m%d_%H%M%S').XXXXXX")"
            chmod 600 "$bkp"
            "$AGE_BIN" -r "$pub" -o "$bkp" "$bkp_raw"
            rm -f "$bkp_raw"
            echo "==> Backed up existing local usr/inferno/ to $bkp (age-encrypted, chmod 600)"
        else
            bkp="$(mktemp "$BACKUP_DIR/pre_pull_$(date '+%Y%m%d_%H%M%S').XXXXXX")"
            chmod 600 "$bkp"
            mv "$bkp_raw" "$bkp"
            echo "==> Backed up existing local usr/inferno/ to $bkp (chmod 600)"
        fi
        prune_backups
    fi

    mkdir -p "$ROOT/usr"
    if [ "$skip_session" -eq 1 ]; then
        tar -C "$ROOT" -xzf "$tar_file" --exclude='usr/inferno/lib/wmsession'
    else
        tar -C "$ROOT" -xzf "$tar_file"
    fi
    rm -f "$tar_file"
    chmod 700 "$USR_DIR" 2>/dev/null || true

    echo "==> Restored usr/inferno/ from encrypted vault."

    emu="$(detect_emu || true)"
    if [ -n "$emu" ] && [ -f "$ROOT/dis/finance-init.dis" ]; then
        echo "==> Validating restored Finance configs (finance-init -c)..."
        SDL_VIDEODRIVER=dummy INFERNO_FULLSCREEN=0 "$emu" -r "$ROOT" /dis/sh.dis -c \
            'finance-init -c; echo halt > /dev/sysctl' || true
    fi
}

prune_backups() {
    [ -d "$BACKUP_DIR" ] || return 0
    # Keep only the 3 most recent pre_pull_* backups
    cnt=0
    for f in $(ls -1t "$BACKUP_DIR"/pre_pull_* 2>/dev/null || true); do
        cnt=$((cnt + 1))
        if [ "$cnt" -gt 3 ]; then
            rm -f "$f"
        fi
    done
}

cmd_clean_backups() {
    if [ -d "$BACKUP_DIR" ]; then
        rm -f "$BACKUP_DIR"/pre_pull_*
        echo "==> Cleared local pre-pull backups in $BACKUP_DIR"
    else
        echo "==> No local backups directory ($BACKUP_DIR)."
    fi
}

cmd_rotate_key() {
    require_age
    if ! command -v "$AGE_KEYGEN_BIN" >/dev/null 2>&1; then
        echo "Error: '$AGE_KEYGEN_BIN' not found." >&2
        exit 1
    fi
    load_config
    kf="$VAULT_KEYFILE"
    mkdir -p "$(dirname "$kf")"
    chmod 700 "$(dirname "$kf")"
    if [ -f "$kf" ]; then
        old_kf="${kf}.old.$(date '+%Y%m%d_%H%M%S')"
        mv "$kf" "$old_kf"
        chmod 600 "$old_kf"
        echo "==> Archived previous keyfile to: $old_kf (delete after updating your password manager)"
    fi
    umask 077
    "$AGE_KEYGEN_BIN" -o "$kf"
    chmod 600 "$kf"
    pub="$(awk '/^# public key:/ {print $4}' "$kf")"
    VAULT_MODE="keyfile"
    VAULT_KEYFILE="$kf"
    save_config
    echo "==> Generated new age keypair at: $kf (public key: $pub)"
    echo "==> Re-encrypting and pushing vault with the new key..."
    cmd_push "vault: rotate age keypair"
    echo "IMPORTANT: Save the new $kf in your password manager and update your other PCs."
}

cmd_status() {
    load_config
    echo "Vault Configuration ($CFG_FILE):"
    echo "  Repo:    $VAULT_REPO"
    echo "  Local:   $VAULT_DIR"
    echo "  Mode:    $VAULT_MODE"
    if [ "$VAULT_MODE" = "keyfile" ]; then
        if [ -f "$VAULT_KEYFILE" ]; then
            perm="$(file_mode_octal "$VAULT_KEYFILE")"
            echo "  Keyfile: $VAULT_KEYFILE (present, mode=$perm)"
        else
            echo "  Keyfile: $VAULT_KEYFILE (MISSING)"
        fi
    fi
    if [ -f "$VAULT_DIR/manifest.txt" ]; then
        echo ""
        echo "Last Vault Snapshot:"
        sed 's/^/  /' "$VAULT_DIR/manifest.txt"
    fi
    git -C "$VAULT_DIR" fetch origin >/dev/null 2>&1 || true
    upstream="$(git -C "$VAULT_DIR" rev-parse --abbrev-ref --symbolic-full-name '@{u}' 2>/dev/null || true)"
    if [ -n "$upstream" ]; then
        behind="$(git -C "$VAULT_DIR" rev-list --count "HEAD..$upstream" 2>/dev/null || echo 0)"
        ahead="$(git -C "$VAULT_DIR" rev-list --count "$upstream..HEAD" 2>/dev/null || echo 0)"
        echo ""
        echo "Remote Sync: ahead=$ahead, behind=$behind"
    fi
}

if [ $# -lt 1 ]; then
    usage
    exit 1
fi

cmd="$1"
shift
case "$cmd" in
    init)          cmd_init "$@" ;;
    keygen)        cmd_keygen "$@" ;;
    push)          cmd_push "$@" ;;
    pull)          cmd_pull "$@" ;;
    rotate-key)    cmd_rotate_key "$@" ;;
    clean-backups) cmd_clean_backups "$@" ;;
    status)        cmd_status "$@" ;;
    -h|--help)  usage ;;
    *)          echo "Unknown command: $cmd" >&2; usage >&2; exit 1 ;;
esac
