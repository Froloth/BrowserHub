#!/usr/bin/env bash
# Measures how long everyday automated Chrome commands of browserctl take, from process start to exit.
#
# It builds the release binary with eyebuild (purpose `latency-bench`, so nothing lands in the
# repository), then runs each command several times against its own BROWSERHUB_HOME and a
# small local fixture page, and prints the median (p50) and the slowest run of each.
#
# The browser is the one the CLI finds. Set BROWSERHUB_AUTOMATED_CHROME to measure with another one.
#
# usage: scripts/measure-cli-latency.sh [--runs N] [--keep-build]
set -euo pipefail

purpose=latency-bench
runs=15
keep_build=false

usage() {
    sed -n '2,10p' "${BASH_SOURCE[0]}" | sed 's/^# \{0,1\}//'
}

while [[ $# -gt 0 ]]; do
    case "$1" in
        --keep-build) keep_build=true ;;
        --runs)
            [[ $# -ge 2 && "$2" =~ ^[1-9][0-9]*$ ]] || { echo "--runs needs a count of 1 or more" >&2; exit 64; }
            runs=$2
            shift
            ;;
        -h | --help) usage; exit 0 ;;
        *) echo "unknown argument: $1" >&2; usage >&2; exit 64 ;;
    esac
    shift
done

for tool in eyebuild perl; do
    command -v "$tool" > /dev/null || { echo "$tool is needed and was not found" >&2; exit 69; }
done

# The BrowserHub root package builds browserctl (BH-7.4b).
cd "$(dirname "${BASH_SOURCE[0]}")/../.."
TMPDIR="$(eyebuild dir latency-tmp)"
export TMPDIR

work=""
server=""
cli=""

cleanup() {
    if [[ -n "$cli" && -n "$work" ]]; then "$cli" daemon stop > /dev/null 2>&1 || true; fi
    if [[ -n "$server" ]]; then
        kill "$server" 2> /dev/null || true
        wait "$server" 2> /dev/null || true
    fi
    if [[ -n "$work" ]]; then rm -rf "$work"; fi
    eyebuild rm latency-tmp > /dev/null 2>&1 || true
    if [[ "$keep_build" == false ]]; then eyebuild rm "$purpose" > /dev/null 2>&1 || true; fi
}
trap cleanup EXIT

echo "building the release binary (eyebuild purpose: $purpose)" >&2
eyebuild swift "$purpose" -- build -c release >&2
cli="$(eyebuild swift "$purpose" -- build -c release --show-bin-path 2> /dev/null | tail -n 1)/browserctl"
[[ -x "$cli" ]] || { echo "the release binary was not built: $cli" >&2; exit 70; }

# Its own home: the daemon, the sessions and the browser profile of this run touch nothing else.
work="$(mktemp -d "$TMPDIR/ab-latency.XXXXXX")"
export BROWSERHUB_HOME="$work/home"
unset BROWSERHUB_SESSION

# The fixture: one page with a form, served on a free loopback port. The port is its first line.
perl -MIO::Socket::INET -e '
    my $page = "<!doctype html><title>Latency fixture</title><h1>Latency fixture</h1>"
        . "<form><label>Email <input name=email type=email></label>"
        . "<label>Password <input name=password type=password></label>"
        . "<label><input type=checkbox checked> Remember me</label><button>Continue</button></form>"
        . join("", map { "<p><a href=\"#item$_\">Item $_</a></p>" } 1 .. 20);
    my $server = IO::Socket::INET->new(LocalAddr => "127.0.0.1", LocalPort => 0, Listen => 16, ReuseAddr => 1)
        or die "fixture server: $!\n";
    $| = 1;
    print $server->sockport, "\n";
    while (my $client = $server->accept) {
        while (defined(my $line = <$client>)) { last if $line =~ /^\r?\n$/ }
        print $client "HTTP/1.1 200 OK\r\nContent-Type: text/html; charset=utf-8\r\n"
            . "Content-Length: " . length($page) . "\r\nConnection: close\r\n\r\n" . $page;
        close $client;
    }
' -- > "$work/port" &
server=$!
for _ in $(seq 1 50); do
    [[ -s "$work/port" ]] && break
    perl -e 'select(undef, undef, undef, 0.1)'
done
[[ -s "$work/port" ]] || { echo "the fixture server did not start" >&2; exit 70; }
fixture="http://127.0.0.1:$(head -n 1 "$work/port")/"

# measure <label> <runs> <command...>: runs the command, prints the p50 and the slowest run.
measure() {
    perl -MTime::HiRes=time -e '
        my ($label, $runs, @command) = @ARGV;
        my @ms;
        for (1 .. $runs) {
            my $start = time;
            my $pid = fork;
            die "fork: $!\n" unless defined $pid;
            if (!$pid) {
                open STDOUT, ">", "/dev/null";
                exec { $command[0] } @command;
                exit 127;
            }
            waitpid $pid, 0;
            die sprintf("%s: `%s` exited with %d\n", $label, "@command[1 .. $#command]", $? >> 8) if $?;
            push @ms, (time - $start) * 1000;
        }
        @ms = sort { $a <=> $b } @ms;
        printf "%-24s p50 %9.1f ms   max %9.1f ms   runs %d\n", $label, $ms[$#ms / 2], $ms[-1], $runs;
    ' -- "$@"
}

echo "browserctl automated Chrome command latency (release build, $(uname -sm))"
measure "--help" "$runs" "$cli" --help
measure "daemon status (stopped)" "$runs" "$cli" daemon status
# The first open starts the daemon and the browser. It is one run, and every later one is warm.
measure "open (cold start)" 1 "$cli" open "$fixture" || {
    echo "the first open failed: set BROWSERHUB_AUTOMATED_CHROME to a Chromium-family browser" >&2
    exit 69
}
measure "daemon status" "$runs" "$cli" daemon status
measure "session list" "$runs" "$cli" session list
measure "open (fixture)" "$runs" "$cli" open "$fixture"
measure "snapshot (fixture)" "$runs" "$cli" snapshot
