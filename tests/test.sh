#!/usr/bin/env bash
# Tests for sync-youtube-downloads. Usage: tests/test.sh [--help]
set -uo pipefail
if [ "${1:-}" = "--help" ] || [ "${1:-}" = "-h" ]; then
  cat <<'EOF'
Usage: tests/test.sh [-h|--help]

Run the sync-youtube-downloads test suite against the script in the repo root.
Every case works in a fresh temporary directory (removed on exit) and uses
sync-youtube-downloads.example.env, or an env file written into that
directory, so no real source, destination or sync-youtube-downloads.env is
touched.

Prints one FAIL block per failed check, then "passed N, failed M".
Exit codes: 0 all checks passed, 1 at least one check failed.

Environment: none read. SYD_ENV_FILE is set for the script under test.

Example:
  tests/test.sh        # or: make test (make ci also runs lint)
EOF
  exit 0
fi
Root=$(cd "$(dirname "$0")/.." && pwd)
ScriptPath="$Root/sync-youtube-downloads"
TmpDir=$(mktemp -d); trap 'rm -rf "$TmpDir"' EXIT
PassCount=0; FailCount=0
check() { if [ "$2" = "$3" ]; then PassCount=$((PassCount+1)); else FailCount=$((FailCount+1)); printf 'FAIL: %s\n  want: %s\n  got:  %s\n' "$1" "$3" "$2"; fi; }
# Print a file followed by "." so command substitution keeps trailing newlines.
content() { cat "$1"; printf '.'; }
# Check the blank-line invariants: never two blank lines in a row, which also
# means the file never ends with more than one trailing blank line.
max_blank_run() { awk '/^[ \t]*$/ { run++; if (run > max) max = run; next } { run = 0 } END { print max + 0 }' "$1"; }

ExampleEnv="$Root/sync-youtube-downloads.example.env"
Profile=$(sed -n 's/^PROFILE_MUSIC_VIDEOS=//p' "$ExampleEnv")
Template=$(sed -n 's/^OUTPUT_MUSIC_VIDEOS=//p' "$ExampleEnv")
export SYD_ENV_FILE="$ExampleEnv"
Ua=https://www.youtube.com/channel/UCaaa
Ub=https://www.youtube.com/channel/UCbbb
Uc=https://www.youtube.com/channel/UCccc
Ud=https://www.youtube.com/channel/UCddd

check "example env profile string literal" "$Profile" "| --no-match-filters --match-filter title~='(?i)music video|official video' --match-filter \"title!~='(?i)lyric video|visualizer|visualiser' & description~='(?i)music video|official video'\""
check "example env default template" "$Template" "/downloads/music-videos/%(uploader)s/%(title)s.%(ext)s"
check "example env has commented override" "$(grep -c '^# *OUTPUT_MUSIC_VIDEOS@' "$ExampleEnv")" 1

cat > "$TmpDir/src.md" <<'X'
# Musicians

https://www.youtube.com/channel/UCaaa # Alpha
- https://www.youtube.com/channel/UCbbb # Beta [missing since 2026-11-01]
https://www.youtube.com/channel/UCccc
https://www.youtube.com/channel/UCaaa # Alpha again
  https://www.youtube.com/channel/UCddd   #  Delta  
some note
X

# --- Default template, old-format dest without a trailing newline ----------
printf '%s/ | old # Gamma' "$Uc" > "$TmpDir/dest.txt"
"$ScriptPath" "$TmpDir/src.md" "$TmpDir/dest.txt" music-videos 2>/dev/null
check "default template run exit" "$?" 0
Out=" --output '$Template'"
check "default template layout" "$(content "$TmpDir/dest.txt")" "$Uc/ | old # Gamma

# Alpha
$Ua $Profile$Out

# Beta [missing since 2026-11-01]
$Ub $Profile$Out

#  Delta
$Ud $Profile$Out

."
check "default run blank runs" "$(max_blank_run "$TmpDir/dest.txt")" 1

# --- Idempotency ------------------------------------------------------------
Before=$(cksum < "$TmpDir/dest.txt")
"$ScriptPath" "$TmpDir/src.md" "$TmpDir/dest.txt" music-videos 2>/dev/null
check "idempotent exit" "$?" 0
check "idempotent" "$(cksum < "$TmpDir/dest.txt")" "$Before"
check "idempotent dry run prints nothing" "$("$ScriptPath" -n "$TmpDir/src.md" "$TmpDir/dest.txt" music-videos 2>/dev/null; printf .)" "."

# --- No profile: no profile string, no output template ----------------------
"$ScriptPath" "$TmpDir/src.md" "$TmpDir/new.txt" 2>/dev/null
check "no profile, missing dest" "$(content "$TmpDir/new.txt")" "# Alpha
$Ua

# Beta [missing since 2026-11-01]
$Ub

$Uc

#  Delta
$Ud

."

# --- Empty dest: no leading blank line ---------------------------------------
: > "$TmpDir/empty.txt"; "$ScriptPath" "$TmpDir/src.md" "$TmpDir/empty.txt" 2>/dev/null
check "empty dest same as missing dest" "$(content "$TmpDir/empty.txt")" "$(content "$TmpDir/new.txt")"

# --- Dest already ending in a blank line: no extra separator ----------------
printf '# Zed\nhttps://z.com/c/z\n\n' > "$TmpDir/blank-end.txt"
printf 'https://y.com/c/1 # one\nhttps://y.com/c/2\n' > "$TmpDir/small.md"
"$ScriptPath" "$TmpDir/small.md" "$TmpDir/blank-end.txt" 2>/dev/null
check "dest ending in blank line" "$(content "$TmpDir/blank-end.txt")" "# Zed
https://z.com/c/z

# one
https://y.com/c/1

https://y.com/c/2

."
# Whitespace-only last line counts as blank too.
printf 'https://z.com/c/z\n  \n' > "$TmpDir/ws-end.txt"
"$ScriptPath" "$TmpDir/small.md" "$TmpDir/ws-end.txt" 2>/dev/null
check "dest ending in whitespace line" "$(max_blank_run "$TmpDir/ws-end.txt")" 1
# Dest with a trailing newline but no blank line gets exactly one separator.
printf 'https://z.com/c/z # Zed\n' > "$TmpDir/nl-end.txt"
"$ScriptPath" "$TmpDir/small.md" "$TmpDir/nl-end.txt" 2>/dev/null
check "dest ending in newline" "$(content "$TmpDir/nl-end.txt")" "https://z.com/c/z # Zed

# one
https://y.com/c/1

https://y.com/c/2

."

# --- Dedup against a new-format dest ----------------------------------------
cat > "$TmpDir/new-format.txt" <<X
# Alpha
$Ua $Profile$Out

$Uc $Profile$Out

X
"$ScriptPath" "$TmpDir/src.md" "$TmpDir/new-format.txt" music-videos 2>/dev/null
check "new-format dedup appends only new" "$(grep -cE '^https?://' "$TmpDir/new-format.txt")" 4
check "new-format dedup no Alpha dup" "$(grep -c '^# Alpha$' "$TmpDir/new-format.txt")" 1
check "new-format dedup blank runs" "$(max_blank_run "$TmpDir/new-format.txt")" 1
Before=$(cksum < "$TmpDir/new-format.txt")
"$ScriptPath" "$TmpDir/src.md" "$TmpDir/new-format.txt" music-videos 2>/dev/null
check "new-format idempotent" "$(cksum < "$TmpDir/new-format.txt")" "$Before"
# A "# URL" line is a name/comment, not a channel line, so it doesn't dedup.
printf '# %s\n' "https://y.com/c/1" > "$TmpDir/commented.txt"
"$ScriptPath" "$TmpDir/small.md" "$TmpDir/commented.txt" 2>/dev/null
check "commented URL is not a channel line" "$(grep -c '^https://y.com/c/1$' "$TmpDir/commented.txt")" 1

# --- Dry run prints exactly the blocks --------------------------------------
DryRunOutput=$("$ScriptPath" --dry-run "$TmpDir/src.md" "$TmpDir/dry.txt" music-videos 2>/dev/null; printf .)
"$ScriptPath" "$TmpDir/src.md" "$TmpDir/real.txt" music-videos 2>/dev/null
check "dry run prints the blocks" "$DryRunOutput" "$(content "$TmpDir/real.txt")"
check "dry run writes nothing" "$([ -e "$TmpDir/dry.txt" ] && echo yes || echo no)" no

# --- Per-channel overrides, quoting, env parsing ----------------------------
cat > "$TmpDir/t.env" <<'X'
PROFILE_TV=--tv
OUTPUT_TV=/d/tv/%(title)s.%(ext)s
OUTPUT_TV@UCbbb=/d/first/%(title)s.%(ext)s
OUTPUT_TV@UCbbb=/d/b/%(title)s.%(ext)s
export OUTPUT_TV@@handle=/d/handle/%(title)s.%(ext)s
OUTPUT_TV@ucaaa=/d/wrong-case
OUTPUT_TV@UCeee=
OUTPUT_TVX=/d/prefix-collision
PROFILE_PLAIN=--plain
OUTPUT_PLAINX=/d/prefix-collision
OUTPUT_PLAIN_X=/d/prefix-collision
PROFILE_Q=--q
OUTPUT_Q=/d/it's here/%(title)s & \n $HOME.%(ext)s
X
printf 'OUTPUT_TV@UCddd=/d/crlf/%%(id)s\r\n' >> "$TmpDir/t.env"
cat > "$TmpDir/tv.md" <<'X'
https://www.youtube.com/channel/UCaaa # Alpha
https://www.youtube.com/channel/UCbbb/ # Beta
https://www.youtube.com/@handle/ # Handle
https://www.youtube.com/channel/UCddd # Delta
https://www.youtube.com/channel/UCeee # Echo
X
"$ScriptPath" -e "$TmpDir/t.env" "$TmpDir/tv.md" "$TmpDir/tv.txt" tv 2>/dev/null
check "override run exit" "$?" 0
check "overrides" "$(content "$TmpDir/tv.txt")" "# Alpha
$Ua --tv --output '/d/tv/%(title)s.%(ext)s'

# Beta
$Ub/ --tv --output '/d/b/%(title)s.%(ext)s'

# Handle
https://www.youtube.com/@handle/ --tv --output '/d/handle/%(title)s.%(ext)s'

# Delta
$Ud --tv --output '/d/crlf/%(id)s'

# Echo
https://www.youtube.com/channel/UCeee --tv

."

"$ScriptPath" -e "$TmpDir/t.env" "$TmpDir/tv.md" "$TmpDir/plain.txt" plain 2>/dev/null
check "profile without OUTPUT" "$(sed -n 2p "$TmpDir/plain.txt")" "$Ua --plain"
check "profile without OUTPUT has no --output" "$(grep -c -- '--output' "$TmpDir/plain.txt")" 0

"$ScriptPath" -e "$TmpDir/t.env" "$TmpDir/tv.md" "$TmpDir/q.txt" q 2>/dev/null
QLine=$(sed -n 2p "$TmpDir/q.txt")
check "template with quote is shell-quoted" "$QLine" "$Ua --q --output '/d/it'\\''s here/%(title)s & \\n \$HOME.%(ext)s'"
# Round-trip: the shell must read the quoted word back as the literal template.
eval "set -- ${QLine#"$Ua --q "}"
check "quoted template round-trips" "$2" '/d/it'"'"'s here/%(title)s & \n $HOME.%(ext)s'
check "quoted template is one word" "$#" 2

# --- Errors and options (unchanged behavior) --------------------------------
"$ScriptPath" "$TmpDir/src.md" "$TmpDir/x.txt" nope 2>/dev/null; check "unknown profile exit" "$?" 2
"$ScriptPath" "$TmpDir/missing" "$TmpDir/x.txt" 2>/dev/null; check "missing source exit" "$?" 1
"$ScriptPath" "$TmpDir/src.md" 2>/dev/null; check "too few args exit" "$?" 2
SYD_ENV_FILE=/nonexistent "$ScriptPath" "$TmpDir/src.md" "$TmpDir/x.txt" music-videos 2>/dev/null; check "missing env file exit" "$?" 2
SYD_ENV_FILE=/nonexistent "$ScriptPath" "$TmpDir/src.md" "$TmpDir/y.txt" 2>/dev/null; check "no profile needs no env file" "$?" 0
"$ScriptPath" --help >/dev/null; check "--help exit" "$?" 0
check "--help has example" "$("$ScriptPath" --help | grep -c '^Example')" 1
check "--help documents OUTPUT_" "$("$ScriptPath" --help | grep -c 'OUTPUT_<NAME>@<channel-key>')" 1
check "test --help has example" "$("$Root/tests/test.sh" --help | grep -c '^Example')" 1

# Relative paths that look like awk assignments (name=value) must be read as
# files. Run from inside the tmp dir so the operands stay relative.
mkdir "$TmpDir/eq"
printf 'https://y.com/c/1 # one\n' > "$TmpDir/eq/src"
(cd "$TmpDir/eq" && "$ScriptPath" src 'k=v' 2>/dev/null && "$ScriptPath" src 'k=v' 2>/dev/null)
check "dest named k=v exit" "$?" 0
check "dest named k=v second run appends nothing" "$(content "$TmpDir/eq/k=v")" "# one
https://y.com/c/1

."
cp "$TmpDir/eq/src" "$TmpDir/eq/a=b"
(cd "$TmpDir/eq" && "$ScriptPath" 'a=b' out.txt 2>/dev/null)
check "source named a=b is read" "$(sed -n 2p "$TmpDir/eq/out.txt" 2>/dev/null)" "https://y.com/c/1"

echo "passed $PassCount, failed $FailCount"
[ "$FailCount" -eq 0 ]
