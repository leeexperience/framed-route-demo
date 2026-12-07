#!/usr/bin/env bash
# End-to-end checks. Prints PASS/FAIL per test; saves logs/pcaps to RESULTS_ROOT/<ts>/.
#   sudo ./e2e.sh smoke    env checks + PFCP IE + DN <-> first LAN host, no NAT
#   sudo ./e2e.sh full     smoke + every LAN host + TCP (negative tests: see negative.sh)
# Expects: setup-lab.sh base, subscriber.sh set, start-stack.sh already done.
source "$(dirname "$0")/lib.sh"
set +e   # tests decide pass/fail themselves
need_root
own_dirs
MODE=${1:-smoke}
R=$RESULTS_ROOT/$(date +%Y%m%d-%H%M%S)-$MODE; mkdir -p "$R"
L=$(readlink -f "$RUN_DIR/current")
PASS=0; FAIL=0
res() { # res <id> <0=pass> <desc> [detail]
  local line
  if [ "$2" -eq 0 ]; then line="PASS  $1  $3"; PASS=$((PASS+1))
  else line="FAIL  $1  $3${4:+  -- $4}"; FAIL=$((FAIL+1)); fi
  echo "$line" | tee -a "$R/summary.txt"
}

# --- capture helpers -------------------------------------------------------
cap_start() { # cap_start <ns|host> <if> <name> <filter>
  local pre=(); [ "$1" != host ] && pre=(ip netns exec "$1")
  "${pre[@]}" tcpdump -U -n -i "$2" -w "$R/$3.pcap" "$4" >/dev/null 2>"$R/$3.tcpdump.err" &
  echo $! >"$R/$3.cap.pid"; sleep 1
}
cap_stop() { sleep 1; kill "$(cat "$R/$1.cap.pid")" 2>/dev/null; wait "$(cat "$R/$1.cap.pid")" 2>/dev/null
  tcpdump -n -r "$R/$1.pcap" >"$R/$1.txt" 2>/dev/null; }

UE_IP=$(cat "$L/ue_ip" 2>/dev/null)
FIRST_LAN=${LAN_HOSTS%% *}
HOSTS=$FIRST_LAN; [ "$MODE" = full ] && HOSTS=$LAN_HOSTS

echo "results: $R" | tee "$R/summary.txt"
echo "UE IP: ${UE_IP:-?}  framed: $FRAMED_CIDR  lan: $HOSTS" | tee -a "$R/summary.txt"

# --- environment ------------------------------------------------------------
[ "$(sysctl -n net.ipv4.ip_forward)" = 1 ]; res E1 $? "host ip_forward=1"
rpf_ok() { local v; v=$(nsx_or_host "$1" sysctl -n "net.ipv4.conf.$2.rp_filter"); [ "$v" = 0 ] || [ "$v" = 2 ]; }
nsx_or_host() { if [ "$1" = host ]; then shift; "$@"; else nsx "$@"; fi; }
ok=0; bad=""
for spec in host:all host:$UPF_GTP_IF host:$VETH_DN_HOST $NS_CPE:all $NS_CPE:$CPE_LAN_BR $NS_CPE:$UE_TUN_IF; do
  rpf_ok "${spec%%:*}" "${spec#*:}" || { ok=1; bad+=" $spec"; }
done
res E2 $ok "rp_filter 0/2 on host+cpe path" "$bad"
pol=$(iptables -S FORWARD | awk '/^-P FORWARD/{print $3}')
iptables -C FORWARD -i "$UPF_GTP_IF" -o "$VETH_DN_HOST" -j ACCEPT -m comment --comment "$IPT_COMMENT" 2>/dev/null &&
iptables -C FORWARD -i "$VETH_DN_HOST" -o "$UPF_GTP_IF" -j ACCEPT -m comment --comment "$IPT_COMMENT" 2>/dev/null
res E3 $? "FORWARD upfgtp<->DN accepted (policy=$pol)"
marks=$(iptables -t mangle -S | grep -i -- "--set-xmark\|--set-mark" | grep -i "${DL_MARK#0x}")
echo "$marks" >"$R/mangle_marks.txt"
n=$(grep -c . <<<"$marks"); grep -q -- "-d $FRAMED_CIDR" <<<"$marks" && [ "$n" = 1 ] && ! grep -q -- "-d ${UE_POOL}" <<<"$marks"
res E4 $? "exactly one DL mark rule, -d $FRAMED_CIDR only (not $UE_POOL)" "$n rule(s), see mangle_marks.txt"
u=$L/ue.yaml; y() { grep -E "^[[:space:]]*$1:" "$u" | head -1 | sed -E 's/.*: *"?([^" #]*)"?.*/\1/'; }
[ "imsi-$(y mcc)$(y mnc)$(y msin)" = "$SUPI" ] && [ "$(y dnn)" = "$DNN" ] && [ "$(y sst)" = "$SNSSAI_SST" ] && [ "$(y sd)" = "$SNSSAI_SD" ]
res E5 $? "ue.yaml SUPI/DNN/S-NSSAI match subscriber ($SUPI $DNN $SNSSAI_SST/$SNSSAI_SD)"
sudo -u "$LAB_USER" "$(dirname "$0")/subscriber.sh" show >"$R/subscriber.json" 2>&1
grep -q "$FRAMED_CIDR" "$R/subscriber.json"; res E6 $? "MongoDB smData has ipv4FrameRouteList $FRAMED_CIDR"
[ -z "$(nsx "$NS_CPE" iptables -t nat -S | grep -v '^-P')" ]; res E7 $? "CPE namespace has no NAT rules"

# --- control plane ------------------------------------------------------------
PCAP=$(ls -t "$L"/core/*/free5gc.pcap 2>/dev/null | head -1)
# run.sh's tcpdump writes buffered (no -U): SIGUSR2 makes it flush, then retry briefly.
# PFCP only (the capture also holds SBI/HTTP, which carries the subscription JSON).
pfcp_has_route() {
  pkill -USR2 -f "tcpdump -i any .*-w $L/" 2>/dev/null; sleep 1
  cp "$PCAP" "$R/core-cp.pcap" && tcpdump -r "$R/core-cp.pcap" -w "$R/pfcp.pcap" udp port 8805 2>/dev/null
  grep -aq "$FRAMED_CIDR 0.0.0.0 1" "$R/pfcp.pcap"
}
[ -n "$PCAP" ] && { pfcp_has_route || pfcp_has_route || pfcp_has_route; }
res P1 $? "PFCP Session Establishment carries Framed-Route '$FRAMED_CIDR 0.0.0.0 1'" "${PCAP:-no pcap}"
[ -n "$UE_IP" ]; res P2 $? "PDU session up, UE IP ${UE_IP:-none}"

# --- data plane ---------------------------------------------------------------
# N6 captures all IP (not just ICMP) so show-interfaces.sh can prove no GTP-U leaks onto N6.
cap_start host "$VETH_DN_HOST" n6 ip
cap_start host lo n3 "udp port 2152"
# CPE side (for show-interfaces.sh): each LAN port of the CPE bridge, and the UE tunnel.
CPE_CAPS=""
for h in $LAN_HOSTS; do cap_start "$NS_CPE" "$(lan_veth "$h")" "cpe_$(lan_veth "$h")" ip; CPE_CAPS+=" cpe_$(lan_veth "$h")"; done
cap_start "$NS_CPE" "$UE_TUN_IF" "cpe_$UE_TUN_IF" ip; CPE_CAPS+=" cpe_$UE_TUN_IF"
nsx "$NS_CPE" ping -c "$PING_COUNT" -W 2 -I "$UE_IP" "$DN_NS_IP" >"$R/T1_ping.txt" 2>&1
res T1 $? "UE ($UE_IP) -> DN $DN_NS_IP ping (baseline session)"

i=2
for h in $HOSTS; do
  ip_h=${LAN_IP[$h]}
  cap_start "$NS_DN" "$VETH_DN_NS" "dn_$h" "icmp and host $ip_h"
  nsx "$h" ping -c "$PING_COUNT" -W 2 "$DN_NS_IP" >"$R/T${i}_ul_$h.txt" 2>&1; rc=$?
  cap_stop "dn_$h"
  res "T$i" $rc "UL $h ($ip_h) -> DN ping"
  grep -q "IP $ip_h > $DN_NS_IP: ICMP echo request" "$R/dn_$h.txt"
  res "T$i.nat" $? "DN sees source $ip_h (not NATed)" "see dn_$h.txt"
  i=$((i+1))

  cap_start "$h" "$(lan_veth_ns "$h")" "lan_$h" icmp
  nsx "$NS_DN" ping -c "$PING_COUNT" -W 2 "$ip_h" >"$R/T${i}_dl_$h.txt" 2>&1; rc=$?
  cap_stop "lan_$h"
  res "T$i" $rc "DL DN -> $h ($ip_h) ping (DN-initiated)"
  grep -q "IP $DN_NS_IP > $ip_h: ICMP echo request" "$R/lan_$h.txt"
  res "T$i.src" $? "$h sees source $DN_NS_IP" "see lan_$h.txt"
  i=$((i+1))

  if [ "$MODE" = full ]; then
    # UL TCP: device -> DN
    nsx "$NS_DN" timeout 5 nc -l -p "$TCP_PORT" >"$R/tcp_ul_$h.rx" 2>&1 & np=$!; sleep 0.5
    echo "hello-from-$h" | nsx "$h" timeout 3 nc -q1 "$DN_NS_IP" "$TCP_PORT"; wait "$np"
    grep -q "hello-from-$h" "$R/tcp_ul_$h.rx"; res "T$i" $? "TCP $h -> DN:$TCP_PORT"; i=$((i+1))
    # DL TCP: DN asks the device, the device answers with its own identity
    echo "id=$h ip=$ip_h" | nsx "$h" timeout 5 nc -l -q1 -p "$TCP_PORT" >/dev/null 2>&1 & np=$!; sleep 0.5
    nsx "$NS_DN" timeout 3 nc -q1 "$ip_h" "$TCP_PORT" </dev/null >"$R/tcp_dl_$h.rx" 2>&1; wait "$np"
    grep -qx "id=$h ip=$ip_h" "$R/tcp_dl_$h.rx"
    res "T$i" $? "TCP DN -> $h:$TCP_PORT (DN-initiated), reply '$(cat "$R/tcp_dl_$h.rx")'"; i=$((i+1))
  fi
done
if [ "$MODE" = full ]; then
  n_hosts=$(wc -w <<<"$HOSTS"); n_uniq=$(cat "$R"/tcp_dl_*.rx | sort -u | grep -c .)
  [ "$n_uniq" -eq "$n_hosts" ]
  res T.distinct $? "DN got a distinct reply from each device ($n_uniq/$n_hosts)" "see tcp_dl_*.rx"
fi
cap_stop n6
cap_stop n3
for c in $CPE_CAPS; do cap_stop "$c"; done
# UL GTP-U must go to the UPF N3 address the SMF advertises (smfcfg = upfcfg = UPF_N3_IP).
grep -q "> ${UPF_N3_IP}.2152: UDP" "$R/n3.txt"
res T.n3 $? "UL GTP-U on N3 sent to $UPF_N3_IP:2152" "see n3.txt"
! grep -E "> [0-9.]+\.2152: UDP" "$R/n3.txt" | grep -v "$GNB_N3_IP.2152: UDP" | grep -vq "> ${UPF_N3_IP}.2152:"
res T.n3b $? "no GTP-U sent to any other UPF address" "see n3.txt"
# On N6 nothing may appear translated: every ICMP must be between DN and UE/framed addresses.
awk '/ICMP/{print $3, $5}' "$R/n6.txt" | tr -d ':' | sort -u >"$R/n6_pairs.txt"
FR_NET=${FRAMED_CIDR%.*/*}
! tr ' ' '\n' <"$R/n6_pairs.txt" | grep -vxE "${DN_NS_IP//./\\.}|${UE_IP//./\\.}|${FR_NET//./\\.}\.[0-9]+" | grep -q .
res T.n6 $? "N6 (host $VETH_DN_HOST) shows only DN/UE/framed addresses, no MASQUERADE" "see n6_pairs.txt"

# --- evidence -------------------------------------------------------------------
{
  echo "## host routes"; ip route; ip route show table all | grep -- "$UPF_GTP_IF"
  echo "## mangle"; iptables -t mangle -L PREROUTING -v -n
  echo "## FORWARD"; iptables -L FORWARD -v -n | head -20
  echo "## nat POSTROUTING"; iptables -t nat -L POSTROUTING -v -n
  echo "## upfgtp"; ip -s -d link show "$UPF_GTP_IF"
  echo "## cpe"; nsx "$NS_CPE" ip -br addr; nsx "$NS_CPE" ip route; nsx "$NS_CPE" ip -s link show "$UE_TUN_IF"
  echo "## gtp5g PDRs (best effort: seid 1..4, pdr 1..8)"
  for s in 1 2 3 4; do for p in 1 2 3 4 5 6 7 8; do
    echo "$UPF_GTP_IF $s $p" >/proc/gtp5g/pdr 2>/dev/null && out=$(cat /proc/gtp5g/pdr 2>/dev/null) &&
      [ -n "$out" ] && printf -- '-- seid %s pdr %s\n%s\n' "$s" "$p" "$out"
  done; done
  echo "## dmesg gtp5g"; dmesg | grep -i gtp5g | tail -40
} >"$R/state.txt" 2>&1
rsync -a --exclude key/ "$L/" "$R/stack-logs/" 2>/dev/null || cp -r "$L" "$R/stack-logs" 2>/dev/null
chown -R "$LAB_USER" "$R"
echo "TOTAL: $PASS passed, $FAIL failed  ($R)" | tee -a "$R/summary.txt"
[ "$FAIL" -eq 0 ]
