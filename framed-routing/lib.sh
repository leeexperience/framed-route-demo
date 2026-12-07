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

# git as the lab user (root would hit git's "dubious ownership" check on the user's repo).
lab_git() { if [ "$(id -u)" -eq 0 ]; then sudo -u "$LAB_USER" git "$@"; else git "$@"; fi; }

# Were bin/smf, bin/upf and the WebConsole built from the submodule commits this repo pins?
# `make` stamps each binary with its submodule's commit (util/version.COMMIT_HASH). Prints one line per
# component; returns 1 on any mismatch.
build_check() {
  local rc=0 c dir bin head pin stamp
  for c in smf upf webconsole; do
    case $c in
      webconsole) dir=webconsole; bin=$WEBCONSOLE_DIR/bin/webconsole ;;
      *)          dir=NFs/$c;     bin=$FREE5GC_DIR/bin/$c ;;
    esac
    head=$(lab_git -C "$FREE5GC_DIR/$dir" rev-parse HEAD 2>/dev/null || true)
    pin=$(lab_git -C "$FREE5GC_DIR" ls-tree HEAD "$dir" 2>/dev/null | awk '{print $3}')
    stamp=$(grep -aoE 'version\.COMMIT_HASH=\+?[0-9a-f]{7,40}' "$bin" 2>/dev/null | head -1 | sed -E 's/.*=\+?//' || true)
    if [ -z "$head" ] || [ "$head" != "$pin" ]; then
      echo "$c: checked out ${head:0:7}, but this repo pins ${pin:0:7} (git submodule update -- $dir)"; rc=1
    elif [ -z "$stamp" ] || [ "${head#"$stamp"}" = "$head" ]; then
      echo "$c: $bin was built from ${stamp:-an unknown commit}, not ${head:0:8} (cd $FREE5GC_DIR && make -B $c)"; rc=1
    else
      echo "$c: ${head:0:7} ok"
    fi
  done
  if ! grep -rqs "Framed Route" "$WEBCONSOLE_DIR/public"; then
    echo "webconsole: public/ has no Framed Routes UI (./webconsole.sh build)"; rc=1
  fi
  return $rc
}

# DL GTP-U source address towards the gNB (see lab.env, UPF_N3_IP). No-op when N3 is the default 127.0.0.1.
n3_src_route() {  # n3_src_route add|del
  [ "$UPF_N3_IP" != 127.0.0.1 ] || return 0
  if [ "$1" = add ]; then
    ip route replace local "$GNB_N3_IP/32" dev lo src "$UPF_N3_IP" table local
    log "route: local $GNB_N3_IP dev lo src $UPF_N3_IP (table local)"
  elif ip route show table local "$GNB_N3_IP/32" | grep -q "src $UPF_N3_IP"; then
    ip route del local "$GNB_N3_IP/32" dev lo src "$UPF_N3_IP" table local
    log "route: local $GNB_N3_IP src $UPF_N3_IP removed"
  fi
}
n3_src_ok() { ip route get "$GNB_N3_IP" | grep -q "src $UPF_N3_IP"; }

# The host-side rules that depend on upfgtp existing (see docs/dev-log/NOTES.md).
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

# Root scripts create run/ and results/; keep them owned by the lab user (owner of the repo).
own_dirs() {
  [ "$(id -u)" -eq 0 ] || return 0
  mkdir -p "$RUN_DIR" "$RESULTS_ROOT"
  chown "$LAB_USER" "$RUN_DIR" "$RESULTS_ROOT"
}
