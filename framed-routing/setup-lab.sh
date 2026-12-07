#!/usr/bin/env bash
# Build the namespace lab. Idempotent: safe to re-run.
#   sudo ./setup-lab.sh base   namespaces, veths, bridge, addresses, sysctls, FORWARD rules
#   sudo ./setup-lab.sh upf    host route + DL mark for FRAMED_CIDR (needs UPF_GTP_IF up)
#   sudo ./setup-lab.sh cpe    CPE default route into the UE tunnel (needs UE_TUN_IF up)
#   sudo ./setup-lab.sh unmark remove only the DL mark rule (negative test)
#   sudo ./setup-lab.sh status show what exists
source "$(dirname "$0")/lib.sh"

ensure_ns() { ns_exists "$1" || { ip netns add "$1"; log "netns $1 created"; }; nsx "$1" ip link set lo up; }

ensure_veth_to_ns() {  # <host-if> <ns> <ns-if>
  local h=$1 ns=$2 n=$3
  if ! link_exists "$h"; then
    ip link add "$h" type veth peer name "$n"
    ip link set "$n" netns "$ns"
    log "veth $h <-> $ns:$n created"
  fi
}

base() {
  ensure_ns "$NS_CPE"; ensure_ns "$NS_DN"
  for h in $LAN_HOSTS; do ensure_ns "$h"; done

  # CPE <-> host (stand-in for the radio link UE <-> gNB)
  ensure_veth_to_ns "$VETH_CPE_HOST" "$NS_CPE" "$VETH_CPE_NS"
  ip addr replace "$CPE_LINK_HOST_IP/$CPE_LINK_PREFIXLEN" dev "$VETH_CPE_HOST"
  ip link set "$VETH_CPE_HOST" up
  nsx "$NS_CPE" ip addr replace "$CPE_LINK_NS_IP/$CPE_LINK_PREFIXLEN" dev "$VETH_CPE_NS"
  nsx "$NS_CPE" ip link set "$VETH_CPE_NS" up

  # CPE LAN bridge + hosts
  ns_link_exists "$NS_CPE" "$CPE_LAN_BR" || nsx "$NS_CPE" ip link add "$CPE_LAN_BR" type bridge
  nsx "$NS_CPE" ip addr replace "$CPE_LAN_IP/$LAN_PREFIXLEN" dev "$CPE_LAN_BR"
  nsx "$NS_CPE" ip link set "$CPE_LAN_BR" up
  for h in $LAN_HOSTS; do
    local a b; a=$(lan_veth "$h"); b=$(lan_veth_ns "$h")
    if ! ns_link_exists "$NS_CPE" "$a"; then
      nsx "$NS_CPE" ip link add "$a" type veth peer name "$b"
      nsx "$NS_CPE" ip link set "$b" netns "$h"
      log "veth $NS_CPE:$a <-> $h:$b created"
    fi
    nsx "$NS_CPE" ip link set "$a" master "$CPE_LAN_BR" up
    nsx "$h" ip addr replace "${LAN_IP[$h]}/$LAN_PREFIXLEN" dev "$b"
    nsx "$h" ip link set "$b" up
    nsx "$h" ip route replace default via "$CPE_LAN_IP"
  done
  # CPE is a plain router: forward, loose/no rp_filter, and NO NAT.
  nsx "$NS_CPE" sysctl -qw net.ipv4.ip_forward=1
  for k in all default "$CPE_LAN_BR" "$VETH_CPE_NS"; do nsx "$NS_CPE" sysctl -qw "net.ipv4.conf.$k.rp_filter=0"; done

  # DN
  ensure_veth_to_ns "$VETH_DN_HOST" "$NS_DN" "$VETH_DN_NS"
  ip addr replace "$DN_HOST_IP/$DN_PREFIXLEN" dev "$VETH_DN_HOST"
  ip link set "$VETH_DN_HOST" up
  nsx "$NS_DN" ip addr replace "$DN_NS_IP/$DN_PREFIXLEN" dev "$VETH_DN_NS"
  nsx "$NS_DN" ip link set "$VETH_DN_NS" up
  nsx "$NS_DN" ip route replace default via "$DN_HOST_IP"

  # Host: forwarding between upfgtp and DN veth (Docker sets FORWARD policy DROP).
  sysctl -qw net.ipv4.ip_forward=1
  ipt_add filter FORWARD -i "$UPF_GTP_IF" -o "$VETH_DN_HOST" -j ACCEPT
  ipt_add filter FORWARD -i "$VETH_DN_HOST" -o "$UPF_GTP_IF" -j ACCEPT
  # DL GTP-U to the gNB must come from UPF_N3_IP (lab.env).
  n3_src_route add
  log "base lab ready"
}

upf() {
  link_exists "$UPF_GTP_IF" || die "$UPF_GTP_IF not present: start the UPF first"
  upf_rules add
  log "upf rules ready: route $FRAMED_CIDR dev $UPF_GTP_IF, mark $DL_MARK"
}

cpe() {
  ns_link_exists "$NS_CPE" "$UE_TUN_IF" || die "$UE_TUN_IF not in $NS_CPE: start the UE first"
  nsx "$NS_CPE" ip route replace default dev "$UE_TUN_IF"
  nsx "$NS_CPE" sysctl -qw "net.ipv4.conf.$UE_TUN_IF.rp_filter=0"
  log "cpe default route -> $UE_TUN_IF"
}

unmark() {  # negative test only: remove just the DL mark rule
  ipt_del mangle PREROUTING -d "$FRAMED_CIDR" -j MARK --set-mark "$DL_MARK"
  log "DL mark rule removed (restore with: setup-lab.sh upf)"
}

status() {
  echo "== host"; sysctl net.ipv4.ip_forward net.ipv4.conf.all.rp_filter
  ip -br addr show "$VETH_CPE_HOST" 2>/dev/null; ip -br addr show "$VETH_DN_HOST" 2>/dev/null
  ip route show "$FRAMED_CIDR"
  ip route get "$GNB_N3_IP" | head -1
  iptables -S FORWARD | head -3; iptables -S FORWARD | grep -- "$IPT_COMMENT" || true
  iptables -t mangle -S PREROUTING | grep -- "$IPT_COMMENT" || true
  for ns in "$NS_CPE" "$NS_DN" $LAN_HOSTS; do
    echo "== $ns"; ns_exists "$ns" || { echo absent; continue; }
    nsx "$ns" ip -br addr; nsx "$ns" ip route
  done
}

need_root
own_dirs
case "${1:-base}" in
  base) base ;; upf) upf ;; cpe) cpe ;; status) status ;; unmark) unmark ;;
  *) die "usage: $0 base|upf|cpe|unmark|status" ;;
esac
