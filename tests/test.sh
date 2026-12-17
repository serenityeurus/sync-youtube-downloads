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

Environment:
  TMPDIR   where mktemp creates the case directory (default /tmp). When the
           suite runs as root (or can otherwise read mode-000 files), the
           unreadable- and unwritable-destination cases run the script as
           the user nobody
           via setpriv, runuser or sudo -n, so nobody must be able to reach
           that directory; if not, those cases are skipped with the reason.
  SYD_TEST_MULTIBYTE_LOCALE  when set (e.g. C.UTF-8), the BOM cases also run
           with awk forced to LC_ALL=<locale>, plus a check that fails unless
           that awk counts the BOM as one character. Unset, nothing changes.
           make test-gawk sets it.
  SYD_ENV_FILE is set (not read) for the script under test, and
  SYD_TEST_MULTIBYTE_AWK for the multibyte awk wrapper.

Example:
  tests/test.sh        # or: make test (make ci also runs lint)
  make test-gawk       # the suite again with gawk, BOM cases multibyte
EOF
  exit 0
fi
Root=$(cd "$(dirname "$0")/.." && pwd)
ScriptPath="$Root/sync-youtube-downloads"
TmpDir=$(mktemp -d)
# PID of the background process that holds stdin open in the "open" stdin
# case below. Stopped and reaped by stop_stdin_holder, and again on any exit
# (including failures and INT/TERM) so no stray sleep outlives the suite.
# SIGKILL, not SIGTERM: until a reader opens the FIFO the holder is still a
# forked bash blocked in open(), with this script's TERM trap inherited, so
# it would catch SIGTERM, keep blocking, and the wait below would hang.
StdinHolderPid=
stop_stdin_holder() {
  if [ -n "$StdinHolderPid" ]; then
    kill -KILL "$StdinHolderPid" 2>/dev/null
    wait "$StdinHolderPid" 2>/dev/null
    StdinHolderPid=
  fi
}
trap 'stop_stdin_holder; rm -rf "$TmpDir"' EXIT
trap 'exit 130' INT; trap 'exit 143' TERM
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
# The $HOME in the expected value is literal on purpose.
# shellcheck disable=SC2016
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

# A dest that exists but can't be read (chmod 000, or write-only 200) fails
# up front through die: exit 1, one clear message, no awk error, file
# unchanged. Both modes are checked in real and dry-run mode.
#
# The case only means something for a process that file modes actually stop.
# Root, and a non-root process with CAP_DAC_OVERRIDE or CAP_DAC_READ_SEARCH,
# read a mode-000 file anyway (CI runs as root in node:22-bookworm). So the
# decision tests the effect, not `id -u`: if this process can read a mode-000
# file, the script runs as the unprivileged user "nobody" instead, through
# the first of setpriv, runuser or sudo -n that works here and really can't
# read the file. With no working route, they are skipped with the reason.
# Under fakeroot (`id -u` says 0) chmod itself is faked and the real file
# stays readable, and so are setuid calls, so the probe sees a readable file
# and no route: that is a skip, not a failure.
# The nobody route also needs this process to chown the dests to nobody (see
# the 200 and file-400 cases). Root without CAP_CHOWN (e.g. docker run
# --cap-drop CHOWN) can read mode-000 files but can't chown, and a dest left
# owned by root turns the 200 case into a copy of 000, so a write-only
# regression would pass. A scratch file is chowned to nobody before any
# route is tried: if that fails, the cases are skipped with the reason, and
# a later per-case chown that still fails counts as a FAIL, never a pass.
# The setup, chmod and checks stay in this process; only the script runs as
# nobody, from a copy, since the checkout's directories need not be
# traversable by nobody (the copy is the same bytes, and these cases pass no
# profile, so the script's own directory isn't used).
UnreadableDir="$TmpDir/unreadable"
mkdir "$UnreadableDir"
printf 'https://y.com/c/1 # one\n' > "$UnreadableDir/src.md"
printf 'probe\n' > "$UnreadableDir/probe"
chmod 000 "$UnreadableDir/probe"
# Succeed if the command prefix in "$@" (none: this process) can read the
# mode-000 probe, by the script's own check (bash's -r) or by actually
# opening it. The $1 is expanded by the inner bash, so the quotes are single.
# shellcheck disable=SC2016
probe_readable() {
  ${1+"$@"} bash -c '[ -r "$1" ] || cat -- "$1" >/dev/null 2>&1' bash "$UnreadableDir/probe" 2>/dev/null
}
# Hand a case's dest to nobody; a failure is counted as a FAIL (with chown's
# own message on stderr), so the case can't pass on a root-owned dest.
chown_to_nobody() {
  chown "$NobodyUid:$NobodyGid" "$1" || {
    FailCount=$((FailCount+1))
    printf 'FAIL: chown %s to nobody (%s:%s)\n' "$1" "$NobodyUid" "$NobodyGid"
  }
}
AsUser=(); UnreadableScript="$ScriptPath"; UnreadableSkip=
if probe_readable; then
  printf 'probe\n' > "$UnreadableDir/chown-probe"
  if ! NobodyUid=$(id -u nobody 2>/dev/null) || ! NobodyGid=$(id -g nobody 2>/dev/null); then
    UnreadableSkip="no 'nobody' user to run them as"
  elif ! chown "$NobodyUid:$NobodyGid" "$UnreadableDir/chown-probe" 2>/dev/null; then
    UnreadableSkip="this process can't chown a file to nobody (no CAP_CHOWN?), which the nobody route needs"
  else
    # Let nobody reach the case files: traverse the tmp dir, read the dir,
    # the source and the script copy. The dests get their modes per case.
    chmod 711 "$TmpDir"; chmod 755 "$UnreadableDir"; chmod 644 "$UnreadableDir/src.md"
    cp "$ScriptPath" "$UnreadableDir/sync-youtube-downloads"
    chmod 755 "$UnreadableDir/sync-youtube-downloads"
    RouteRanButCantReach=
    for Runner in setpriv runuser sudo; do
      command -v "$Runner" >/dev/null || continue
      case "$Runner" in
        setpriv) AsUser=(setpriv "--reuid=$NobodyUid" "--regid=$NobodyGid" --clear-groups --) ;;
        runuser) AsUser=(runuser -u nobody --) ;;
        sudo) AsUser=(sudo -n -u nobody --) ;;
      esac
      # Positive control first: a route only counts if nobody can reach
      # the source and the script copy. Otherwise "can't read the probe"
      # would also be true when nobody can't traverse the tmp dir at all
      # (e.g. TMPDIR under /root), and every case would fail for that
      # reason instead of the mode under test.
      if "${AsUser[@]}" true 2>/dev/null; then
        if "${AsUser[@]}" test -r "$UnreadableDir/src.md" 2>/dev/null \
          && "${AsUser[@]}" test -x "$UnreadableDir/sync-youtube-downloads" 2>/dev/null; then
          if ! probe_readable "${AsUser[@]}"; then
            UnreadableScript="$UnreadableDir/sync-youtube-downloads"
            echo "note: unreadable and unwritable dest tests run as nobody via $Runner (this process can read mode-000 files)"
            break
          fi
        else
          RouteRanButCantReach=$Runner
        fi
      fi
      AsUser=()
    done
    if [ ${#AsUser[@]} -eq 0 ]; then
      if [ -n "$RouteRanButCantReach" ]; then
        UnreadableSkip="nobody (via $RouteRanButCantReach) can't reach the case files under $TmpDir; set TMPDIR to a directory nobody can traverse"
      else
        UnreadableSkip="no working setpriv, runuser or sudo -n route to an unprivileged user"
      fi
    fi
  fi
fi
if [ -n "$UnreadableSkip" ]; then
  echo "skip: unreadable and unwritable dest tests (a mode-000 file is readable here, uid $(id -u); $UnreadableSkip)"
else
  for Mode in 000 200; do
    for RunMode in real dry; do
      Dest="$TmpDir/unreadable/dest-$Mode-$RunMode.txt"
      printf 'https://z.com/c/z # Zed\n' > "$Dest"
      DestBefore=$(cksum < "$Dest")
      # On the nobody route, nobody must own dest, or mode 200 (write-only)
      # leaves nobody with no access at all and the case is a copy of 000.
      [ ${#AsUser[@]} -eq 0 ] || chown_to_nobody "$Dest"
      chmod "$Mode" "$Dest"
      DryFlag=(); [ "$RunMode" = dry ] && DryFlag=(-n)
      UnreadableOut=$(${AsUser[@]+"${AsUser[@]}"} "$UnreadableScript" ${DryFlag[@]+"${DryFlag[@]}"} "$TmpDir/unreadable/src.md" "$Dest" 2>"$TmpDir/unreadable/err"; printf 'exit=%s' "$?")
      chmod 600 "$Dest"
      check "unreadable dest ($Mode, $RunMode) exit" "$UnreadableOut" "exit=1"
      check "unreadable dest ($Mode, $RunMode) message" "$(cat "$TmpDir/unreadable/err")" "sync-youtube-downloads: error: destination file not readable: $Dest"
      check "unreadable dest ($Mode, $RunMode) unchanged" "$(cksum < "$Dest")" "$DestBefore"
    done
  done

  # A dest that can't be written (issue #16) fails up front through die the
  # same way: exit 1, "cannot write <path>", nothing on stdout (so a dry run
  # never says "would append"), no raw shell "Permission denied", dest
  # unchanged. Shapes:
  #   file-400   existing, readable, read-only file. On the nobody route
  #              nobody owns it, so only the write bit is missing.
  #   dir-000    existing file inside a mode-000 directory: it can't even
  #              be stat'ed, so the script sees it as missing.
  #   newdir-555 missing dest in a directory that can't be written, so it
  #              can't be created.
  # Same route as above: whatever lets this process read a mode-000 file
  # (root, CAP_DAC_OVERRIDE, CAP_DAC_READ_SEARCH) also lets it write a
  # mode-400 file or search a mode-000 dir, and without either capability
  # it can do neither. Each case dir is put back to 755 before the checks so
  # the checks and the EXIT cleanup can reach it.
  for Shape in file-400 dir-000 newdir-555; do
    for RunMode in real dry; do
      CaseDir="$UnreadableDir/$Shape-$RunMode"
      Dest="$CaseDir/dest.txt"
      mkdir "$CaseDir"; chmod 755 "$CaseDir"
      DestBefore=absent
      if [ "$Shape" != newdir-555 ]; then
        printf 'https://z.com/c/z # Zed\n' > "$Dest"
        DestBefore=$(cksum < "$Dest")
      fi
      case "$Shape" in
        file-400)
          [ ${#AsUser[@]} -eq 0 ] || chown_to_nobody "$Dest"
          chmod 400 "$Dest" ;;
        dir-000) chmod 000 "$CaseDir" ;;
        newdir-555) chmod 555 "$CaseDir" ;;
      esac
      DryFlag=(); [ "$RunMode" = dry ] && DryFlag=(-n)
      UnwritableOut=$(${AsUser[@]+"${AsUser[@]}"} "$UnreadableScript" ${DryFlag[@]+"${DryFlag[@]}"} "$UnreadableDir/src.md" "$Dest" 2>"$UnreadableDir/err"; printf 'exit=%s' "$?")
      chmod 755 "$CaseDir"
      [ -e "$Dest" ] && chmod 600 "$Dest"
      check "unwritable dest ($Shape, $RunMode) exit, no stdout" "$UnwritableOut" "exit=1"
      check "unwritable dest ($Shape, $RunMode) message" "$(cat "$UnreadableDir/err")" "sync-youtube-downloads: error: cannot write $Dest"
      check "unwritable dest ($Shape, $RunMode) unchanged" "$([ -e "$Dest" ] && cksum < "$Dest" || echo absent)" "$DestBefore"
    done
  done
fi

# A dangling symlink dest (issue #16) is an error in real and dry-run mode,
# never "would append": exit 1, nothing on stdout, the link untouched and its
# target not created. Two targets: one in a missing directory (a real append
# would fail), and one in an existing directory, where a plain ">>" would
# follow the link and quietly create the target file. Needs no privilege
# drop: neither case depends on file modes.
mkdir "$TmpDir/dangling"
printf 'https://y.com/c/1 # one\n' > "$TmpDir/dangling/src.md"
for LinkShape in missing-dir existing-dir; do
  for RunMode in real dry; do
    Link="$TmpDir/dangling/$LinkShape-$RunMode.txt"
    case "$LinkShape" in
      missing-dir) LinkTarget="$TmpDir/dangling/nowhere/$RunMode.txt" ;;
      existing-dir) LinkTarget="$TmpDir/dangling/target-$RunMode.txt" ;;
    esac
    ln -s "$LinkTarget" "$Link"
    DryFlag=(); [ "$RunMode" = dry ] && DryFlag=(-n)
    DanglingOut=$("$ScriptPath" ${DryFlag[@]+"${DryFlag[@]}"} "$TmpDir/dangling/src.md" "$Link" 2>"$TmpDir/dangling/err"; printf 'exit=%s' "$?")
    check "dangling symlink dest ($LinkShape, $RunMode) exit, no stdout" "$DanglingOut" "exit=1"
    check "dangling symlink dest ($LinkShape, $RunMode) message" "$(cat "$TmpDir/dangling/err")" "sync-youtube-downloads: error: destination is a dangling symlink (target missing or unreachable): $Link"
    check "dangling symlink dest ($LinkShape, $RunMode) target not created" "$([ -e "$LinkTarget" ] && echo created || echo absent)" absent
    check "dangling symlink dest ($LinkShape, $RunMode) link unchanged" "$(readlink -- "$Link")" "$LinkTarget"
  done
done
# An empty dest or one ending in "/" (issue #28) names a directory, not a
# file, so it is rejected before anything is checked or read, in real and
# dry-run mode alike: exit 1, one error line, nothing on stdout, nothing
# created. Before the fix the dry run said "would append" (exit 0) for ""
# and newname/ while the real run failed with "cannot write". Run from
# inside the case dir so the relative operands resolve there.
mkdir -p "$TmpDir/slash/dir"
printf 'https://y.com/c/1 # one\n' > "$TmpDir/slash/src.md"
for SlashShape in empty newname-slash dir-slash dir-double-slash; do
  case "$SlashShape" in
    empty) SlashDest=""; SlashMsg="destination is empty" ;;
    newname-slash) SlashDest="newname/" ;;
    dir-slash) SlashDest="dir/" ;;
    dir-double-slash) SlashDest="dir//" ;;
  esac
  [ "$SlashShape" = empty ] || SlashMsg="destination ends with '/' (a directory, not a file): $SlashDest"
  for RunMode in real dry; do
    DryFlag=(); [ "$RunMode" = dry ] && DryFlag=(-n)
    SlashOut=$(cd "$TmpDir/slash" && "$ScriptPath" ${DryFlag[@]+"${DryFlag[@]}"} src.md "$SlashDest" 2>"$TmpDir/slash.err"; printf 'exit=%s' "$?")
    check "slash/empty dest ($SlashShape, $RunMode) exit, no stdout" "$SlashOut" "exit=1"
    check "slash/empty dest ($SlashShape, $RunMode) message" "$(cat "$TmpDir/slash.err")" "sync-youtube-downloads: error: $SlashMsg"
  done
done
check "slash/empty dest creates nothing" "$(cd "$TmpDir/slash" && find . | LC_ALL=C sort | paste -sd ' ' -)" ". ./dir ./src.md"
# Rejected even when the source is missing too: the dest shape is an
# argument error, checked before any file is looked at.
check "slash dest checked before source" "$(cd "$TmpDir/slash" && "$ScriptPath" -n missing.md newname/ 2>&1; printf 'exit=%s' "$?")" "sync-youtube-downloads: error: destination ends with '/' (a directory, not a file): newname/"$'\n'"exit=1"
# Same order in real mode (issue #35), for both dest errors: the run must
# fail on the dest with the same stderr and exit as the dry run, print
# nothing on stdout, and create nothing (no missing.md, no newname).
for BadDest in "" newname/; do
  OrderDry=$(cd "$TmpDir/slash" && "$ScriptPath" -n missing.md "$BadDest" 2>&1 >/dev/null; printf 'exit=%s' "$?")
  OrderReal=$(cd "$TmpDir/slash" && "$ScriptPath" missing.md "$BadDest" 2>"$TmpDir/slash-order.err"; printf 'exit=%s' "$?")
  check "bad dest checked before missing source, real mode (${BadDest:-empty})" "$(cat "$TmpDir/slash-order.err")"$'\n'"$OrderReal" "$OrderDry"
  check "bad dest checked before missing source, real mode (${BadDest:-empty}) is the dest error" "$(grep -c 'error: destination ' "$TmpDir/slash-order.err")/$(grep -c 'source file' "$TmpDir/slash-order.err")" "1/0"
done
check "bad dest before missing source creates nothing" "$(cd "$TmpDir/slash" && find . | LC_ALL=C sort | paste -sd ' ' -)" ". ./dir ./src.md"
# A trailing slash on an existing regular file (issue #35) is rejected with
# the same trailing-slash message, not "not a regular file" or "cannot
# write" (the OS reports ENOTDIR for file.txt/), and the file is untouched.
mkdir "$TmpDir/slash-file"
printf 'https://y.com/c/1 # one\n' > "$TmpDir/slash-file/src.md"
printf 'https://z.com/c/z # Zed\n' > "$TmpDir/slash-file/file.txt"
FileSlashBefore=$(cksum < "$TmpDir/slash-file/file.txt")
for RunMode in real dry; do
  DryFlag=(); [ "$RunMode" = dry ] && DryFlag=(-n)
  FileSlashOut=$(cd "$TmpDir/slash-file" && "$ScriptPath" ${DryFlag[@]+"${DryFlag[@]}"} src.md file.txt/ 2>"$TmpDir/slash-file.err"; printf 'exit=%s' "$?")
  check "file.txt/ dest ($RunMode) exit, no stdout" "$FileSlashOut" "exit=1"
  check "file.txt/ dest ($RunMode) message" "$(cat "$TmpDir/slash-file.err")" "sync-youtube-downloads: error: destination ends with '/' (a directory, not a file): file.txt/"
  check "file.txt/ dest ($RunMode) file unchanged" "$(cksum < "$TmpDir/slash-file/file.txt")" "$FileSlashBefore"
done
# A dest without the slash is unaffected: dir (existing directory) keeps its
# own error, and dir/new.txt is a normal file path.
check "dir dest without slash still not a regular file" "$(cd "$TmpDir/slash" && "$ScriptPath" -n src.md dir 2>&1 >/dev/null; printf 'exit=%s' "$?")" "sync-youtube-downloads: error: destination is not a regular file: dir"$'\n'"exit=1"
(cd "$TmpDir/slash" && "$ScriptPath" src.md dir/new.txt 2>/dev/null)
check "file inside dir is a valid dest" "$(sed -n 2p "$TmpDir/slash/dir/new.txt" 2>/dev/null)" "https://y.com/c/1"

# A symlink to an existing regular file is still a valid dest.
printf 'https://z.com/c/z # Zed\n' > "$TmpDir/dangling/real-target.txt"
ln -s "$TmpDir/dangling/real-target.txt" "$TmpDir/dangling/good-link.txt"
"$ScriptPath" "$TmpDir/dangling/src.md" "$TmpDir/dangling/good-link.txt" 2>/dev/null
check "symlink to regular file dest exit" "$?" 0
check "symlink to regular file dest appended through the link" "$(grep -c '^https://y.com/c/1$' "$TmpDir/dangling/real-target.txt")" 1
check "symlink to regular file dest link kept" "$([ -L "$TmpDir/dangling/good-link.txt" ] && echo link || echo replaced)" link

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

# Relative paths starting with "-" must not be read as options by any tool
# (tail, sed, ...). Passed after "--" so the script's own parser accepts them.
# The dest gets content without a trailing newline so both tail calls run.
mkdir "$TmpDir/dash"
printf 'https://y.com/c/1 # one\nhttps://y.com/c/2\n' > "$TmpDir/dash/-src.md"
printf 'https://y.com/c/0 # zero' > "$TmpDir/dash/-dest.txt"
printf 'PROFILE_DASH=--dash\n' > "$TmpDir/dash/-dash.env"
(cd "$TmpDir/dash" && "$ScriptPath" -- -src.md -dest.txt 2>/dev/null)
check "dest named -dest.txt exit" "$?" 0
check "dest named -dest.txt content" "$(content "$TmpDir/dash/-dest.txt")" "https://y.com/c/0 # zero

# one
https://y.com/c/1

https://y.com/c/2

."
Before=$(cksum < "$TmpDir/dash/-dest.txt")
(cd "$TmpDir/dash" && "$ScriptPath" -- -src.md -dest.txt 2>/dev/null)
check "dest named -dest.txt second run exit" "$?" 0
check "dest named -dest.txt second run appends nothing" "$(cksum < "$TmpDir/dash/-dest.txt")" "$Before"
# An env file starting with "-" is read too, including the "Available:" list
# on an unknown profile (sed on the env file).
DashErr=$(cd "$TmpDir/dash" && "$ScriptPath" -e -dash.env -- -src.md -x.txt nope 2>&1 >/dev/null)
check "env file named -dash.env lists profiles" "$(printf '%s' "$DashErr" | grep -c 'Available: dash$')" 1
(cd "$TmpDir/dash" && "$ScriptPath" -e -dash.env -- -src.md -p.txt dash 2>/dev/null)
check "env file named -dash.env profile used" "$(sed -n 2p "$TmpDir/dash/-p.txt")" "https://y.com/c/1 --dash"
# A "-"-named dest that already ends in a newline: the separator logic must
# read the file itself (tail exits early or misreads otherwise), giving
# exactly one blank line before the first new block.
printf 'https://y.com/c/0 # zero\n' > "$TmpDir/dash/-nl.txt"
(cd "$TmpDir/dash" && "$ScriptPath" -- -src.md -nl.txt 2>/dev/null)
check "dest named -nl.txt exit" "$?" 0
check "dest named -nl.txt content" "$(content "$TmpDir/dash/-nl.txt")" "https://y.com/c/0 # zero

# one
https://y.com/c/1

https://y.com/c/2

."

# A dest named exactly "-". GNU tail reads "-" as stdin even after "--", so
# the script must open it by redirection. Each run is time-limited: reading
# stdin instead of the file would hang while stdin stays open. Stdin is fed
# a final blank line, the opposite of the real dest, so reading the wrong
# input also changes the separator.
# Run "$@" with a time limit in seconds, keeping the caller's stdin. Exit 124
# (timeout) or 142 (perl SIGALRM) means the limit was hit.
run_limited() {
  local limit=$1; shift
  if command -v timeout >/dev/null; then timeout "$limit" "$@"
  elif command -v perl >/dev/null; then perl -e 'alarm shift; exec @ARGV or die "exec: $!\n"' "$limit" "$@"
  else "$@"
  fi
}
# Create the FIFO the "open" stdin case reads from. On failure print why and
# return 1, so the caller fails loudly instead of writing to a regular file.
# Also require the path to be a FIFO afterwards, in case mkfifo exits 0
# without making one.
make_stdin_fifo() {
  local fifo_path=$1 mkfifo_error
  if ! mkfifo_error=$(mkfifo "$fifo_path" 2>&1); then
    printf 'mkfifo %s failed: %s' "$fifo_path" "${mkfifo_error:-no error output}"
    return 1
  fi
  if [ ! -p "$fifo_path" ]; then
    printf 'mkfifo %s exited 0 but left no FIFO there' "$fifo_path"
    return 1
  fi
}
# Prove the guard fires (issue #24): stub mkfifo on PATH, once failing and
# once "succeeding" with a regular file, and check both are refused.
mkdir -p "$TmpDir/mkfifo-stub/fail" "$TmpDir/mkfifo-stub/fake"
printf '#!/bin/sh\necho "mkfifo: stub failure" >&2\nexit 1\n' > "$TmpDir/mkfifo-stub/fail/mkfifo"
# shellcheck disable=SC2016 # "$1" must reach the stub unexpanded; the stub expands it
printf '#!/bin/sh\n: > "$1"\n' > "$TmpDir/mkfifo-stub/fake/mkfifo"
chmod +x "$TmpDir/mkfifo-stub/fail/mkfifo" "$TmpDir/mkfifo-stub/fake/mkfifo"
GuardOut=$(PATH="$TmpDir/mkfifo-stub/fail:$PATH" make_stdin_fifo "$TmpDir/mkfifo-stub/fail.fifo")
check "mkfifo guard: failing mkfifo is refused" "$?/$GuardOut" "1/mkfifo $TmpDir/mkfifo-stub/fail.fifo failed: mkfifo: stub failure"
check "mkfifo guard: failing mkfifo leaves no file" "$([ -e "$TmpDir/mkfifo-stub/fail.fifo" ] && echo exists || echo none)" none
GuardOut=$(PATH="$TmpDir/mkfifo-stub/fake:$PATH" make_stdin_fifo "$TmpDir/mkfifo-stub/fake.fifo")
check "mkfifo guard: regular file is refused" "$?/$GuardOut" "1/mkfifo $TmpDir/mkfifo-stub/fake.fifo exited 0 but left no FIFO there"

DashDestWant="https://y.com/c/0 # zero

# one
https://y.com/c/1

https://y.com/c/2

."
for StdinMode in piped open closed; do
  mkdir "$TmpDir/dash-$StdinMode"
  cp "$TmpDir/dash/-src.md" "$TmpDir/dash-$StdinMode/src.md"
  printf 'https://y.com/c/0 # zero' > "$TmpDir/dash-$StdinMode/-"
  DryOut=$(cd "$TmpDir/dash-$StdinMode" && printf 'junk\n\n' | run_limited 10 "$ScriptPath" -n -- src.md - 2>/dev/null; printf .)
  check "dest named - dry run (stdin $StdinMode)" "$DryOut" "${DashDestWant#https://y.com/c/0 # zero}"
  case "$StdinMode" in
    piped) # stdin has data and reaches EOF
      (cd "$TmpDir/dash-$StdinMode" && printf 'junk\n\n' | run_limited 10 "$ScriptPath" -- src.md - 2>/dev/null) ;;
    open) # stdin is a pipe that stays open past the limit. The writer is
      # a tracked background sleep on a FIFO, not a process substitution:
      # bash 3.2 (macOS) doesn't expose a process substitution's PID, so it
      # could not be stopped and would linger for 20 s after the check.
      # If the FIFO can't be made, fail here and skip the run: the redirect
      # below would otherwise create a regular file, stdin would hit EOF at
      # once, and the case would pass without testing an open stdin.
      if ! FifoError=$(make_stdin_fifo "$TmpDir/open-stdin.fifo"); then
        check "dest named - stdin FIFO created (stdin open)" "$FifoError" "a FIFO at $TmpDir/open-stdin.fifo"
        continue
      fi
      sleep 20 > "$TmpDir/open-stdin.fifo" 2>/dev/null &
      StdinHolderPid=$!
      (cd "$TmpDir/dash-$StdinMode" && run_limited 10 "$ScriptPath" -- src.md - 2>/dev/null < "$TmpDir/open-stdin.fifo") ;;
    closed)
      (cd "$TmpDir/dash-$StdinMode" && run_limited 10 "$ScriptPath" -- src.md - 2>/dev/null <&-) ;;
  esac
  RunExit=$?
  if [ "$StdinMode" = open ]; then
    HeldPid=$StdinHolderPid
    stop_stdin_holder
    check "dest named - stdin holder stopped (stdin open)" "$(kill -0 "$HeldPid" 2>/dev/null && echo running || echo stopped)" stopped
  fi
  check "dest named - exit (stdin $StdinMode)" "$RunExit" 0
  check "dest named - content (stdin $StdinMode)" "$(content "$TmpDir/dash-$StdinMode/-")" "$DashDestWant"
done

# Guard the open-stdin call site (issue #37). The stub checks above prove
# make_stdin_fifo fails loudly, but a bare mkfifo in the "open" arm would
# fail silently (the sleep redirect then makes a regular file, stdin hits EOF
# at once) and every check would still pass. So read this file's own "open)"
# arm, comments stripped, and require:
#   1. exactly one "open)" arm, so the guard can't read the wrong code;
#   2. no mkfifo anywhere in it (make_stdin_fifo doesn't contain the string);
#   3. an "if ! VAR=$(make_stdin_fifo PATH)" guard, so a failure is acted on
#      rather than ignored;
#   3b. that guard's failure branch (up to the first "fi") leaves the loop
#      iteration with "continue" or "exit" as a command of its own, so
#      neutering it to ":" (fall through and run with a regular file as
#      stdin) is caught (issue #43);
#   4. the run reads stdin from that same PATH.
# A static check, because the arm is inline in the loop and can't be run on
# its own under a stubbed mkfifo. Comment stripping drops " #..." to end of
# line, which is safe while the arm has no "#" inside strings.
# Print the lines of the failure branch of the "if ! VAR=$(make_stdin_fifo ..."
# guard in the text on stdin: everything after its "then" line up to the first
# "fi" line. Prints nothing when there is no such guard.
fifo_guard_failure_branch() {
  awk '
    in_branch && /^[[:space:]]*fi([[:space:]]|;|$)/ { exit }
    in_branch { print }
    /^[[:space:]]*if ! [A-Za-z_][A-Za-z0-9_]*=\$\(make_stdin_fifo [^)]*\); then[[:space:]]*$/ { in_branch = 1 }
  '
}
# Succeed when the text on stdin has a "continue" or "exit" command line.
leaves_iteration() {
  grep -qE '^[[:space:]]*(continue|exit)([[:space:]]+[0-9]+)?[[:space:]]*(;|$)'
}
# Prove the branch check itself: a neutered ":" arm must fail it, a "continue"
# or "exit" arm must pass it, and "exit" inside a string or after "fi" must not.
BranchSample='if ! E=$(make_stdin_fifo "$P"); then
  check "x" "$E" "y"
  :
fi'
check "fifo guard branch: ':' arm does not leave the iteration" "$(printf '%s\n' "$BranchSample" | fifo_guard_failure_branch | leaves_iteration && echo leaves || echo stays)" stays
check "fifo guard branch: 'continue' arm leaves the iteration" "$(printf '%s\n' "$BranchSample" | sed 's/^  :$/  continue/' | fifo_guard_failure_branch | leaves_iteration && echo leaves || echo stays)" leaves
check "fifo guard branch: 'exit 1' arm leaves the iteration" "$(printf '%s\n' "$BranchSample" | sed 's/^  :$/  exit 1/' | fifo_guard_failure_branch | leaves_iteration && echo leaves || echo stays)" leaves
check "fifo guard branch: 'exit' in a string does not count" "$(printf '%s\n' "$BranchSample" | sed 's/^  :$/  check "exit" a b/' | fifo_guard_failure_branch | leaves_iteration && echo leaves || echo stays)" stays
check "fifo guard branch: 'continue' after the fi does not count" "$(printf '%s\n' "$BranchSample" | sed 's/^fi$/fi\ncontinue/' | fifo_guard_failure_branch | leaves_iteration && echo leaves || echo stays)" stays
OpenArmCount=$(grep -cE '^[[:space:]]*open\)' "$Root/tests/test.sh")
check "open-stdin call site: one open) arm in tests/test.sh" "$OpenArmCount" 1
OpenArm=$(awk '
  { code = $0; sub(/(^|[[:space:]])#.*$/, "", code) }
  !in_arm && code ~ /^[[:space:]]*open\)/ { in_arm = 1 }
  in_arm { print code; if (code ~ /;;[[:space:]]*$/) exit }
' "$Root/tests/test.sh")
check "open-stdin call site: no bare mkfifo in the open) arm" "$(printf '%s\n' "$OpenArm" | grep -n mkfifo)" ""
OpenFifoPath=$(printf '%s\n' "$OpenArm" | sed -nE 's/^[[:space:]]*if ! [A-Za-z_][A-Za-z0-9_]*=\$\(make_stdin_fifo ("[^"]+")\); then[[:space:]]*$/\1/p')
check "open-stdin call site: open) arm creates its FIFO via if ! ...make_stdin_fifo" "$([ -n "$OpenFifoPath" ] && echo guarded || echo unguarded)" guarded
check "open-stdin call site: failure branch of the make_stdin_fifo guard leaves the iteration (continue or exit)" "$(printf '%s\n' "$OpenArm" | fifo_guard_failure_branch | leaves_iteration && echo leaves || echo stays)" leaves
check "open-stdin call site: open) arm reads stdin from the guarded FIFO" "$(printf '%s\n' "$OpenArm" | grep -cF "< $OpenFifoPath)")" 1

# --- Multibyte awk for the BOM cases (issue #21) ----------------------------
# The script runs awk under LC_ALL=C, so every awk reads bytes there and its
# length(bom) is 3, whatever locale the suite runs in. To exercise the
# multibyte branch (length(bom) == 1), SYD_TEST_MULTIBYTE_LOCALE=<locale>
# makes the BOM cases below run a second time with "awk" on PATH replaced
# by a wrapper that execs the current awk with LC_ALL forced to <locale>
# (make test-gawk sets it, with gawk as awk). Only the BOM cases: forced
# multibyte, gawk rewrites invalid UTF-8 to U+FFFD and warns on stderr, so
# the invalid UTF-8 cases further down fail by design (that is why the
# script pins LC_ALL=C). Unset (plain make test), nothing changes.
# The check below fails the run if the wrapper's awk doesn't count the BOM
# as one character (no multibyte support, or the locale doesn't exist), so
# the multibyte branch can't silently go unexercised.
BomAwkModes=(byte)
if [ -n "${SYD_TEST_MULTIBYTE_LOCALE:-}" ]; then
  MultibyteAwkDir="$TmpDir/multibyte-awk"
  mkdir "$MultibyteAwkDir"
  # Resolved now, so the wrapper can't find itself on PATH.
  SYD_TEST_MULTIBYTE_AWK=$(command -v awk); export SYD_TEST_MULTIBYTE_AWK SYD_TEST_MULTIBYTE_LOCALE
  # shellcheck disable=SC2016 # the wrapper expands these when it runs
  printf '%s\n' '#!/bin/sh' 'LC_ALL=$SYD_TEST_MULTIBYTE_LOCALE; export LC_ALL' 'exec "$SYD_TEST_MULTIBYTE_AWK" "$@"' > "$MultibyteAwkDir/awk"
  chmod 755 "$MultibyteAwkDir/awk"
  echo "note: BOM cases also run with awk = $SYD_TEST_MULTIBYTE_AWK forced to LC_ALL=$SYD_TEST_MULTIBYTE_LOCALE"
  check "multibyte awk counts the BOM as one character (LC_ALL=$SYD_TEST_MULTIBYTE_LOCALE)" "$(LC_ALL=C PATH="$MultibyteAwkDir:$PATH" awk 'BEGIN { print length("\357\273\277") }' 2>&1)" 1
  BomAwkModes+=(multibyte)
fi
# Print the PATH and the test-name suffix for a BOM awk mode.
bom_awk_path() { if [ "$1" = multibyte ]; then printf '%s' "$MultibyteAwkDir:$PATH"; else printf '%s' "$PATH"; fi; }
bom_awk_tag() { if [ "$1" = multibyte ]; then printf ', multibyte awk'; fi; }

# --- Dest whose first line starts with a UTF-8 BOM (issue #11) --------------
# Editors on Windows (and some sync tools) prefix the file with EF BB BF. The
# URL on that line must still dedupe, and the BOM bytes must stay in place.
# Run under a UTF-8 and the C locale: a multibyte-aware awk sees the BOM as
# one character, a byte awk as three.
mkdir "$TmpDir/bom"
printf 'https://y.com/c/1 # one\nhttps://y.com/c/2\n' > "$TmpDir/bom/src.md"
for BomAwkMode in "${BomAwkModes[@]}"; do
  BomPath=$(bom_awk_path "$BomAwkMode"); BomTag=$(bom_awk_tag "$BomAwkMode")
  for BomLocale in C C.UTF-8; do
    for BomShape in url bullet; do
      BomDest="$TmpDir/bom/$BomShape-$BomLocale-$BomAwkMode.txt"
      case "$BomShape" in
        url) printf '\357\273\277https://y.com/c/1 # one\n' > "$BomDest" ;;
        bullet) printf '\357\273\277- https://y.com/c/1 # one\n' > "$BomDest" ;;
      esac
      BomFirstLine=$(head -n 1 < "$BomDest"; printf .)
      PATH=$BomPath LC_ALL=$BomLocale "$ScriptPath" "$TmpDir/bom/src.md" "$BomDest" 2>/dev/null
      check "BOM dest ($BomShape, $BomLocale$BomTag) first run exit" "$?" 0
      check "BOM dest ($BomShape, $BomLocale$BomTag) first run appends only the new URL" "$(grep -c 'https://y.com/c/1' < "$BomDest")/$(grep -c 'https://y.com/c/2' < "$BomDest")" "1/1"
      BomBefore=$(cksum < "$BomDest")
      check "BOM dest ($BomShape, $BomLocale$BomTag) second dry run prints nothing" "$(PATH=$BomPath LC_ALL=$BomLocale "$ScriptPath" -n "$TmpDir/bom/src.md" "$BomDest" 2>/dev/null; printf .)" "."
      PATH=$BomPath LC_ALL=$BomLocale "$ScriptPath" "$TmpDir/bom/src.md" "$BomDest" 2>/dev/null
      check "BOM dest ($BomShape, $BomLocale$BomTag) second run exit" "$?" 0
      check "BOM dest ($BomShape, $BomLocale$BomTag) second run appends nothing" "$(cksum < "$BomDest")" "$BomBefore"
      check "BOM dest ($BomShape, $BomLocale$BomTag) keeps BOM bytes" "$(head -c 3 < "$BomDest" | od -An -tx1 | tr -d ' \n')" "efbbbf"
      check "BOM dest ($BomShape, $BomLocale$BomTag) first line unchanged" "$(head -n 1 < "$BomDest"; printf .)" "$BomFirstLine"
    done
  done
done

# --- Doubled BOM, or U+FEFF on a later dest line (issue #20) -----------------
# Only the BOM at the very start of line 1 used to be ignored. A doubled
# leading BOM, or a U+FEFF in front of a URL on any later line (a dest edited
# or concatenated from BOM-prefixed files), hid that URL from the dedupe, so
# its channel was appended again on every run. Each shape below already holds
# c/1, so only c/2 may be appended, once: the second run (and dry run) must do
# nothing. The bytes already in the dest, BOMs included, must never change,
# and the BOM count stays what it was. "plain" has no BOM at all and pins the
# unchanged behaviour. Both locales, as for the cases above.
mkdir "$TmpDir/bom-edge"
printf 'https://y.com/c/1 # one\nhttps://y.com/c/2\n' > "$TmpDir/bom-edge/src.md"
for BomAwkMode in "${BomAwkModes[@]}"; do
  BomPath=$(bom_awk_path "$BomAwkMode"); BomTag=$(bom_awk_tag "$BomAwkMode")
  for BomLocale in C C.UTF-8; do
    for BomShape in plain double triple double-bullet later later-bullet later-double indented; do
      BomDest="$TmpDir/bom-edge/$BomShape-$BomLocale-$BomAwkMode.txt"
      case "$BomShape" in
        plain) printf '# zed\nhttps://z.com/c/z\n\n# one\nhttps://y.com/c/1\n' > "$BomDest"; BomCount=0 ;;
        double) printf '\357\273\277\357\273\277https://y.com/c/1 # one\n' > "$BomDest"; BomCount=2 ;;
        triple) printf '\357\273\277\357\273\277\357\273\277https://y.com/c/1 # one\n' > "$BomDest"; BomCount=3 ;;
        double-bullet) printf '\357\273\277\357\273\277- https://y.com/c/1 # one\n' > "$BomDest"; BomCount=2 ;;
        later) printf '# zed\nhttps://z.com/c/z\n\n# one\n\357\273\277https://y.com/c/1\n' > "$BomDest"; BomCount=1 ;;
        later-bullet) printf '# zed\nhttps://z.com/c/z\n\n# one\n\357\273\277- https://y.com/c/1\n' > "$BomDest"; BomCount=1 ;;
        later-double) printf '\357\273\277https://z.com/c/z\n\n# one\n\357\273\277\357\273\277https://y.com/c/1\n' > "$BomDest"; BomCount=3 ;;
        indented) printf '# zed\nhttps://z.com/c/z\n\n# one\n  \357\273\277https://y.com/c/1\n' > "$BomDest"; BomCount=1 ;;
      esac
      BomEdgeSize=$(wc -c < "$BomDest"); BomEdgeSum=$(cksum < "$BomDest")
      BomDry=$(PATH=$BomPath LC_ALL=$BomLocale "$ScriptPath" -n "$TmpDir/bom-edge/src.md" "$BomDest" 2>/dev/null; printf 'exit=%s.' "$?")
      check "BOM edge ($BomShape, $BomLocale$BomTag) dry run appends only c/2" "$(printf '%s' "$BomDry" | grep -c '^https://')/$(printf '%s' "$BomDry" | grep -c '^https://y.com/c/2$')" "1/1"
      check "BOM edge ($BomShape, $BomLocale$BomTag) dry run leaves dest unchanged" "$(cksum < "$BomDest")" "$BomEdgeSum"
      PATH=$BomPath LC_ALL=$BomLocale "$ScriptPath" "$TmpDir/bom-edge/src.md" "$BomDest" 2>/dev/null
      check "BOM edge ($BomShape, $BomLocale$BomTag) first run exit" "$?" 0
      check "BOM edge ($BomShape, $BomLocale$BomTag) c/1 not appended again" "$(grep -c 'https://y.com/c/1' < "$BomDest")" 1
      check "BOM edge ($BomShape, $BomLocale$BomTag) c/2 appended once" "$(grep -c 'https://y.com/c/2' < "$BomDest")" 1
      check "BOM edge ($BomShape, $BomLocale$BomTag) original bytes unchanged" "$(head -c "$BomEdgeSize" < "$BomDest" | cksum)" "$BomEdgeSum"
      check "BOM edge ($BomShape, $BomLocale$BomTag) BOM count unchanged" "$(LC_ALL=C grep -o $'\357\273\277' < "$BomDest" | wc -l | tr -d ' ')" "$BomCount"
      BomBefore=$(cksum < "$BomDest")
      check "BOM edge ($BomShape, $BomLocale$BomTag) second dry run prints nothing" "$(PATH=$BomPath LC_ALL=$BomLocale "$ScriptPath" -n "$TmpDir/bom-edge/src.md" "$BomDest" 2>/dev/null; printf .)" "."
      PATH=$BomPath LC_ALL=$BomLocale "$ScriptPath" "$TmpDir/bom-edge/src.md" "$BomDest" 2>/dev/null
      check "BOM edge ($BomShape, $BomLocale$BomTag) second run exit" "$?" 0
      check "BOM edge ($BomShape, $BomLocale$BomTag) second run appends nothing" "$(cksum < "$BomDest")" "$BomBefore"
    done
  done
done

# --- Dest that holds only a UTF-8 BOM (issue #22) ---------------------------
# A dest that is just EF BB BF ("bom") or EF BB BF plus a newline ("bom-nl")
# has no content: the first block goes straight after it, with no blank line
# in between, exactly as for an empty dest. The BOM bytes (and the newline
# that "bom-nl" already has) stay as they are. Dry-run stdout must be the
# bytes the real run appends, and a second run appends nothing. Both locales,
# as for issue #11.
mkdir "$TmpDir/bom-only"
printf 'https://y.com/c/1 # one\nhttps://y.com/c/2\n' > "$TmpDir/bom-only/src.md"
BomOnlyBlocks=$'# one\nhttps://y.com/c/1\n\nhttps://y.com/c/2\n\n'
for BomLocale in C C.UTF-8; do
  for BomShape in bom bom-nl; do
    BomDest="$TmpDir/bom-only/$BomShape-$BomLocale.txt"
    case "$BomShape" in
      bom) printf '\357\273\277' > "$BomDest"; BomOrig=$'\357\273\277' ;;
      bom-nl) printf '\357\273\277\n' > "$BomDest"; BomOrig=$'\357\273\277\n' ;;
    esac
    BomSum=$(cksum < "$BomDest"); BomSize=$(wc -c < "$BomDest")
    BomDry=$(LC_ALL=$BomLocale "$ScriptPath" -n "$TmpDir/bom-only/src.md" "$BomDest" 2>/dev/null; printf 'exit=%s.' "$?")
    check "BOM-only dest ($BomShape, $BomLocale) dry run prints the blocks, no separator" "$BomDry" "${BomOnlyBlocks}exit=0."
    check "BOM-only dest ($BomShape, $BomLocale) dry run leaves dest unchanged" "$(cksum < "$BomDest")" "$BomSum"
    LC_ALL=$BomLocale "$ScriptPath" "$TmpDir/bom-only/src.md" "$BomDest" 2>/dev/null
    check "BOM-only dest ($BomShape, $BomLocale) first run exit" "$?" 0
    check "BOM-only dest ($BomShape, $BomLocale) content" "$(content "$BomDest")" "$BomOrig$BomOnlyBlocks."
    check "BOM-only dest ($BomShape, $BomLocale) original bytes unchanged" "$(head -c "$BomSize" < "$BomDest" | cksum)" "$BomSum"
    check "BOM-only dest ($BomShape, $BomLocale) dry run equals appended bytes" "${BomDry%exit=0.}." "$(tail -c "+$((BomSize + 1))" < "$BomDest"; printf .)"
    BomBefore=$(cksum < "$BomDest")
    check "BOM-only dest ($BomShape, $BomLocale) second dry run prints nothing" "$(LC_ALL=$BomLocale "$ScriptPath" -n "$TmpDir/bom-only/src.md" "$BomDest" 2>/dev/null; printf .)" "."
    LC_ALL=$BomLocale "$ScriptPath" "$TmpDir/bom-only/src.md" "$BomDest" 2>/dev/null
    check "BOM-only dest ($BomShape, $BomLocale) second run exit" "$?" 0
    check "BOM-only dest ($BomShape, $BomLocale) second run appends nothing" "$(cksum < "$BomDest")" "$BomBefore"
  done
done

# --- Source whose first line starts with a UTF-8 BOM (issue #18) ------------
# Same BOM as above, on the source side: the URL on line 1 must still be
# recognised, so that channel is synced exactly once, with its name, and the
# BOM bytes are never copied into the destination. Both locales, as above.
# The BOM on a non-URL header line ("header" shape) must not hide the URL on
# the next line either. "both" has a BOM on source and dest line 1.
mkdir "$TmpDir/bom-src"
for BomAwkMode in "${BomAwkModes[@]}"; do
  BomPath=$(bom_awk_path "$BomAwkMode"); BomTag=$(bom_awk_tag "$BomAwkMode")
  for BomLocale in C C.UTF-8; do
    for BomShape in url bullet header both; do
      BomSrc="$TmpDir/bom-src/$BomShape-$BomLocale-$BomAwkMode.md"
      BomDest="$TmpDir/bom-src/$BomShape-$BomLocale-$BomAwkMode.txt"
      case "$BomShape" in
        url|both) printf '\357\273\277https://y.com/c/1 # one\nhttps://y.com/c/2\n' > "$BomSrc" ;;
        bullet) printf '\357\273\277- https://y.com/c/1 # one\n- https://y.com/c/2\n' > "$BomSrc" ;;
        header) printf '\357\273\277# Channels\nhttps://y.com/c/1 # one\nhttps://y.com/c/2\n' > "$BomSrc" ;;
      esac
      BomWant=$'# one\nhttps://y.com/c/1\n\nhttps://y.com/c/2\n\n.'
      if [ "$BomShape" = both ]; then
        printf '\357\273\277https://z.com/c/z # Zed\n' > "$BomDest"
        BomWant=$'\357\273\277https://z.com/c/z # Zed\n\n'"$BomWant"
      fi
      PATH=$BomPath LC_ALL=$BomLocale "$ScriptPath" "$BomSrc" "$BomDest" 2>/dev/null
      check "BOM source ($BomShape, $BomLocale$BomTag) first run exit" "$?" 0
      check "BOM source ($BomShape, $BomLocale$BomTag) first run syncs each channel once" "$(grep -c 'https://y.com/c/1' < "$BomDest")/$(grep -c 'https://y.com/c/2' < "$BomDest")" "1/1"
      check "BOM source ($BomShape, $BomLocale$BomTag) first run content" "$(content "$BomDest")" "$BomWant"
      check "BOM source ($BomShape, $BomLocale$BomTag) BOM bytes copied" "$(LC_ALL=C grep -c $'\357\273\277' < "$BomDest")" "$([ "$BomShape" = both ] && echo 1 || echo 0)"
      BomBefore=$(cksum < "$BomDest")
      check "BOM source ($BomShape, $BomLocale$BomTag) second dry run prints nothing" "$(PATH=$BomPath LC_ALL=$BomLocale "$ScriptPath" -n "$BomSrc" "$BomDest" 2>/dev/null; printf .)" "."
      PATH=$BomPath LC_ALL=$BomLocale "$ScriptPath" "$BomSrc" "$BomDest" 2>/dev/null
      check "BOM source ($BomShape, $BomLocale$BomTag) second run exit" "$?" 0
      check "BOM source ($BomShape, $BomLocale$BomTag) second run appends nothing" "$(cksum < "$BomDest")" "$BomBefore"
    done
  done
done
# A BOM is only stripped at the very start of the file: one later in the
# source (e.g. two files concatenated) still hides that line, as before.
printf 'https://y.com/c/1\n\357\273\277https://y.com/c/2\n' > "$TmpDir/bom-src/mid.md"
check "BOM source mid-file not stripped" "$("$ScriptPath" -n "$TmpDir/bom-src/mid.md" "$TmpDir/bom-src/mid.txt" 2>/dev/null; printf .)" $'https://y.com/c/1\n\n.'

# --- Dest with invalid UTF-8 bytes (issue #19) -------------------------------
# A Latin-1 "é" (\351) or a truncated sequence (\303 alone) is not valid
# UTF-8. In a UTF-8 locale BSD awk aborted with "towc: multibyte conversion
# failure" (exit 2) and macOS tr stopped at the byte with "Illegal byte
# sequence". The dest must still be deduped and appended to, in both
# locales, with nothing but the script's own message on stderr, and every
# byte before the append left as it was. Shapes:
#   comment  URL line to dedupe, invalid byte in its name
#   bom      the same after a BOM, so the BOM strip runs on that line
#   ws-end   last line is whitespace plus an invalid byte and has no newline:
#            it is not blank, so a newline and a blank line are added
#   mixed    invalid bytes on a non-URL line before the URL line
mkdir "$TmpDir/badutf8"
printf 'https://y.com/c/1 # one\nhttps://y.com/c/2\n' > "$TmpDir/badutf8/src.md"
for BadLocale in C C.UTF-8; do
  for BadShape in comment bom ws-end mixed; do
    BadDest="$TmpDir/badutf8/$BadShape-$BadLocale.txt"
    BadAppend=$'\n# one\nhttps://y.com/c/1\n\nhttps://y.com/c/2\n\n'
    case "$BadShape" in
      comment) printf 'https://y.com/c/1 # caf\351\n' > "$BadDest"; BadAppend=$'\nhttps://y.com/c/2\n\n' ;;
      bom) printf '\357\273\277https://y.com/c/1 caf\351 \303\n' > "$BadDest"; BadAppend=$'\nhttps://y.com/c/2\n\n' ;;
      ws-end) printf 'https://y.com/c/1\n \351 ' > "$BadDest"; BadAppend=$'\n\nhttps://y.com/c/2\n\n' ;;
      mixed) printf '# \377\376 notes \351\nhttps://z.com/c/z # \303\n' > "$BadDest" ;;
    esac
    BadSum=$(cksum < "$BadDest"); BadSize=$(wc -c < "$BadDest")
    BadDry=$(LC_ALL=$BadLocale "$ScriptPath" -n "$TmpDir/badutf8/src.md" "$BadDest" 2>"$TmpDir/badutf8/err"; printf 'exit=%s.' "$?")
    check "invalid UTF-8 dest ($BadShape, $BadLocale) dry run prints the append" "$BadDry" "${BadAppend}exit=0."
    check "invalid UTF-8 dest ($BadShape, $BadLocale) dry run leaves dest unchanged" "$(cksum < "$BadDest")" "$BadSum"
    LC_ALL=$BadLocale "$ScriptPath" "$TmpDir/badutf8/src.md" "$BadDest" 2>"$TmpDir/badutf8/err"
    check "invalid UTF-8 dest ($BadShape, $BadLocale) exit" "$?" 0
    check "invalid UTF-8 dest ($BadShape, $BadLocale) stderr" "$(cat "$TmpDir/badutf8/err")" "appended $(printf '%s' "$BadAppend" | grep -cE '^https?://') channel(s) to $BadDest"
    check "invalid UTF-8 dest ($BadShape, $BadLocale) bytes before the append unchanged" "$(head -c "$BadSize" < "$BadDest" | cksum)" "$BadSum"
    check "invalid UTF-8 dest ($BadShape, $BadLocale) appended bytes" "$(tail -c "+$((BadSize + 1))" < "$BadDest"; printf .)" "$BadAppend."
    BadBefore=$(cksum < "$BadDest")
    LC_ALL=$BadLocale "$ScriptPath" "$TmpDir/badutf8/src.md" "$BadDest" 2>/dev/null
    check "invalid UTF-8 dest ($BadShape, $BadLocale) second run exit" "$?" 0
    check "invalid UTF-8 dest ($BadShape, $BadLocale) second run appends nothing" "$(cksum < "$BadDest")" "$BadBefore"
  done
done

# --- Source with a BOM and invalid UTF-8 on line 1 (issue #31) --------------
# gawk in a UTF-8 locale rewrote the invalid bytes on the BOM-stripped line
# to U+FFFD (EF BF BD); BSD awk aborted. Copied names keep their raw bytes.
for BadLocale in C C.UTF-8; do
  BadSrc="$TmpDir/badutf8/bom-src-$BadLocale.md"
  BadDest="$TmpDir/badutf8/bom-src-$BadLocale.txt"
  printf '\357\273\277https://y.com/c/1 # caf\351\nhttps://y.com/c/2 # \303x\n' > "$BadSrc"
  LC_ALL=$BadLocale "$ScriptPath" "$BadSrc" "$BadDest" 2>"$TmpDir/badutf8/err"
  check "BOM + invalid UTF-8 source ($BadLocale) exit" "$?" 0
  check "BOM + invalid UTF-8 source ($BadLocale) stderr" "$(cat "$TmpDir/badutf8/err")" "appended 2 channel(s) to $BadDest"
  check "BOM + invalid UTF-8 source ($BadLocale) raw bytes copied" "$(od -An -tx1 2>/dev/null < "$BadDest" | tr -d ' \n')" "$(printf '# caf\351\nhttps://y.com/c/1\n\n# \303x\nhttps://y.com/c/2\n\n' | od -An -tx1 | tr -d ' \n')"
done

# --- Env file with invalid UTF-8 bytes (issue #33) ---------------------------
# Invalid bytes in a comment, in another profile's value and in the requested
# profile's value, several of them a lone UTF-8 lead byte (\303) right before
# the newline. Before the fix, in a UTF-8 locale:
#   - macOS sed aborted the "Available:" pipeline with "RE error: illegal
#     byte sequence" (exit 1, no message from the script);
#   - GNU sed's ".*" stopped at the first invalid byte, so the rest of the
#     value leaked into the "Available:" list;
#   - bash 5.2 on glibc read "\303\n" as one character, so read -r joined
#     that line with the next: the found value gained "\n<next line>", and a
#     profile right after such a line (here OTHER, after the comment) was
#     not found at all.
# A found profile's value and template must come through byte for byte.
# en_US.UTF-8 runs only where it is installed (the CI image has C.UTF-8).
mkdir "$TmpDir/badenv"
BadEnv="$TmpDir/badenv/bad.env"
printf '%s\n' \
  $'# notes caf\351 \377\376 \303' \
  $'PROFILE_OTHER=--other caf\351 \303' \
  $'PROFILE_MUSIC_VIDEOS=--mv \303\251 caf\351 \377 \303' \
  $'OUTPUT_MUSIC_VIDEOS=/t/%(title)s.\351' \
  'PROFILE_LAST=--last' > "$BadEnv"
printf 'https://y.com/c/1 # one\n' > "$TmpDir/badenv/src.md"
BadEnvLocales="C C.UTF-8"
# grep without -q reads all of locale's output: with -q, locale can die of
# SIGPIPE and pipefail turns that into "not installed".
if locale -a 2>/dev/null | grep -ixE 'en_US\.utf-?8' >/dev/null; then
  BadEnvLocales="$BadEnvLocales en_US.UTF-8"
else
  echo "skip: invalid UTF-8 env file tests under en_US.UTF-8 (locale not installed)"
fi
hex() { od -An -tx1 | tr -d ' \n'; }
for BadLocale in $BadEnvLocales; do
  for BadProfile in music-videos other last; do
    BadDest="$TmpDir/badenv/$BadProfile-$BadLocale.txt"
    case "$BadProfile" in
      music-videos) BadLine=$'https://y.com/c/1 --mv \303\251 caf\351 \377 \303 --output \'/t/%(title)s.\351\'' ;;
      other) BadLine=$'https://y.com/c/1 --other caf\351 \303' ;;
      last) BadLine='https://y.com/c/1 --last' ;;
    esac
    LC_ALL=$BadLocale "$ScriptPath" -e "$BadEnv" "$TmpDir/badenv/src.md" "$BadDest" "$BadProfile" 2>"$TmpDir/badenv/err"
    check "invalid UTF-8 env ($BadProfile, $BadLocale) exit" "$?" 0
    check "invalid UTF-8 env ($BadProfile, $BadLocale) stderr" "$(cat "$TmpDir/badenv/err")" "appended 1 channel(s) to $BadDest"
    check "invalid UTF-8 env ($BadProfile, $BadLocale) bytes" "$({ hex < "$BadDest"; } 2>/dev/null)" "$(printf '# one\n%s\n\n' "$BadLine" | hex)"
  done
  BadErr=$(LC_ALL=$BadLocale "$ScriptPath" -e "$BadEnv" -n "$TmpDir/badenv/src.md" "$TmpDir/badenv/x.txt" nope 2>&1 >/dev/null; printf 'exit=%s' "$?")
  check "invalid UTF-8 env (unknown profile, $BadLocale) Available list" "$BadErr" "sync-youtube-downloads: error: unknown profile 'nope' (no PROFILE_NOPE in $BadEnv). Available: last music-videos other
exit=2"
done

# --- Dry run stdout equals the bytes a real run appends ----------------------
# For each dest shape: copy it, dry-run against the original, real-run the
# copy, and compare stdout with the bytes after the original length.
mkdir "$TmpDir/dry"
printf 'https://y.com/c/1 # one\nhttps://y.com/c/2\n' > "$TmpDir/dry/src.md"
: > "$TmpDir/dry/empty.txt"
printf 'https://z.com/c/z # Zed\n' > "$TmpDir/dry/nonempty.txt"
printf 'https://z.com/c/z # Zed' > "$TmpDir/dry/no-newline.txt"
printf '# Zed\nhttps://z.com/c/z\n\n' > "$TmpDir/dry/blank-end.txt"
printf 'https://z.com/c/z\n  ' > "$TmpDir/dry/ws-no-newline.txt"
for Shape in missing empty nonempty no-newline blank-end ws-no-newline; do
  Orig="$TmpDir/dry/$Shape.txt"; Real="$TmpDir/dry/$Shape.real"
  OrigSum=absent; OrigSize=0
  if [ -e "$Orig" ]; then cp "$Orig" "$Real"; OrigSize=$(wc -c < "$Orig"); OrigSum=$(cksum < "$Orig"); fi
  DryOut=$("$ScriptPath" -n "$TmpDir/dry/src.md" "$Orig" 2>/dev/null; printf .)
  "$ScriptPath" "$TmpDir/dry/src.md" "$Real" 2>/dev/null
  Appended=$(tail -c "+$((OrigSize + 1))" -- "$Real"; printf .)
  check "dry run equals appended bytes ($Shape dest)" "$DryOut" "$Appended"
  check "dry run leaves $Shape dest unchanged" "$([ -e "$Orig" ] && cksum < "$Orig" || echo absent)" "$OrigSum"
done
# Spot-check the separator itself, not just dry/real agreement.
check "dry run prints separator for non-empty dest" "$("$ScriptPath" -n "$TmpDir/dry/src.md" "$TmpDir/dry/nonempty.txt" 2>/dev/null | head -c 1 | od -An -c | tr -d ' ')" '\n'
check "dry run no separator for blank-ending dest" "$("$ScriptPath" -n "$TmpDir/dry/src.md" "$TmpDir/dry/blank-end.txt" 2>/dev/null | head -n 1)" "# one"

echo "passed $PassCount, failed $FailCount"
[ "$FailCount" -eq 0 ]
