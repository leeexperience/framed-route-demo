#!/usr/bin/env bash
# Start core (free5gc run.sh, with control-plane pcap) + gNB on host + UE in NS_CPE,
# then apply the post-start lab rules. Logs go to RUN_DIR/<timestamp>/.
#   sudo ./start-stack.sh      (run with output redirected to a file, not a pipe, if unattended)
source "$(dirname "$0")/lib.sh"
need_root
own_dirs
D=$(cd "$(dirname "$0")" && pwd)

# Detached start: own session, every fd redirected, so nothing holds our stdout open.
bg() {  # bg <logprefix> <dir> <cmd...>   -> <logprefix>.log / <logprefix>.pid
  local p=$1 d=$2; shift 2
  (cd "$d" && exec setsid "$@") >"$p.log" 2>&1 </dev/null &
  echo $! >"$p.pid"
}
# First IPv4 address on/after a YAML key line.
yget() { grep -A1 -E "^[[:space:]]*$2:" "$1" | grep -oE "[0-9]+(\.[0-9]+){3}" | head -1; }

#   sudo ./start-stack.sh core   only the free5gc core via its own run.sh (no lab, no UE/gNB);
#                                used by `env-mode.sh check`, works in stock and framed mode
MODE=${1:-lab}
case $MODE in lab|core) ;; *) die "usage: $0 [core]" ;; esac

# ---- preflight: lab.env must agree with the configs it mirrors ----
a=$(yget "$FREE5GC_DIR/config/amfcfg.yaml" ngapIpList)
[ "$a" = "$AMF_N2_IP" ] || die "AMF_N2_IP=$AMF_N2_IP but amfcfg ngapIpList=$a"
u=$(yget "$FREE5GC_DIR/config/upfcfg.yaml" ifList)
[ "$u" = "$UPF_N3_IP" ] || die "UPF_N3_IP=$UPF_N3_IP but upfcfg gtpu ifList=$u"
s=$(grep -A3 "interfaceType: N3" "$FREE5GC_DIR/config/smfcfg.yaml" | grep -oE "[0-9]+(\.[0-9]+){3}" | head -1)
[ "$s" = "$UPF_N3_IP" ] || die "smfcfg userplaneInformation N3 endpoint=$s but UPF listens on $UPF_N3_IP"
pgrep -f "^\./bin/(amf|smf|upf) " >/dev/null && die "core already running (./stop-stack.sh first)"
if [ "$MODE" = core ]; then
  TS=$(date +%Y%m%d-%H%M%S); L=$RUN_DIR/$TS-core; mkdir -p "$L"; ln -sfn "$L" "$RUN_DIR/current"
  log "starting core only (run.sh) -> $L/core"
  bg "$L/run.sh" "$FREE5GC_DIR" ./run.sh -p "$L/core"
  wait_for "$WAIT_TIMEOUT" link_exists "$UPF_GTP_IF" || die "$UPF_GTP_IF did not appear; see $L/run.sh.log"
  wait_for "$WAIT_TIMEOUT" sh -c "ss -Sln | grep -q '$AMF_N2_IP:38412'" || die "AMF N2 $AMF_N2_IP:38412 not listening"
  sleep 5   # let NFs register to NRF and the UPF associate
  chown -R "$LAB_USER" "$RUN_DIR"
  log "core up (no lab). logs: $L"
  exit 0
fi
ns_exists "$NS_CPE" || die "lab not set up (./setup-lab.sh base first)"
envst=$(sudo -u "$LAB_USER" "$D/env-mode.sh" status 2>&1) && grep -q '^mode: framed ' <<<"$envst" ||
  die "the lab needs framed mode with matching binaries: ./env-mode.sh framed  (now: $(grep -E '^(mode|binaries):' <<<"$envst" | tr '\n' ' '))"
sudo -u "$LAB_USER" "$D/build-fru.sh" verify || die "free-ran-ue binary is not the tested build (./build-fru.sh)"
# Sanity check: UDR/PCF read SM policy data under the hex S-NSSAI key (e.g. 01010203). The official
# WebConsole branch writes it that way; a failure means the subscriber was saved by another build.
sudo -u "$LAB_USER" "$D/subscriber.sh" policy-check ||
  die "SM policy data not readable by UDR/PCF: re-save the subscriber with the $WEBCONSOLE_BRANCH WebConsole (README, Troubleshooting)"

TS=$(date +%Y%m%d-%H%M%S); L=$RUN_DIR/$TS; mkdir -p "$L"; ln -sfn "$L" "$RUN_DIR/current"
sudo -u "$LAB_USER" "$D/gen-config.sh"
cp "$GEN_DIR"/*.yaml "$L/"

log "starting core -> $L/core"
bg "$L/run.sh" "$FREE5GC_DIR" ./run.sh -p "$L/core" -cp
wait_for "$WAIT_TIMEOUT" link_exists "$UPF_GTP_IF" || die "$UPF_GTP_IF did not appear; see $L/run.sh.log"
wait_for "$WAIT_TIMEOUT" sh -c "ss -Sln | grep -q '$AMF_N2_IP:38412'" || die "AMF N2 $AMF_N2_IP:38412 not listening"
sleep 3   # let NFs register to NRF
"$D/setup-lab.sh" upf

log "starting gNB"
bg "$L/gnb" "$FRU_DIR" "$FRU_BIN" gnb -c "$L/gnb.yaml"
wait_for "$WAIT_TIMEOUT" sh -c "ss -tln | grep -q '$CPE_LINK_HOST_IP:'" || die "gNB not listening on $CPE_LINK_HOST_IP; see $L/gnb.log"

log "starting UE in $NS_CPE"
bg "$L/ue" "$FRU_DIR" ip netns exec "$NS_CPE" "$FRU_BIN" ue -c "$L/ue.yaml"
wait_for "$WAIT_TIMEOUT" ns_link_exists "$NS_CPE" "$UE_TUN_IF" || die "$UE_TUN_IF not up in $NS_CPE; see $L/ue.log"
"$D/setup-lab.sh" cpe

UE_IP=$(nsx "$NS_CPE" ip -4 -o addr show "$UE_TUN_IF" | awk '{print $4}' | cut -d/ -f1)
echo "$UE_IP" >"$L/ue_ip"
chown -R "$LAB_USER" "$RUN_DIR"
log "stack up. UE IP $UE_IP. logs: $L"
