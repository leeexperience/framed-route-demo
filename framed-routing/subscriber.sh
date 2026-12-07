#!/usr/bin/env bash
# Read/modify the lab subscriber directly in MongoDB (no sudo).
#   ./subscriber.sh show
#   ./subscriber.sh set <cidr> [<cidr>...]   (writes ipv4FrameRouteList; negative tests only)
#   ./subscriber.sh clear
#   ./subscriber.sh backup <file>            (smData document of the lab slice)
#   ./subscriber.sh backup-all <dir>         (every collection holding the lab SUPI)
#   ./subscriber.sh policy-check             (exit 1 if UDR/PCF cannot find SM policy data)
#   ./subscriber.sh policy-compat            (OPTIONAL repair tool, not needed with the c40b94b-based
#                                             WebConsole branch: adds the hex S-NSSAI key UDR/PCF read
#                                             when a newer WebConsole wrote "1-010203"; see docs/dev-log/NOTES.md)
source "$(dirname "$0")/lib.sh"
COL="subscriptionData.provisionedData.smData"
Q="{ueId:'$SUPI', servingPlmnId:'$SERVING_PLMN', 'singleNssai.sst':$SNSSAI_SST, 'singleNssai.sd':'$SNSSAI_SD'}"
F="dnnConfigurations.$DNN.ipv4FrameRouteList"
# UDR/PCF at the root-pinned versions match smPolicySnssaiData keys as SST(2 hex)+SD.
HEXKEY=$(printf '%02x%s' "$SNSSAI_SST" "$SNSSAI_SD")
m() { mongosh --quiet "$MONGO_DB" --eval "$1"; }

case "${1:-show}" in
  show)   m "printjson(db['$COL'].findOne($Q, {_id:0, ueId:1, singleNssai:1, '$F':1}))" ;;
  backup) m "printjson(db['$COL'].findOne($Q))" > "${2:?file}"; log "backup -> $2" ;;
  backup-all)
          d=${2:?dir}; mkdir -p "$d"
          for c in $(m "print(db.getCollectionNames().join(' '))"); do
            n=$(m "print(db['$c'].countDocuments({ueId:'$SUPI'}))")
            [ "$n" -gt 0 ] && m "print(EJSON.stringify(db['$c'].find({ueId:'$SUPI'}).toArray(), null, 2))" > "$d/$c.json"
          done
          log "backup-all -> $d ($(ls "$d" | wc -l) collections)" ;;
  set)    shift; [ $# -ge 1 ] || die "need at least one cidr"
          list=$(printf "{ipv4Mask:'%s'}," "$@"); list="[${list%,}]"
          m "const r=db['$COL'].updateOne($Q, {\$set:{'$F': $list}}); printjson(r); if(r.matchedCount!==1) quit(1)" ;;
  clear)  m "printjson(db['$COL'].updateOne($Q, {\$unset:{'$F':''}}))" ;;
  policy-check)
          ok=$(m "const p=db['policyData.ues.smData'].findOne({ueId:'$SUPI'});
                  const s=p && p.smPolicySnssaiData && Object.entries(p.smPolicySnssaiData)
                    .find(([k])=>k.toLowerCase()==='$HEXKEY');
                  print(!!(s && s[1].smPolicyDnnData && s[1].smPolicyDnnData['$DNN']))")
          [ "$ok" = true ] || { log "policyData.ues.smData has no '$HEXKEY'/$DNN entry for $SUPI (re-save the subscriber in the WebConsole UI; ./subscriber.sh policy-compat repairs data written by a newer WebConsole)"; exit 1; }
          log "SM policy data OK ($HEXKEY/$DNN)" ;;
  policy-compat)
          m "const c=db['policyData.ues.smData'], p=c.findOne({ueId:'$SUPI'});
             if(!p){print('no policy data'); quit(1)}
             const d=p.smPolicySnssaiData||{}, alt='$SNSSAI_SST-$SNSSAI_SD'.toLowerCase();
             const src=d['$HEXKEY']||d[alt];
             if(!src){print('no entry for $HEXKEY or '+alt); quit(1)}
             if(d['$HEXKEY']){print('already present'); quit(0)}
             printjson(c.updateOne({_id:p._id},{\$set:{'smPolicySnssaiData.$HEXKEY':src}}))"
          log "policy-compat: ensured smPolicySnssaiData['$HEXKEY'] for $SUPI" ;;
  *) die "usage: $0 show|set|clear|backup|backup-all|policy-check|policy-compat" ;;
esac
