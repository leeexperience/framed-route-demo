#!/usr/bin/env bash
# Per-interface evidence for framed routing, read from the pcaps of a run:
#   N4 (PFCP), N3 (GTP-U), N6 (fr-dn-h), and the CPE (LAN ports + UE tunnel).
#
#   ./show-interfaces.sh <results dir>     summarize an e2e.sh / --live run (no sudo; needs tshark)
#   sudo ./show-interfaces.sh --live       capture now: 1 ping fr-lan1 -> DN, 1 ping DN -> fr-lan2,
#                                          save to results/<ts>-live/, then summarize
#   options: --no-color
#
# Every section ends with PASS/FAIL, the pcap file and frame numbers (open them in Wireshark:
# "Go to packet"). Exit status 0 only if every section passes.
source "$(dirname "$0")/lib.sh"
set +e
D=$(cd "$(dirname "$0")" && pwd)

LIVE=0; COLOR=1; DIR=
for a in "$@"; do
  case $a in
    --live) LIVE=1 ;;
    --no-color) COLOR=0 ;;
    -h|--help) sed -n '2,11p' "$0" | sed 's/^# \{0,1\}//'; exit 0 ;;
    *) DIR=$a ;;
  esac
done
[ -t 1 ] || COLOR=0
if [ $COLOR = 1 ]; then B=$'\e[1m'; G=$'\e[32m'; RD=$'\e[31m'; DIM=$'\e[2m'; N=$'\e[0m'; else B= G= RD= DIM= N=; fi
command -v tshark >/dev/null || die "tshark not installed: sudo apt-get install tshark (answer No to non-root capture)"

HOSTS=($LAN_HOSTS)

# ------------------------------------------------------------------ live capture
if [ $LIVE = 1 ]; then
  need_root
  own_dirs
  L=$(readlink -f "$RUN_DIR/current")
  UE_IP=$(cat "$L/ue_ip" 2>/dev/null)
  [ -n "$UE_IP" ] && link_exists "$UPF_GTP_IF" && ns_link_exists "$NS_CPE" "$UE_TUN_IF" ||
    die "the lab is not up: sudo ./setup-lab.sh base && sudo ./start-stack.sh"
  H1=${HOSTS[0]}; H2=${HOSTS[1]:-${HOSTS[0]}}
  DIR=$RESULTS_ROOT/$(date +%Y%m%d-%H%M%S)-live; mkdir -p "$DIR"
  echo "UE IP: $UE_IP  framed: $FRAMED_CIDR  lan: $LAN_HOSTS" >"$DIR/summary.txt"
  PIDS=()
  cap() {  # cap <ns|host> <if> <name> <filter>
    local pre=(); [ "$1" != host ] && pre=(ip netns exec "$1")
    "${pre[@]}" tcpdump -U -n -i "$2" -w "$DIR/$3.pcap" "$4" >/dev/null 2>"$DIR/$3.tcpdump.err" & PIDS+=($!)
  }
  # N4: the PFCP of the current session is in run.sh's capture (it happened at start-stack time).
  pkill -USR2 -f "tcpdump -i any .*-w $L/" 2>/dev/null; sleep 1
  CP=$(ls -t "$L"/core/*/free5gc.pcap 2>/dev/null | head -1)
  [ -n "$CP" ] && tcpdump -r "$CP" -w "$DIR/pfcp.pcap" udp port 8805 2>/dev/null
  cap host lo n3 "udp port 2152"
  cap host "$VETH_DN_HOST" n6 ip
  for h in "${HOSTS[@]}"; do cap "$NS_CPE" "$(lan_veth "$h")" "cpe_$(lan_veth "$h")" ip; done
  cap "$NS_CPE" "$UE_TUN_IF" "cpe_$UE_TUN_IF" ip
  sleep 2
  echo
  printf '%s\n' "${B}Live capture on N3 (lo), N6 ($VETH_DN_HOST), CPE ($(for h in "${HOSTS[@]}"; do printf '%s ' "$(lan_veth "$h")"; done)$UE_TUN_IF)${N}"
  nsx "$H1" ping -c 1 -W 3 "$DN_NS_IP" >"$DIR/ping_ul_$H1.txt" 2>&1 \
    && echo "  ping $H1 (${LAN_IP[$H1]}) -> DN $DN_NS_IP     ${G}reply received${N}" \
    || echo "  ping $H1 (${LAN_IP[$H1]}) -> DN $DN_NS_IP     ${RD}no reply${N}"
  nsx "$NS_DN" ping -c 1 -W 3 "${LAN_IP[$H2]}" >"$DIR/ping_dl_$H2.txt" 2>&1 \
    && echo "  ping DN $DN_NS_IP -> $H2 (${LAN_IP[$H2]})     ${G}reply received${N}" \
    || echo "  ping DN $DN_NS_IP -> $H2 (${LAN_IP[$H2]})     ${RD}no reply${N}"
  sleep 1; kill "${PIDS[@]}" 2>/dev/null; wait "${PIDS[@]}" 2>/dev/null
  rm -f "$DIR"/*.tcpdump.err
  chown -R "$LAB_USER" "$DIR"
  # Analysis runs as the lab user (tshark as root is discouraged).
  args=("$DIR"); [ $COLOR = 0 ] && args+=(--no-color)
  [ -t 1 ] && exec sudo -u "$LAB_USER" "$D/show-interfaces.sh" "${args[@]}"
  sudo -u "$LAB_USER" "$D/show-interfaces.sh" "${args[@]}" | tee "$DIR/interfaces.txt"
  exit "${PIPESTATUS[0]}"
fi

# ------------------------------------------------------------------ analysis
[ -n "$DIR" ] && [ -d "$DIR" ] || die "usage: $0 <results dir> | sudo $0 --live"
DIR=$(cd "$DIR" && pwd)
UE_IP=$(sed -n 's/^UE IP: \([0-9.]*\).*/\1/p' "$DIR/summary.txt" 2>/dev/null | head -1)
FR_NET=${FRAMED_CIDR%.*/*}                      # 192.168.10
is_lan() { [[ $1 == "$FR_NET".* ]]; }
TS() { tshark -n -r "$@" 2>/dev/null; }         # quiet tshark
# frames <list...>: "12 13 40" -> "12,13,40" (first 8, then "… (+n)")
frames() { local a=($@) n=$#; local s; s=$(IFS=,; echo "${a[*]:0:8}"); [ "$n" -gt 8 ] && s+=",… (+$((n-8)))"; echo "$s"; }
RESULT=()
verdict() {  # verdict <section> <ok 0/1> <pcap> <frames> <reason>
  if [ "$2" = 0 ]; then printf '  %s  %s\n' "${G}${B}PASS${N}" "$5"; RESULT+=("$1 PASS")
  else printf '  %s  %s\n' "${RD}${B}FAIL${N}" "$5"; RESULT+=("$1 FAIL"); fi
  printf '  %s\n' "${DIM}pcap: $3   frames: ${4:-none}${N}"
}
section() { echo; printf '%s\n' "${B}── $1 ${N}${DIM}$(printf '─%.0s' $(seq 1 $((66 - ${#1}))))${N}"; }

printf '\n%s\n' "${B}Per-interface evidence: framed route $FRAMED_CIDR, UE ${UE_IP:-?}${N}"
printf '%s\n' "${DIM}$DIR${N}"

# ---------------------------------------------------------------- N4
section "N4  PFCP (udp 8805)  SMF $([ -n "$UE_IP" ] && echo "<-> UPF")"
P=$DIR/pfcp.pcap; N4_UL_TEID=; N4_DL_TEID=
if [ ! -s "$P" ]; then verdict N4 1 "pfcp.pcap" "" "no PFCP capture in this run"
else
  REQ=$(TS "$P" -Y "pfcp.msg_type==50" -T fields -e frame.number -e pfcp.seqno | tail -1)
  RF=${REQ%%$'\t'*}; SEQ=${REQ##*$'\t'}
  RSP=$(TS "$P" -Y "pfcp.msg_type==51 && pfcp.seqno==$SEQ" -T fields -e frame.number -e pfcp.cause | head -1)
  SF=${RSP%%$'\t'*}; CAUSE=${RSP##*$'\t'}
  MOD=$(TS "$P" -Y "pfcp.msg_type==52 && frame.number>$RF" -T fields -e frame.number -e pfcp.seqno -e pfcp.outer_hdr_creation.teid -e pfcp.outer_hdr_creation.ipv4 | head -1)
  IFS=$'\t' read -r MF MSEQ MTEID MIP <<<"$MOD"
  MCAUSE=; MRF=
  [ -n "$MF" ] && { r=$(TS "$P" -Y "pfcp.msg_type==53 && pfcp.seqno==$MSEQ" -T fields -e frame.number -e pfcp.cause | head -1); MRF=${r%%$'\t'*}; MCAUSE=${r##*$'\t'}; }
  # One line per Create PDR of the request: id, direction, F-TEID, UE IP, SDF filter, Framed-Route.
  PDRS=$(TS "$P" -Y "frame.number==$RF" -V | awk '
    function flush() { if (id != "") printf "%s|%s|%s|%s|%s|%s\n", id, src, teid, ue, sdf, fr; id=""; src=""; teid=""; ue=""; sdf=""; fr="" }
    /^    Create PDR : / { flush(); inpdr=1; next }
    /^    [A-Z]/         { flush(); inpdr=0 }
    inpdr && /^        PDR ID : / { id=$NF }
    inpdr && /Source Interface: /  { s=$0; sub(/.*Source Interface: /, "", s); sub(/ \(.*/, "", s); src=s }
    inpdr && /^ +TEID: /           { teid=$NF }
    inpdr && /^ +IPv4 address: /   { ue=$NF }
    inpdr && /Flow Description: /  { s=$0; sub(/.*Flow Description: /, "", s); sdf=s }
    inpdr && /Framed-Route: /      { s=$0; sub(/.*Framed-Route: /, "", s); fr=s }
    END { flush() }')
  echo "  Session Establishment Request (frame $RF), Create PDRs:"
  printf "    %-4s %-10s %-12s %-11s %-36s %s\n" PDR direction F-TEID "UE IP" "SDF filter" Framed-Route
  ul_ok=1; dl_ok=1
  while IFS='|' read -r id src teid ue sdf fr; do
    [ -n "$id" ] || continue
    dir=$([ "$src" = Access ] && echo "UL(Access)" || echo "DL(Core)")
    printf "    %-4s %-10s %-12s %-11s %-36s %s\n" "$id" "$dir" "${teid:--}" "${ue:--}" "${sdf:--}" "${fr:-${RD}(none)${N}}"
    if [ "$fr" = "$FRAMED_CIDR 0.0.0.0 1" ]; then
      [ "$src" = Access ] && { ul_ok=0; N4_UL_TEID=${N4_UL_TEID:-$teid}; }
      [ "$src" = Core ] && dl_ok=0
    fi
  done <<<"$PDRS"
  cause_txt() { [ "$1" = 1 ] && echo "1 (Request accepted)" || echo "${1:-none}"; }
  echo "  Session Establishment Response (frame $SF): cause $(cause_txt "$CAUSE")"
  if [ -n "$MF" ]; then
    N4_DL_TEID=${MTEID%%,*}
    echo "  Session Modification Request  (frame $MF): DL FAR outer header -> gNB ${MIP%%,*}, TEID $N4_DL_TEID"
    echo "  Session Modification Response (frame $MRF): cause $(cause_txt "$MCAUSE")"
  fi
  ok=1; [ $ul_ok = 0 ] && [ $dl_ok = 0 ] && [ "$CAUSE" = 1 ] && ok=0
  verdict N4 $ok "$P" "$(frames $RF $SF $MF $MRF)" \
    "Framed-Route '$FRAMED_CIDR 0.0.0.0 1' in the UL and DL Create PDRs; session accepted"
fi

# ---------------------------------------------------------------- N3
section "N3  GTP-U (udp 2152)  gNB $GNB_N3_IP <-> UPF $UPF_N3_IP"
P=$DIR/n3.pcap
if [ ! -s "$P" ]; then verdict N3 1 "n3.pcap" "" "no N3 capture in this run"
else
  ROWS=$(TS "$P" -Y "gtp.message==0xff" -T fields -E separator=';' -e frame.number -e ip.src -e ip.dst -e gtp.teid |
    awk -F';' -v upf="$UPF_N3_IP" -v gnb="$GNB_N3_IP" '{
      split($2, s, ","); split($3, d, ",")
      dir = (d[1] == upf) ? "UL" : (d[1] == gnb) ? "DL" : "??"
      k = dir ";" $4 ";" s[1] " > " d[1] ";" s[2] " > " d[2]
      n[k]++; f[k] = f[k] " " $1; if (!(k in o)) o[k] = NR
    } END { for (k in n) print o[k] ";" k ";" n[k] ";" f[k] }' | sort -t';' -k2,2r -k1,1n | cut -d';' -f2-)
  printf "    %-3s %-11s %-25s %-29s %4s  %s\n" dir TEID "outer src > dst" "inner src > dst" pkts frames
  ALLF=()
  while IFS=';' read -r dir teid outer inner cnt fr; do
    [ -n "$dir" ] || continue
    printf "    %-3s %-11s %-25s %-29s %4s  %s\n" "$dir" "$teid" "$outer" "$inner" "$cnt" "$(frames $fr)"
    is_lan "${inner%% *}" || is_lan "${inner##* }" && ALLF+=($(echo $fr | cut -d' ' -f1))
  done <<<"$ROWS"
  # Per LAN device: the TEIDs its packets used, per direction.
  ok=0; declare -A ULT DLT
  for h in "${HOSTS[@]}"; do
    ip=${LAN_IP[$h]}
    ULT[$h]=$(awk -F';' -v ip="$ip" '$1=="UL" && $4 ~ "^"ip" > " {print $2}' <<<"$ROWS" | sort -u | paste -sd' ')
    DLT[$h]=$(awk -F';' -v ip="$ip" '$1=="DL" && $4 ~ " > "ip"$" {print $2}' <<<"$ROWS" | sort -u | paste -sd' ')
    printf "    %-8s %-14s UL TEID %-12s DL TEID %s\n" "$h" "$ip" "${ULT[$h]:-${RD}none${N}}" "${DLT[$h]:-${RD}none${N}}"
    [ -n "${ULT[$h]}" ] && [ -n "${DLT[$h]}" ] || ok=1
  done
  UL_SET=$(for h in "${HOSTS[@]}"; do echo ${ULT[$h]}; done | tr ' ' '\n' | grep . | sort -u)
  DL_SET=$(for h in "${HOSTS[@]}"; do echo ${DLT[$h]}; done | tr ' ' '\n' | grep . | sort -u)
  [ "$(grep -c . <<<"$UL_SET")" = 1 ] && [ "$(grep -c . <<<"$DL_SET")" = 1 ] || ok=1
  if [ $ok = 0 ]; then
    printf '    %s\n' "${B}SAME TEID for every LAN device: UL $UL_SET, DL $DL_SET -> one PDU session carries all of them${N}"
  else
    printf '    %s\n' "${RD}TEIDs differ between devices, or a device has no traffic in one direction${N}"
  fi
  xref=""
  [ -n "$N4_UL_TEID" ] && [ -n "$UL_SET" ] && { [ "$UL_SET" = "$N4_UL_TEID" ] && xref+="UL TEID = N4 UL PDR F-TEID $N4_UL_TEID. " || { ok=1; xref+="UL TEID != N4 F-TEID $N4_UL_TEID. "; }; }
  [ -n "$N4_DL_TEID" ] && [ -n "$DL_SET" ] && { [ "$DL_SET" = "$N4_DL_TEID" ] && xref+="DL TEID = N4 outer header TEID $N4_DL_TEID." || { ok=1; xref+="DL TEID != N4 outer header TEID $N4_DL_TEID."; }; }
  [ -n "$xref" ] && echo "    $xref"
  verdict N3 $ok "$P" "$(frames ${ALLF[@]})" \
    "LAN traffic in both directions inside GTP-U; all devices share one UL and one DL TEID"
fi

# ---------------------------------------------------------------- N6
section "N6  $VETH_DN_HOST (UPF -> DN $DN_NS_IP)"
P=$DIR/n6.pcap
if [ ! -s "$P" ]; then verdict N6 1 "n6.pcap" "" "no N6 capture in this run"
else
  GTP_N=$(TS "$P" -Y "udp.port==2152 || gtp" -T fields -e frame.number | grep -c .)
  # Only traffic to/from the DN; the host's own packets on the veth (e.g. mDNS) are counted and ignored.
  OTHER_N=$(TS "$P" -Y "ip && !(ip.addr==$DN_NS_IP)" -T fields -e frame.number | grep -c .)
  ROWS=$(TS "$P" -Y "ip.addr==$DN_NS_IP" -T fields -E separator=';' -e frame.number -e ip.src -e ip.dst -e _ws.col.Protocol |
    awk -F';' '{k=$2" > "$3";"$4; n[k]++; f[k]=f[k]" "$1; if (!(k in o)) o[k]=NR} END {for (k in n) print o[k]";"k";"n[k]";"f[k]}' |
    sort -t';' -k1,1n | cut -d';' -f2-)
  printf "    %-31s %-6s %4s  %s\n" "src > dst (as seen on N6)" proto pkts frames
  ok=0; ALLF=(); bad=0
  while IFS=';' read -r pair proto cnt fr; do
    [ -n "$pair" ] || continue
    printf "    %-31s %-6s %4s  %s\n" "$pair" "$proto" "$cnt" "$(frames $fr)"
    for a in ${pair/ > / }; do
      [ "$a" = "$DN_NS_IP" ] || [ "$a" = "$UE_IP" ] || is_lan "$a" || bad=1
    done
    { is_lan "${pair%% *}" || is_lan "${pair##* }"; } && ALLF+=($(echo $fr | cut -d' ' -f1))
  done <<<"$ROWS"
  for h in "${HOSTS[@]}"; do
    ip=${LAN_IP[$h]}
    grep -q "^$ip > $DN_NS_IP;" <<<"$ROWS" && grep -q "^$DN_NS_IP > $ip;" <<<"$ROWS" || ok=1
  done
  [ "$GTP_N" = 0 ] && [ $bad = 0 ] || ok=1
  echo "    GTP-U packets on N6: $GTP_N.  Peers of the DN other than UE / $FR_NET.x: $([ $bad = 0 ] && echo none || echo "${RD}present${N}")"
  [ "$OTHER_N" -gt 0 ] && echo "    ${DIM}($OTHER_N packet(s) not to/from the DN, e.g. the host's own mDNS, ignored)${N}"
  verdict N6 $ok "$P" "$(frames ${ALLF[@]})" \
    "every LAN device <-> DN in plain IP with its own address: no GTP header, no NAT to the UE IP"
fi

# ---------------------------------------------------------------- CPE / LAN
section "CPE  $NS_CPE: LAN ports -> $UE_TUN_IF (UE)"
ok=0; files=(); ALLF=()
lanpairs() { TS "$1" -Y "ip" -T fields -E separator=';' -e frame.number -e ip.src -e ip.dst |
  awk -F';' '{k=$2" > "$3; n[k]++; f[k]=f[k]" "$1; if (!(k in o)) o[k]=NR} END {for (k in n) print o[k]";"k";"n[k]";"f[k]}' |
  sort -t';' -k1,1n | cut -d';' -f2-; }
for h in "${HOSTS[@]}"; do
  v=$(lan_veth "$h"); P=$DIR/cpe_$v.pcap; ip=${LAN_IP[$h]}; files+=("cpe_$v.pcap")
  if [ ! -s "$P" ]; then echo "    $v: ${RD}no capture${N} (results from an e2e.sh without CPE captures)"; ok=1; continue; fi
  ROWS=$(lanpairs "$P")
  other=$(awk -F';' -v me="$ip" '{split($1,a," > "); for (i in a) if (a[i] ~ /^'"${FR_NET//./\\.}"'\./ && a[i] != me && a[i] !~ /\.1$/) print a[i]}' <<<"$ROWS" | sort -u | paste -sd' ')
  up=$(awk -F';' -v me="$ip" -v dn="$DN_NS_IP" '$1==me" > "dn {s+=$2} END {print s+0}' <<<"$ROWS")
  dn=$(awk -F';' -v me="$ip" -v dn="$DN_NS_IP" '$1==dn" > "me {s+=$2} END {print s+0}' <<<"$ROWS")
  f=$(awk -F';' -v me="$ip" -v dn="$DN_NS_IP" '$1==me" > "dn || $1==dn" > "me {print $3}' <<<"$ROWS" | tr '\n' ' ')
  printf "    %-11s (%s %s)  to DN %3s pkts, from DN %3s pkts   frames %s\n" "$v" "$h" "$ip" "$up" "$dn" "$(frames $f)"
  [ "$up" -gt 0 ] && [ "$dn" -gt 0 ] && [ -z "$other" ] || ok=1
  [ -n "$other" ] && echo "      ${RD}other LAN addresses on this port: $other${N}"
done
P=$DIR/cpe_$UE_TUN_IF.pcap; files+=("cpe_$UE_TUN_IF.pcap")
if [ ! -s "$P" ]; then echo "    $UE_TUN_IF: ${RD}no capture${N}"; ok=1
else
  ROWS=$(lanpairs "$P")
  echo "    $UE_TUN_IF (the UE's tunnel; every packet here goes through the one PDU session):"
  printf "      %-31s %4s  %s\n" "src > dst" pkts frames
  while IFS=';' read -r pair cnt fr; do
    [ -n "$pair" ] || continue
    printf "      %-31s %4s  %s\n" "$pair" "$cnt" "$(frames $fr)"
  done <<<"$ROWS"
  for h in "${HOSTS[@]}"; do
    ip=${LAN_IP[$h]}
    grep -q "^$ip > $DN_NS_IP;" <<<"$ROWS" && grep -q "^$DN_NS_IP > $ip;" <<<"$ROWS" || ok=1
    ALLF+=($(grep "^$ip > $DN_NS_IP;" <<<"$ROWS" | cut -d';' -f3 | awk '{print $1}'))
    ALLF+=($(grep "^$DN_NS_IP > $ip;" <<<"$ROWS" | cut -d';' -f3 | awk '{print $1}'))
  done
fi
verdict CPE $ok "${files[*]}" "$UE_TUN_IF: $(frames ${ALLF[@]})" \
  "each LAN port carries only its device; both devices' packets cross $UE_TUN_IF with their own addresses (routed, no NAT)"

echo
printf '%s\n' "${B}RESULT: ${RESULT[*]}${N}"
[[ " ${RESULT[*]} " != *FAIL* ]]
