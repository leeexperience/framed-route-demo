#!/usr/bin/env bash
# Human-readable proof of framed routing, for a live demo or a recording.
# Shows the actual evidence for each claim (stored config, PFCP IE, packets, replies) and ends with
# one verdict line. It changes nothing unless you pass --why.
#
#   sudo ./demo.sh            the six-step proof
#   sudo ./demo.sh --pause    wait for Enter between steps (live presentation)
#   sudo ./demo.sh --why      also show why the DL mark rule is needed: remove it, show the
#                             downlink failing, restore it, show it working again
#   sudo ./demo.sh --no-color plain output
# Needs: framed mode, the lab up (setup-lab.sh base, start-stack.sh). Transcript and captures are saved
# in results/<timestamp>-demo/.
source "$(dirname "$0")/lib.sh"
set +e
need_root
own_dirs
D=$(cd "$(dirname "$0")" && pwd)

PAUSE=0; WHY=0; COLOR=1; [ -t 1 ] || COLOR=0
for a in "$@"; do
  case $a in
    --pause) PAUSE=1 ;; --why) WHY=1 ;; --no-color) COLOR=0 ;;
    -h|--help) sed -n '2,13p' "$0"; exit 0 ;;
    *) die "unknown option $a (see --help)" ;;
  esac
done
if [ $COLOR = 1 ]; then B=$'\e[1m'; G=$'\e[32m'; RD=$'\e[31m'; Y=$'\e[33m'; DIM=$'\e[2m'; N=$'\e[0m'
else B=; G=; RD=; Y=; DIM=; N=; fi

R=$RESULTS_ROOT/$(date +%Y%m%d-%H%M%S)-demo; mkdir -p "$R"
exec > >(tee "$R/transcript.raw") 2>&1
L=$(readlink -f "$RUN_DIR/current")
UE_IP=$(cat "$L/ue_ip" 2>/dev/null)
HOSTS=($LAN_HOSTS)
TOTAL=0; OK=0; CLAIMS=()

line()  { printf '%s\n' "${DIM}────────────────────────────────────────────────────────────────────${N}"; }
step()  { echo; [ $PAUSE = 1 ] && { read -r -p "${DIM}(press Enter for the next step)${N}" </dev/tty 2>/dev/tty; }
          printf '%s\n' "${B}[$1] $2${N}"; line; }
info()  { printf '   %s\n' "$*"; }
ev()    { printf '   %s%s%s\n' "$DIM" "$*" "$N"; }      # raw evidence
claim() {  # claim <0=proven> <text>
  TOTAL=$((TOTAL + 1))
  if [ "$1" -eq 0 ]; then OK=$((OK + 1)); printf '   %s✔ %s%s\n' "$G" "$2" "$N"; CLAIMS+=("${G}✔${N} $2")
  else printf '   %s✘ %s%s\n' "$RD" "$2" "$N"; CLAIMS+=("${RD}✘${N} $2"); fi
}
ping_sum() {  # ping_sum <ping output file> -> "3/3 replies, avg 0.08 ms"
  local tx rx avg
  tx=$(grep -oE '[0-9]+ packets transmitted' "$1" | grep -oE '^[0-9]+')
  rx=$(grep -oE '[0-9]+ received' "$1" | grep -oE '^[0-9]+')
  avg=$(grep -oE '= [0-9.]+/[0-9.]+' "$1" | cut -d/ -f2)
  echo "${rx:-0}/${tx:-?} replies${avg:+, avg $avg ms}"
}
cap() {  # cap <ns> <if> <name> <count> <filter>: capture up to <count> packets in the background
  ip netns exec "$1" timeout 15 tcpdump -lnq -i "$2" -c "$4" "$5" >"$R/$3.txt" 2>/dev/null &
  echo $! >"$R/$3.pid"; sleep 1
}
cap_wait() { local p; p=$(cat "$R/$1.pid"); sleep 1; kill "$p" 2>/dev/null; wait "$p" 2>/dev/null; }
mark_pkts() { iptables -t mangle -L PREROUTING -v -n -x | awk -v c="$IPT_COMMENT" -v d="$FRAMED_CIDR" \
                '$0 ~ c && $0 ~ d && /MARK/ {print $1; exit}'; }

# ---- preconditions -------------------------------------------------------------------------------
[ -n "$UE_IP" ] && link_exists "$UPF_GTP_IF" && ns_exists "$NS_CPE" && ns_link_exists "$NS_CPE" "$UE_TUN_IF" ||
  die "the lab is not up. Bring it up first:
    ./env-mode.sh framed && ./webconsole.sh start
    sudo ./setup-lab.sh base && sudo ./start-stack.sh"

echo
printf '%s\n' "${B}══════════════════════════════════════════════════════════════════════${N}"
printf '%s\n' "${B}  Framed routing demo: one PDU session carries the whole LAN $FRAMED_CIDR${N}"
printf '%s\n' "${B}══════════════════════════════════════════════════════════════════════${N}"
for i in "${!HOSTS[@]}"; do   # last device carries the rest of the path: "─┴─ CPE ── … ── DN"
  h=${HOSTS[$i]}
  if [ "$i" -lt $(( ${#HOSTS[@]} - 1 )) ]; then info "$h ${LAN_IP[$h]} ─┐"
  else info "$h ${LAN_IP[$h]} ─┴─ CPE (UE $UE_IP) ── gNB ── UPF ── DN $DN_NS_IP"; fi
done
info "$(sudo -u "$LAB_USER" "$D/env-mode.sh" status 2>/dev/null | grep '^mode:')"
info "$(date '+%Y-%m-%d %H:%M:%S')"

# ---- 1. configuration ----------------------------------------------------------------------------
step 1/6 "Configuration: what the WebConsole stored for the subscriber"
routes=$(mongosh --quiet "$MONGO_DB" --eval "
  const d=db['subscriptionData.provisionedData.smData'].findOne({ueId:'$SUPI', servingPlmnId:'$SERVING_PLMN',
    'singleNssai.sst':$SNSSAI_SST, 'singleNssai.sd':'$SNSSAI_SD'});
  const l=d && d.dnnConfigurations && d.dnnConfigurations['$DNN'] && d.dnnConfigurations['$DNN'].ipv4FrameRouteList;
  print((l||[]).map(r=>r.ipv4Mask).join(' '))" 2>/dev/null)
info "Subscriber $SUPI, slice $SNSSAI_SST/$SNSSAI_SD, DNN $DNN"
ev "ipv4FrameRouteList: ${routes:-<none>}"
[ "$routes" = "$FRAMED_CIDR" ]; claim $? "The subscriber has the framed route $FRAMED_CIDR (set in the WebConsole UI)"

# ---- 2. control plane ----------------------------------------------------------------------------
step 2/6 "Control plane: the SMF tells the UPF about the LAN (PFCP, N4)"
PCAP=$(ls -t "$L"/core/*/free5gc.pcap 2>/dev/null | head -1); ie=""
for _ in 1 2 3; do   # run.sh's capture is buffered: ask tcpdump to flush, then read the PFCP packets
  pkill -USR2 -f "tcpdump -i any .*-w $L/" 2>/dev/null; sleep 1
  [ -n "$PCAP" ] && cp "$PCAP" "$R/core-cp.pcap" && tcpdump -r "$R/core-cp.pcap" -w "$R/pfcp.pcap" udp port 8805 2>/dev/null
  ie=$(grep -ao "$FRAMED_CIDR 0.0.0.0 1" "$R/pfcp.pcap" 2>/dev/null | head -1); [ -n "$ie" ] && break
done
info "PFCP Session Establishment Request, SMF → UPF:"
ev "Framed-Route IE = \"${ie:-<not found>}\"   (prefix, gateway, metric)"
[ -n "$ie" ]; claim $? "The SMF sent the framed route to the UPF when the PDU session was set up"

# ---- 3. UPF host state ---------------------------------------------------------------------------
step 3/6 "UPF host: the LAN prefix is routed into the GTP tunnel device"
rt=$(ip route show "$FRAMED_CIDR"); mk=$(mark_pkts)
ev "ip route:  ${rt:-<none>}"
ev "DL mark:   MARK $DL_MARK for $FRAMED_CIDR $( [ -n "$mk" ] && echo "(present, $mk packets so far)" || echo "<missing>")"
grep -q "dev $UPF_GTP_IF" <<<"$rt" && [ -n "$mk" ]
claim $? "Traffic to $FRAMED_CIDR goes into $UPF_GTP_IF with the gtp5g DL mark"

# ---- 4. uplink -----------------------------------------------------------------------------------
step 4/6 "Uplink: each LAN device reaches the DN, and the DN sees its real address"
ul_ok=0
for h in "${HOSTS[@]}"; do
  ip_h=${LAN_IP[$h]}
  cap "$NS_DN" "$VETH_DN_NS" "ul_$h" 2 "icmp and host $ip_h"
  ip netns exec "$h" ping -c "$PING_COUNT" -W 2 -q "$DN_NS_IP" >"$R/ul_$h.ping" 2>&1; rc=$?
  cap_wait "ul_$h"
  info "$h ($ip_h) → DN $DN_NS_IP: $(ping_sum "$R/ul_$h.ping")"
  seen=$(grep -m1 "IP $ip_h > $DN_NS_IP" "$R/ul_$h.txt" | cut -d' ' -f2-)
  ev "  captured at the DN:  ${seen:-<nothing from $ip_h>}"
  [ $rc -eq 0 ] && [ -n "$seen" ] || ul_ok=1
done
claim $ul_ok "Every LAN device reaches the DN with its own address (no NAT on the CPE or the UPF)"

# ---- 5. downlink ---------------------------------------------------------------------------------
step 5/6 "Downlink: the DN starts the conversation with each LAN device"
dl_ok=0; m0=$(mark_pkts)
for h in "${HOSTS[@]}"; do
  ip_h=${LAN_IP[$h]}
  ip netns exec "$NS_DN" ping -c "$PING_COUNT" -W 2 -q "$ip_h" >"$R/dl_$h.ping" 2>&1 || dl_ok=1
  info "DN $DN_NS_IP → $h ($ip_h): $(ping_sum "$R/dl_$h.ping")"
done
m1=$(mark_pkts)
ev "packets that matched the DL mark during this step: $(( ${m1:-0} - ${m0:-0} ))"
claim $dl_ok "The DN reaches every LAN device directly (DN-initiated, through the same PDU session)"

# ---- 6. distinct devices -------------------------------------------------------------------------
step 6/6 "Each device answers for itself (TCP, DN → device)"
replies=()
for h in "${HOSTS[@]}"; do
  ip_h=${LAN_IP[$h]}
  echo "I am $h ($ip_h)" | ip netns exec "$h" timeout 5 nc -l -q1 -p "$TCP_PORT" >/dev/null 2>&1 & np=$!; sleep 0.5
  rep=$(ip netns exec "$NS_DN" timeout 3 nc -q1 "$ip_h" "$TCP_PORT" </dev/null 2>/dev/null); wait "$np" 2>/dev/null
  info "DN connects to $ip_h:$TCP_PORT  →  reply: \"${rep:-<no reply>}\""
  replies+=("$rep")
done
n_uniq=$(printf '%s\n' "${replies[@]}" | grep . | sort -u | wc -l)
[ "$n_uniq" -eq "${#HOSTS[@]}" ]
claim $? "${#HOSTS[@]} different devices answered behind a single UE address ($UE_IP)"

# ---- optional: why the DL mark matters ------------------------------------------------------------
if [ $WHY = 1 ]; then
  h=${HOSTS[0]}; ip_h=${LAN_IP[$h]}
  step "why" "What happens without the gtp5g DL mark rule?"
  "$D/setup-lab.sh" unmark >"$R/why-unmark.log" 2>&1
  ev "removed: MARK $DL_MARK for $FRAMED_CIDR"
  ip netns exec "$h" ping -c "$PING_COUNT" -W 2 -q "$DN_NS_IP" >"$R/why-ul.ping" 2>&1
  info "$h → DN (uplink):          $(ping_sum "$R/why-ul.ping")   ${Y}requests arrive, replies are lost${N}"
  ip netns exec "$NS_DN" ping -c "$PING_COUNT" -W 2 -q "$ip_h" >"$R/why-dl.ping" 2>&1; rc_broken=$?
  info "DN → $h (downlink):        $(ping_sum "$R/why-dl.ping")"
  "$D/setup-lab.sh" upf >"$R/why-restore.log" 2>&1
  ev "restored: setup-lab.sh upf"
  ip netns exec "$NS_DN" ping -c "$PING_COUNT" -W 2 -q "$ip_h" >"$R/why-dl-restored.ping" 2>&1; rc_fixed=$?
  info "DN → $h after restoring:   $(ping_sum "$R/why-dl-restored.ping")"
  [ $rc_broken -ne 0 ] && [ $rc_fixed -eq 0 ]
  claim $? "Without the mark the downlink to the LAN fails; with it, it works again"
fi

# ---- verdict --------------------------------------------------------------------------------------
echo
printf '%s\n' "${B}══════════════════════════════════════════════════════════════════════${N}"
printf '%s\n' "${B}  Summary${N}"
for c in "${CLAIMS[@]}"; do printf '   %s\n' "$c"; done
echo
if [ $OK -eq $TOTAL ]; then
  printf '%s\n' "  ${G}${B}RESULT: PASS${N}  ($OK/$TOTAL claims proven)"
else
  printf '%s\n' "  ${RD}${B}RESULT: FAIL${N}  ($OK/$TOTAL claims proven; for details run: sudo ./e2e.sh full)"
fi
printf '%s\n' "${B}══════════════════════════════════════════════════════════════════════${N}"
info "${DIM}transcript and captures: $R${N}"
sleep 0.2
sed 's/\x1b\[[0-9;]*m//g' "$R/transcript.raw" >"$R/transcript.txt" 2>/dev/null && rm -f "$R/transcript.raw"
rm -f "$R"/*.pid
chown -R "$LAB_USER" "$R"
[ $OK -eq $TOTAL ]
