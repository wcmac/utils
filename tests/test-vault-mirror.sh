#!/bin/bash
# Tests for bin/vault-mirror. Run by hand after changing it:
#
#     tests/test-vault-mirror.sh
#
# Uses throwaway folders and its own config and lock, so your real vault and
# mirror are never touched. Files can't be made cloud-only by hand, so the
# tests have vault-mirror look for the "hidden" file flag instead.

set -u
REPO="$(cd "$(dirname "$0")/.." && pwd)"
M="$REPO/bin/vault-mirror"
T="$(cd "$(mktemp -d /tmp/vault-mirror-test.XXXXXX)" && pwd -P)"
trap 'chmod -R u+rwx "$T"; /bin/rm -rf "$T"' EXIT

export VAULT_MIRROR_CONFIG="$T/config" VAULT_MIRROR_LOCK="$T/lock"
export VAULT_MIRROR_CLOUD_ONLY_FLAG=hidden
V="$T/Bob's Vault"; D="$T/My Drive/obsidian"

pass=0; failn=0
ok()  { echo "PASS: $1"; pass=$((pass+1)); }
bad() { echo "FAIL: $1"; failn=$((failn+1)); }
check() { local desc=$1; shift; if "$@"; then ok "$desc"; else bad "$desc"; fi; }
expect() {  # expect DESC WANT-RC PATTERN [ARGS...]
    local desc=$1 want=$2 pat=$3; shift 3
    out=$("$M" "$@" 2>&1 </dev/null); rc=$?
    if [ "$rc" = "$want" ] && grep -qE -- "$pat" <<<"$out"; then ok "$desc"
    else bad "$desc (rc=$rc)"; echo "$out" | sed 's/^/    | /'; fi
}
config() { printf 'vault = %s\nmirror = %s\n' "$1" "$2" > "$VAULT_MIRROR_CONFIG"; }
state() { (cd "$1" && find . -exec stat -f '%N %z %m %p' {} + | sort; find . -type f -exec cat {} + | md5); }

# ── Fixtures ─────────────────────────────────────────────────────────────────

mkdir -p "$V/.obsidian/plugins/p" "$V/sub dir" "$V/.trash" "$V/.git" \
         "$D/.obsidian" "$D/old" "$T/wrong"
echo one > "$V/it's é.md"; echo two > "$V/sub dir/b.md"; echo s > "$V/.obsidian/app.json"
echo p > "$V/.obsidian/plugins/p/main.js"
for f in .trash/t .git/g .DS_Store "sub dir/._b.md" .obsidian/workspace.json \
         ".obsidian/workspace 2.json" .obsidian/copilot-index-1.json; do echo x > "$V/$f"; done
echo x > "$D/.obsidian/copilot-index-0.json"; echo x > "$D/.DS_Store"
echo x > "$D/old/gone.md"; echo stale > "$D/it's é.md"
touch -t 202001010000 "$D/it's é.md"

# ── Refusals ─────────────────────────────────────────────────────────────────

before=$(state "$D")
expect "no config"                    1 "config file not found"
config "$V" "$T/nope/obsidian";  expect "missing mirror"         1 "mirror folder not found"
config "$T/nope" "$D";           expect "missing vault"          1 "vault not found"
config "$V" "$T/wrong";          expect "wrong mirror name"      1 "must be named 'obsidian'"
config "$T/wrong" "$D";          expect "not a vault"            1 "not an Obsidian vault"
config "$V" "Drive/obsidian";    expect "relative path"          1 "absolute path"
mkdir "$V/obsidian"
config "$V" "$V/obsidian";       expect "mirror inside vault"    1 "inside the vault"
ln -s "$V/obsidian" "$T/obsidian"
config "$V" "$T/obsidian";       expect "...through a symlink"   1 "inside the vault"
rmdir "$V/obsidian"; rm "$T/obsidian"
mkdir -p "$T/obsidian/v/.obsidian"
config "$T/obsidian/v" "$T/obsidian"; expect "vault inside mirror" 1 "inside the mirror"
printf 'vault = %s\n' "$V" > "$T/config"; expect "missing setting" 1 "no value for 'mirror'"
config "$V" "$D"
expect "unknown option"               2 "usage:" --delete
chflags hidden "$V/sub dir/b.md"
expect "cloud-only file"              1 "1 vault items are cloud-only"
check  "...is listed"                 grep -q '^  sub dir/b.md$' <<<"$out"
expect "...also refused in a dry run" 1 "cloud-only" -n
chflags nohidden "$V/sub dir/b.md"
exec 8>>"$T/lock"; lockf -s -t 0 8
expect "second run at once"           1 "another run is in progress"
exec 8>&-
check  "refusals changed nothing"     [ "$(state "$D")" = "$before" ]

# ── Sync ─────────────────────────────────────────────────────────────────────

vault_before=$(state "$V")
expect "dry run (lock file left behind)"  0 "would copy 4 files and delete 3; 4 files" -n
check  "...lists deletions"           grep -q 'deleting old/gone.md' <<<"$out"
check  "...changed nothing"           [ "$(state "$D")" = "$before" ]
expect "real run"                     0 "^Copied 4 files, deleted 3; 4 files"
want="./.obsidian/app.json
./.obsidian/plugins/p/main.js
./it's é.md
./sub dir/b.md"
check  "...mirror holds exactly the right files" \
       [ "$(cd "$D" && find . -type f | LC_ALL=C sort)" = "$want" ]
check  "...stale file updated"        cmp -s "$V/it's é.md" "$D/it's é.md"
check  "...vault unchanged"           [ "$(state "$V")" = "$vault_before" ]
expect "nothing to do"                0 "^Copied 0 files, deleted 0"
rm "$V/sub dir/b.md"; echo new > "$V/new.md"
expect "add and delete"               0 "^Copied 1 files, deleted 1"

echo z > "$V/locked.md"; chmod 000 "$V/locked.md"
expect "unreadable file fails"        1 "FAILED: rsync"
chmod 600 "$V/locked.md"
mkdir "$V/priv"; echo k > "$V/priv/k.md"; "$M" >/dev/null 2>&1; chmod 000 "$V/priv"
expect "unreadable folder refused"    1 "could not read the whole vault"
check  "...its mirror copy is kept"   [ -f "$D/priv/k.md" ]
chmod 700 "$V/priv"

echo; echo "$pass passed, $failn failed"
[ "$failn" = 0 ]
