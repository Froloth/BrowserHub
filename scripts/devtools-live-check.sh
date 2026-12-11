#!/bin/zsh
# Live check of the devtools engine (migration plan BH-1, "실제" and "자동화 신호").
# Opens Tests/Fixtures/signals.html in a Chrome with a fresh profile under a temporary BROWSERHUB_HOME, runs
# page -> fill -> click -> value check, checks that the covered button is refused, reads the signals, quits and checks
# that no process of that profile remains.
# A parent watchdog enforces a deadline and an exact budget of one main Chrome process, and cleans up on failure or
# interruption. Processes are identified only by this run's profile path; the user's Chrome is never touched.
set -u
root=${0:A:h:h}
deadline=${DEADLINE:-120}
bin="$root/.build/debug/browserctl"
run=$(mktemp -d /tmp/bh-live.XXXXXX)
export BROWSERHUB_HOME="$run/home"
profile="$BROWSERHUB_HOME/devtools-profile"
page_url="file://$root/Tests/Fixtures/signals.html"

# browserctl calls go through a daemon started on demand; it records its pid in daemon.lock.
daemon_pid() { local p=$(cat "$BROWSERHUB_HOME/daemon.lock" 2>/dev/null); [[ -n $p ]] && ps -o args= -p $p 2>/dev/null | grep -q 'browserctl daemon' && print $p; true; }
profile_pids() { pgrep -f -- "--user-data-dir=$profile" 2>/dev/null; daemon_pid; }
main_pids() { for p in $(pgrep -f -- "--user-data-dir=$profile" 2>/dev/null); do ps -o comm= -p $p | grep -q 'Google Chrome$' && echo $p; done; true; }
cleanup() {
  for i in 1 2 3; do
    local owned=($(profile_pids))
    (( ${#owned} == 0 )) && break
    kill -STOP $owned 2>/dev/null; kill -KILL $owned 2>/dev/null; sleep 0.3
  done
  [[ -n ${watchdog:-} ]] && kill $watchdog 2>/dev/null
}
fail() { print -u2 "FAIL: $*"; exit 1; }
trap cleanup EXIT
trap 'fail interrupted' INT TERM

(( $(profile_pids | wc -l) == 0 )) || fail "a Chrome with this run's profile already exists"
swift build --package-path "$root" --product browserctl >/dev/null 2>&1 || fail "build failed"

# Watchdog: a separate process that kills the run and its Chrome on deadline breach or a second main Chrome.
main=$$
(
  start=$SECONDS
  while kill -0 $main 2>/dev/null; do
    n=$(main_pids | wc -l | tr -d ' ')
    if (( SECONDS - start > deadline )); then print -u2 "WATCHDOG: deadline ${deadline}s"; kill -TERM $main; break; fi
    if (( n > 1 )); then print -u2 "WATCHDOG: $n main Chrome processes > budget 1"; kill -TERM $main; break; fi
    sleep 0.2
  done
) &
watchdog=$!

ctl() { "$bin" --engine devtools "$@"; }
element() { print -r -- "$1" | grep -E "^[0-9]+ $2" | head -1 | cut -d' ' -f1; }

ctl open "$page_url" || fail "open"
print "main Chrome processes after open: $(main_pids | wc -l | tr -d ' ')"
page=$(ctl page) || fail "page"
print -r -- "$page" | head -8
name=$(element "$page" 'input\[text\]'); go=$(element "$page" 'button "Go"'); covered=$(element "$page" 'button "Covered"')
[[ -n $name && -n $go && -n $covered ]] || fail "elements not found"
print "fill $name: $(ctl fill $name 'Ada Lovelace')"
print "click $go: $(ctl click $go)"
if out=$(ctl click $covered 2>&1); then fail "covered click was not refused: $out"; fi
print "click $covered (covered): $out"
value=$(ctl js "document.getElementById('name').value") || fail "js"
result=$(ctl js "document.getElementById('result').textContent")
coveredResult=$(ctl js "document.getElementById('covered-result').textContent")
print "value: $value | result: $result | covered: $coveredResult"
[[ $value == 'Ada Lovelace' && $result == 'clicked with name "Ada Lovelace"' && $coveredResult == 'covered not clicked' ]] || fail "values"
sleep 0.6
signals=$(ctl js "document.getElementById('signals').textContent") || fail "signals"
print -r -- "$signals"
ctl quit || fail "quit"
kill $(daemon_pid) 2>/dev/null
for i in {1..20}; do (( $(profile_pids | wc -l) == 0 )) && break; sleep 0.25; done
left=$(profile_pids | wc -l | tr -d ' ')
print "processes of this run's profile and daemon after quit: $left"
(( left == 0 )) || fail "processes remain after quit"
print "PASS page, fill, click, value check, covered-click refusal, quit with no process left"
# The plan allows one signal for devtools only: navigator.webdriver of the Chrome started with a debugging port.
other=$(( $(print -r -- "$signals" | head -1 | cut -d' ' -f2) - $(print -r -- "$signals" | grep '^webdriver ' | cut -d' ' -f2) ))
(( other == 0 )) || fail "automation signals other than the devtools navigator.webdriver exception (see the counts above)"
print "PASS no automation signals besides the allowed devtools navigator.webdriver"
