#!/bin/bash
# Tests for bin/vault-snapshot. Run by hand after changing it, or
# lib/vault-common.sh, or etc/vault-excludes:
#
#     tests/test-vault-snapshot.sh
#
# Uses throwaway folders and its own config, so your real vault and snapshots
# are never touched. The "hidden" file flag stands in for cloud-only files.

set -u
REPO="$(cd "$(dirname "$0")/.." && pwd)"
SNAP="$REPO/bin/vault-snapshot"
T="$(cd "$(mktemp -d /tmp/vault-snap-test.XXXXXX)" && pwd -P)"
trap 'chmod -R u+rwx "$T"; /bin/rm -rf "$T"' EXIT

export VAULT_MIRROR_CONFIG="$T/config" VAULT_MIRROR_CLOUD_ONLY_FLAG=hidden
V="$T/Bob's Vault"; D="$T/My Drive/snaps"; day=$(date +%Y-%m-%d)

pass=0; failn=0
ok()  { echo "PASS: $1"; pass=$((pass+1)); }
bad() { echo "FAIL: $1"; failn=$((failn+1)); }
check() { local desc=$1; shift; if "$@"; then ok "$desc"; else bad "$desc"; fi; }
expect() {  # expect DESC WANT-RC PATTERN [ARGS...]
    local desc=$1 want=$2 pat=$3; shift 3
    out=$("$SNAP" "$@" 2>&1 </dev/null); rc=$?
    if [ "$rc" = "$want" ] && grep -qE -- "$pat" <<<"$out"; then ok "$desc"
    else bad "$desc (rc=$rc)"; echo "$out" | sed 's/^/    | /'; fi
}
config() { printf 'vault = %s\nsnapshots = %s\n' "$1" "$2" > "$VAULT_MIRROR_CONFIG"; }
state() { (cd "$1" && find . -exec stat -f '%N %z %m %p' {} + | sort; find . -type f -exec cat {} + | md5); }
count() { ls "$D" | wc -l | tr -d ' '; }

# ── Fixtures ─────────────────────────────────────────────────────────────────

mkdir -p "$V/.obsidian/plugins/obsidian-completr" "$V/journal" "$V/sub/.git" \
         "$V/sub/._d" "$V/.trash" "$V/.git" "$D"
keep=(".gitignore" ".obsidian/app.json" ".obsidian/plugins/obsidian-completr/main.js"
      "# Obsidian trash.md" "it's é.md" "journal/2026.md" "my.trash" "pic.png" "sub/a._b" "workspace.json")
skip=(.trash/t .git/g sub/.git/g .DS_Store sub/.DS_Store sub/._b.md sub/._d/x
      .obsidian/workspace.json ".obsidian/workspace 2.json" .obsidian/workspace-mobile.json
      .obsidian/copilot-index-1.json .obsidian/plugins/obsidian-completr/scanned_words.txt)
for f in "${keep[@]}" "${skip[@]}"; do echo "x $f" > "$V/$f"; done
xattr -w user.test 1 "$V/pic.png"    # must not become a ._ file

# ── Refusals ─────────────────────────────────────────────────────────────────

expect "no config"                   1 "^vault-snapshot: config file not found"
config "$V" "$T/nope";        expect "missing snapshots folder" 1 "snapshots folder not found"
config "$T/nope" "$D";        expect "missing vault"            1 "vault not found"
config "$T/My Drive" "$D";    expect "not a vault"              1 "not an Obsidian vault"
config "$V" "$V/journal";     expect "folder inside the vault"  1 "inside the vault"
printf 'vault = %s\n' "$V" > "$T/config"; expect "missing setting" 1 "no value for 'snapshots'"
config "$V" "$D"
expect "unknown option"              2 "usage:" --delete
expect "two labels"                  2 "usage:" a b
expect "label with a slash"          1 "bad label" ../x
chflags hidden "$V/journal/2026.md"
expect "cloud-only file"             1 "1 vault items are cloud-only"
check  "...is listed"                grep -q '^  journal/2026.md$' <<<"$out"
chflags nohidden "$V/journal/2026.md"
chmod 000 "$V/pic.png"
expect "unreadable file"             1 "FAILED: tar"
chmod 644 "$V/pic.png"
mkdir "$V/.obsidian/workspace-x"; echo x > "$V/.obsidian/workspace-x/a.json"
expect "file wrongly left out by tar" 1 "archive has 10 files but the vault has 11"
rm -r "$V/.obsidian/workspace-x"
check  "refusals saved nothing"      [ "$(count)" = 0 ]

# ── Snapshots ────────────────────────────────────────────────────────────────

before=$(state "$V")
expect "snapshot"                    0 "^10 files"
A="$D/obsidian-vault-$day.tgz"
check  "...has the dated name"       [ -f "$A" ]
check  "...is private"               [ "$(stat -f %Lp "$A")" = 600 ]
mkdir "$T/x"; tar -xzf "$A" -C "$T/x"
# Extracting on macOS re-encodes accented names (NFC to NFD); undo that here.
check  "...holds exactly the right files" \
       [ "$(cd "$T/x/Bob's Vault" && find . -type f | iconv -f UTF-8-MAC -t UTF-8 | LC_ALL=C sort)" = \
         "$(printf './%s\n' "${keep[@]}" | LC_ALL=C sort)" ]
same=1; for f in "${keep[@]}"; do cmp -s "$V/$f" "$T/x/Bob's Vault/$f" || same=0; done
check  "...with the right contents"  [ $same = 1 ]
sum=$(md5 -q "$A")
expect "same day again adds the time" 0 "obsidian-vault-$day-[0-9]{4}\.tgz"
expect "label"                       0 "obsidian-vault-$day-before-x\.tgz" before-x
n=$(count)
# Take the timed names for this minute and the next, in case it rolls over.
for t in $(date +%H%M) $(date -v+1M +%H%M); do echo mine > "$D/obsidian-vault-$day-before-x-$t.tgz"; done
expect "all names taken"             1 "already exists" before-x
check  "...existing files untouched" [ "$(cat "$D/obsidian-vault-$day-before-x-"*.tgz | sort -u)" = mine ]
check  "...nothing added"            [ "$(count)" = $((n+2)) ]
check  "first snapshot untouched"    [ "$(md5 -q "$A")" = "$sum" ]
check  "vault unchanged"             [ "$(state "$V")" = "$before" ]
check  "no temp files left"          [ -z "$(find /tmp/ -maxdepth 1 -name 'vault-snapshot.*' -user "$USER" 2>/dev/null)" ]

echo; echo "$pass passed, $failn failed"
[ "$failn" = 0 ]
