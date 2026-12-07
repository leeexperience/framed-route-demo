> Legacy demo history and env-mode.sh (homework/demo switching on my VM). The project now lives on the main branch, under framed-routing/.

# framed-route-demo

End-to-end lab for free5GC **framed routing**: one PDU session carries a whole LAN
(192.168.10.0/24) behind a CPE. The CPE, the LAN hosts and the DN are Linux network
namespaces on a single host. The UE/gNB simulator is free-ran-ue.

```
fr-lan1 192.168.10.11 ─┐
fr-lan2 192.168.10.12 ─┴─ [fr-cpe: UE ueTun0, router, no NAT] ── gNB (host) ── UPF upfgtp ── [fr-dn 10.100.0.2]
```

For the person running the demo or building the visualization: **[handover.md](handover.md)**.
Final results and problem list: [REPORT.md](REPORT.md). Running log: [NOTES.md](NOTES.md).
Curated demo material (UI screenshots, an example demo.sh transcript): [docs/](docs/).

## Versions

Tested together on 2026-12-05. A different combination may work but has not been tested.

| Component | Version | Source |
|---|---|---|
| free5gc (root) | `71e8508987148c52cade6cc924d947c3d4aa457d` | https://github.com/free5gc/free5gc |
| **SMF** (switched) | `80c4fb65b313953226b2c0b3a2adf7886ac467cd`, branch `feature/framed-route-v1` | **joshhandsome/smf** (the teammate's fork) |
| **UPF** (switched) | `355eff6dc6905cfd95d4156560a2dcbf316063e8`, branch `feature/framed-route-v1` | **joshhandsome/go-upf** (the teammate's fork) |
| **WebConsole** (switched) | `9165e7ccd4e006fc8851d12f4a174c674912cbbd`, branch `framed-route-c40b94b` (= root-pinned `c40b94b` + 3 commits) | **leeexperience/webconsole** |
| other NFs | as pinned by the root commit (see below) | free5gc/* |
| free-ran-ue | `44abc3f9dbff2073750326211fe70bb866b96541`, built by `./build-fru.sh` | https://github.com/free-ran-ue/free-ran-ue |
| gtp5g | 0.10.2 (`4d3c39b`, v0.10.2-4; needed for kernel 7.0) | https://github.com/free5gc/gtp5g |
| OS / kernel | Ubuntu 24.04.2 LTS, 7.0.0-34-generic | |
| Go | go1.26.2 linux/amd64 | |
| Node / yarn | Node v20.20.2; yarn 4.1.0 in `webconsole/frontend` (global 1.22.22) | |
| MongoDB | server 8.2.12, mongosh 2.12.0 | |
| Tools | tcpdump 4.99.4, iptables 1.8.10 (nf_tables), rsync, nc; UI tests only: Firefox 135 (snap) + geckodriver 0.35.0 | |

`git submodule status` in `~/free5gc` (`+` = checked out differently from the root's pin):
```
 4bfa50992227725db7a644433cb7fc3e6530c659 NFs/amf (v1.4.5-46-g4bfa509)
 b693e38a316345fd79515a0f6e7592817e8d9c36 NFs/ausf (v1.4.5-8-gb693e38)
 504e400131728092f7442db35749cef59bbe8ebc NFs/bsf (v1.0.3-3-g504e400)
 4e06244b5612856db5b48aad4ce75eac44ad3db7 NFs/chf (v1.2.5-3-g4e06244)
 1dc7553e3223cc479e202fcc6a57372c4f1d1fb1 NFs/n3iwf (v1.3.5-11-g1dc7553)
 6cd30f516ba96c0ce48567c755be185f665b8c15 NFs/nef (v1.2.5-8-g6cd30f5)
 4522e4a9d71493bfd6a6efdd25e48c1a023e1e6b NFs/nrf (v1.4.5-17-g4522e4a)
 c1092f6f865dcf00df64ab791febea187be902f7 NFs/nssf (v1.4.4-9-gc1092f6)
 eb57557fbe21e29ffccdb994a4c18fe6a8d2aecd NFs/pcf (v1.4.5-16-geb57557)
 c20368b92971963e14d923c4ea518db01f61300f NFs/scp (heads/main)
+80c4fb65b313953226b2c0b3a2adf7886ac467cd NFs/smf (v1.4.5-75-g80c4fb6)
 0e9c4a24efa23f5d46c04e5af06f2730482582ce NFs/tngf (v1.1.4-40-g0e9c4a2)
 ba18ef3be5e667432488a8f9126fbcccf3d6384c NFs/udm (v1.4.5-16-gba18ef3)
 db69aa0e5b827306d4b8f1420c98fc13300ead66 NFs/udr (v1.4.4-15-gdb69aa0)
+355eff6dc6905cfd95d4156560a2dcbf316063e8 NFs/upf (v1.2.12-27-g355eff6)
+9165e7ccd4e006fc8851d12f4a174c674912cbbd webconsole (v1.4.5-53-g9165e7c)
```

Why the WebConsole is based on `c40b94b` (the root's pin) and not on upstream main: newer upstream
WebConsole writes SM-policy S-NSSAI keys as `1-010203`. The pinned UDR/PCF only read `01010203`, so PDU
sessions fail after any UI save. See REPORT.md P6.

## Switching between homework (stock) and demo (framed)

The VM has two environments. They differ only in `NFs/smf`, `NFs/upf` and `webconsole` (the binary and
frontend `public/`):

| Mode | SMF | UPF | WebConsole | Used for |
|---|---|---|---|---|
| `stock` | `9b8ac73` | `616a4ff` | `c40b94b` | regular free5gc work: exactly what the free5gc root commit `71e8508` pins |
| `framed` | `80c4fb6` | `355eff6` | `9165e7c` | this demo (lab scripts, e2e, UI with Framed Routes) |

```bash
./env-mode.sh status                 # mode, checked-out commits, installed binaries vs the mode's checksums
./env-mode.sh stock                  # switch to homework mode
./env-mode.sh framed                 # switch to demo mode
./env-mode.sh check                  # optional: start core (run.sh) + WebConsole, sanity-check, stop again
./env-mode.sh rebuild stock|framed   # rebuild a prebuilt set (new machine, new commits or toolchain)
```

- **A switch stops everything first:** the lab stack, the WebConsole, and every process running from
  `~/free5gc`, **including a `run.sh` you started yourself**. Then it runs `teardown.sh`. Then it checks out
  the commits (stock: `git submodule update --checkout -- NFs/smf NFs/upf webconsole`; framed: the commits
  above, WebConsole on branch `framed-route-c40b94b`). It installs the prebuilt set from
  `bin-sets/<mode>/` and verifies it by sha256. It takes about 30 s, is idempotent, and ends with a line like
  `mode: stock (smf 9b8ac73, upf 616a4ff, webconsole c40b94b)`.
- It aborts if any of the three repos has uncommitted changes, except the WebConsole's local
  `config/webuicfg*.yaml`. Those are kept, and a copy goes to `backups/webuicfg-<ts>/`.
- Never touched: `~/free5gc/config/`, the other NFs, gtp5g, MongoDB, `~/free-ran-ue`.
- **In stock mode** run free5gc the usual way (`cd ~/free5gc && ./run.sh`). The lab scripts need framed mode:
  `start-stack.sh` refuses to start otherwise.
- **The lab subscriber `imsi-208930000000001` stays in MongoDB.** The stock SMF ignores
  `ipv4FrameRouteList`. But **saving that subscriber in the stock WebConsole drops the field** (the stock UI
  doesn't know it). Back in framed mode, run `./ui_acceptance.py lab-set` (e2e check E6 flags a missing route).
- If you rebuild smf/upf/webconsole yourself in stock mode (`make …`), `status` reports MISMATCH, because
  the build time is embedded. `./env-mode.sh stock` reinstalls the set; `./env-mode.sh rebuild stock`
  records your build instead.
- `bin-sets/` is gitignored. On a new machine, run `./env-mode.sh rebuild framed` and
  `./env-mode.sh rebuild stock` once, after the fresh setup below.

## Fresh machine setup

Assumes Ubuntu 24.04 with Go, Node 20 + corepack, MongoDB, tcpdump, nc and rsync installed, as in the
[free5gc install guide](https://free5gc.org/guide/).

```bash
# 1. free5gc at the tested root commit, with the pinned NFs
#    (after this, don't run a plain `git submodule update` again: switch modes with
#     ./env-mode.sh, which runs it only for NFs/smf, NFs/upf and webconsole)
git clone https://github.com/free5gc/free5gc.git ~/free5gc && cd ~/free5gc
git checkout 71e8508987148c52cade6cc924d947c3d4aa457d
git submodule update --init --recursive

# 2. switch SMF, UPF and WebConsole to the forks (detached at the exact commits)
git -C NFs/smf remote add team https://github.com/joshhandsome/smf.git
git -C NFs/smf fetch team feature/framed-route-v1 && git -C NFs/smf checkout 80c4fb65b313953226b2c0b3a2adf7886ac467cd
git -C NFs/upf remote add team https://github.com/joshhandsome/go-upf.git
git -C NFs/upf fetch team feature/framed-route-v1 && git -C NFs/upf checkout 355eff6dc6905cfd95d4156560a2dcbf316063e8
git -C webconsole remote add me https://github.com/leeexperience/webconsole.git
git -C webconsole fetch me framed-route-c40b94b && git -C webconsole checkout -b framed-route-c40b94b 9165e7ccd4e006fc8851d12f4a174c674912cbbd

# 3. build the NFs (-B: never trust old binaries, see handover Troubleshooting)
make -B smf upf            # the other NFs: `make` once if bin/ is empty

# 4. gtp5g kernel module
git clone https://github.com/free5gc/gtp5g.git ~/gtp5g && cd ~/gtp5g
git checkout 4d3c39b && make && sudo make install && sudo modprobe gtp5g
cat /proc/gtp5g/version 2>/dev/null || modinfo gtp5g | grep ^version   # expect 0.10.2

# 5. lab repo, free-ran-ue, configs
git clone https://github.com/leeexperience/framed-route-demo.git ~/framed-routing-demo
git clone https://github.com/free-ran-ue/free-ran-ue.git ~/free-ran-ue
cd ~/framed-routing-demo
./build-fru.sh             # builds 44abc3f into bin/free-ran-ue and records the commit
git -C ~/free5gc apply config-snapshot/free5gc-config.patch
#   then set natifname in ~/free5gc/config/upfcfg.yaml (config-snapshot/README.md)

# 6. WebConsole (frontend deps once, then build + start; normal user)
(cd ~/free5gc/webconsole/frontend && corepack enable && yarn install)
./webconsole.sh build && ./webconsole.sh start      # http://127.0.0.1:5000, admin / free5gc

# 7. prebuilt sets for both modes (see "Switching between homework (stock) and demo (framed)")
./env-mode.sh rebuild stock && ./env-mode.sh rebuild framed

# 8. check lab.env (the "PER MACHINE" lines), then optionally sudoers (edit the paths/user in it first)
sudo visudo -cf sudoers.framed-demo && sudo install -m 0440 sudoers.framed-demo /etc/sudoers.d/framed-demo
```

Then create the subscriber in the WebConsole: imsi-208930000000001, PLMN 20893, S-NSSAI 1/010203,
DNN internet, the K/OPc from free-ran-ue's `config/ue.yaml`, and Framed Routes `192.168.10.0/24`. Or
run `./ui_acceptance.py lab-set` on an existing subscriber. Finally run the commands in [Run](#run).

`lab.env` paths default to `$HOME/free5gc` and `$HOME/free-ran-ue` of the invoking user, also under sudo.
`start-stack.sh` refuses to start when lab.env disagrees with amfcfg/upfcfg/smfcfg, when the
free-ran-ue binary isn't the 44abc3f build, or when the subscriber's SM policy data can't be read by UDR/PCF.

## Run
Framed mode only (`./env-mode.sh framed` first).
```bash
sudo ./setup-lab.sh base              # namespaces, veths, FORWARD rules
sudo ./start-stack.sh                 # core + gNB + UE, then route + DL mark
sudo ./demo.sh                        # human-readable proof: 6 steps with evidence + one verdict line
                                      #   (--pause between steps, --why adds the DL-mark break/restore)
sudo ./e2e.sh smoke                   # or: full (both LAN hosts, TCP, per-device replies), 26 checks
sudo ./stop-stack.sh
sudo ./teardown.sh                    # removes only what setup-lab.sh added
```
Results (PASS/FAIL summary, pcaps, logs, gtp5g state) go to `results/<timestamp>-<mode>/`.

WebConsole and UI tests (normal user, no sudo):
```bash
./webconsole.sh build && ./webconsole.sh start   # builds the checked-out WebConsole (warns if not framed-route-c40b94b)
./ui_acceptance.py all                           # subscriber + profile UI checks (headless Firefox)
./ui_acceptance.py lab-set | lab-clear           # set / remove FRAMED_CIDR on the lab subscriber via the UI
./negative.sh                                    # no-route, no-mark, two-prefixes (+ restore each)
./subscriber.sh show | backup-all <dir>          # inspect / back up the lab subscriber in MongoDB
```
No step is needed after saving a subscriber in the UI. `./subscriber.sh policy-compat` is an optional
repair tool, **not needed with the c40b94b-based branch**. It only fixes policy data written by a newer
WebConsole build.

Optional passwordless sudo for the five root scripts only: `sudoers.framed-demo`
(install with `visudo -cf` + `install -m 0440` into `/etc/sudoers.d/`; remove it after the project).

## Notes
`NOTES.md` is the running log of manual steps, problems found and fixes.
