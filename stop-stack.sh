#!/usr/bin/env bash
# Stop UE, gNB and core gracefully (SIGTERM, then SIGKILL after a grace period).
# Only touches processes this lab started (pid files) and free5gc NF binaries.
source "$(dirname "$0")/lib.sh"
need_root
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
rm -f "$FREE5GC_DIR/run.pid"
link_exists "$UPF_GTP_IF" && log "WARNING: $UPF_GTP_IF still present"
log "stack stopped"
