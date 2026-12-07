# Framed routing lab: running notes

> **Development log, kept as written.** It was produced on the development VM, where the lab lived in a
> separate repo (`~/framed-routing-demo`) next to a free5gc checkout with local config edits, and where
> `env-mode.sh` switched that checkout between the upstream and the framed-routing submodules. That repo's
> history is in `framed-routing/` (git subtree) and on the `legacy-demo` branch. In this repo the lab runs
> from `framed-routing/` against the repo root and the upstream `config/`; see [../../README.md](../../README.md).

Running log of manual steps, problems found and fixes applied (source for handover.md).

## Layout
| file | sudo | purpose |
|---|---|---|
| lab.env | - | every IP / interface / name used by the scripts |
| lib.sh | - | shared helpers (tagged iptables add/del, upf_rules) |
| gen-config.sh | no | generate gNB/UE yaml from free-ran-ue templates into generated/ |
| subscriber.sh | no | show / set / clear / backup ipv4FrameRouteList in MongoDB |
| setup-lab.sh | yes | `base` (netns+veth+bridge+FORWARD), `upf` (route+mark), `cpe` (default via UE tun), `status` |
| start-stack.sh / stop-stack.sh | yes | core (run.sh -cp) + gNB (host) + UE (in fr-cpe) |
| e2e.sh | yes | `smoke` / `full`, PASS/FAIL, results/<ts>-<mode>/ |
| teardown.sh | yes | delete our netns, veths, tagged iptables rules, framed route |

Topology:
```
fr-lan1 192.168.10.11 ─┐
fr-lan2 192.168.10.12 ─┴─ fr-br-lan 192.168.10.1 [fr-cpe: UE, ueTun0=10.60.x.x, ip_forward, no NAT]
                                                   │ fr-cpe-n 10.200.1.2 ── fr-cpe-h 10.200.1.1 (host)
host: gNB (UE side on 10.200.1.1, N2/N3 127.0.0.2) ── UPF (N3 127.0.0.1, upfgtp)
                                                   │ fr-dn-h 10.100.0.1
                                         fr-dn: fr-dn-n 10.100.0.2
```

## Log

### 2026-12-05 Smoke test preparation
- Rebuilt with `make -B smf upf` in ~/free5gc (old binaries were from 2026-09-19 and predated the
  framed-route commits from 2026-10-25). Old binaries saved in bin-backup/.
  - smf = 80c4fb65b313953226b2c0b3a2adf7886ac467cd (feature/framed-route-v1, detached HEAD, clean)
  - upf = 355eff6dc6905cfd95d4156560a2dcbf316063e8 (clean)
- UDM/UDR are not rebuilt: openapi v1.3.0 `Udm_SDM_DnnConfiguration` already has `Ipv4FrameRouteList`
  (json+bson tags), so the field passes UDR -> UDM -> SMF.
- gtp5g 0.10.2 loaded (needs >= 0.10.0).
- **Problem: free-ran-ue gnb.yaml `upfN3Ip: 127.0.0.102` but the UPF N3 address is 127.0.0.1.** The gNB sends UL
  GTP-U to its configured upfN3Ip (gnb/gnb.go:432) instead of the address from NGAP, so UL would never
  reach the UPF. Fix: the generated gnb.yaml uses UPF_N3_IP from lab.env.
- free-ran-ue ue.yaml has `ignoreSetupTunnel: true`; the generated one sets false. TUN name = base + index -> ueTun0.
- Checked free-ran-ue UE (ue/ue.go setupTunnelDevice): it forwards every IPv4 packet read from the TUN, with no
  source-IP filter, so LAN packets routed into ueTun0 go into GTP unchanged.
- Host: ip_forward=1, rp_filter all/default=2 (loose, OK). Docker is installed -> FORWARD policy is
  probably DROP; setup-lab.sh adds tagged ACCEPT rules upfgtp<->fr-dn-h.
- UPF upfcfg `natifname: enp1s0`: MASQUERADE only on enp1s0 egress; DN traffic leaves via fr-dn-h. e2e T.n6 checks this.
- sudo on this host needs a password, so Claude cannot run root steps non-interactively.
- MongoDB: backed up smData of imsi-208930000000001 to backups/, then
  `./subscriber.sh set 192.168.10.0/24` (manual mongosh step for the smoke test, before any UI work).

### 2026-12-05 Smoke test run
- Teammate approved temporary NOPASSWD for the 5 root scripts: /etc/sudoers.d/framed-demo
  (source: sudoers.framed-demo). Remove after the project: `sudo rm /etc/sudoers.d/framed-demo`.
- Host FORWARD policy confirmed DROP (Docker). Tagged ACCEPT rules upfgtp<->fr-dn-h are required.
- **Problem 1: free-ran-ue gnb.yaml `amfN2Ip: 127.0.0.1` but the AMF listens on 127.0.0.18** (amfcfg ngapIpList).
  The gNB failed with "SCTP connect ... connection refused". Fix: AMF_N2_IP in lab.env.
  start-stack.sh now runs a preflight that compares lab.env with amfcfg ngapIpList, upfcfg gtpu ifList and
  the smfcfg userplaneInformation N3 endpoint (all must be 127.0.0.1 / 127.0.0.18).
- **Problem 2: PDU session never set up.** gNB: "Error initial context setup: missing mandatory IE"; UE:
  "error read NAS PDU Session Establishment Accept: EOF". Chain of events:
  1. The AMF sends a UE Context Release right after Registration Complete because the Registration Request has
     no Follow-On-Request flag and no Uplink Data Status (amf internal/gmm/handler.go, HandleRegistrationComplete).
  2. The PDU session therefore goes out in an Initial Context Setup Request, which the free-ran-ue gNB cannot
     handle: it requires a top-level NAS-PDU (gnb/ngapDispatcher.go:101).
  - Not related to framed routing: the control run with ipv4FrameRouteList cleared failed the same way.
  - Root cause: the NAS registration type octet on the wire was 0x71 (FOR=0), but the free-ran-ue source
    (ue/nas.go) sets FOR_Pending=true, and nas v1.3.0 encodes that correctly (would be 0x79). So
    ~/free-ran-ue/build/free-ran-ue (built 2026-10-06, no VCS info) does not match the checked-out source.
  - Fix: rebuild from the free-ran-ue HEAD (44abc3f) into bin/free-ran-ue; lab.env FRU_BIN points there.
    ~/free-ran-ue/build is left untouched. On the wire the octet is now 0x79 (FOR=1) and the session comes up.
  - **Provenance check (verdict: (b) local modification, NOT an upstream bug).**
    - Repo: clone of upstream on 2026-09-20 03:16; reflog has only the clone (no checkouts or branch switches);
      no stash; HEAD 44abc3f (2026-09-18) = origin/main. No commits after the binary's build date exist locally.
    - Upstream history: no commit ever set FOR=0. 1bcb435 (2025-07-11) `SetFOR(1)`, 6733538 (2026-08-20)
      `FOR_Pending: true`. Searched -S for FollowOnRequest, FollowOnRequestPending, FOR_Pending, SetFOR(, RegType5GS,
      NgksiAndRegistrationType5GS.
    - Binary was built by the Makefile in place (`go build -o build/free-ran-ue main.go`, so no VCS info),
      source path /home/cndi/free-ran-ue, same deps as HEAD (nas v1.3.0, ngap v1.2.0).
    - Machine code: comparing opcode+source-line per function for every ue/gnb/cmd function, old binary vs a
      Makefile-style build of HEAD, exactly one function differs: ue.buildUeRegistrationRequest. In the old binary
      nas.go:100 (`FOR_Pending: true,`) emits no instruction; in HEAD's build it emits `MOVB $0x1, 0(AX)`.
      nas.go:101 is at the same line in both -> line 100 existed but did not set the flag (e.g. `false` or commented).
    - File mtimes 2026-10-06: ue/ue.go 16:12, gnb/gnb.go 16:53, **build 17:55**, **ue/nas.go 18:00**. All three
      now equal HEAD, so they were edited during homework, the binary was built, then the files were restored
      without rebuilding. The ue.go/gnb.go edits left no code difference in the binary.
    - The exact diff is not recoverable (never committed); the reconstruction above is from the binary.
  - Config mismatches are local edits too (`git diff`, upstream HEAD values in brackets):
    gnb.yaml amfN2Ip 127.0.0.1 [10.0.1.1], ranN2Ip/ranN3Ip 127.0.0.2 [10.0.1.2], upfN3Ip 127.0.0.102 [10.0.1.1],
    ranControl/DataPlaneIp 127.0.0.2 [10.0.2.1], api.ip 127.0.0.2 [10.0.1.2]; ue.yaml ranControl/DataPlaneIp
    127.0.0.2 [10.0.2.1], ignoreSetupTunnel true [false] (mtime 2026-09-21 20:23). Upstream defaults target a
    different (10.0.x) topology and would not match this core either; lab.env + gen-config.sh set them explicitly.
- Script bugs fixed: background jobs held the caller's stdout open (bg() now redirects all fds); run/ owned by
  root; the PASS/FAIL counters ran in a subshell.
- Result: `e2e.sh smoke` 17/17 PASS (results/20261205-012234-smoke). `e2e.sh full` 26/26 PASS
  (results/20261205-012254-full), including distinct per-device replies to DN-initiated TCP.
- Evidence: the PFCP pcap contains "192.168.10.0/24 0.0.0.0 1". gtp5g PDR 1 shows UL count 9 and drop 0.
  The mangle MARK rule was hit only by DL to 192.168.10.11. N3 UL goes 127.0.0.2:2152 -> 127.0.0.1:2152.
  The N6 capture shows only 10.100.0.2 <-> 192.168.10.11 / 10.60.0.1 (no MASQUERADE).

### 2026-12-05 Phase 1: WebConsole (branch framed-route in ~/free5gc/webconsole)
- Commits: 0e8d1c9 feat (framed routes), 5e75b67 fix (unique DOM ids), c09f65b fix (static IPv4 flag).
  config/webuicfg.yaml and config/webuicfg-original.yaml are not committed.
- Toolchain: `yarn build` fails with "command not found: vite" (yarn 4 runner vs the existing node_modules);
  `npx vite build` works and is what webconsole.sh uses. No `yarn install` was run (no network installs).
- Baseline before my changes: 5 tsc errors (pre-existing; vite build does not typecheck), 26/26 vitest.
  After: same 5 tsc errors (one moved line), 51/51 vitest, go test ./... OK.
- Deploy: ./webconsole.sh build|start|stop (vite build -> public/, go build -> bin/webconsole, runs as user).
  The previous binary and public/ are saved in bin-backup/.
- **Problem: editing any subscriber created without a static IP fails with HTTP 400** "invalid static IPv4
  address ... IPv4 address is required". The reverse mapping used `value.staticIpAddress?.length !== 0`;
  MongoDB omits the empty array, so `undefined !== 0` turned the switch on with an empty address. This became
  blocking once the backend started validating static IPs (1e1f5f2). Upstream main has the same line.
  Fixed in its own commit (c09f65b) with a regression test, so it can be a separate upstream PR.
- **Problem: SM policy S-NSSAI key version skew (environment / WebConsole base, not framed routing).**
  - Symptom: after saving the lab subscriber in the UI, PDU session setup fails. PCF: "Can't find UE SM Policy
    Data in UDR"; SMF: "set sm policy association failed: 400"; AMF: "CreateSmContextRequest Error: 403".
  - Cause: the framed-route branch is based on upstream 20332f4 (61 commits newer than the WebConsole commit
    c40b94b pinned by the free5gc root repo). That includes 7ac565a "wip: checkpoint issue 1215 SM policy
    S-NSSAI changes", which writes subscriber smPolicySnssaiData keys as "1-010203" (TS 29.571 style).
    UDR (db69aa0, default.go PolicyDataUesUeIdSmDataGet) and PCF (eb57557, pcf_util.go GetSMPolicyDnnData)
    match keys with SnssaiModelsToHex = "01010203". The Profile mapper still writes the hex form.
  - Lab workaround: `./subscriber.sh policy-compat` adds the hex key next to the UI-written key (data only,
    reversible). start-stack.sh refuses to start (policy-check) when the hex key is missing. **It must be
    re-run after every UI save of the lab subscriber.**
  - Mistake: policyData was not backed up before the first UI save; smData was. From now on
    `subscriber.sh backup-all` snapshots every collection holding the lab SUPI.

### 2026-12-05 Phase 2-4: UI acceptance and e2e
- ui_acceptance.py drives the real UI in headless Firefox (snap geckodriver; stdlib-only W3C WebDriver
  client in webdriver.py), then checks MongoDB after each step. Screenshots and DB snapshots go to results/.
- results/20261205-020028-ui-all: 16/16 PASS (subscriber create, detail page, edit keeps route, cap blocks
  with the V1 message, invalid CIDR hint, remove via UI omits the field; profile create, detail, edit, cap,
  subscriber created from profile inherits the route). Test subscribers imsi-...0002/0003 and profile
  framed-route-test were deleted through the API afterwards.
- Lab subscriber: route cleared via UI (results/20261205-020210-ui-lab-clear), then set via UI
  (results/20261205-020309-ui-lab-set); smData otherwise unchanged (only key order differs from the backup).
- e2e full with the UI-configured route (after policy-compat): 26/26 PASS, results/20261205-020841-full.

### 2026-12-05 Negative tests (negative.sh) and final state
- results/20261205-022434-negative: OVERALL PASS; every break is followed by a restore and an e2e full 26/26.
  - N1 no-route (cleared via UI): e2e 11/26; failing exactly E6 P1 T2-T9 T.distinct. UE baseline (T1) still OK.
    PFCP has 0 Framed-Route IEs. PDR UL count = only the UE's own 3 packets. LAN packets never reach the DN
    (gtp5g has no PDR for them). The mark rule still matched 131 DL packets, so host rules alone are not enough.
    Restore via UI -> 26/26 (results/20261205-022836-full).
  - N2 no-mark (`setup-lab.sh unmark`): e2e 14/26. UL requests reach the DN (T2.nat/T6.nat PASS: 3 echo requests
    seen), but no reply or DN-initiated packet reaches the LAN (0 seen on lan1). This reproduces the documented
    pitfall. Restore `setup-lab.sh upf` -> 26/26 (results/20261205-022959-full).
  - N3 two-prefixes (mongosh): the SMF rejects with "apply sm policy decision error: framed route V1 requires
    exactly one IPv4 prefix"; no PDU session (start-stack stops at ueTun0); 0 Framed-Route IEs on N4, while
    SBI (UDM->SMF) carried both prefixes. Restore through the UI: the edit page loads both rows with the
    V1 limit message (results/20261205-023438-ui-lab-set, L0-over-limit-loaded-box.png); delete the extra row,
    save -> 26/26 (results/20261205-023338-full).
- Problems fixed in my own checks during this phase (not product bugs):
  - P1/N3 grepped the whole control-plane pcap, which also holds SBI HTTP (the subscription JSON). Checks now
    filter PFCP (udp 8805).
  - run.sh's tcpdump writes buffered (no -U), so a pcap read right after session setup was truncated.
    e2e now sends SIGUSR2 (flush) and retries.
  - The best-effort PDR dump in e2e writes probes to /proc/gtp5g/pdr; non-existent IDs log
    "proc_pdr_write: ... not exists" in dmesg. Harmless noise.
- Final state: route configured through the UI (+ policy-compat), stack restarted, e2e full 26/26:
  **results/20261205-023622-full**. WebConsole running from framed-route c09f65b.

### 2026-12-05 (day) Decision P6: align WebConsole with the root-pinned c40b94b
- User decision: stay on the VM's pinned versions; no NF/free5gc upgrade. Rebase the WebConsole work onto
  c40b94b (the WebConsole commit pinned by free5gc root 71e8508).
- Branch `framed-route-c40b94b` = c40b94b + cherry-picks:
  - 8eb8d52 feat (from 0e8d1c9): applied cleanly. Adapted framed-route.test.ts: c40b94b's subscriber form
    uses `zodResolver(subscriptionDTOSchema)` (the custom `resolveSubscriberForm` only exists upstream later),
    so the three resolver tests use that resolver. Squashed into the feat commit (fixup + autosquash).
  - 38e492b fix ids (from 5e75b67): applied cleanly.
  - 9165e7c static-IP fix (from c09f65b): **kept**. The bug exists on c40b94b: the same
    `staticIpAddress?.length !== 0` line, and backend validation 1e1f5f2 is an ancestor of c40b94b. Proof: the
    regression test fails against c40b94b's subscription.ts (1 failed) and passes with the fix. The only
    conflict was test-file context (upstream tests that don't exist on c40b94b); resolved by appending the
    regression test to c40b94b's file.
- Baselines on c40b94b: tsc 4 errors (ListItems x2, SimpleListMenu, ChangePassword), vitest 14/14.
  After: tsc 4 (same 4), vitest 39/39 (14 + 24 framed-route + 1 regression), `go test ./...` OK.
- Toolchain note: the installed frontend/node_modules (zod 3.24.2, axios 1.18.0, vite 6.4.3) matches
  c40b94b's lockfile, not the newer base's (zod ^4). No install was needed.
- When checking out c40b94b, the tracked config/webuicfg.yaml became the c40b94b version (it lacks the
  `nrfCertPem` line, which c40b94b's backend doesn't read). There were no local edits to lose. A copy of the
  previous version is in the session scratchpad only. Not committed.
- Results:
  - UI suite 16/16: results/20261205-134915-ui-all
  - **Key test:** removed the hex key so policyData held only "1-010203" (the broken state; policy-check
    rc=1). Saved the lab subscriber via the UI (results/20261205-135102-ui-lab-set). policyData was
    **replaced** with exactly `{'01010203': …}` (policy-check rc=0). Restarted the stack, then e2e full
    **26/26 with no manual step**: results/20261205-135221-full
  - negative.sh on the new branch (restores now use only the UI): OVERALL PASS,
    results/20261205-140258-negative
  - final: results/20261205-141341-full 26/26
- framed-route-c40b94b is the official branch. The old `framed-route` stays local and is pushed for reference
  only. policy-compat stays as an optional repair tool; start-stack keeps the read-only `policy-check`
  preflight with a hint to re-save via the UI.

### 2026-12-05 (day) Reproducibility
- lab.env paths derive from the repo location and its owner's home (`stat -c %U`). $HOME and $SUDO_USER both
  break under `sudo -u` from root scripts. **Problem hit:** the first version used `${SUDO_USER:-…}`. Inside
  start-stack's `sudo -u cndi build-fru.sh verify`, SUDO_USER is `root`, so FRU_DIR became /root/free-ran-ue.
  The whole negative run failed (results/20261205-135715-negative, invalid). Fixed; all scripts now use
  $LAB_USER.
- build-fru.sh builds free-ran-ue from `git archive 44abc3f` (local edits in ~/free-ran-ue can't leak in)
  with -trimpath, and records commit + sha256 in bin/free-ran-ue.commit. start-stack verifies it. The previous
  binary is in bin-backup/free-ran-ue.44abc3f-20261205-0121. The new binary passed every e2e since 13:54.
- gen-config.sh now reads the gnb/ue templates with `git show 44abc3f:config/…` and also sets the gNB console
  `api.ip`. Output is byte-identical to the previous generated configs.
- config-snapshot/: amfcfg (unchanged), smfcfg/upfcfg, free5gc-config.patch (vs 71e8508) and a README with
  every changed value. No keys or certs (scanned). webuicfg isn't copied (unchanged on the branch; never commit
  webuicfg*). cert/nrf.pem only differs because the NRF rewrites it at start.
- SMF and UPF forks are at team/feature/framed-route-v1 (80c4fb6, 355eff6), detached HEAD. gtp5g source
  ~/gtp5g at 4d3c39b (v0.10.2-4, branch kernel7-compatible = origin/master).

### 2026-12-05 (afternoon) env-mode.sh: stock vs framed on one VM
- Request: switch the VM between "stock" (NFs/smf, NFs/upf, webconsole as pinned by root 71e8508: smf 9b8ac73,
  upf 616a4ff, webconsole c40b94b) and "framed" (80c4fb6, 355eff6, 9165e7c), and leave it in stock.
- env-mode.sh (normal user) has status | stock | framed | rebuild <mode> | check. Root steps go only through the
  sudo-approved scripts. I extended two of them:
  - `stop-stack.sh --all` also stops everything running from ~/free5gc however it was started: run.sh
    (matched by cwd), any process whose exe is under ~/free5gc/bin (UPF last), the WebConsole binary and
    run.sh's tcpdump. It fails if anything is left.
  - `start-stack.sh core` starts only free5gc's run.sh (no lab).
  - `start-stack.sh` (lab) now refuses unless `env-mode.sh status` reports framed with matching binaries.
    Tested in stock mode (refused) and framed mode (26/26).
- Stock checkout uses `git submodule update --checkout -- NFs/smf NFs/upf webconsole`, as you asked (only these
  paths; `--checkout` makes the default update mode explicit). Framed checks out the commits detached, and the
  WebConsole branch `framed-route-c40b94b` when it points at 9165e7c. config/webuicfg*.yaml are copied to
  backups/webuicfg-<ts>/ and restored after checkout. Any other uncommitted change aborts.
- Prebuilt sets: bin-sets/{stock,framed}/ (smf, upf, webconsole, public/, manifest with commits + sha256,
  gitignored). Built with `make -B smf upf` and `webconsole.sh build` (20–40 s per set including the stop; Go build cache warm).
  - The WebConsole backend binary is byte-identical in both sets (the framed changes are frontend only).
    vite and go build are deterministic here; the smf/upf binaries differ because make embeds the build time.
- Problems found in my own probes:
  - The first stock check expected "[ERRO]"/"[SMF]" log tags, but the NF log is logfmt (`level="error"`,
    `NF="SMF"`). The error check passed vacuously and the commit check failed. Fixed and rerun. The log has 0
    errors; there are 3 warnings, all the CHF retrying the WebConsole FTP (127.0.0.1:2121) before the
    WebConsole is up, which is benign.
  - `status` must prefer the current mode when an artifact matches both sets.
- Results:
  - stock check 27/27: results/20261205-144517-envcheck-stock. Run via run.sh; all 10 NFs + UPF up; NRF has
    AMF AUSF CHF NEF NSSF PCF SMF UDM UDR; PFCP association accepted; the running SMF/UPF report commits
    9b8ac737/616a4ff6; the WebConsole bundle and pages have no "Framed Routes"; clean stop.
  - framed: e2e full 26/26 results/20261205-144649-full, and again through the guarded start-stack
    results/20261205-145016-full. framed check 27/27 results/20261205-144724-envcheck-framed.
  - `env-mode.sh stock` twice in a row: both end with the same mode line (idempotent).
- Facts for homework:
  - The stock SMF source has no FrameRoute code, so it ignores ipv4FrameRouteList.
  - The stock UI's DTOs don't map the field, so saving the lab subscriber in the stock UI drops it. Re-add with
    `ui_acceptance.py lab-set` in framed mode.
  - run.sh itself drops NfProfile and the *.subsToNotify collections at every start (free5gc behavior, both
    modes).
- Final state: stock mode, nothing running, no namespaces/routes/rules; status reports all checksums match.
  The installed framed artifacts from before this work are in bin-backup/installed-framed-20261205-1415/.

### 2026-12-07 demo.sh and handover for the visualization teammate
- Added demo.sh: a human-readable proof for people (e2e.sh stays the detailed test). Six steps, each prints its
  evidence and a ✔/✘ claim: stored route (MongoDB), PFCP Framed-Route IE (run.sh capture, flushed with
  SIGUSR2), host route + DL mark, uplink with the DN capture showing the device's own address, DN-initiated
  downlink with the mark-counter delta, a distinct TCP reply per device. Then one RESULT line.
  - `--pause` waits for Enter between steps; `--why` removes the mark, shows DL failing, restores it.
  - Saves transcript.txt and the captures in results/<ts>-demo/. Read-only without `--why`.
- Written while sudo needed a password (the user had removed /etc/sudoers.d/framed-demo). I checked the syntax
  and the non-root logic (MongoDB query, PFCP grep on today's capture, ping/tcpdump parsing) on real data.
  **The user ran it:** 6/6 (results/20261207-142254-demo), 6/6 with --pause (…-142312-demo), 7/7 with --why
  (…-142421-demo).
- Fixed after those runs (cosmetic, both visible in the transcripts):
  - the topology header drew two "─┐" with a misaligned connector;
  - the --pause prompt went into the transcript (now sent to /dev/tty).
  - Also removed leftover *.pid files from the results dir. The header fix was rendered and checked; the
    whole script was not rerun as root after these edits.
- Handover for the visualization/video teammate (handover.md):
  - new "Start here" and §5 "Visual demo kit": demo.sh as the backbone, screenshots, the PFCP pcap in
    Wireshark, recording tips, GUI ideas;
  - JSON one-liners for live counters in §6; sudo status in §7.
- docs/ (tracked, curated):
  - 9 element screenshots of the Framed Routes section (viewed before copying). The full-page screenshots in
    results/ show the subscriber's K/OPc, so they were not copied, and handover warns not to show them in a
    video.
  - docs/demo-transcript-example.txt (the 7/7 run).
- Finding for the GUI: `upfgtp` counts only RX (uplink); its TX stays 0 (gtp5g doesn't account DL there).
  Use the mangle MARK counter or the gtp5g PDR DL count for downlink.
- Tools on the VM: Wireshark (GUI) and jq yes; tshark, tmux, OBS and asciinema not installed.
- REPORT.md: summary rows for demo.sh and env-mode, state at handover, manual steps, handover pointer.

### 2026-12-07 show-interfaces.sh and the final report (final repo, main)
Autonomous; where a decision was needed I took the more conservative option and noted it here.
- **show-interfaces.sh** (new): per-interface proof from a run's pcaps (N4, N3, N6, CPE), each section ending in
  PASS/FAIL with the pcap and frame numbers. `--live` captures, sends 1 ping lan1→DN and 1 ping DN→lan2, saves
  `results/<ts>-live/` and analyses it as the normal user.
  - Needs tshark: installed with apt, answering **No** to non-root capture (wireshark-common/install-setuid
    false). The capture itself is always tcpdump as root; tshark only reads files. Added to the prerequisites.
  - e2e.sh now also captures each CPE LAN port and `ueTun0` (in fr-cpe). Its N6 capture filter went from `icmp`
    to `ip`, so that "no GTP-U on N6" is checked on all traffic, not only ICMP. Nothing else in e2e changed.
  - N6 ignores packets that don't involve the DN (the host's own mDNS on fr-dn-h made the first version FAIL),
    and says how many it ignored. Conservative: the check stays strict for everything to/from the DN.
  - Bugs found while checking against raw pcaps and fixed: the per-device TEID table used the outer instead of
    the inner address; the TEID cross-check printed "!=" for an empty set.
  - Checked against the raw pcaps with tcpdump: frame 7 GTP header `32ff 0058 0000 0002`; UL 31 / DL 32
    packets in n3.pcap of 20261207-162044-full, the same as the tool's table.
- Runs on the final repo (all in framed-routing/results/): e2e full 26/26 (20261207-162044-full) and the tool
  all PASS on it; `--live` all PASS (…-162159-live); negative OVERALL PASS (…-162226-negative), with the
  tool FAILing as expected during N1 (…-162409-full) and N2 (…-162712-full); restores 26/26; UI 16/16
  (…-163332-ui-all); WebConsole checks (…-163655-webconsole-checks); routing/radio validity (…-163809-validity).
- **Evidence in git:** results/ stays gitignored. Files the report cites were copied to docs/evidence/<same
  name>/ after a K/OPc scan. Excluded: core-cp.pcap (SBI with authentication data), generated configs, full
  MongoDB dumps, full-page screenshots. From core-cp.pcap only the 4 sm-data frames (no auth data, scanned)
  were extracted to sbi-sm-data.pcap.
- **Top-level README.md** rewritten as the final report in Traditional Chinese (sections 1–14). Decisions:
  - The CPE uses a plain `default dev ueTun0` route, not policy routing; the report states the actual mechanism.
  - gtp5g's "no PDR found" message is logged at INFO and doesn't show in dmesg, so the report doesn't claim it;
    the no-mark failure is shown by captures (no DL TEID on N3) instead.
  - The round-trip evidence (c40b94b drops the route on load→save) comes from a vitest file run against each
    version's own mapper; vitest swallowed console.log, so the test writes its line to a file.
  - SMF/UPF sections and the team contributions are placeholders (TODO) as asked; nothing about them was guessed.
  - Screenshots: 4 element crops of the Framed Routes section (S1, S2, S4, S5), viewed: no keys. The P5 crop
    was identical to S1 and was dropped.
  - Mermaid diagrams were checked for parser-breaking characters but not rendered locally; each has a text
    version next to it or the same facts in a table.
- Tools on the VM now include tshark 4.2.2 (earlier note said not installed).
