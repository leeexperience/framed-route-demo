#!/usr/bin/env bash
# Generate gNB/UE configs from the free-ran-ue templates (templates are not modified).
source "$(dirname "$0")/lib.sh"
mkdir -p "$GEN_DIR"

setkey() {  # setkey <file> <key> <value>  (top-level-unique YAML keys only)
  grep -qE "^[[:space:]]*$2:" "$1" || die "key $2 not found in $1"
  sed -i -E "s|^([[:space:]]*$2:[[:space:]]*)(\"[^\"]*\"\|[^ #]+)|\1\"$3\"|" "$1"
}
setbool() { sed -i -E "s|^([[:space:]]*$2:[[:space:]]*)(true\|false)|\1$3|" "$1"; }

g=$GEN_DIR/gnb.yaml; cp "$FRU_GNB_TEMPLATE" "$g"
setkey "$g" amfN2Ip "$AMF_N2_IP"
setkey "$g" ranN2Ip "$GNB_N2_IP"
setkey "$g" upfN3Ip "$UPF_N3_IP"
setkey "$g" ranN3Ip "$GNB_N3_IP"
setkey "$g" ranControlPlaneIp "$CPE_LINK_HOST_IP"
setkey "$g" ranDataPlaneIp "$CPE_LINK_HOST_IP"

u=$GEN_DIR/ue.yaml; cp "$FRU_UE_TEMPLATE" "$u"
setkey "$u" ranControlPlaneIp "$CPE_LINK_HOST_IP"
setkey "$u" ranDataPlaneIp "$CPE_LINK_HOST_IP"
setkey "$u" dnn "$DNN"
setkey "$u" ueTunnelDevice "$UE_TUN_BASE"
setbool "$u" ignoreSetupTunnel false

log "generated $g $u"
grep -nE "Ip:|dnn:|sst:|sd:|ueTunnelDevice|ignoreSetupTunnel|mcc|mnc|msin" "$g" "$u" | sed 's/#.*//' >&2
