# Shared by bin/vault-mirror and bin/vault-snapshot, which source it.
# Bash; needs $ROOT set to the root of this repo.

export PATH=/usr/bin:/bin:/usr/sbin:/sbin    # built-in tools, also under launchd

CONFIG="${VAULT_MIRROR_CONFIG:-$HOME/.config/vault-mirror/config}"
EXCLUDES="$ROOT/etc/vault-excludes"
# Overridable only so the tests can run without real cloud-only files.
CLOUD_ONLY_FLAG="${VAULT_MIRROR_CLOUD_ONLY_FLAG:-dataless}"

say()  { printf '%s\n' "$*"; }
fail() { printf '%s: %s\n' "$(basename "$0")" "$*" >&2; exit 1; }

require_files() {  # the exclusion list and config must be readable
    [ -r "$EXCLUDES" ] || fail "exclusion list not found: $EXCLUDES"
    [ -r "$CONFIG" ] || fail "config file not found: $CONFIG (see --help)"
}

has_setting() { grep -q "^[[:space:]]*$1[[:space:]]*=" "$CONFIG"; }

raw_setting() {  # print the value of KEY as written
    local v
    v=$(sed -n "s/^[[:space:]]*$1[[:space:]]*=[[:space:]]*//p" "$CONFIG" |
        sed 's/[[:space:]]*$//')
    case "$v" in
        '') fail "$CONFIG: no value for '$1'" ;;
        *$'\n'*) fail "$CONFIG: '$1' is set more than once" ;;
    esac
    printf '%s\n' "$v"
}

setting() {  # print the path set for KEY, with a leading ~/ expanded
    local v
    v=$(raw_setting "$1") || exit 1
    case "$v" in '~/'*) v="$HOME/${v#??}" ;; esac
    case "$v" in /*) ;; *) fail "$CONFIG: '$1' must be an absolute path: $v" ;; esac
    printf '%s\n' "$v"
}

is_within() {  # is folder $1 the same as, or inside, folder $2? (by inode)
    local p=$1 id
    id=$(stat -f %d:%i "$2") || return 0
    while :; do
        [ "$(stat -f %d:%i "$p")" = "$id" ] && return 0
        [ "$p" = / ] && return 1
        p=$(dirname "$p")
    done
}

refuse_cloud_only() {  # stop if anything in vault $1 is cloud-only, listing it
    local found
    found=$(cd "$1" && find . \( -flags "+$CLOUD_ONLY_FLAG" -o -name '.*.icloud' \) -print) ||
        fail "could not read the whole vault; nothing was changed"
    [ -n "$found" ] || return 0
    printf '%s\n' "$found" | sed 's|^\./|  |' >&2
    fail "$(printf '%s\n' "$found" | wc -l | tr -d ' ') vault items are cloud-only (listed above); nothing was changed.
In Finder, right-click the vault folder and choose Keep Downloaded, then retry."
}

count_vault_files() {  # how many files in vault $1 the exclusion list keeps
    rsync -r --list-only "--exclude-from=$EXCLUDES" "$1/" | grep -c '^-'
}
