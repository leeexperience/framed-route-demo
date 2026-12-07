# free5GC Framed Routing

**Framed routing lets one PDU session carry a whole LAN behind a CPE, without NAT.** A 5G CPE (the UE)
has a LAN behind it (here 192.168.10.0/24 with two devices). The subscriber's DNN configuration gets an
IPv4 *framed route* for that LAN in the WebConsole. At PDU session setup the SMF sends it to the UPF in the
PFCP Framed-Route IE, and the UPF installs it in gtp5g. From then on every LAN device reaches the data
network (DN), and the DN can reach every device, through the CPE's single PDU session. The DN sees each
device's own address.

This repository is free5GC v4.3.0 (`71e8508`) with the SMF, UPF and WebConsole submodules switched to our
framed-routing versions, plus the test lab (`framed-routing/`) and project documents (`docs/`). Nothing else
from upstream is changed, including `config/`.

## Team

| Student ID | Name |
|---|---|
| 414551016 | 劉順松 |
| 314551133 | 李京諺 |
| 315551116 | 沈宇倫 |
| 315554034 | 李玠廷 |

## Topology (the lab, one VM)

```
                     ┌──────────── fr-cpe (netns) ─────────────┐
fr-lan1 192.168.10.11 ─┐  fr-br-lan 192.168.10.1                  │
fr-lan2 192.168.10.12 ─┴─ (router, no NAT) ── ueTun0 10.60.0.1     │  UE = free-ran-ue
                     └──── fr-cpe-n 10.200.1.2 ───────────────────┘
                                   │ veth (the "radio")
                     host: fr-cpe-h 10.200.1.1 ── gNB (free-ran-ue, N2/N3 127.0.0.2)
                                   │ N2 → AMF 127.0.0.18        │ N3 GTP-U → UPF 127.0.0.8:2152
                     host: free5GC core (AMF, SMF, UPF + gtp5g "upfgtp", …)   N4 PFCP SMF 127.0.0.1 ↔ UPF 127.0.0.8
                                   │ route 192.168.10.0/24 dev upfgtp + mangle MARK 0x80000018
                     host: fr-dn-h 10.100.0.1 ── fr-dn (netns) 10.100.0.2  = the DN
```

## What changed

| Component | Submodule | Fork, branch | Commits |
|---|---|---|---|
| SMF | `NFs/smf` | [joshhandsome/smf](https://github.com/joshhandsome/smf/tree/feature/framed-route-v1) `feature/framed-route-v1` | [`b447254`](https://github.com/joshhandsome/smf/commit/b4472541e886bb402368504845c7a96d38b454b9), [`80c4fb6`](https://github.com/joshhandsome/smf/commit/80c4fb65b313953226b2c0b3a2adf7886ac467cd) |
| UPF | `NFs/upf` | [joshhandsome/go-upf](https://github.com/joshhandsome/go-upf/tree/feature/framed-route-v1) `feature/framed-route-v1` | [`56d19b4`](https://github.com/joshhandsome/go-upf/commit/56d19b4b14e64bc235fa139c6dca4aceee1cdc35), [`355eff6`](https://github.com/joshhandsome/go-upf/commit/355eff6dc6905cfd95d4156560a2dcbf316063e8) |
| WebConsole | `webconsole` | [leeexperience/webconsole](https://github.com/leeexperience/webconsole/tree/framed-route-c40b94b) `framed-route-c40b94b` | [`8eb8d52`](https://github.com/leeexperience/webconsole/commit/8eb8d52c142e0356184de6e431982263d7944eb9), [`38e492b`](https://github.com/leeexperience/webconsole/commit/38e492bf8b07df116bf143964bf7ed74425bdc24), [`9165e7c`](https://github.com/leeexperience/webconsole/commit/9165e7ccd4e006fc8851d12f4a174c674912cbbd) |

- **SMF:** reads `ipv4FrameRouteList` from the subscriber's DNN configuration and sends it to the UPF as the
  PFCP Framed-Route IE (`"<prefix> 0.0.0.0 1"`). Version 1 accepts exactly one IPv4 prefix, a single UPF and
  no IPv6, and the prefix must not contain the UE address. Anything else rejects the session with a clear
  error.
- **UPF:** passes the Framed-Route IE to gtp5g (`PDI_FRAMED_ROUTE`) over netlink, so the PDR matches traffic
  for the LAN prefix.
- **WebConsole:** a "Framed Routes (IPv4)" section per DNN on the subscriber and profile pages (create, edit,
  detail). It validates canonical CIDRs and blocks saving more than one route, with the message
  *"The current SMF (V1) supports only one IPv4 framed route per DNN."* It also fixes a pre-existing bug that
  turned on the static-IP switch for subscribers without a static IP. Based on `c40b94b`, the WebConsole this
  free5GC release pins, so UDR/PCF read its policy data unchanged.
- **Base of the SMF and UPF forks:** the framed-route commits sit on newer upstream `main` (SMF `270e703`,
  UPF `6b71f51`, October 2026), so the submodules also carry the upstream fixes made after v4.3.0's pins
  (SMF `9b8ac73`, UPF `616a4ff`). The WebConsole stays on the pinned `c40b94b` on purpose (policy-data key
  format, see the dev log P6).
- **Everything else** (other NFs, `config/`, `cert/`, scripts) is upstream `71e8508`. Check with:
  `git diff --stat 71e8508 -- . ':!framed-routing' ':!docs'`.

## Quick start

Prerequisites: Ubuntu 22.04/24.04 with Go, Node 20 (corepack), MongoDB and the usual
[free5GC requirements](https://free5gc.org/guide/); the gtp5g kernel module **>= 0.10.0** (tested 0.10.2);
for the lab also tcpdump, nc, rsync, jq and a separate [free-ran-ue](https://github.com/free-ran-ue/free-ran-ue)
checkout (default `~/free-ran-ue`).

```bash
git clone --recursive https://github.com/leeexperience/free5gc-framed-routing.git
cd free5gc-framed-routing
make                                            # all NFs into bin/

# gtp5g >= 0.10.0 (skip if installed: modinfo gtp5g | grep ^version)
git clone https://github.com/free5gc/gtp5g.git ~/gtp5g && (cd ~/gtp5g && make && sudo make install) && sudo modprobe gtp5g

cd framed-routing
git clone https://github.com/free-ran-ue/free-ran-ue.git ~/free-ran-ue   # if you don't have it
./build-fru.sh                                  # free-ran-ue 44abc3f -> framed-routing/bin/
(cd ../webconsole/frontend && corepack enable && yarn install)
./webconsole.sh build && ./webconsole.sh start  # http://127.0.0.1:5000  (admin / free5gc)

sudo ./setup-lab.sh base                        # namespaces, veths, FORWARD rules
./ui_acceptance.py lab-set                      # framed route on the lab subscriber, via the UI*
sudo ./start-stack.sh > /tmp/start.log 2>&1; tail -1 /tmp/start.log   # core + gNB + UE, route + DL mark
sudo ./e2e.sh full                              # 26 checks, expect: TOTAL: 26 passed, 0 failed
sudo ./demo.sh                                  # the same proof, human-readable
```
\* The lab subscriber (`imsi-208930000000001`, PLMN 20893, S-NSSAI 1/010203, DNN `internet`, K/OPc from
free-ran-ue's `config/ue.yaml`) must exist in the WebConsole first: see
[framed-routing/README.md → First run](framed-routing/README.md#first-run).

To stop: `sudo ./stop-stack.sh && ./webconsole.sh stop && sudo ./teardown.sh`.

## Documentation

| What | Where |
|---|---|
| Lab: setup, scripts, tests | [framed-routing/README.md](framed-routing/README.md) |
| Handover for the visualization and demo video | [framed-routing/handover.md](framed-routing/handover.md) |
| Final report | [docs/report/](docs/report/) |
| Slides | [docs/slides/](docs/slides/) |
| Demo video | [docs/video.md](docs/video.md) |
| Development log (test results, problems, decisions) | [framed-routing/docs/dev-log/REPORT.md](framed-routing/docs/dev-log/REPORT.md), [NOTES.md](framed-routing/docs/dev-log/NOTES.md) |
| Original free5GC README | [docs/free5gc-README.md](docs/free5gc-README.md) |

## Known limitations

- **One IPv4 framed route per DNN** (SMF version 1). Two prefixes make the SMF reject the session; the UI blocks
  saving them.
- **Single UPF** only (no ULCL / I-UPF chains).
- **No IPv6** framed routes.
- **Two host steps in the lab.** (1) The UPF doesn't install `ip route <prefix> dev upfgtp` or the
  `iptables -t mangle … MARK 0x80000018` rule that gtp5g needs for downlink to the LAN; `setup-lab.sh upf`
  (called by `start-stack.sh`) adds both, tagged so they can be removed cleanly. (2) With the upstream N3
  address `127.0.0.8`, gtp5g sends downlink GTP-U from `127.0.0.1` (the kernel's source for loopback), and
  free-ran-ue's gNB drops it (its N3 socket only accepts `upfN3Ip`). `setup-lab.sh base` adds
  `ip route add local 127.0.0.2/32 dev lo src 127.0.0.8 table local`; `teardown.sh` removes it. This is a
  single-host lab artifact, not part of framed routing, and `config/` stays unchanged.
