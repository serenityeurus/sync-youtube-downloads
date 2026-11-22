#!/usr/bin/env bash
# Tests for sync-youtube-downloads. Usage: tests/test.sh [--help]
set -uo pipefail
if [ "${1:-}" = "--help" ] || [ "${1:-}" = "-h" ]; then
  cat <<'EOF'
Usage: tests/test.sh [-h|--help]

Run the sync-youtube-downloads test suite against the script in the repo root.
Every case works in a fresh temporary directory (removed on exit) and uses
sync-youtube-downloads.example.env as the env file, so no real source,
destination or sync-youtube-downloads.env is touched.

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

Profile=$(sed -n 's/^PROFILE_MUSIC_VIDEOS=//p' "$Root/sync-youtube-downloads.example.env")
export SYD_ENV_FILE="$Root/sync-youtube-downloads.example.env"

cat > "$TmpDir/src.md" <<'X'
# Musicians

https://www.youtube.com/channel/UCaaa # Alpha
- https://www.youtube.com/channel/UCbbb # Beta [missing since 2026-11-01]
https://www.youtube.com/channel/UCccc
https://www.youtube.com/channel/UCaaa # Alpha again
  https://www.youtube.com/channel/UCddd   #  Delta  
some note
X
printf 'https://www.youtube.com/channel/UCccc/ | old # Gamma' > "$TmpDir/dest.txt"   # no trailing newline

"$ScriptPath" "$TmpDir/src.md" "$TmpDir/dest.txt" music-videos 2>/dev/null
check "profile run exit" "$?" 0
check "line 1 kept" "$(sed -n 1p "$TmpDir/dest.txt")" "https://www.youtube.com/channel/UCccc/ | old # Gamma"
check "appended with profile" "$(sed -n 2p "$TmpDir/dest.txt")" "https://www.youtube.com/channel/UCaaa $Profile # Alpha"
check "missing marker kept, bullet dropped" "$(sed -n 3p "$TmpDir/dest.txt")" "https://www.youtube.com/channel/UCbbb $Profile # Beta [missing since 2026-11-01]"
check "trimmed comment" "$(sed -n 4p "$TmpDir/dest.txt")" "https://www.youtube.com/channel/UCddd $Profile #  Delta"
check "line count" "$(wc -l < "$TmpDir/dest.txt" | tr -d ' ')" 4
check "profile string literal" "$Profile" "| --no-match-filters --match-filter title~='(?i)music video|official video' --match-filter \"title!~='(?i)lyric video|visualizer|visualiser' & description~='(?i)music video|official video'\""

Before=$(cksum < "$TmpDir/dest.txt")
"$ScriptPath" "$TmpDir/src.md" "$TmpDir/dest.txt" music-videos 2>/dev/null
check "idempotent" "$(cksum < "$TmpDir/dest.txt")" "$Before"

"$ScriptPath" "$TmpDir/src.md" "$TmpDir/new.txt" 2>/dev/null
check "new dest created" "$(wc -l < "$TmpDir/new.txt" | tr -d ' ')" 4
check "no profile, no comment" "$(sed -n 3p "$TmpDir/new.txt")" "https://www.youtube.com/channel/UCccc"
check "no profile line" "$(sed -n 1p "$TmpDir/new.txt")" "https://www.youtube.com/channel/UCaaa # Alpha"

: > "$TmpDir/empty.txt"; "$ScriptPath" "$TmpDir/src.md" "$TmpDir/empty.txt" 2>/dev/null
check "empty dest" "$(wc -l < "$TmpDir/empty.txt" | tr -d ' ')" 4

DryRunOutput=$("$ScriptPath" --dry-run "$TmpDir/src.md" "$TmpDir/dry.txt" music-videos 2>/dev/null)
check "dry run prints" "$(printf '%s\n' "$DryRunOutput" | wc -l | tr -d ' ')" 4
check "dry run writes nothing" "$([ -e "$TmpDir/dry.txt" ] && echo yes || echo no)" no

"$ScriptPath" "$TmpDir/src.md" "$TmpDir/x.txt" nope 2>/dev/null; check "unknown profile exit" "$?" 2
"$ScriptPath" "$TmpDir/missing" "$TmpDir/x.txt" 2>/dev/null; check "missing source exit" "$?" 1
"$ScriptPath" "$TmpDir/src.md" 2>/dev/null; check "too few args exit" "$?" 2
SYD_ENV_FILE=/nonexistent "$ScriptPath" "$TmpDir/src.md" "$TmpDir/x.txt" music-videos 2>/dev/null; check "missing env file exit" "$?" 2
SYD_ENV_FILE=/nonexistent "$ScriptPath" "$TmpDir/src.md" "$TmpDir/y.txt" 2>/dev/null; check "no profile needs no env file" "$?" 0
"$ScriptPath" --help >/dev/null; check "--help exit" "$?" 0
check "--help has example" "$("$ScriptPath" --help | grep -c '^Example')" 1
check "test --help has example" "$("$Root/tests/test.sh" --help | grep -c '^Example')" 1

# Relative paths that look like awk assignments (name=value) must be read as
# files. Run from inside the tmp dir so the operands stay relative.
mkdir "$TmpDir/eq"
printf 'https://y.com/c/1 # one\n' > "$TmpDir/eq/src"
(cd "$TmpDir/eq" && "$ScriptPath" src 'k=v' 2>/dev/null && "$ScriptPath" src 'k=v' 2>/dev/null)
check "dest named k=v exit" "$?" 0
check "dest named k=v second run appends nothing" "$(wc -l < "$TmpDir/eq/k=v" | tr -d ' ')" 1
cp "$TmpDir/eq/src" "$TmpDir/eq/a=b"
(cd "$TmpDir/eq" && "$ScriptPath" 'a=b' out.txt 2>/dev/null)
check "source named a=b is read" "$(cat "$TmpDir/eq/out.txt" 2>/dev/null)" "https://y.com/c/1 # one"

echo "passed $PassCount, failed $FailCount"
[ "$FailCount" -eq 0 ]
