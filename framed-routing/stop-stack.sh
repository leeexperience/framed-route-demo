#!/usr/bin/env bash
# Stop UE, gNB and core gracefully (SIGTERM, then SIGKILL after a grace period).
# Only touches processes this lab started (pid files) and free5gc NF binaries.
#   sudo ./stop-stack.sh          the lab stack
#   sudo ./stop-stack.sh --all    also everything else running from this free5gc checkout, however it
#                                 was started (run.sh by hand, single NFs, the WebConsole binary)
source "$(dirname "$0")/lib.sh"
need_root
ALL=0; [ "${1:-}" = "--all" ] && ALL=1
L=$(readlink -f "$RUN_DIR/current")

term() {  # term <pid...>
  [ $# -gt 0 ] || return 0
  kill -TERM "$@" 2>/dev/null || true
  for _ in $(seq 10); do kill -0 "$@" 2>/dev/null || return 0; sleep 1; done
  kill -KILL "$@" 2>/dev/null || true
}
pids_of() { pgrep -f "$1" || true; }

term $(pids_of "$FRU_BIN ue -c")
term $(pids_of "$FRU_BIN gnb -c")
for nf in nef chf ausf nssf udm pcf udr smf amf nrf; do
  term $(pids_of "^\./bin/$nf -c")
done
term $(pids_of "bin/upf -c")              # UPF last: it removes upfgtp on clean exit
for f in "$L"/*.pid; do [ -f "$f" ] && term "$(cat "$f")"; done
# run.sh's tcpdump (control-plane pcap) for this run only
term $(pids_of "tcpdump -i any sctp port 38412.*-w $L/")

if [ $ALL -eq 1 ]; then
  F5=$(readlink -f "$FREE5GC_DIR")
  exe_pids() {  # pids whose executable is <path> (exact) or under <dir>/
    local p e
    for p in /proc/[0-9]*; do
      e=$(readlink -f "$p/exe" 2>/dev/null) || continue
      case $e in "$1"|"$1"/*) echo "${p#/proc/}" ;; esac
    done
  }
  runsh=$(for p in $(pgrep -f "run\.sh" || true); do
            [ "$(readlink -f /proc/$p/cwd 2>/dev/null)" = "$F5" ] && echo "$p"; done)
  term $runsh                                              # run.sh first: it restarts nothing
  others=$(exe_pids "$F5/bin" | while read -r p; do
             [ "$(readlink -f /proc/$p/exe)" = "$F5/bin/upf" ] || echo "$p"; done)
  term $others                                             # every NF except the UPF
  term $(exe_pids "$(readlink -f "$WEBCONSOLE_DIR")/bin/webconsole")
  term $(exe_pids "$F5/bin/upf")                           # UPF last (removes upfgtp)
  term $(pids_of "tcpdump -i any (sctp port 38412|udp port 2152)")   # run.sh's capture
  left=$( (exe_pids "$F5/bin"; exe_pids "$(readlink -f "$WEBCONSOLE_DIR")/bin") | sort -u)
  [ -z "$left" ] || die "still running from $F5: $(ps -o pid=,args= -p $(echo $left | tr ' ' ,))"
  log "nothing from $F5 is running"
fi
rm -f "$FREE5GC_DIR/run.pid"
link_exists "$UPF_GTP_IF" && log "WARNING: $UPF_GTP_IF still present"
log "stack stopped"
