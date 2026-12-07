#!/usr/bin/env bash
# Remove only what setup-lab.sh created. Idempotent.
# Never flushes tables: deletes our tagged iptables rules one by one.
source "$(dirname "$0")/lib.sh"
need_root

upf_rules del
ipt_del filter FORWARD -i "$UPF_GTP_IF" -o "$VETH_DN_HOST" -j ACCEPT
ipt_del filter FORWARD -i "$VETH_DN_HOST" -o "$UPF_GTP_IF" -j ACCEPT
n3_src_route del

# Deleting a netns destroys veth ends inside it, which removes the peers too.
for ns in $LAN_HOSTS "$NS_CPE" "$NS_DN"; do
  if ns_exists "$ns"; then ip netns del "$ns"; log "netns $ns deleted"; fi
done
for l in "$VETH_CPE_HOST" "$VETH_DN_HOST"; do
  if link_exists "$l"; then ip link del "$l"; log "link $l deleted"; fi
done
log "teardown done"
