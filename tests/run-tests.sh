#!/usr/bin/env bash
# Runs pdm.sh against the local test server (tests/testserver.py) and checks
# every download case: exit code, file name, and SHA-256 of the result.
#
# Usage: tests/run-tests.sh [--net] [--clean]
#   --net    also run a download from a real server on the internet
#   --clean  delete the work folder afterwards when every test passed
# The test server is started on port 8099 if it isn't already running.

set -u
cd "$(dirname "$0")/.." || exit 1
PDM=$PWD/pdm.sh
PORT=8099
B=http://127.0.0.1:$PORT
NET=0; CLEAN=0
for a in "$@"; do case $a in --net) NET=1 ;; --clean) CLEAN=1 ;; esac; done

pass=0; failed=0; failures=()
WORK=$(mktemp -d "${TMPDIR:-/tmp}/pdm-tests.XXXXXX")

if ! curl -s -o /dev/null "$B/sha/1"; then
    python3 tests/testserver.py "$PORT" >"$WORK/server.log" 2>&1 &
    SERVER=$!
    trap 'kill $SERVER 2>/dev/null' EXIT
    for _ in 1 2 3 4 5 6 7 8 9 10; do curl -s -o /dev/null "$B/sha/1" && break; sleep 0.3; done
fi

sha_of() { if command -v sha256sum >/dev/null; then sha256sum "$1"; else shasum -a 256 "$1"; fi | cut -d' ' -f1; }
want_sha() { curl -s "$B/sha/$1"; }

# t NAME: starts a test in a fresh folder; the checks below report into it.
t() { T=$1; D="$WORK/$(printf '%02d' $((pass + failed + 1)))"; mkdir -p "$D"; LOG="$D/log"; ok=1; }
run() { (cd "$D" && "$PDM" -y "$@") >"$LOG" 2>&1; RC=$?; }
check() { [ "$ok" = 1 ] || return; if ! eval "$1"; then ok=0; why="$2"; fi; }
done_t() {
    if [ "$ok" = 1 ]; then pass=$((pass + 1)); printf 'PASS  %s\n' "$T"
    else failed=$((failed + 1)); failures+=("$T"); printf 'FAIL  %s  (%s)\n' "$T" "$why"; sed 's/^/      | /' "$LOG" | tr '\r' '\n' | tail -6; fi
}
rc_is() { check "[ $RC = $1 ]" "exit code $RC, expected $1"; }
file_is() { check "[ -f \"$D/$1\" ] && [ \"\$(sha_of \"$D/$1\")\" = \"$2\" ]" "$1 missing or wrong content"; }
no_file() { check "[ ! -e \"$D/$1\" ]" "$1 should not exist"; }
log_has() { check "tr '\r' '\n' <\"$LOG\" | grep -q -- \"$1\"" "output lacks: $1"; }

echo "Work folder: $WORK"

t "8 chunks, 5 MB";              run -n 8 "$B/file/5242880"
rc_is 0; file_is 5242880 "$(want_sha 5242880)"; done_t

t "1 chunk";                     run -n 1 "$B/file/1048576"
rc_is 0; file_is 1048576 "$(want_sha 1048576)"; done_t

t "32 chunks, 64 MB";            run -n 32 "$B/file/67108864"
rc_is 0; file_is 67108864 "$(want_sha 67108864)"; done_t

t "size not divisible by chunks"; run -n 7 "$B/file/1000003"
rc_is 0; file_is 1000003 "$(want_sha 1000003)"; done_t

t "more chunks than bytes";      run -n 8 "$B/file/5"
rc_is 0; file_is 5 "$(want_sha 5)"; done_t

t "chunks that don't divide evenly"; run -n 8 "$B/file/10"
rc_is 0; file_is 10 "$(want_sha 10)"; done_t

t "1-byte file";                 run -n 4 "$B/file/1"
rc_is 0; file_is 1 "$(want_sha 1)"; done_t

t "empty file";                  run "$B/file/0"
rc_is 0; check "[ -f \"$D/0\" ] && [ ! -s \"$D/0\" ]" "empty file not created"; done_t

t "server without range support"; run -n 8 "$B/norange/2097152"
rc_is 0; file_is 2097152 "$(want_sha 2097152)"; log_has "single resumable connection"; done_t

t "name from Content-Disposition"; run "$B/cd/4096"
rc_is 0; file_is "report final.bin" "$(want_sha 4096)"; done_t

t "name from filename* (UTF-8)"; run "$B/cdstar/4096"
rc_is 0; file_is "naïve file.bin" "$(want_sha 4096)"; done_t

t "%-encoded name in URL";       run "$B/file/4096/My%20File%20(v2).bin"
rc_is 0; file_is "My File (v2).bin" "$(want_sha 4096)"; done_t

t "query string stripped from name"; run "$B/file/4096/data.bin?token=abc&x=1"
rc_is 0; file_is "data.bin" "$(want_sha 4096)"; done_t

t "-o and -d";                   mkdir -p "$D/out"; run -n 4 -o custom.bin -d out "$B/file/100000"
rc_is 0; file_is "out/custom.bin" "$(want_sha 100000)"; done_t

t "3 redirects";                 run -n 4 "$B/redirect/3/file/300000/r.bin"
rc_is 0; file_is "r.bin" "$(want_sha 300000)"; log_has "Redirected to"; done_t

t "flaky server (drops connections)"; run -n 4 "$B/flaky/4194304"
rc_is 0; file_is 4194304 "$(want_sha 4194304)"; done_t

t "busy server, then OK (503 x2)"; run -n 4 "$B/busy/2/200000?run=$$-$RANDOM"
rc_is 0; file_is 200000 "$(want_sha 200000)"; log_has "Server busy"; done_t

t "always busy (503)";           run "$B/status/503"
rc_is 1; log_has "HTTP 503"; no_file 503; done_t

t "not found (404)";             run "$B/status/404"
rc_is 1; log_has "HTTP 404"; no_file 404; done_t

t "server lies about ranges";    run -n 4 "$B/liar/2097152"
rc_is 1; log_has "ignored a range"; no_file 2097152; done_t

t "unreachable server";          run "http://127.0.0.1:9/file/10"
rc_is 1; log_has "Could not reach"; done_t

t "correct -s SHA-256";          run -s "$(want_sha 50000)" "$B/file/50000"
rc_is 0; log_has "SHA-256 OK"; done_t

t "wrong -s SHA-256";            run -s "$(printf '0%.0s' {1..64})" "$B/file/50000"
rc_is 1; log_has "MISMATCH"; done_t

t "-c deletes chunks, -y keeps them"; run -c -n 4 "$B/file/100000"
rc_is 0; check "[ ! -e \"$D/.100000.parts\" ]" "chunk folder left behind with -c"
(cd "$D" && "$PDM" -y -o kept.bin -n 4 "$B/file/100000") >>"$LOG" 2>&1
check "[ -d \"$D/.kept.bin.parts\" ]" "chunk folder missing without -c"; done_t

t "refuses to overwrite";        echo old >"$D/x.bin"; run -o x.bin "$B/file/1000"
rc_is 1; log_has "already exists"; check "[ \"\$(cat \"$D/x.bin\")\" = old ]" "existing file changed"; done_t

t "interrupt and resume";
(cd "$D" && exec "$PDM" -y -n 4 "$B/slow/8388608") >"$LOG" 2>&1 & P=$!
sleep 4; kill -TERM $P; wait $P; RC1=$?
check "[ $RC1 = 130 ]" "interrupted run exited $RC1, expected 130"
check "[ -d \"$D/.8388608.parts\" ]" "chunks not kept after interrupt"
got=$(cat "$D"/.8388608.parts/p* 2>/dev/null | wc -c)
check "[ $got -gt 0 ] && [ $got -lt 8388608 ]" "partial chunks hold $got bytes"
run -n 4 "$B/slow/8388608"
rc_is 0; file_is 8388608 "$(want_sha 8388608)"; log_has "Resuming"; done_t

t "resume after the link expired"
(cd "$D" && exec "$PDM" -y -n 2 -o s.bin "$B/signed/4194304") >"$LOG" 2>&1 & P=$!
sleep 4; kill -TERM $P; wait $P
run -n 2 -o s.bin "$B/signed/4194304"
rc_is 0; file_is s.bin "$(want_sha 4194304)"; done_t

t "file changed size between runs"
(cd "$D" && exec "$PDM" -y -n 4 -o c.bin "$B/slow/4194304") >"$LOG" 2>&1 & P=$!
sleep 2; kill -TERM $P; wait $P
run -n 4 -o c.bin "$B/file/5000000"
rc_is 1; log_has "changed size"; no_file c.bin; done_t

t "bad -n value";                run -n abc "$B/file/10"
rc_is 2; done_t

t "-y without a URL";            run
rc_is 2; done_t

t "-h shows help";               (cd "$D" && "$PDM" -h) >"$LOG" 2>&1; RC=$?
rc_is 0; log_has "Usage:"; done_t

if [ "$NET" = 1 ]; then
    # Real servers: GitHub release assets redirect to short-lived signed links.
    t "internet: GitHub release asset"
    U=https://github.com/cli/cli/releases/download/v2.40.0/gh_2.40.0_checksums.txt
    run -n 4 "$U"
    rc_is 0; file_is gh_2.40.0_checksums.txt "$(curl -sL "$U" | sha256sum | cut -d' ' -f1)"; done_t
fi

echo
echo "$pass passed, $failed failed."
if [ "$failed" = 0 ] && [ "$CLEAN" = 1 ]; then rm -r "$WORK"; else echo "Files and logs kept in $WORK"; fi
[ "$failed" = 0 ]
