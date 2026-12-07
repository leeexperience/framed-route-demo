#!/usr/bin/env bash
# Switch ~/free5gc between two environments (run as the normal user; root steps go through the
# sudo-approved lab scripts):
#   stock   NFs/smf, NFs/upf and webconsole exactly as pinned by the free5gc root commit (homework)
#   framed  the framed-routing demo: FRAMED_*_COMMIT in lab.env (SMF/UPF forks, WebConsole branch)
#
#   ./env-mode.sh status                 current mode, checkouts, installed binaries vs the mode's checksums
#   ./env-mode.sh stock | framed         stop everything + teardown, check out, install the prebuilt set, verify
#   ./env-mode.sh rebuild stock|framed   the same, but build the set (make -B smf upf; webconsole.sh build)
#                                        and store it in bin-sets/<mode>/ with a manifest
#   ./env-mode.sh check                  start the core (run.sh) + WebConsole, sanity-check them for the
#                                        current mode, then stop everything again
# Only smf, upf, webconsole (binary + public/) differ between modes. ~/free5gc/config, the other NFs,
# gtp5g, MongoDB and ~/free-ran-ue are never touched.
source "$(dirname "$0")/lib.sh"
[ "$(id -u)" -ne 0 ] || die "run as the normal user (it calls sudo for the lab scripts itself)"
D=$(cd "$(dirname "$0")" && pwd)
F5=$FREE5GC_DIR
COMPS="smf upf webconsole"
ARTS="smf upf webconsole public"

path_of() { case $1 in smf) echo NFs/smf ;; upf) echo NFs/upf ;; webconsole) echo webconsole ;; esac; }
want() {  # want <mode> <component> -> full commit
  case $1 in
    stock) git -C "$F5" ls-tree HEAD "$(path_of "$2")" | awk '{print $3}' ;;
    framed) case $2 in smf) echo "$FRAMED_SMF_COMMIT" ;; upf) echo "$FRAMED_UPF_COMMIT" ;;
                       webconsole) echo "$FRAMED_WEBCONSOLE_COMMIT" ;; esac ;;
    *) die "unknown mode $1" ;;
  esac
}
head_of() { git -C "$F5/$(path_of "$1")" rev-parse HEAD; }
art_path() {
  case $1 in smf) echo "$F5/bin/smf" ;; upf) echo "$F5/bin/upf" ;;
             webconsole) echo "$WEBCONSOLE_DIR/bin/webconsole" ;; public) echo "$WEBCONSOLE_DIR/public" ;; esac
}
sum_of() {  # sha256 of a file, or of a directory tree (relative paths + contents)
  if [ -d "$1" ]; then (cd "$1" && find . -type f -print0 | LC_ALL=C sort -z | xargs -0 sha256sum) | sha256sum | cut -d' ' -f1
  elif [ -f "$1" ]; then sha256sum "$1" | cut -d' ' -f1
  else echo missing; fi
}
mget() { sed -n "s/^$2=//p" "$BIN_SETS/$1/manifest" 2>/dev/null || true; }   # mget <mode> <key>

mode_now() {
  local m c ok
  for m in stock framed; do
    ok=1; for c in $COMPS; do [ "$(head_of "$c")" = "$(want "$m" "$c")" ] || ok=0; done
    [ $ok = 1 ] && { echo "$m"; return; }
  done
  echo mixed
}
final_line() {
  echo "mode: $1 (smf $(head_of smf | cut -c1-7), upf $(head_of upf | cut -c1-7), webconsole $(head_of webconsole | cut -c1-7))"
}

# verify_installed <mode>: installed artifacts == bin-sets/<mode>/manifest
verify_installed() {
  local m=$1 a s w bad=0
  [ -f "$BIN_SETS/$m/manifest" ] || { log "no bin-sets/$m/manifest (./env-mode.sh rebuild $m)"; return 1; }
  for a in $ARTS; do
    s=$(sum_of "$(art_path "$a")"); w=$(mget "$m" "${a}_sha256")
    if [ "$s" = "$w" ]; then log "  ok        $a ${s:0:12}"; else log "  MISMATCH  $a installed ${s:0:12}, $m set ${w:0:12}"; bad=1; fi
  done
  return $bad
}

# The set must exist, be intact, and be built from the commits this mode wants.
check_set() {
  local m=$1 c a
  [ -f "$BIN_SETS/$m/manifest" ] || die "no prebuilt set for $m: ./env-mode.sh rebuild $m"
  for c in $COMPS; do
    [ "$(mget "$m" "${c}_commit")" = "$(want "$m" "$c")" ] ||
      die "bin-sets/$m was built from $c $(mget "$m" "${c}_commit" | cut -c1-7), mode wants $(want "$m" "$c" | cut -c1-7): ./env-mode.sh rebuild $m"
  done
  for a in $ARTS; do
    [ "$(sum_of "$BIN_SETS/$m/$a")" = "$(mget "$m" "${a}_sha256")" ] || die "bin-sets/$m/$a does not match its manifest"
  done
}

check_clean() {  # abort on uncommitted changes, except the WebConsole's local config/webuicfg*.yaml
  local c dir bad
  for c in $COMPS; do
    dir=$F5/$(path_of "$c")
    bad=$(git -C "$dir" status --porcelain=v1 --untracked-files=all |
          { if [ "$c" = webconsole ]; then grep -vE '^.. config/webuicfg[^/]*\.yaml$'; else cat; fi; } || true)
    [ -z "$bad" ] || die "$dir has uncommitted changes (commit, stash or remove them first):
$bad"
  done
}

stop_all() {
  log "stopping the WebConsole, the lab stack and every process from $F5"
  "$D/webconsole.sh" stop
  sudo -n "$D/stop-stack.sh" --all >&2 || die "stop-stack.sh --all failed"
  sudo -n "$D/teardown.sh" >&2 || die "teardown.sh failed"
  local busy
  busy=$( { ss -Hlntu; ss -HSln; } 2>/dev/null | awk '{print $5}' |
          grep -E '^(127\.0\.0\.[0-9]+:(8000|8805|2152)|.*:(5000|38412))$' || true)
  [ -z "$busy" ] || die "still listening after stop (started from elsewhere?): $(echo $busy)"
  ip netns list | grep -q '^fr-' && die "lab namespaces still present"
  link_exists "$UPF_GTP_IF" && die "$UPF_GTP_IF still present"
  log "nothing running, no lab resources"
}

checkout() {  # checkout <mode>
  local m=$1 c keep f
  for c in $COMPS; do
    git -C "$F5/$(path_of "$c")" cat-file -e "$(want "$m" "$c")^{commit}" 2>/dev/null ||
      die "$(path_of "$c"): commit $(want "$m" "$c" | cut -c1-7) not present (fetch it: README, Fresh machine setup)"
  done
  # keep the WebConsole's local config files whatever happens to the tracked copy
  keep=$DEMO_DIR/backups/webuicfg-$(date +%Y%m%d-%H%M%S); mkdir -p "$keep"
  for f in "$WEBCONSOLE_DIR"/config/webuicfg*.yaml; do [ -f "$f" ] && cp -p "$f" "$keep/"; done
  git -C "$WEBCONSOLE_DIR" diff --quiet -- config/ || git -C "$WEBCONSOLE_DIR" checkout -q -- config/
  if [ "$m" = stock ]; then
    log "git submodule update --checkout -- NFs/smf NFs/upf webconsole"
    git -C "$F5" submodule update --checkout -- NFs/smf NFs/upf webconsole >&2
  else
    git -C "$F5/NFs/smf" checkout -q --detach "$FRAMED_SMF_COMMIT"
    git -C "$F5/NFs/upf" checkout -q --detach "$FRAMED_UPF_COMMIT"
    if [ "$(git -C "$WEBCONSOLE_DIR" rev-parse -q --verify "refs/heads/$WEBCONSOLE_BRANCH" || true)" = "$FRAMED_WEBCONSOLE_COMMIT" ]; then
      git -C "$WEBCONSOLE_DIR" checkout -q "$WEBCONSOLE_BRANCH"
    else
      git -C "$WEBCONSOLE_DIR" checkout -q --detach "$FRAMED_WEBCONSOLE_COMMIT"
    fi
  fi
  for f in "$keep"/*.yaml; do [ -f "$f" ] && cp -p "$f" "$WEBCONSOLE_DIR/config/"; done
  for f in "$keep"/*.yaml; do [ -f "$f" ] && { cmp -s "$f" "$WEBCONSOLE_DIR/config/$(basename "$f")" || die "could not restore $f"; }; done
  for c in $COMPS; do
    [ "$(head_of "$c")" = "$(want "$m" "$c")" ] || die "$(path_of "$c") is at $(head_of "$c"), expected $(want "$m" "$c")"
  done
  log "checked out $m; local webuicfg files kept (copy in ${keep#"$DEMO_DIR"/})"
}

install_set() {
  local m=$1 S=$BIN_SETS/$1 a dst
  for a in smf upf webconsole; do
    dst=$(art_path "$a"); mkdir -p "$(dirname "$dst")"
    cp -p "$S/$a" "$dst.env-mode.tmp" && mv -f "$dst.env-mode.tmp" "$dst"
  done
  rsync -a --delete "$S/public/" "$WEBCONSOLE_DIR/public/"
  log "installed bin-sets/$m"
}

build_set() {
  local m=$1 T=$BIN_SETS/.$1.new a c
  log "building smf upf (make -B) ..."
  (cd "$F5" && make -B smf upf) >&2 || die "make -B smf upf failed"
  log "building WebConsole (webconsole.sh build) ..."
  ENV_MODE_BUILD=1 "$D/webconsole.sh" build || die "WebConsole build failed"
  rm -rf "$T"; mkdir -p "$T"
  cp -p "$F5/bin/smf" "$F5/bin/upf" "$WEBCONSOLE_DIR/bin/webconsole" "$T/"
  cp -a "$WEBCONSOLE_DIR/public" "$T/public"
  {
    echo "mode=$m"
    echo "built=$(date -Iseconds)"
    echo "free5gc_root=$(git -C "$F5" rev-parse HEAD)"
    for c in $COMPS; do echo "${c}_commit=$(head_of "$c")"; done
    for a in $ARTS; do echo "${a}_sha256=$(sum_of "$T/$a")"; done
    echo "go=$(go version | cut -d' ' -f3)"
    echo "node=$(node -v)"
    echo "method=make -B smf upf; webconsole.sh build (npx vite build -> public/, go build -> bin/webconsole)"
  } >"$T/manifest"
  if [ -d "$BIN_SETS/$m" ]; then rm -rf "$BIN_SETS/$m.prev"; mv "$BIN_SETS/$m" "$BIN_SETS/$m.prev"; fi
  mv "$T" "$BIN_SETS/$m"
  log "stored bin-sets/$m"
}

cmd_status() {
  local m c a s st fr which rc=0
  m=$(mode_now)
  printf '%-11s %-9s %-9s %-9s\n' component checkout stock framed
  for c in $COMPS; do
    printf '%-11s %-9s %-9s %-9s\n' "$c" "$(head_of "$c" | cut -c1-7)" "$(want stock "$c" | cut -c1-7)" "$(want framed "$c" | cut -c1-7)"
  done
  echo "installed binaries (sha256) vs bin-sets:"
  for a in $ARTS; do
    s=$(sum_of "$(art_path "$a")"); st=$(mget stock "${a}_sha256"); fr=$(mget framed "${a}_sha256")
    which=none
    if [ "$s" = "$st" ] && [ "$s" = "$fr" ]; then which="stock+framed"
    elif [ "$s" = "$st" ]; then which=stock; elif [ "$s" = "$fr" ]; then which=framed; fi
    printf '  %-11s %s  = %s\n' "$a" "${s:0:12}" "$( [ "$which" = stock+framed ] && echo "stock and framed sets (identical)" || echo "$which set")"
    case $which in *"$m"*) ;; *) rc=1 ;; esac
  done
  echo "running: $(pgrep -fc '^\./bin/[a-z0-9]+ -c|/free5gc/bin/|bin/webconsole' || true) free5gc process(es); lab namespaces: $(ip netns list | grep -c '^fr-' || true)"
  final_line "$m"
  if [ "$m" = mixed ]; then echo "binaries: n/a (checkouts match neither mode; run ./env-mode.sh stock or framed)"; return 1; fi
  if [ $rc = 0 ]; then echo "binaries: all match the $m set"; else echo "binaries: MISMATCH (run ./env-mode.sh $m)"; fi
  return $rc
}

cmd_switch() {  # cmd_switch <mode> [rebuild]
  local m=$1 rebuild=${2:-}
  [ -n "$rebuild" ] || check_set "$m"
  check_clean
  stop_all
  checkout "$m"
  if [ -n "$rebuild" ]; then build_set "$m"; else install_set "$m"; fi
  verify_installed "$m" || die "installed binaries do not match bin-sets/$m"
  final_line "$m"
}

# --- check: core via run.sh + WebConsole, read-only sanity checks, then stop everything ---------------
cmd_check() {
  local m R L n pass=0 fail=0 nf log errs types tok code bundle
  set +e +o pipefail   # every probe records PASS/FAIL instead of aborting
  m=$(mode_now); [ "$m" != mixed ] || die "mixed checkout; switch first"
  verify_installed "$m" || die "binaries do not match the $m set"
  R=$RESULTS_ROOT/$(date +%Y%m%d-%H%M%S)-envcheck-$m; mkdir -p "$R"
  ok() { if [ "$1" -eq 0 ]; then echo "PASS  $2" | tee -a "$R/summary.txt"; pass=$((pass + 1));
         else echo "FAIL  $2${3:+  -- $3}" | tee -a "$R/summary.txt"; fail=$((fail + 1)); fi; }
  stop_all
  trap 'log "cleanup: stopping everything"; "$D/webconsole.sh" stop; sudo -n "$D/stop-stack.sh" --all >&2 || true' EXIT
  sudo -n "$D/start-stack.sh" core >"$R/start.log" 2>&1; ok $? "core started with run.sh ($m)" "see $R/start.log"
  L=$(readlink -f "$RUN_DIR/current"); log=$(ls "$L"/core/*/free5gc.log 2>/dev/null | head -1)
  for nf in nrf amf smf udr pcf udm nssf ausf chf nef; do
    pgrep -f "^\./bin/$nf -c" >/dev/null; ok $? "$nf running"
  done
  pgrep -f "bin/upf -c" >/dev/null; ok $? "upf running"
  ss -HSln | grep -q "$AMF_N2_IP:38412"; ok $? "AMF N2 listening on $AMF_N2_IP:38412"
  ip link show "$UPF_GTP_IF" >/dev/null 2>&1; ok $? "UPF created $UPF_GTP_IF"
  sed 's/\x1b\[[0-9;]*m//g' "$log" >"$R/free5gc.log" 2>/dev/null
  [ -s "$R/free5gc.log" ]; ok $? "NF log present ($(wc -l <"$R/free5gc.log") lines)"
  errs=$(grep -E 'level="?(error|fatal|panic)|\[(ERRO|FATA)\]|panic:' "$R/free5gc.log" || true)
  [ -z "$errs" ]; ok $? "no error/fatal/panic in the NF log ($(grep -c 'level="\?warn' "$R/free5gc.log") warnings)" "$(echo "$errs" | head -3)"
  grep -iE 'association' "$R/free5gc.log" | grep -iqE 'setup|success|establish'; ok $? "PFCP association SMF<->UPF"
  types=$(mongosh --quiet "$MONGO_DB" --eval 'print(db.NfProfile.distinct("nfType").sort().join(" "))')
  [ "$types" = "AMF AUSF CHF NEF NSSF PCF SMF UDM UDR" ]; ok $? "NFs registered at NRF: $types"
  for nf in smf upf; do   # the binaries print the commit make embedded: must be this mode's checkout
    n=$(grep -m1 "msg=\"${nf^^} version" "$R/free5gc.log" | grep -oE 'commit hash: +[+]?[0-9a-f]+' | grep -oE '[0-9a-f]{7,}$')
    echo "$nf $n" >>"$R/versions.txt"
    [ -n "$n" ] && [ "${n:0:7}" = "$(head_of "$nf" | cut -c1-7)" ]; ok $? "running ${nf^^} reports commit ${n:-?} (checkout $(head_of "$nf" | cut -c1-7))"
  done
  "$D/webconsole.sh" start >"$R/webconsole.log" 2>&1; ok $? "WebConsole started"
  code=$(curl -s -o /dev/null -w '%{http_code}' "$WEBCONSOLE_URL/"); [ "$code" = 200 ]; ok $? "WebConsole serves / (HTTP $code)"
  tok=$(curl -s -X POST "$WEBCONSOLE_URL/api/login" -H 'Content-Type: application/json' \
        -d "{\"username\":\"$WEBCONSOLE_USER\",\"password\":\"$WEBCONSOLE_PASS\"}" |
        python3 -c 'import sys,json; print(json.load(sys.stdin).get("access_token",""))' 2>/dev/null || true)
  code=$(curl -s -o "$R/subscribers.json" -w '%{http_code}' -H "Token: $tok" "$WEBCONSOLE_URL/api/subscriber")
  [ "$code" = 200 ]; ok $? "WebConsole API login + subscriber list (HTTP $code)"
  bundle=$(curl -s "$WEBCONSOLE_URL/" | grep -oE '/assets/[^"]+\.js' | while read -r a; do curl -s "$WEBCONSOLE_URL$a"; done |
           grep -c 'Framed Routes' || true)
  if [ "$m" = framed ]; then [ "$bundle" -gt 0 ]; else [ "$bundle" -eq 0 ]; fi
  ok $? "served JS bundle $([ "$bundle" -gt 0 ] && echo contains || echo has no) 'Framed Routes' ($m UI)"
  python3 -I "$D/ui_acceptance.py" "probe-$m" >"$R/ui-probe.log" 2>&1
  ok $? "UI pages: framed-route section $([ "$m" = framed ] && echo present || echo absent) ($(grep -o 'results/[^)]*' "$R/ui-probe.log" | tail -1))"
  cp -p "$L/run.sh.log" "$R/" 2>/dev/null || true
  trap - EXIT
  "$D/webconsole.sh" stop
  sudo -n "$D/stop-stack.sh" --all >"$R/stop.log" 2>&1; ok $? "stopped cleanly (stop-stack.sh --all)"
  ! pgrep -f '^\./bin/[a-z0-9]+ -c|bin/upf -c|bin/webconsole' >/dev/null; ok $? "no free5gc process left"
  echo "CHECK $m: $pass passed, $fail failed  ($R)" | tee -a "$R/summary.txt"
  [ $fail -eq 0 ]
}

case "${1:-status}" in
  status) cmd_status ;;
  stock|framed) cmd_switch "$1" ;;
  rebuild) case "${2:-}" in stock|framed) cmd_switch "$2" rebuild ;; *) die "usage: $0 rebuild stock|framed" ;; esac ;;
  check) cmd_check ;;
  *) die "usage: $0 status | stock | framed | rebuild stock|framed | check" ;;
esac
