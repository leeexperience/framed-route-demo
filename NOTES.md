# Framed routing lab: running notes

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
