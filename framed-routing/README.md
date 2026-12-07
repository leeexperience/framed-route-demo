# framed-routing: the test lab

End-to-end lab for free5GC **framed routing**: one PDU session carries a whole LAN (192.168.10.0/24)
behind a CPE. The CPE, the LAN hosts and the DN are Linux network namespaces on a single host. The UE/gNB
simulator is free-ran-ue.

```
fr-lan1 192.168.10.11 ─┐
fr-lan2 192.168.10.12 ─┴─ [fr-cpe: UE ueTun0, router, no NAT] ── gNB (host) ── UPF upfgtp ── [fr-dn 10.100.0.2]
```

- Project overview, team, what changed in each component: [the top-level README](../README.md)
- For the person running the demo or building the visualization: **[handover.md](handover.md)**
- Final test report and problem list: [docs/dev-log/REPORT.md](docs/dev-log/REPORT.md); running log:
  [docs/dev-log/NOTES.md](docs/dev-log/NOTES.md)
- Curated demo material (UI screenshots, an example demo.sh transcript): [docs/](docs/)

This directory lives inside the free5GC repo. The scripts use the repo root as `FREE5GC_DIR` (its `bin/`,
`config/`, `webconsole/`, `run.sh`). They never change `config/`: the lab runs on the upstream defaults
([config-snapshot/README.md](config-snapshot/README.md)).

## Versions

Tested together; a different combination may work but has not been tested.

| Component | Version | Source |
|---|---|---|
| free5GC (repo root) | `71e8508987148c52cade6cc924d947c3d4aa457d` (v4.3.0), unmodified except the three submodules below | https://github.com/free5gc/free5gc |
| **SMF** | `80c4fb65b313953226b2c0b3a2adf7886ac467cd`, branch `feature/framed-route-v1` | https://github.com/joshhandsome/smf |
| **UPF** | `355eff6dc6905cfd95d4156560a2dcbf316063e8`, branch `feature/framed-route-v1` | https://github.com/joshhandsome/go-upf |
| **WebConsole** | `9165e7ccd4e006fc8851d12f4a174c674912cbbd`, branch `framed-route-c40b94b` (= upstream-pinned `c40b94b` + 3 commits) | https://github.com/leeexperience/webconsole |
| other NFs | as pinned by `71e8508` | free5gc/* |
| free-ran-ue | `44abc3f9dbff2073750326211fe70bb866b96541`, built by `./build-fru.sh` (separate checkout) | https://github.com/free-ran-ue/free-ran-ue |
| gtp5g | >= 0.10.0; tested 0.10.2 (`4d3c39b`, needed for kernel 7.0) | https://github.com/free5gc/gtp5g |
| OS / kernel | Ubuntu 24.04.2 LTS, 7.0.0-34-generic | |
| Go | go1.26.2 linux/amd64 | |
| Node / yarn | Node v20.20.2; yarn 4.1.0 in `webconsole/frontend` | |
| MongoDB | server 8.2.12, mongosh 2.12.0 | |
| Tools | tcpdump 4.99.4, tshark 4.2.2 (for `show-interfaces.sh`), iptables 1.8.10 (nf_tables), rsync, nc, jq; UI tests only: Firefox (snap) + geckodriver 0.35.0 | |

The submodule commits are recorded by the repo itself (`git submodule status`); a `--recursive` clone
checks them out. Why the WebConsole is based on `c40b94b` (the pinned one) and not on upstream main:
newer upstream WebConsole writes SM-policy S-NSSAI keys as `1-010203`. The pinned UDR/PCF only read
`01010203`, so PDU sessions fail after any UI save. See [REPORT.md P6](docs/dev-log/REPORT.md).

## First run

Assumes Ubuntu 24.04 with Go, Node 20 + corepack, MongoDB, tcpdump, tshark, nc, rsync and jq installed, as in the
[free5GC install guide](https://free5gc.org/guide/).

```bash
# 1. the repo, with every submodule at the recorded commit
git clone --recursive https://github.com/leeexperience/free5gc-framed-routing.git ~/free5gc-framed-routing
cd ~/free5gc-framed-routing
make                       # all NFs into bin/ (each stamped with its submodule commit); WebConsole: step 4

# 2. gtp5g kernel module (>= 0.10.0)
git clone https://github.com/free5gc/gtp5g.git ~/gtp5g && cd ~/gtp5g
make && sudo make install && sudo modprobe gtp5g
modinfo gtp5g | grep ^version

# 3. free-ran-ue: a separate checkout (FRU_DIR in lab.env, default ~/free-ran-ue)
git clone https://github.com/free-ran-ue/free-ran-ue.git ~/free-ran-ue
cd ~/free5gc-framed-routing/framed-routing
./build-fru.sh             # builds 44abc3f into framed-routing/bin/free-ran-ue and records the commit

# 4. WebConsole (frontend deps once, then build + start; normal user)
(cd ../webconsole/frontend && corepack enable && yarn install)
./webconsole.sh build && ./webconsole.sh start      # http://127.0.0.1:5000, admin / free5gc

# 5. optional: passwordless sudo for the five root scripts (see the template's header)
```

Then create the lab subscriber in the WebConsole: `imsi-208930000000001`, PLMN 20893, S-NSSAI 1/010203,
DNN `internet`, the K/OPc from free-ran-ue's `config/ue.yaml`, and Framed Routes `192.168.10.0/24`. If the
subscriber already exists, `./ui_acceptance.py lab-set` sets the framed route through the UI. Then run the
commands in [Run](#run).

`lab.env` is the single source of truth for names and addresses. `FREE5GC_DIR` defaults to the repo root
and `FRU_DIR` to `~/free-ran-ue` of the repo's owner (also under sudo); override either in the environment.
`start-stack.sh` refuses to start when:
- lab.env disagrees with `config/amfcfg.yaml`, `upfcfg.yaml` or `smfcfg.yaml`;
- `bin/smf`, `bin/upf` or the WebConsole were not built from the submodule commits this repo records
  (`make` stamps each binary with its commit), or `webconsole/public/` lacks the Framed Routes UI;
- the free-ran-ue binary isn't the 44abc3f build;
- the subscriber's SM policy data can't be read by UDR/PCF.

## Run

From `framed-routing/`:
```bash
sudo ./setup-lab.sh base              # namespaces, veths, FORWARD rules
sudo ./start-stack.sh > /tmp/start.log 2>&1; tail -1 /tmp/start.log   # core + gNB + UE, then route + DL mark
sudo ./demo.sh                        # human-readable proof: 6 steps with evidence + one verdict line
                                      #   (--pause between steps, --why adds the DL-mark break/restore)
sudo ./e2e.sh smoke                   # or: full (both LAN hosts, TCP, per-device replies), 26 checks
./show-interfaces.sh results/<ts>-full   # per-interface evidence (N4, N3, N6, CPE) from that run's pcaps
sudo ./show-interfaces.sh --live      # capture now (1 ping lan1 -> DN, 1 ping DN -> lan2) and summarize
sudo ./stop-stack.sh
sudo ./teardown.sh                    # removes only what setup-lab.sh added
```
Redirect start-stack's output to a file: a pipe can hang, because the background processes keep it open.
Results (PASS/FAIL summary, pcaps, logs, gtp5g state) go to `results/<timestamp>-<mode>/` (gitignored).

### Per-interface evidence: `show-interfaces.sh`

Reads the pcaps of a run (needs tshark: `sudo apt-get install tshark`, answer **No** to non-root capture) and
prints one section per interface. Each section ends with PASS/FAIL, the pcap and frame numbers to open in
Wireshark ("Go to packet").

| Section | pcap (written by `e2e.sh` and `--live`) | PASS when |
|---|---|---|
| N4 PFCP | `pfcp.pcap` (from run.sh's capture, udp 8805) | the Session Establishment Request carries Framed-Route `192.168.10.0/24 0.0.0.0 1` in the UL (Access) and DL (Core) Create PDRs, and the Response cause is 1 (Request accepted). Also shows the Session Modification with the gNB's DL TEID |
| N3 GTP-U | `n3.pcap` (lo, udp 2152) | every LAN device has UL and DL packets, all devices use **the same UL TEID and the same DL TEID** (one PDU session), and the TEIDs match N4 |
| N6 | `n6.pcap` (`fr-dn-h`, all IP) | each device ↔ DN in plain IP with its own address; no GTP-U on N6; the DN's peers are only the UE and 192.168.10.x (no NAT). The host's own packets (e.g. mDNS) are ignored |
| CPE | `cpe_fr-v-lan1.pcap`, `cpe_fr-v-lan2.pcap`, `cpe_ueTun0.pcap` (in `fr-cpe`) | each LAN port carries only its device, both directions; both devices cross `ueTun0` with their own addresses (routed, no NAT) |

`--live` needs the lab up; it saves to `results/<ts>-live/` (also `interfaces.txt`). Its N4 section shows the
PFCP of the current session (from run.sh's capture), since pings create no new PFCP messages. Results made by
an `e2e.sh` older than the CPE captures fail the CPE section ("no capture").

WebConsole and UI tests (normal user, no sudo):
```bash
./webconsole.sh build && ./webconsole.sh start   # builds the checked-out webconsole submodule
./ui_acceptance.py all                           # subscriber + profile UI checks (headless Firefox)
./ui_acceptance.py lab-set | lab-clear           # set / remove FRAMED_CIDR on the lab subscriber via the UI
./negative.sh                                    # no-route, no-mark, two-prefixes (+ restore each)
./subscriber.sh show | backup-all <dir>          # inspect / back up the lab subscriber in MongoDB
```
After changing the route in the UI, restart the stack (`stop-stack.sh`, `start-stack.sh`): the SMF reads
it at PDU session setup. `./subscriber.sh policy-compat` is an optional repair tool, **not needed with the
`c40b94b`-based WebConsole**; it only fixes policy data written by a newer WebConsole build.

Optional passwordless sudo for the five root scripts only: `sudoers.framed-demo.template` (fill in the
user and repo path, check with `visudo -cf`, install into `/etc/sudoers.d/`; remove it after the project).

## Files

| File | What |
|---|---|
| `lab.env`, `lib.sh` | all names, addresses and paths; shared helpers (incl. the build check) |
| `setup-lab.sh`, `teardown.sh` | namespaces, veths, FORWARD rules; `setup-lab.sh upf` adds the route + DL mark |
| `start-stack.sh`, `stop-stack.sh` | core (`run.sh`), gNB, UE; preflight checks |
| `gen-config.sh`, `build-fru.sh` | free-ran-ue configs from lab.env; the pinned free-ran-ue build |
| `subscriber.sh`, `webconsole.sh` | MongoDB subscriber inspection/backup; WebConsole build/start/stop |
| `demo.sh`, `e2e.sh`, `negative.sh` | human-readable proof; 26-check end-to-end test; break-and-restore tests |
| `show-interfaces.sh` | per-interface evidence (N4, N3, N6, CPE) from a run's pcaps, or `--live` |
| `ui_acceptance.py`, `webdriver.py` | WebConsole UI tests (geckodriver, no Selenium) |
| `config-snapshot/` | the upstream config values the lab depends on |
| `docs/` | screenshots, an example transcript, the development log |
