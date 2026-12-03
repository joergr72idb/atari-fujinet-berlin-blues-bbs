#!/bin/sh
# 24/7 supervisor for one BBS instance (phase 6 item 5): starts FujiNet-PC (via tools/run-fujinet) and
# atari800, and restarts BOTH when
#   - atari800 ends (crash, window closed), or
#   - the Atari stops talking SIO: FujiNet-PC logs every SIO frame (the BBS polls N1 every ~20 ms), so a
#     log that hasn't changed for STALE seconds means a hung emulator or a dead NetSIO link.
# This probe never touches the caller line. Both always restart together (a restarted atari800 never
# links to a running FujiNet-PC). Also rotates the FujiNet-PC log (~15 MB/h) at MAXLOG to <log>.1.
#   tools/live.sh live                 the live BBS (as `make run`; normally via the systemd user service)
#   tools/live.sh test XEX             test instance, headless (after tools/emu.sh prepared build/fujinet-test)
# Stop: SIGTERM/SIGINT (systemctl --user stop berlin-blues, make stop, Ctrl-C) stops both.
# Pausing the emulator (atari800 F1 menu) for more than STALE seconds counts as hung.
cd "$(dirname "$0")/.." || exit 1
ROOT=$PWD
[ -n "$DEV" ] || for d in $ROOT/../development-kit-atari-xl-and-fujinet $ROOT/../atari-dev; do [ -d $d/opt ] && { DEV=$d; break; }; done
ATARI800=${ATARI800:-$DEV/opt/atari800/bin/atari800}
STALE=${STALE:-300}          # seconds without SIO before a restart
GRACE=${GRACE:-120}          # after a start: time to boot before the probe counts
MAXLOG=${MAXLOG:-50000000}   # bytes
case "$1" in
  live) FN=opt/fujinet-pc; LOG=build/fujinet.log; XEX=build/bbs.xex; NETSIO=; FNARGS=
        ln -sfn ../../sd $FN/SD ;;
  test) FN=build/fujinet-test; LOG=build/fujinet-test.log; XEX=$2; NETSIO=9998; FNARGS="-u http://127.0.0.1:8001"
        export SDL_VIDEODRIVER=dummy SDL_AUDIODRIVER=dummy ;;
  *) echo "usage: $0 live | test XEX" >&2; exit 2 ;;
esac
[ -f "$XEX" ] && [ -x "$FN/fujinet" ] || { echo "missing $XEX or $FN/fujinet" >&2; exit 1; }
say() { echo "$(date '+%F %T') live.sh $1: $2"; }
mtime() { stat -c %Y "$LOG" 2>/dev/null || echo 0; }
quit() { say "$1" "stopping"; [ -n "$a8" ] && kill $a8 2>/dev/null; tools/inst.sh "$1" stop; exit 0; }
INST=$1
trap 'quit $INST' TERM INT HUP

n=0; since=$(date +%s)
while :; do
  pkill -f "python3 -m [n]etsiohub" 2>/dev/null     # the Altirra NetSIO hub also binds UDP 9997
  tools/inst.sh $INST stop
  (cd $FN && exec nohup ./run-fujinet $FNARGS >> "$ROOT/$LOG" 2>&1 < /dev/null) &
  sleep 2
  "$ATARI800" -config atari800.cfg -no-kbdjoy0 -no-kbdjoy1 -xl -netsio $NETSIO -run "$XEX" < /dev/null &
  a8=$!
  start=$(date +%s)
  say $INST "started (atari800 $a8)"
  why="atari800 ended"
  while kill -0 $a8 2>/dev/null; do
    sleep 10 & wait $!
    if [ "$(stat -c %s "$LOG" 2>/dev/null || echo 0)" -gt "$MAXLOG" ]; then
      cp "$LOG" "$LOG.1" && : > "$LOG"                # run-fujinet appends (>>), so truncating is safe
    fi
    now=$(date +%s)
    if [ $((now - start)) -gt "$GRACE" ] && [ $((now - $(mtime))) -gt "$STALE" ]; then
      why="no SIO for $((now - $(mtime))) s"; break
    fi
  done
  say $INST "$why - restarting atari800 + FujiNet-PC"
  kill $a8 2>/dev/null; wait $a8 2>/dev/null; a8=
  # restart loop guard: more than 3 restarts within 15 min -> wait 5 min
  now=$(date +%s)
  if [ $((now - since)) -gt 900 ]; then n=0; since=$now; fi
  n=$((n + 1))
  if [ $n -gt 3 ]; then say $INST "too many restarts - waiting 5 min"; sleep 300 & wait $!; n=0; since=$(date +%s)
  else sleep 5 & wait $!; fi
done
