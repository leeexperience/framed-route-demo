#!/usr/bin/env bash
# Read/modify the framed route of the lab subscriber directly in MongoDB (no sudo).
#   ./subscriber.sh show
#   ./subscriber.sh set <cidr> [<cidr>...]   (writes ipv4FrameRouteList)
#   ./subscriber.sh clear
#   ./subscriber.sh backup <file>
source "$(dirname "$0")/lib.sh"
COL="subscriptionData.provisionedData.smData"
Q="{ueId:'$SUPI', servingPlmnId:'$SERVING_PLMN', 'singleNssai.sst':$SNSSAI_SST, 'singleNssai.sd':'$SNSSAI_SD'}"
F="dnnConfigurations.$DNN.ipv4FrameRouteList"
m() { mongosh --quiet "$MONGO_DB" --eval "$1"; }

case "${1:-show}" in
  show)   m "printjson(db['$COL'].findOne($Q, {_id:0, ueId:1, singleNssai:1, '$F':1}))" ;;
  backup) m "printjson(db['$COL'].findOne($Q))" > "${2:?file}"; log "backup -> $2" ;;
  set)    shift; [ $# -ge 1 ] || die "need at least one cidr"
          list=$(printf "{ipv4Mask:'%s'}," "$@"); list="[${list%,}]"
          m "const r=db['$COL'].updateOne($Q, {\$set:{'$F': $list}}); printjson(r); if(r.matchedCount!==1) quit(1)" ;;
  clear)  m "printjson(db['$COL'].updateOne($Q, {\$unset:{'$F':''}}))" ;;
  *) die "usage: $0 show|set|clear|backup" ;;
esac
