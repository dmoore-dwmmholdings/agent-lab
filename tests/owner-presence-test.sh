#!/usr/bin/env bash
# ok and bad always return 0, so "test && ok || bad" is safe here.
# shellcheck disable=SC2015,SC2016
# Tests for owner-presence. The macOS signal sources are stubbed: fake `ioreg`
# and `stat` commands read their answers from files in a temp folder, and the
# tests change those files to move the owner between present and away.
#
# Run: tests/owner-presence-test.sh
set -u

here=$(cd "$(dirname "$0")" && pwd)
tool="$here/../owner-presence"

work=$(mktemp -d "${TMPDIR:-/tmp}/owner-presence-test.XXXXXX")
trap 'rm -rf "$work"' EXIT
stub="$work/stub"
mkdir -p "$stub" "$work/bin" "$work/home"

# Fake ioreg. Files in $stub:
#   idle_ns   HIDIdleTime value, or "fail" to make the probe fail
#   locked    yes or no (screen lock), or "none" for no IOConsoleUsers line
#   fb        framebuffer power states, one per line (empty = none)
cat >"$work/bin/ioreg" <<'EOF'
#!/bin/sh
stub=$OWNER_PRESENCE_TEST_STUB
case "$*" in
  *IOHIDSystem*)
    v=$(cat "$stub/idle_ns")
    [ "$v" = fail ] && exit 1
    echo '+-o IOHIDSystem  <class IOHIDSystem>'
    echo "  |   \"HIDIdleTime\" = $v"
    ;;
  *Root*)
    l=$(cat "$stub/locked")
    echo '+-o Root  <class IORegistryEntry>'
    case "$l" in
      yes) echo '  "IOConsoleUsers" = ({"kCGSSessionOnConsoleKey"=Yes,"CGSSessionScreenIsLocked"=Yes,"kCGSSessionUserIDKey"=501})' ;;
      no) echo '  "IOConsoleUsers" = ({"kCGSSessionOnConsoleKey"=Yes,"kCGSSessionUserIDKey"=501})' ;;
    esac
    ;;
  *IODisplayWrangler*)
    echo '+-o IODisplayWrangler  <class IODisplayWrangler>'
    ;;
  *IOMobileFramebufferShim*)
    while read -r s; do
      [ -n "$s" ] && echo "  \"IOPowerManagement\" = {\"CapabilityFlags\"=32768,\"MaxPowerState\"=1,\"CurrentPowerState\"=$s}"
    done <"$stub/fb"
    ;;
esac
exit 0
EOF
cat >"$work/bin/stat" <<'EOF'
#!/bin/sh
cat "$OWNER_PRESENCE_TEST_STUB/console"
EOF
chmod +x "$work/bin/ioreg" "$work/bin/stat"

export OWNER_PRESENCE_TEST_STUB="$stub"
export OWNER_PRESENCE_IOREG="$work/bin/ioreg"
export OWNER_PRESENCE_STAT="$work/bin/stat"
export OWNER_PRESENCE_PYTHON=false
export OWNER_PRESENCE_DIR="$work/home"
export OWNER_PRESENCE_QUIET=1
unset OWNER_PRESENCE_IDLE_THRESHOLD OWNER_PRESENCE_POLL_INTERVAL \
  OWNER_PRESENCE_RESUME_HYSTERESIS OWNER_PRESENCE_USE_DISPLAY_SLEEP \
  OWNER_PRESENCE_CONFIG OWNER_PRESENCE_OVERRIDE

me=$(id -un)
pass=0
fail=0

ok() { pass=$((pass + 1)); echo "ok   $1"; }
bad() { fail=$((fail + 1)); echo "FAIL $1"; }

# Owner at the Mac: input 2 s ago, unlocked, display on, own console.
reset_stub() {
  echo 2000000000 >"$stub/idle_ns"
  echo no >"$stub/locked"
  echo 1 >"$stub/fb"
  echo "$me" >"$stub/console"
  rm -f "$work/home/override" "$work/home/config"
}
set_present() { echo 2000000000 >"$stub/idle_ns"; }
set_away() { echo 900000000000 >"$stub/idle_ns"; }

# expect_status NAME EXPECTED_RC EXPECTED_REASON
expect_status() {
  local out rc reason
  out=$("$tool" status --json 2>/dev/null)
  rc=$?
  reason=$(printf '%s' "$out" | sed -n 's/.*"reason":"\([^"]*\)".*/\1/p')
  if [ "$rc" = "$2" ] && [ "$reason" = "$3" ]; then
    ok "$1"
  else
    bad "$1 (rc=$rc reason=$reason, want rc=$2 reason=$3)"
  fi
}

# --- decision logic -------------------------------------------------------

reset_stub
expect_status "recent input is present" 10 recent_input

reset_stub; set_away
expect_status "idle over threshold is away" 0 idle

reset_stub; echo 299000000000 >"$stub/idle_ns"
expect_status "idle just under threshold is present" 10 recent_input

reset_stub; echo 300000000000 >"$stub/idle_ns"
expect_status "idle at threshold is away" 0 idle

reset_stub; echo yes >"$stub/locked"
expect_status "locked screen is away" 0 screen_locked

reset_stub; echo 0 >"$stub/fb"
expect_status "display asleep is away" 0 display_asleep

reset_stub; printf '0\n1\n' >"$stub/fb"
expect_status "one display on is present" 10 recent_input

reset_stub; echo 0 >"$stub/fb"
OWNER_PRESENCE_USE_DISPLAY_SLEEP=0 expect_status "display sleep can be ignored" 10 recent_input

reset_stub; echo fail >"$stub/idle_ns"
expect_status "idle probe failure is present" 10 idle_unknown

reset_stub; echo garbage >"$stub/idle_ns"
expect_status "unparsable idle is present" 10 idle_unknown

reset_stub; echo none >"$stub/locked"; set_away
expect_status "unknown lock state falls back to idle" 0 idle

reset_stub; echo loginwindow >"$stub/console"
expect_status "login window is away" 0 login_window

reset_stub; echo someone-else >"$stub/console"; set_away
expect_status "other console user is present" 10 other_console_user

reset_stub; set_away; echo present >"$work/home/override"
expect_status "override present wins" 10 override_present

reset_stub; echo away >"$work/home/override"
expect_status "override away wins" 0 override_away

reset_stub; set_away; echo auto >"$work/home/override"
expect_status "override auto uses signals" 0 idle

reset_stub; set_away; echo maybe >"$work/home/override"
expect_status "bad override is present" 10 override_invalid

reset_stub; echo 60000000000 >"$stub/idle_ns"
OWNER_PRESENCE_IDLE_THRESHOLD=30 expect_status "env sets idle threshold" 0 idle

reset_stub; echo 60000000000 >"$stub/idle_ns"; echo 'idle_threshold = 30  # comment' >"$work/home/config"
expect_status "config file sets idle threshold" 0 idle

reset_stub; echo 60000000000 >"$stub/idle_ns"; echo 'idle_threshold=30' >"$work/home/config"
OWNER_PRESENCE_IDLE_THRESHOLD=120 expect_status "env wins over config file" 10 recent_input

# --- output and errors ----------------------------------------------------

reset_stub
out=$("$tool" status); rc=$?
[ "$out" = present ] && [ "$rc" = 10 ] && ok "plain status prints present" || bad "plain status prints present ($out, $rc)"

reset_stub; set_away
out=$("$tool" status); rc=$?
[ "$out" = away ] && [ "$rc" = 0 ] && ok "plain status prints away" || bad "plain status prints away ($out, $rc)"

reset_stub
out=$("$tool" status --json)
case "$out" in
  '{"state":"present","reason":"recent_input","idle_seconds":2,"idle_threshold":300,"screen_locked":false,"display":"awake","console":"self","override":"auto"}') ok "json fields" ;;
  *) bad "json fields ($out)" ;;
esac

reset_stub
OWNER_PRESENCE_IDLE_THRESHOLD=abc "$tool" status >/dev/null 2>&1; rc=$?
[ "$rc" = 2 ] && ok "bad env value is an error" || bad "bad env value is an error (rc=$rc)"

reset_stub; echo 'colour=blue' >"$work/home/config"
"$tool" status >/dev/null 2>&1; rc=$?
[ "$rc" = 2 ] && ok "unknown config key is an error" || bad "unknown config key is an error (rc=$rc)"

"$tool" status --bogus >/dev/null 2>&1; rc=$?
[ "$rc" = 2 ] && ok "unknown option is an error" || bad "unknown option is an error (rc=$rc)"

"$tool" nonsense >/dev/null 2>&1; rc=$?
[ "$rc" = 2 ] && ok "unknown command is an error" || bad "unknown command is an error (rc=$rc)"

# --- wait-away -------------------------------------------------------------

export OWNER_PRESENCE_POLL_INTERVAL=0.1
export OWNER_PRESENCE_RESUME_HYSTERESIS=0

reset_stub; set_away
"$tool" wait-away --timeout 2; rc=$?
[ "$rc" = 0 ] && ok "wait-away returns at once when away" || bad "wait-away returns at once when away (rc=$rc)"

reset_stub
start=$SECONDS
"$tool" wait-away --timeout 1; rc=$?
[ "$rc" = 10 ] && [ $((SECONDS - start)) -le 3 ] && ok "wait-away times out with 10" || bad "wait-away times out with 10 (rc=$rc)"

reset_stub
"$tool" wait-away --timeout 5 &
wpid=$!
sleep 0.5
set_away
wait "$wpid"; rc=$?
[ "$rc" = 0 ] && ok "wait-away returns when owner leaves" || bad "wait-away returns when owner leaves (rc=$rc)"

# Hysteresis: with 1 s hysteresis, a short away blip must not release.
reset_stub
OWNER_PRESENCE_RESUME_HYSTERESIS=1 "$tool" wait-away --timeout 5 &
wpid=$!
sleep 0.3; set_away; sleep 0.3; set_present
sleep 0.5
if kill -0 "$wpid" 2>/dev/null; then ok "short away blip does not release wait-away"; else bad "short away blip does not release wait-away"; fi
set_away
wait "$wpid"; rc=$?
[ "$rc" = 0 ] && ok "wait-away releases after hysteresis" || bad "wait-away releases after hysteresis (rc=$rc)"

# --- run -------------------------------------------------------------------

reset_stub; set_away
"$tool" run -- sh -c 'exit 7'; rc=$?
[ "$rc" = 7 ] && ok "run passes exit code through" || bad "run passes exit code through (rc=$rc)"

"$tool" run true; rc=$?
[ "$rc" = 0 ] && ok "run without -- works" || bad "run without -- works (rc=$rc)"

"$tool" run -- sh -c 'kill -TERM $$'; rc=$?
[ "$rc" = 143 ] && ok "run reports death by signal as 128+n" || bad "run reports death by signal as 128+n (rc=$rc)"

"$tool" run >/dev/null 2>&1; rc=$?
[ "$rc" = 2 ] && ok "run without command is an error" || bad "run without command is an error (rc=$rc)"

# Pause and resume. The child counts ticks into a file; while paused the
# count must not move. The child also starts a grandchild to check that the
# whole process group is stopped.
proc_state() { ps -o stat= -p "$1" 2>/dev/null | cut -c1; }

reset_stub; set_away
count="$work/count"
gpidf="$work/gpid"
: >"$count"
"$tool" run -- sh -c '
  sleep 30 & echo $! >"'"$gpidf"'"
  i=0; while [ $i -lt 40 ]; do i=$((i+1)); echo $i >"'"$count"'"; sleep 0.1; done
  kill $! 2>/dev/null; exit 3' &
rpid=$!
sleep 0.6
set_present
sleep 0.6
gpid=$(cat "$gpidf" 2>/dev/null)
c1=$(cat "$count")
sleep 0.6
c2=$(cat "$count")
[ -n "$c1" ] && [ "$c1" = "$c2" ] && ok "run pauses while owner is present" || bad "run pauses while owner is present ($c1 -> $c2)"
[ "$(proc_state "$gpid")" = T ] && ok "run stops the whole process group" || bad "run stops the whole process group (state $(proc_state "$gpid"))"
set_away
sleep 0.6
c3=$(cat "$count")
[ "$c3" != "$c2" ] && ok "run resumes when owner is away" || bad "run resumes when owner is away ($c2 -> $c3)"
wait "$rpid"; rc=$?
[ "$rc" = 3 ] && ok "run exit code after pause and resume" || bad "run exit code after pause and resume (rc=$rc)"

# Start waits while present.
reset_stub
marker="$work/started"
rm -f "$marker"
"$tool" run -- sh -c 'touch "'"$marker"'"' &
rpid=$!
sleep 0.5
[ ! -e "$marker" ] && ok "run does not start while owner is present" || bad "run does not start while owner is present"
set_away
wait "$rpid"
[ -e "$marker" ] && ok "run starts when owner leaves" || bad "run starts when owner leaves"

# A signal to run while the child is paused: the child is resumed, gets the
# signal, and run exits with the child's code.
reset_stub; set_away
"$tool" run -- sh -c 'trap "exit 42" TERM; while :; do sleep 0.1; done' &
rpid=$!
sleep 0.4
set_present
sleep 0.5
kill -TERM "$rpid"
wait "$rpid"; rc=$?
[ "$rc" = 42 ] && ok "signal to run reaches a paused child" || bad "signal to run reaches a paused child (rc=$rc)"

# SIGHUP to run while paused: the child is resumed, dies of the signal, and
# run exits with 128+1. (Background jobs of a script ignore SIGINT, so the
# test uses SIGHUP.)
reset_stub; set_away
"$tool" run -- sh -c 'while :; do sleep 0.1; done' &
rpid=$!
sleep 0.4
set_present
sleep 0.5
kill -HUP "$rpid"
wait "$rpid"; rc=$?
[ "$rc" = 129 ] && ok "SIGHUP to run ends a paused child with 129" || bad "SIGHUP to run ends a paused child with 129 (rc=$rc)"

echo
echo "passed: $pass  failed: $fail"
[ "$fail" = 0 ]
