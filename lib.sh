# shellcheck shell=bash
# Common helpers. Source after setting DEMO_DIR or from a script in DEMO_DIR.
set -euo pipefail

_LIB_DIR=$(cd "$(dirname "${BASH_SOURCE[0]}")" && pwd)
# shellcheck source=lab.env
source "$_LIB_DIR/lab.env"

log()  { printf '[%s] %s\n' "$(date +%H:%M:%S)" "$*" >&2; }
die()  { log "ERROR: $*"; exit 1; }
need_root() { [ "$(id -u)" -eq 0 ] || die "run with sudo"; }

nsx()  { local ns=$1; shift; ip netns exec "$ns" "$@"; }
ns_exists()   { ip netns list | awk '{print $1}' | grep -qx "$1"; }
link_exists() { ip link show "$1" &>/dev/null; }
ns_link_exists() { nsx "$1" ip link show "$2" &>/dev/null; }

lan_veth()    { echo "${LAN_VETH_PREFIX}-${1#fr-}"; }       # side in NS_CPE
lan_veth_ns() { echo "${LAN_VETH_PREFIX}-${1#fr-}-n"; }     # side in lan ns

# Add an iptables rule only if missing. Always tagged with IPT_COMMENT.
ipt_add() {  # ipt_add <table> <chain> <rule...>
  local t=$1 c=$2; shift 2
  if ! iptables -t "$t" -C "$c" "$@" -m comment --comment "$IPT_COMMENT" 2>/dev/null; then
    iptables -t "$t" -I "$c" 1 "$@" -m comment --comment "$IPT_COMMENT"
    log "iptables -t $t -I $c $* (added)"
  fi
}
# Delete one of our rules (repeat while present).
ipt_del() {
  local t=$1 c=$2; shift 2
  while iptables -t "$t" -C "$c" "$@" -m comment --comment "$IPT_COMMENT" 2>/dev/null; do
    iptables -t "$t" -D "$c" "$@" -m comment --comment "$IPT_COMMENT"
    log "iptables -t $t -D $c $* (removed)"
  done
}

wait_for() {  # wait_for <seconds> <cmd...>
  local t=$1; shift
  for ((i = 0; i < t; i++)); do "$@" &>/dev/null && return 0; sleep 1; done
  return 1
}

# The host-side rules that depend on upfgtp existing (see NOTES.md).
upf_rules() {  # upf_rules add|del
  local op=$1
  if [ "$op" = add ]; then
    ip route replace "$FRAMED_CIDR" dev "$UPF_GTP_IF"
    ipt_add mangle PREROUTING -d "$FRAMED_CIDR" -j MARK --set-mark "$DL_MARK"
  else
    ip route del "$FRAMED_CIDR" dev "$UPF_GTP_IF" 2>/dev/null || true
    ipt_del mangle PREROUTING -d "$FRAMED_CIDR" -j MARK --set-mark "$DL_MARK"
  fi
}

# Root scripts create run/ and results/; keep them owned by the invoking user.
own_dirs() {
  [ "$(id -u)" -eq 0 ] && [ -n "${SUDO_USER:-}" ] || return 0
  mkdir -p "$RUN_DIR" "$RESULTS_ROOT"
  chown "$SUDO_USER" "$RUN_DIR" "$RESULTS_ROOT"
}
