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
V="$T/Bob's Vault"; D="$T/My Drive/obsidian-gemini/vault-mirror"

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
echo a > "$D/../AGENTS.md"; mkdir "$D/../inbox"; echo i > "$D/../inbox/i.json"    # not the mirror's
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
G=obsidian-gemini/vault-mirror; misnamed="must be named 'vault-mirror' inside 'obsidian-gemini'"
config "$V" "$T/nope/$G";        expect "missing mirror"         1 "mirror folder not found"
config "$T/nope" "$D";           expect "missing vault"          1 "vault not found"
mkdir -p "$T/n/obsidian" "$T/n/vault-mirror" "$T/n/obsidian-gemini/obsidian" "$T/n/$G/vault-mirror" \
         "$T/n/my-obsidian-gemini/vault-mirror" "$T/n/obsidian-gemini/my-vault-mirror"
for d in "$T/wrong" "$T/n/obsidian" "$T/n/obsidian-gemini/obsidian" "$T/n/vault-mirror" \
         "$T/n/$G/vault-mirror" "$T/n/my-obsidian-gemini/vault-mirror" \
         "$T/n/obsidian-gemini/my-vault-mirror"; do
    config "$V" "$d";            expect "refuses ${d#"$T/"}"     1 "$misnamed"
done
config "$V" "$(dirname "$D")";   expect "refuses the holder folder" 1 "$misnamed"
mkdir -p "$T/n/l/obsidian-gemini"
ln -s "$T/n/obsidian" "$T/n/l/$G"
config "$V" "$T/n/l/$G";         expect "right name, but a link elsewhere" 1 "$misnamed"
config "$T/wrong" "$D";          expect "not a vault"            1 "not an Obsidian vault"
config "$V" "Drive/$G";          expect "relative path"          1 "absolute path"
mkdir -p "$V/$G"
config "$V" "$V/$G";             expect "mirror inside vault"    1 "inside the vault"
ln -s "$V/$G" "$T/link"
config "$V" "$T/link";           expect "...through a symlink"   1 "inside the vault"
rm -r "$V/obsidian-gemini"; rm "$T/link"
mkdir -p "$T/$G/v/.obsidian"
config "$T/$G/v" "$T/$G";        expect "vault inside mirror"    1 "inside the mirror"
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

# ── Deletion limit ───────────────────────────────────────────────────────────

# refill N: a vault with one unmirrored file, and N extra files (in a folder,
# which mustn't count) that only the mirror has.
refill() {
    local i
    rm -rf "$V" "$D"; mkdir -p "$V/.obsidian" "$D/x"
    echo k > "$V/keep.md"; cp -p "$V/keep.md" "$D/"; echo c > "$V/tocopy.md"
    for ((i = 1; i <= $1; i++)); do echo $i > "$D/x/$i.md"; done
    before=$(state "$D")
}
unchanged() { [ "$(state "$D")" = "$before" ]; }
limit() { config "$V" "$D"; echo "max_deletions = $1" >> "$VAULT_MIRROR_CONFIG"; }

config "$V" "$D"
refill 51
expect "one over the default limit"   1 "REFUSED.* 51 files .*limit of 50"
check  "...lists the files"           [ "$(grep -c 'deleting x/[0-9]*\.md$' <<<"$out")" = 51 ]
check  "...says how to go ahead"      grep -q -- "--allow-deletions 51" <<<"$out"
check  "...changed nothing"           unchanged
expect "dry run over the limit"       0 "would be REFUSED: 51 .*limit of 50" -n
check  "...still lists everything"    grep -q '^>f.* tocopy.md' <<<"$out"
check  "...changed nothing"           unchanged
expect "--allow-deletions too low"    1 "REFUSED.*limit of 50" --allow-deletions 50
expect "--allow-deletions 0"          1 "REFUSED.*limit of 0" --allow-deletions 0
expect "--allow-deletions, no number" 2 "needs a whole number" --allow-deletions
for v in -n all 5x -1 1.5 '' 99999999999999999999; do
    expect "--allow-deletions '$v'"   2 "needs a whole number" --allow-deletions "$v"
done
check  "...none changed anything"     unchanged
expect "dry run with enough allowed"  0 "would copy 1 files and delete 51" -n --allow-deletions 51
check  "...isn't called refused"      [ "$(grep -c REFUSED <<<"$out")" = 0 ]
expect "--allow-deletions just enough" 0 "^Copied 1 files, deleted 51" --allow-deletions 51
refill 50
expect "exactly at the default limit" 0 "^Copied 1 files, deleted 50"
check  "...no warning in a dry run"   [ "$("$M" -n | grep -c REFUSED)" = 0 ]

refill 60; mv "$D/x"/*.md "$V/"; "$M" >/dev/null; rm "$V"/[1-9]*.md; before=$(state "$D")
expect "vault nearly emptied"         1 "REFUSED.* 60 files"
check  "...changed nothing"           unchanged

refill 3
limit 2;    expect "config limit used"            1 "REFUSED.* 3 files .*limit of 2"
            expect "...overridden for one run"    0 "would copy 1 files and delete 3" -n --allow-deletions 3
limit 0;    expect "0 blocks any deletion"        1 "REFUSED.* 3 files .*limit of 0"
for v in lots -1 2.5 '' "5 0"; do
    limit "$v"; expect "bad config limit '$v'"    1 "max_deletions"
done
expect "...even with --allow-deletions"           1 "max_deletions" --allow-deletions 9
limit 5; echo "max_deletions = 6" >> "$T/config"
            expect "config limit set twice"       1 "more than once"
check  "...none changed anything"     unchanged
limit 08;   expect "leading zero is decimal"      0 "^Copied 1 files, deleted 3"
refill 0
limit 0;    expect "0 still copies"               0 "^Copied 1 files, deleted 0"

refill 0; limit 2; for i in 1 2; do echo > "$D/$(printf 'e\xcc\x81')$i.md"; done; echo > "$D/$(printf 'a\nb')"
expect "odd names are all counted"    1 "REFUSED.* 3 files"

# The vault changes between the count and the real run: stand in for rsync
# with a function that deletes vault files just before the real run.
rsync() {
    case " $* " in *" -n "*|*" --list-only "*) ;; *) rm -f "$TEST_VAULT"/late*.md ;; esac
    command rsync "$@"
}
export -f rsync; export TEST_VAULT="$V"
late() { refill 0; for i in 1 2 3; do echo $i > "$V/late$i.md"; cp -p "$V/late$i.md" "$D/"; done; }
late; limit 2
expect "backstop stops late deletions" 1 "FAILED: the vault changed"
check  "...at the limit"              [ "$(ls "$D" | grep -c late)" = 1 ]
for extra in "" x; do    # with and without an old folder to delete
    late; limit 0; rmdir "$D/x"; [ -z "$extra" ] || mkdir "$D/$extra"
    expect "backstop, limit 0${extra:+, old folder}" 1 "FAILED: the vault changed"
    check  "...deletes no files"      [ "$(ls "$D" | grep -c late)" = 3 ]
done
unset -f rsync

rm -rf "$V" "$D"; mkdir -p "$V/.obsidian" "$D"; echo k > "$V/k.md"; config "$V" "$D"
rsync() { case " $* " in *" -n "*) return 23 ;; esac; command rsync "$@"; }
export -f rsync
expect "failed dry run stops"         1 "dry run exited with code 23; nothing was changed"
check  "...before copying"            [ -z "$(ls "$D")" ]
unset -f rsync

check  "AGENTS.md and inbox left alone" \
       [ "$(cat "$D/../AGENTS.md" "$D/../inbox/i.json")" = "a
i" ]

echo; echo "$pass passed, $failn failed"
[ "$failn" = 0 ]
