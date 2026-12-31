#!/bin/sh
# PocketDeck health check for the Thor. Run it over ssh as root: sh /Library/PocketDeck/health.sh
# Prints no tokens, keys or device names. Exit code: 0 all good, 1 something is wrong (see "result:").
# Overrides for tests: PD_HEALTH_USER, PD_DATA_DIR, PD_HEALTH_LABELS="host-label shell-label", PD_HEALTH_ROOT.
export LC_ALL=en_US.UTF-8
ROOT=${PD_HEALTH_ROOT:-/Library/PocketDeck}
set -- ${PD_HEALTH_LABELS:-me.ariaki.pocketdeck.host me.ariaki.pocketdeck.thor}
HOST_LABEL=$1; SHELL_LABEL=$2
BIN=$ROOT/PocketDeck.app/Contents/MacOS/PocketDeck
BAD=
bad() { BAD="$BAD${BAD:+; }$1"; }

U=${PD_HEALTH_USER:-$(stat -f %Su /dev/console)}
N=$(id -u "$U" 2>/dev/null)
if [ -z "$N" ] || [ "$N" -lt 500 ]; then echo "user: nobody is logged in"; echo "result: PROBLEM: nobody is logged in"; exit 1; fi
DATA=${PD_DATA_DIR:-$(eval echo "~$U")/Library/Application Support/PocketDeck}
echo "user: $U ($N)   macOS: $(sw_vers -productVersion)   clock: $(date '+%F %T %Z')"

# The control socket only answers the user it belongs to.
as_user() { if [ "$(id -u)" = "$N" ]; then "$@"; else sudo -n -u "$U" "$@"; fi; }
get() { printf '%s' "$1" | plutil -extract "$2" raw -o - - 2>/dev/null; }     # JSON KEY, empty when missing
list() { printf '%s' "$1" | plutil -extract "$2" json -o - - 2>/dev/null; }

job() {   # NAME LABEL BINARY, sets PID
    j=$(launchctl print "gui/$N/$2" 2>/dev/null)
    PID=$(printf '%s\n' "$j" | sed -n 's/^	pid = //p')
    runs=$(printf '%s\n' "$j" | sed -n 's/^	runs = //p'); ex=$(printf '%s\n' "$j" | sed -n 's/^	last exit code = //p')
    sig=$(printf '%s\n' "$j" | sed -n 's/^	last terminating signal = //p')
    if [ -z "$j" ]; then echo "$1: job not loaded"; bad "$1 job not loaded"
    elif [ -z "$PID" ]; then echo "$1: NOT running, starts $runs, last exit ${sig:-$ex}"; bad "$1 not running"
    else echo "$1: running, pid $PID, starts $runs, last exit ${sig:-${ex:-none}}"; fi
    [ -x "$3" ] || { echo "$1: missing $3"; bad "$1 binary missing"; }
}
job host "$HOST_LABEL" "$BIN"
job shell "$SHELL_LABEL" "$ROOT/PocketDeckThor.app/Contents/MacOS/PocketDeckThor"; SHELL_PID=$PID
[ -x /usr/bin/openssl ] || { echo "host: /usr/bin/openssl is missing, it cannot make its certificate"; bad "openssl missing"; }

ST=$(as_user env PD_DATA_DIR="$DATA" "$BIN" ctl '{"cmd":"status"}' 2>/dev/null)
if [ "$(get "$ST" ok)" = true ]; then
    if [ "$(get "$ST" local_connected)" = true ]; then echo "shell connected to host: yes"; else echo "shell connected to host: no"; bad "shell not connected"; fi
    if [ "$(get "$ST" ax)" = true ]; then echo "accessibility: granted"; else echo "accessibility: NOT granted (System Settings > Privacy & Security > Accessibility > PocketDeck)"; bad "accessibility not granted"; fi
    echo "lan access: $(get "$ST" lan)   injector: $(get "$ST" injector)   port: $(get "$ST" port)"
else
    echo "shell connected to host: unknown, host does not answer"; echo "accessibility: unknown"; bad "host does not answer"
fi

S=$(cat "$DATA/thor-state.json" 2>/dev/null)
if [ -z "$SHELL_PID" ] || [ "$(get "$S" pid)" != "$SHELL_PID" ]; then
    echo "panel: unknown, no state from the running shell"; bad "no panel state"
else
    P=$(list "$S" panel)
    if [ -z "$P" ] && [ "$(get "$S" hidden)" = true ]; then echo "panel: hidden with the AYN key (a long press shows it again)"
    elif [ -z "$P" ]; then echo "panel: not shown, no bottom display found"; bad "panel not shown"
    else
        echo "panel: frame $P on $(get "$S" display)"
        [ "$(get "$S" display_main)" = false ] || bad "panel is on the main display"
        [ "$(get "$S" covers)" = true ] || bad "panel does not cover its display"
    fi
    i=0; while f=$(list "$S" "screens.$i.frame") && [ -n "$f" ]; do
        echo "display: $(get "$S" "screens.$i.name") id=$(get "$S" "screens.$i.id") $(get "$S" "screens.$i.uuid") main=$(get "$S" "screens.$i.main") frame $f"; i=$((i + 1))
    done
fi

# Long random-looking strings are cut out, in case a system error text ever carries one. Device names are in quotes.
last() { grep -aiE 'fail|error|cannot|another shell is already' "$2" 2>/dev/null | tail -1 | sed -E 's/"[^"]*"/"..."/g; s/[A-Za-z0-9_+=-]{32,}/[cut]/g' | cut -c1-300 | sed "s/^/last error ($1): /"; }
E=$(last host "$DATA/pocketdeck.log"; last shell "$DATA/thor.log")
echo "${E:-last error: none}"
if [ -z "$BAD" ]; then echo "result: OK"; else echo "result: PROBLEM: $BAD"; exit 1; fi
