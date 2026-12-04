#!/usr/bin/env bash
# Negative tests. Each one breaks one thing, checks that exactly the expected e2e checks fail,
# saves evidence, restores the working configuration and proves it with a passing e2e full.
# Runs as the normal user; calls only the sudo-approved lab scripts.
#   ./negative.sh [no-route] [no-mark] [two-prefixes]     (default: all three)
source "$(dirname "$0")/lib.sh"
set +e
[ "$(id -u)" -ne 0 ] || die "run as the normal user"
D=$(cd "$(dirname "$0")" && pwd)
N=$RESULTS_ROOT/$(date +%Y%m%d-%H%M%S)-negative; mkdir -p "$N"
TESTS=${*:-no-route no-mark two-prefixes}
OVERALL=0

say() { echo "$*" | tee -a "$N/summary.txt"; }

stack_restart() {  # stack_restart <logfile>  -> rc of start-stack
  sudo -n "$D/stop-stack.sh" >"$1" 2>&1
  sudo -n "$D/start-stack.sh" >>"$1" 2>&1
}

run_e2e() {  # run_e2e <logfile> -> prints results dir
  sudo -n "$D/e2e.sh" full >"$1" 2>&1
  sed -n 's/^results: //p' "$1" | head -1
}

# expect <e2e-dir> <ids that must FAIL> -- <ids that must PASS>
expect() {
  local dir=$1; shift
  local want=FAIL ok=0 id got
  for id in "$@"; do
    [ "$id" = "--" ] && { want=PASS; continue; }
    got=$(awk -v id="$id" '$2==id{print $1}' "$dir/summary.txt")
    if [ "$got" = "$want" ]; then say "    ok   $id $got (expected $want)"
    else say "    BAD  $id ${got:-missing} (expected $want)"; ok=1; fi
  done
  return $ok
}

verdict() {  # verdict <name> <rc-of-checks>
  if [ "$2" -eq 0 ]; then say "PASS  $1"; else say "FAIL  $1"; OVERALL=1; fi
}

restore_ui_route() {  # set the route through the UI, then re-add the policy key UDR/PCF need
  "$D/ui_acceptance.py" lab-set >"$1" 2>&1 && "$D/subscriber.sh" policy-compat >>"$1" 2>&1
}

confirm_working() {  # confirm_working <tag>
  local log=$N/$1-restore-e2e.log dir
  dir=$(run_e2e "$log")
  if grep -q "TOTAL: 26 passed, 0 failed" "$log"; then say "    restored: e2e full 26/26 PASS ($dir)"; return 0; fi
  say "    restore FAILED: $(grep TOTAL "$log") ($dir)"; return 1
}

# ---------------------------------------------------------------------------------------------
neg_no_route() {
  local t=$N/no-route rc=0 dir; mkdir -p "$t"
  say "== N1 no-route: remove the framed route (via the UI) and re-establish the session"
  "$D/subscriber.sh" backup-all "$t/db-before" >/dev/null 2>&1
  "$D/ui_acceptance.py" lab-clear >"$t/ui-clear.log" 2>&1 && "$D/subscriber.sh" policy-compat >>"$t/ui-clear.log" 2>&1 || rc=1
  "$D/subscriber.sh" show >"$t/subscriber.txt" 2>&1
  stack_restart "$t/stack.log" || { say "    stack did not come up"; rc=1; }
  dir=$(run_e2e "$t/e2e.log"); say "    e2e: $(grep TOTAL "$t/e2e.log")"
  echo "$dir" >"$t/e2e-dir"
  expect "$dir" E6 P1 T2 T3 T6 T7 T.distinct -- P2 T1 T.n3 T.n6 || rc=1
  # evidence: no Framed-Route IE on N4, gtp5g PDR state, LAN packets never reach the DN
  grep -ac "$FRAMED_CIDR 0.0.0.0 1" "$dir/pfcp.pcap" >"$t/pfcp-framed-route-count.txt"
  say "    PFCP Framed-Route occurrences: $(cat "$t/pfcp-framed-route-count.txt") (expected 0)"
  [ "$(cat "$t/pfcp-framed-route-count.txt")" = 0 ] || rc=1
  say "    DN capture lines for LAN hosts: $(cat "$dir"/dn_fr-lan*.txt 2>/dev/null | wc -l) (expected 0)"
  verdict "N1 no-route: LAN traffic blocked, UE session still works" $rc
  say "  restore: set the route through the UI"
  restore_ui_route "$t/restore-ui.log" && stack_restart "$t/restore-stack.log" && confirm_working no-route || OVERALL=1
}

neg_no_mark() {
  local t=$N/no-mark rc=0 dir; mkdir -p "$t"
  say "== N2 no-mark: remove only the DL mark rule (route to upfgtp stays)"
  sudo -n "$D/setup-lab.sh" unmark >"$t/unmark.log" 2>&1 || rc=1
  sudo -n "$D/setup-lab.sh" status >"$t/status-without-mark.txt" 2>&1
  dir=$(run_e2e "$t/e2e.log"); say "    e2e: $(grep TOTAL "$t/e2e.log")"
  echo "$dir" >"$t/e2e-dir"
  # UL requests still reach the DN (T2.nat), but every reply/DL packet to the LAN is lost
  expect "$dir" E4 T2 T3 T6 T7 T4 T5 T8 T9 T.distinct -- E6 P1 P2 T1 T2.nat T6.nat T.n6 || rc=1
  say "    DN saw LAN echo requests: $(grep -c 'ICMP echo request' "$dir/dn_fr-lan1.txt") ; lan1 saw DN-initiated requests: $(grep -c 'ICMP echo request' "$dir/lan_fr-lan1.txt" ) (expected >0 ; 0)"
  grep -A3 "## upfgtp" "$dir/state.txt" >"$t/upfgtp-counters.txt"
  verdict "N2 no-mark: DL to the framed prefix is dropped without the mark" $rc
  say "  restore: setup-lab.sh upf"
  sudo -n "$D/setup-lab.sh" upf >"$t/restore.log" 2>&1 && confirm_working no-mark || OVERALL=1
}

neg_two_prefixes() {
  local t=$N/two-prefixes rc=0 L; mkdir -p "$t"
  say "== N3 two-prefixes: write two IPv4 prefixes with mongosh, SMF V1 must reject the session"
  "$D/subscriber.sh" backup-all "$t/db-before" >/dev/null 2>&1
  "$D/subscriber.sh" set "$FRAMED_CIDR" "$FRAMED_CIDR_2" >"$t/mongosh-set.log" 2>&1 || rc=1
  "$D/subscriber.sh" show >"$t/subscriber.txt" 2>&1
  if stack_restart "$t/stack.log"; then say "    stack came up (unexpected)"; rc=1; else say "    start-stack failed as expected: $(grep ERROR "$t/stack.log" | tail -1)"; fi
  L=$(readlink -f "$RUN_DIR/current")
  sed 's/\x1b\[[0-9;]*m//g' "$L"/core/*/free5gc.log | grep -i "framed route" >"$t/smf-framed-route.log"
  sed 's/\x1b\[[0-9;]*m//g' "$L/ue.log" | grep -E "EROR" >"$t/ue-errors.log"
  say "    SMF: $(head -1 "$t/smf-framed-route.log" | sed -E 's/.*msg="([^"]*)".*/\1/' | cut -c1-200)"
  grep -q "framed route V1 requires exactly one IPv4 prefix" "$t/smf-framed-route.log" || rc=1
  # N4 must not carry either prefix; SBI (UDM -> SMF) does carry both, which shows the SMF received them
  tcpdump -r "$(ls "$L"/core/*/free5gc.pcap)" -w "$t/pfcp.pcap" udp port 8805 2>/dev/null
  tcpdump -r "$(ls "$L"/core/*/free5gc.pcap)" -w "$t/sbi.pcap" tcp port 8000 2>/dev/null
  say "    PFCP Framed-Route IEs: $(grep -ac ' 0.0.0.0 1' "$t/pfcp.pcap") (expected 0); SBI mentions of $FRAMED_CIDR_2: $(grep -ac "$FRAMED_CIDR_2" "$t/sbi.pcap")"
  grep -aq " 0.0.0.0 1" "$t/pfcp.pcap" && rc=1
  rsync -a --exclude key/ "$L/" "$t/stack-logs/"
  verdict "N3 two-prefixes: SMF rejects with 'requires exactly one IPv4 prefix'" $rc
  say "  restore: open the subscriber in the UI (shows 2 rows + limit message), delete the extra row, save"
  sudo -n "$D/stop-stack.sh" >"$t/stop.log" 2>&1
  restore_ui_route "$t/restore-ui.log" && stack_restart "$t/restore-stack.log" && confirm_working two-prefixes || OVERALL=1
}

say "negative tests: $TESTS   ($N)"
for x in $TESTS; do
  case $x in
    no-route) neg_no_route ;; no-mark) neg_no_mark ;; two-prefixes) neg_two_prefixes ;;
    *) die "unknown test $x" ;;
  esac
done
say "OVERALL: $([ $OVERALL -eq 0 ] && echo PASS || echo FAIL)"
exit $OVERALL
