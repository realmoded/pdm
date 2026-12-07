#!/usr/bin/env bash
# pdm.sh - resumable downloader that fetches a file in parallel chunks.
#
# Usage: pdm.sh [options] [URL] [CHUNKS]
#   -n N       parallel chunks (default 8, max 64)
#   -o NAME    save as NAME (default: name from the server or the URL)
#   -d DIR     save into DIR (default: current directory)
#   -s SHA256  verify the finished file against this SHA-256
#   -y         don't ask anything; use the defaults
#   -c         delete the chunk folder after a successful download
#   -h         show this help
# Anything not given is asked for, unless -y is set.
# Run it again with the same URL and name to resume: finished chunks are kept
# and partial chunks continue from where they stopped.
#
# Exit codes: 0 done, 1 failed, 2 bad usage, 130 interrupted.
# Needs: bash 3.2+, curl.

set -u

usage() { sed -n '2,/^# Needs/s/^# \{0,1\}//p' "$0"; }
fsize() { if [ -f "$1" ]; then wc -c <"$1" | tr -d ' '; else echo 0; fi; }
human() { awk -v b="$1" 'BEGIN{split("B KB MB GB TB",u);i=1;while(b>=1024&&i<5){b/=1024;i++};printf (i==1?"%d %s":"%.1f %s"),b,u[i]}'; }
bar()   { awk -v p="$1" 'BEGIN{n=int(p*20/100);s="";for(i=0;i<20;i++)s=s (i<n?"#":"-");printf "%s",s}'; }
lower() { printf '%s' "$1" | tr '[:upper:]' '[:lower:]'; }
sha256() { if command -v sha256sum >/dev/null; then sha256sum "$1"; else shasum -a 256 "$1"; fi | cut -d' ' -f1; }
die()   { echo "$*" >&2; exit 1; }
# Prints the prompt and reads a line, or returns the default under -y.
ask()   { if [ "$YES" = 1 ]; then printf '%s' "$2"; else read -rp "$1" a; printf '%s' "${a:-$2}"; fi; }

CHUNKS=""; NAME=""; DEST=""; WANT_SUM=""; YES=0; CLEAN=0
while getopts ":n:o:d:s:ych" opt; do
    case $opt in
        n) CHUNKS=$OPTARG ;;
        o) NAME=$OPTARG ;;
        d) DEST=$OPTARG ;;
        s) WANT_SUM=$OPTARG ;;
        y) YES=1 ;;
        c) CLEAN=1 ;;
        h) usage; exit 0 ;;
        :) echo "Option -$OPTARG needs a value." >&2; exit 2 ;;
        *) echo "Unknown option -$OPTARG (see -h)." >&2; exit 2 ;;
    esac
done
shift $((OPTIND - 1))
URL=${1:-}
[ -z "$CHUNKS" ] && CHUNKS=${2:-}

command -v curl >/dev/null || die "curl is required."
if [ -z "$URL" ]; then
    [ "$YES" = 1 ] && { echo "A URL is required with -y." >&2; exit 2; }
    while [ -z "$URL" ]; do read -rp "URL to download: " URL; done
fi
[ -z "$CHUNKS" ] && CHUNKS=$(ask "Parallel chunks [8]: " 8)
case $CHUNKS in ''|*[!0-9]*) echo "Chunks must be a number." >&2; exit 2 ;; esac
[ "$CHUNKS" -lt 1 ] && CHUNKS=1
[ "$CHUNKS" -gt 64 ] && CHUNKS=64
DEST=${DEST:-.}
[ -d "$DEST" ] || die "Folder $DEST does not exist."
DEST=$(cd "$DEST" && pwd)

# Probe: ask for the first byte to learn the size, range support and file name.
# Busy servers (5xx) get a few more tries.
for try in 1 2 3 4; do
    echo "Checking $URL ..."
    probe=$(curl -sS -L --max-time 60 -r 0-0 -o /dev/null -D - -w 'EFFECTIVE_URL:%{url_effective}\n' "$URL" 2>&1) ||
        die "Could not reach the URL: $probe"
    probe=$(printf '%s' "$probe" | tr -d '\r')
    # Only the last response matters when there were redirects.
    last=$(printf '%s\n' "$probe" | awk '/^HTTP\//{blk=""} {blk=blk $0 "\n"} END{printf "%s", blk}')
    status=$(printf '%s' "$last" | awk '/^HTTP\//{print $2; exit}')
    case $status in 5??) ;; *) break ;; esac
    [ "$try" = 4 ] && break
    echo "Server busy (HTTP $status), retrying in $((try * 5))s ..."
    sleep $((try * 5))
done

total=$(printf '%s' "$last" | awk 'tolower($1)=="content-range:"{n=split($0,a,"/"); print a[n]}')
eff=$(printf '%s\n' "$probe" | sed -n 's/^EFFECTIVE_URL://p' | tail -1)
[ -n "$eff" ] && [ "$eff" != "$URL" ] && echo "Redirected to $eff"

if [ "$status" = 416 ] && [ "$total" = 0 ]; then
    : # An empty file: there is no first byte to ask for.
elif [ "${status:-0}" -ge 400 ] 2>/dev/null; then
    echo "The server refused the request (HTTP $status)." >&2
    [ "$status" = 503 ] && echo "It may be busy, or limiting how many downloads you can run at once; try again later." >&2
    exit 1
fi

if [ -z "$NAME" ]; then
    cd_line=$(printf '%s' "$last" | grep -i '^content-disposition:' | tail -1)
    # RFC 5987 filename*=UTF-8''name wins over plain filename=.
    NAME=$(printf '%s' "$cd_line" | sed -n "s/.*[Ff][Ii][Ll][Ee][Nn][Aa][Mm][Ee]\*=[^']*'[^']*'\([^;]*\).*/\1/p")
    [ -z "$NAME" ] && NAME=$(printf '%s' "$cd_line" | sed -n 's/.*[Ff][Ii][Ll][Ee][Nn][Aa][Mm][Ee]="\{0,1\}\([^";]*\)"\{0,1\}.*/\1/p')
    [ -z "$NAME" ] && { u=${eff:-$URL}; u=${u%%\#*}; u=${u%%\?*}; NAME=${u##*/}; }
    NAME=$(printf '%b' "${NAME//%/\\x}")
    NAME=${NAME##*/}
    case $NAME in ''|.|..) NAME=download.bin ;; esac
    NAME=$(ask "Save as [$NAME]: " "$NAME")
fi
OUT="$DEST/$NAME"
PARTS="$DEST/.$NAME.parts"
[ -e "$OUT" ] && die "$OUT already exists; pick another name (-o) or move it away first."

verify() {
    [ -z "$WANT_SUM" ] && WANT_SUM=$(ask "Expected SHA-256 to verify (Enter to skip): " "")
    [ -z "$WANT_SUM" ] && return 0
    got_sum=$(sha256 "$OUT")
    if [ "$got_sum" = "$(lower "$WANT_SUM")" ]; then echo "SHA-256 OK"; return 0; fi
    echo "SHA-256 MISMATCH: got $got_sum" >&2
    return 1
}

if [ "$status" = 416 ]; then
    : >"$OUT"
    echo "Saved $OUT (empty file)"
    verify; exit
fi

if [ "$status" != 206 ] || [ -z "$total" ] || [ "$total" = "*" ]; then
    echo "Server does not support ranged downloads; using a single resumable connection."
    curl -L -f -C - --retry 5 -o "$OUT.partial" "$URL" || die "Download failed; run again to resume."
    mv "$OUT.partial" "$OUT" && echo "Saved $OUT ($(human "$(fsize "$OUT")"))"
    verify; exit
fi

mkdir -p "$PARTS" || die "Cannot create $PARTS"
if [ -f "$PARTS/meta" ]; then
    META_SIZE=""; META_CHUNKS=""
    # shellcheck disable=SC1091
    . "$PARTS/meta"
    if [ "$META_SIZE" != "$total" ]; then
        echo "The file on the server changed size ($META_SIZE -> $total)." >&2
        die "Move or remove $PARTS before downloading it again."
    fi
    CHUNKS=$META_CHUNKS
    echo "Resuming with $CHUNKS chunks."
else
    [ "$CHUNKS" -gt "$total" ] && CHUNKS=$total
    printf 'META_SIZE=%s\nMETA_CHUNKS=%s\n' "$total" "$CHUNKS" >"$PARTS/meta"
fi

chunk=$(( (total + CHUNKS - 1) / CHUNKS ))
# Rounding the chunk size up can leave fewer chunks with anything in them
# (10 bytes in 8 chunks is 5 chunks of 2); the rest would ask for bytes past
# the end of the file.
CHUNKS=$(( (total + chunk - 1) / chunk ))
echo "Size: $(human "$total") in $CHUNKS chunks  ->  $OUT"
START=(); END=(); PID=(); TRIES=()
for ((i = 0; i < CHUNKS; i++)); do
    START[i]=$(( i * chunk ))
    END[i]=$(( START[i] + chunk - 1 ))
    [ "${END[i]}" -ge "$total" ] && END[i]=$(( total - 1 ))
    PID[i]=0; TRIES[i]=0
done
part() { printf '%s/p%03d' "$PARTS" "$1"; }

# Fetches the missing end of chunk $1 and appends it, so an interrupted chunk
# resumes. The response headers go to h<chunk> for the main loop to inspect.
# Run in the background; exec makes the background PID curl's own, so killing
# it really stops the transfer instead of leaving curl writing to the chunk.
fetch() {
    local i=$1 f got
    f=$(part "$i"); got=$(fsize "$f")
    exec curl -sS -f -L --connect-timeout 30 -D "$PARTS/h$i" -r "$(( START[i] + got ))-${END[i]}" "$URL" \
        >>"$f" 2>>"$PARTS/errors.log"
}
# Status code of the last response chunk $1 got.
last_status() { tr -d '\r' <"$PARTS/h$1" 2>/dev/null | awk '/^HTTP\//{s=$2} END{print s}'; }

stop() {
    echo
    for p in "${PID[@]}"; do [ "$p" -gt 0 ] && kill "$p" 2>/dev/null; done
    echo "Stopped. Run the same command again to resume."
    exit 130
}
trap stop INT TERM

fail() {
    echo
    for p in "${PID[@]}"; do [ "$p" -gt 0 ] && kill "$p" 2>/dev/null; done
    echo "$*" >&2
    echo "Chunks kept in $PARTS; details in $PARTS/errors.log" >&2
    exit 1
}

t0=$(date +%s); base=-1
while :; do
    have=0; complete=0
    for ((i = 0; i < CHUNKS; i++)); do
        f=$(part "$i"); want=$(( END[i] - START[i] + 1 )); got=$(fsize "$f")
        running=0
        [ "${PID[i]}" -gt 0 ] && kill -0 "${PID[i]}" 2>/dev/null && running=1
        if [ "$running" = 0 ] && [ "${PID[i]}" -gt 0 ]; then
            # The last request for this chunk ended; see why.
            wait "${PID[i]}" 2>/dev/null
            st=$(last_status "$i")
            case $st in
                # A 200 is only fine when the "range" was the whole file anyway.
                200) [ "$got" -ne "$want" ] &&
                     fail "The server ignored a range request (HTTP 200), so chunks can't be trusted. Try -n 1." ;;
                401|403|404|410) fail "The server refused chunk $i (HTTP $st)." ;;
            esac
            PID[i]=0
        fi
        if [ "$got" -gt "$want" ]; then
            [ "$(last_status "$i")" = 200 ] &&
                fail "The server ignored a range request (HTTP 200), so chunks can't be trusted. Try -n 1."
            # More bytes than the chunk holds: start this chunk over.
            [ "$running" = 1 ] && kill "${PID[i]}" 2>/dev/null
            : >"$f"; got=0; PID[i]=0; running=0
        fi
        have=$(( have + got ))
        if [ "$got" -eq "$want" ]; then complete=$(( complete + 1 )); continue; fi
        if [ "$running" = 0 ]; then
            [ "${TRIES[i]}" -ge 50 ] && fail "Chunk $i keeps failing."
            TRIES[i]=$(( TRIES[i] + 1 ))
            [ "${TRIES[i]}" -gt 1 ] && sleep 1
            fetch "$i" &
            PID[i]=$!
        fi
    done

    now=$(date +%s)
    [ "$base" -lt 0 ] && base=$have
    el=$(( now - t0 )); [ "$el" -lt 1 ] && el=1
    speed=$(( (have - base) / el ))
    pct=$(( have * 100 / total ))
    eta="--"; [ "$speed" -gt 0 ] && eta="$(( (total - have) / speed ))s"
    printf '\r[%s] %3d%% %s/%s %s/s ETA %s %d/%d   ' \
        "$(bar "$pct")" "$pct" "$(human "$have")" "$(human "$total")" "$(human "$speed")" "$eta" "$complete" "$CHUNKS"
    [ "$complete" -eq "$CHUNKS" ] && break
    sleep 1
done
echo

# Join the chunks into one file, reporting progress per chunk.
tmp="$OUT.joining"
: >"$tmp" || die "Cannot write $tmp"
joined=0
for ((i = 0; i < CHUNKS; i++)); do
    cat "$(part "$i")" >>"$tmp" || { rm -f "$tmp"; fail "Join failed."; }
    joined=$(( joined + $(fsize "$(part "$i")") ))
    pct=$(( joined * 100 / total ))
    printf '\rJoining [%s] %3d%% chunk %d/%d   ' "$(bar "$pct")" "$pct" $(( i + 1 )) "$CHUNKS"
done
echo
[ "$(fsize "$tmp")" = "$total" ] || fail "Joined size is wrong."
mv "$tmp" "$OUT"
echo "Saved $OUT ($(human "$total"))"

verify || { echo "Chunks kept in $PARTS" >&2; exit 1; }

if [ "$CLEAN" = 1 ]; then
    rm -r "$PARTS" && echo "Chunk folder deleted."
elif [ "$YES" = 0 ]; then
    case $(ask "Delete the chunk folder $PARTS? [y/N]: " n) in
        [yY]*) rm -r "$PARTS" && echo "Chunk folder deleted." ;;
        *) echo "Chunks kept in $PARTS" ;;
    esac
else
    echo "Chunks kept in $PARTS (use -c to delete them automatically)."
fi
