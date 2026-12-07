# Handover: framed routing demo (visualization and demo video)

For the teammate building the visualization and recording the demo (GUI and video). This file is standalone.
Detailed versions, fresh-VM setup and the full test history are in [README.md](README.md),
[REPORT.md](REPORT.md) and [NOTES.md](NOTES.md).

## Start here

**State at handover (2026-12-07):** the feature works end to end and is proven three ways:
- `sudo ./demo.sh`: human-readable, 6/6 claims (7/7 with `--why`). A real run is in
  [docs/demo-transcript-example.txt](docs/demo-transcript-example.txt).
- `sudo ./e2e.sh full`: 26/26 checks.
- `./negative.sh`: 3/3 break-and-restore cases.

**Your job** is to make that visible: a GUI/visualization of the traffic, and a demo video. Nothing in the
5G code needs to change for that. Every number you need is already readable (§6).

**First hour:**
1. `./env-mode.sh status` → if it says stock, run `./env-mode.sh framed` (§0).
2. Bring the lab up (§3), then run `sudo ./demo.sh` and read its output. That is the whole story in one screen.
3. Open http://127.0.0.1:5000 (admin / free5gc), go to Subscribers → `imsi-208930000000001`, and find
   "Framed Routes (IPv4)" (§4).
4. Open the latest `results/<ts>-demo/pfcp.pcap` in Wireshark (§5) and find the Framed-Route IE.
5. Read §5 (the visual demo kit) and §6 (data sources) before designing anything.

**Root:** almost everything needs `sudo` (namespaces, iptables, captures). The passwordless rule was
**removed** on 2026-12-07, so every `sudo` asks for a password. That's fine for interactive work. For long
unattended recordings, either run `sudo -v` first (15 min), or temporarily reinstall the rule (§7) and remove
it again afterwards.

## 0. Switching between homework (stock) and demo (framed)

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
  `./env-mode.sh rebuild stock` once, after the fresh setup ([README](README.md#fresh-machine-setup)).

## 1. What the system does

A CPE (a 5G UE) has a LAN behind it, 192.168.10.0/24, with two devices. The subscriber's DNN
configuration has a **framed route** for that prefix, set in the WebConsole UI. On PDU session setup the
SMF sends it to the UPF (PFCP Framed-Route IE) and the UPF installs it in gtp5g. Every LAN device then
reaches the data network (DN), and the DN can reach every device, both through the CPE's single PDU
session, with **no NAT**: the DN sees the devices' own addresses.

```
                     ┌──────────── fr-cpe (netns) ────────────┐
fr-lan1 192.168.10.11 ─┐  fr-br-lan 192.168.10.1                 │
fr-lan2 192.168.10.12 ─┴─ (router, no NAT) ── ueTun0 10.60.0.1    │  UE = free-ran-ue
                     └──── fr-cpe-n 10.200.1.2 ──────────────────┘
                                   │ veth ("radio")
                     host: fr-cpe-h 10.200.1.1 ── gNB (free-ran-ue, N2/N3 127.0.0.2)
                                   │ N2 → AMF 127.0.0.18      │ N3 GTP-U → UPF 127.0.0.1:2152
                     host: free5gc core (AMF, SMF, UPF + gtp5g "upfgtp", …)   N4 PFCP SMF 127.0.0.1 ↔ UPF 127.0.0.8
                                   │ route 192.168.10.0/24 dev upfgtp + mangle MARK 0x80000018
                     host: fr-dn-h 10.100.0.1 ── fr-dn (netns) 10.100.0.2  = the DN
```
All names and addresses are in `lab.env`.

## 2. Versions and setting up a new VM

- Exact versions (free5gc root, SMF/UPF forks, WebConsole branch `framed-route-c40b94b`, free-ran-ue,
  gtp5g, OS): [README → Versions](README.md#versions)
- Step-by-step setup on a new VM: [README → Fresh machine setup](README.md#fresh-machine-setup)
- free5gc config values the lab depends on: [config-snapshot/README.md](config-snapshot/README.md)

Everything else is derived from `lab.env`. Lines marked `PER MACHINE` are the only ones you should need
to edit.

## 3. Bring-up and bring-down

Run from `~/framed-routing-demo`. Lines starting with `sudo` need root and ask for your password (§7).

| # | Command | Expected (last line) |
|---|---|---|
| 0 | `./env-mode.sh framed` | `mode: framed (smf 80c4fb6, upf 355eff6, webconsole 9165e7c)` |
| 1 | `sudo ./setup-lab.sh base` | `base lab ready` |
| 2 | `./webconsole.sh start` | `WebConsole up at http://127.0.0.1:5000 (pid …)` (or `already running`) |
| 3 | `sudo ./start-stack.sh > /tmp/start.log 2>&1; tail -1 /tmp/start.log` | `stack up. UE IP 10.60.0.1. logs: …/run/<ts>` (about 6 s) |
| 4 | `sudo ./demo.sh` | `RESULT: PASS  (6/6 claims proven)` (about 20 s) |
| 5 | `sudo ./e2e.sh full` (optional, the detailed test) | `TOTAL: 26 passed, 0 failed  (…/results/<ts>-full)` (about 1 min) |

Redirect start-stack's output to a file as in step 3. Piping it (`| tee`) can hang because the
background processes keep the pipe open.

Bring-down:
```bash
sudo ./stop-stack.sh      # UE, gNB, all NFs (the route goes with upfgtp; the mark rule stays, harmless)
./webconsole.sh stop
sudo ./teardown.sh        # route, mark, namespaces, veths: only what the lab added (tagged "framed-routing-demo")
```
To go back to regular free5gc work afterwards: `./env-mode.sh stock`.

If start-stack refuses to start, it says why: config mismatch with lab.env, wrong free-ran-ue binary, SM
policy data not readable, or core already running (run `sudo ./stop-stack.sh` first). See §8.

## 4. Changing the framed route in the UI during the demo

1. Open http://127.0.0.1:5000, log in as `admin` / `free5gc`, go to **Subscribers**, select
   `imsi-208930000000001`, then **Edit**.
2. In the slice **SST 1 / SD 010203**, DNN `internet`, find the section **Framed Routes (IPv4)**:
   - add: **+FRAMED ROUTE**, enter `192.168.10.0/24`
   - remove: **DELETE** on the row
   - limits shown live: more than one row gives the red message *"The current SMF (V1) supports only one
     IPv4 framed route per DNN."* and saving is blocked. `192.168.10.5/24` gives
     *"Host bits must be zero (did you mean 192.168.10.0/24?)"*.
3. **UPDATE**. The subscriber detail page shows a "Framed Routes (IPv4)" row.
4. **Restart the stack**: the SMF reads the subscription only at PDU session setup.
   ```bash
   sudo ./stop-stack.sh && sudo ./start-stack.sh > /tmp/start.log 2>&1; tail -1 /tmp/start.log
   ```
   No other step is needed after a UI save. The WebConsole branch writes policy data in the format UDR/PCF
   expect.

The LAN namespaces are addressed in 192.168.10.0/24, and `setup-lab.sh` adds the host route and mark for
`FRAMED_CIDR`. **Demo adding and removing that prefix, not switching to another one.** A different prefix
needs `lab.env` and the namespaces changed as well.

Scripted equivalents: `./ui_acceptance.py lab-clear` and `./ui_acceptance.py lab-set` drive the same UI
in headless Firefox.

## 5. Visual demo kit (GUI and video)

### 5.1 What is ready to use

| Asset | Where | Use it for |
|---|---|---|
| Narrated terminal proof | `sudo ./demo.sh [--pause] [--why]` | the backbone of the video. Each step prints the evidence and a ✔. `--pause` waits for Enter between steps (talk over it). `--why` adds the "remove the mark → downlink breaks → restore" moment. Read-only without `--why` |
| Example output | [docs/demo-transcript-example.txt](docs/demo-transcript-example.txt) | script and storyboard the video before recording |
| UI screenshots (Framed Routes section only) | [docs/screenshots/](docs/screenshots/) | slides: `S1-create-form` (adding a route), `S2-detail` (detail row), `S4-cap-blocked` (V1 limit message), `S5-invalid-cidr` (validation hint), `P*` (same on profiles), `L0-over-limit-loaded` |
| PFCP capture | `results/<ts>-demo/pfcp.pcap` (each demo.sh run) | Wireshark shot of the Framed-Route IE `192.168.10.0/24 0.0.0.0 1` in the PFCP Session Establishment Request (display filter `pfcp`, expand the Create PDR → PDI part) |
| Per-step evidence files | `results/<ts>-demo/`: `ul_*.txt` (DN captures), `*.ping`, `transcript.txt` | raw data behind each claim |
| Machine-readable counters | §6 | a live GUI (per-hop packet counts, DL mark hits) |

### 5.2 Recording tips
- **Don't show K/OPc.** The subscriber detail and edit pages in the WebConsole display the subscriber's K and
  OPc (the free5gc default test values, but still keys). Crop or scroll past the authentication block, or
  zoom on the "Framed Routes (IPv4)" row. The screenshots in docs/ are already cropped.
- **Don't publish `results/` or `generated/`.** They contain the UE config with K/OPc. Only `docs/` is curated.
- Change the route in the UI → **restart the stack** before showing traffic (§4). In a video, cut the ~20 s
  restart or speed it up.
- Terminal: a large font, `sudo ./demo.sh --pause`, and a dark background (it uses green/red). `--no-color`
  gives plain text for slides.
- A good split screen: left `sudo ./demo.sh --pause`, right `sudo ip netns exec fr-dn tcpdump -lnq -i fr-dn-n icmp`
  (packets with the devices' own addresses scroll past live).
- Wireshark is installed (GUI). tshark, tmux, OBS and asciinema are **not**; install what you need.

### 5.3 Ideas for the visualization (not built yet)
- **Topology view:** the nodes and addresses from §1. Animate a packet's path LAN → CPE → gNB → UPF → DN and
  back, coloring the hop that counts it (counters in §6).
- **"Who is talking" panel:** per-device counters (`fr-v-lan1`, `fr-v-lan2` in fr-cpe), and the DN-side
  capture showing source 192.168.10.11 / .12 (= no NAT).
- **Config ↔ effect:** show the WebConsole value (API in §6) next to the PFCP IE and the gtp5g route. Toggle
  the route in the UI, restart, and the LAN path goes dark (that's negative test N1).
- **The "why" switch:** run `sudo ./setup-lab.sh unmark` / `sudo ./setup-lab.sh upf` and watch the DL
  mark counter and the downlink path stop and resume (negative test N2).
- free-ran-ue has its own console (`~/free-ran-ue/console`, gNB API on 127.0.0.2:40104 per the generated
  gnb.yaml). It might give UE/gNB state for the GUI. **Untested in this lab.**

### 5.4 Suggested storyline (manual version of demo.sh)

1. **Configure.** Show the UI edit page with Framed Routes `192.168.10.0/24`, then the detail page.
   Optional proof in the DB: `./subscriber.sh show`.
2. **Session.** `sudo ./start-stack.sh`. Show in Wireshark the PFCP Session Establishment Request carrying
   the Framed-Route IE `192.168.10.0/24 0.0.0.0 1`. Use `results/<ts>-full/pfcp.pcap` after an e2e run, or
   the live control-plane capture `run/current/core/*/free5gc.pcap` with filter `pfcp`.
3. **Both devices, both directions.** `sudo ./e2e.sh full` and show T2–T9. By hand:
   ```bash
   sudo ip netns exec fr-lan1 ping -c3 10.100.0.2     # LAN → DN
   sudo ip netns exec fr-dn   ping -c3 192.168.10.12  # DN → LAN (DN-initiated)
   ```
   **Distinct replies:** in T5/T9 the DN connects to each device and gets `id=fr-lan1 ip=192.168.10.11` vs
   `id=fr-lan2 ip=192.168.10.12`.
4. **No NAT.** On the DN side (`results/<ts>-full/n6.txt` or live `sudo tcpdump -ni fr-dn-h icmp`):
   ```
   IP 192.168.10.11 > 10.100.0.2: ICMP echo request …
   IP 192.168.10.12 > 10.100.0.2: ICMP echo request …
   ```
   The sources are the devices, not the UE's 10.60.0.1.
5. **Why it's needed.**
   - (a) `sudo ./setup-lab.sh unmark` (or `./negative.sh no-mark`, about 2 min): LAN → DN requests still
     arrive, but no reply gets back. The gtp5g DL path needs the mark on the UPF host.
   - (b) Remove the route in the UI and restart the stack: the UE itself still works (`T1`), but the LAN is
     cut off. N4 carries no Framed-Route IE and the DN sees nothing from 192.168.10.x.
6. **Restore.** `sudo ./setup-lab.sh upf` (mark), or set the route in the UI again and restart. Then
   `sudo ./e2e.sh full` → 26/26.

`./negative.sh` runs all three "why" cases (no-route, no-mark, two-prefixes) with automatic restore, in
about 14 min. Its `results/<ts>-negative/summary.txt` is a ready-made narrative.

## 6. Data sources for the visualization

| Source | Command | Root? | Side effects / notes |
|---|---|---|---|
| gtp5g PDR counters (per session) | `echo "upfgtp 1 1" \| sudo tee /proc/gtp5g/pdr >/dev/null; sudo cat /proc/gtp5g/pdr` (args: iface, SEID, PDR ID; here SEID 1 PDR 1 = UL, PDR 2 = DL) | yes | **Each probe of a non-existent SEID/PDR logs `proc_pdr_write: … not exists` to dmesg.** Probe only IDs you know (seen in e2e `state.txt`). Counters are per session (UE and LAN together); gtp5g has no per-LAN-host counter |
| DL mark counter | `sudo iptables -t mangle -L PREROUTING -v -n -x` | yes | read-only. Rule tagged `/* framed-routing-demo */`; pkts = DL packets to 192.168.10.0/24 |
| FORWARD counters | `sudo iptables -L FORWARD -v -n -x` | yes | read-only. Two tagged rules: `fr-dn-h → upfgtp` (DL) and `upfgtp → fr-dn-h` (UL) |
| Interface counters per hop | LAN: `sudo ip netns exec fr-cpe ip -s link show fr-v-lan1` (and `fr-v-lan2`); tunnel: `sudo ip netns exec fr-cpe ip -s link show ueTun0`; UPF: `ip -s link show upfgtp`; DN: `ip -s link show fr-dn-h` | netns only | read-only. **Per-device traffic = the fr-v-lanN counters.** `upfgtp` counts only RX (uplink): its TX stays 0 because gtp5g doesn't count downlink there. For DL use the mark counter or the PDR DL count |
| Live packets | `sudo tcpdump -ni fr-dn-h` (N6), `sudo tcpdump -ni lo udp port 2152` (N3 GTP-U), `sudo ip netns exec fr-lan1 tcpdump -ni any` | yes | N3 runs on `lo`, so filter on port 2152 |
| Saved captures | `results/<ts>-full/`: `pfcp.pcap` (N4 with Framed-Route), `core-cp.pcap` (NGAP+SBI+PFCP), `n3.pcap`, `n6.pcap`, `dn_fr-lan*.pcap`, `lan_fr-lan*.pcap` (plus `.txt` decodes) | no (to read) | `results/` is gitignored and holds the generated UE configs with **K/OPc** (`stack-logs/ue.yaml`). Don't publish it |
| Logs | `run/current/core/*/free5gc.log` (all NFs), `run/current/gnb.log`, `run/current/ue.log` | no | session timeline; grep `framed` in the SMF lines |
| Config (DB) | `./subscriber.sh show` | no | read-only |
| Config (API) | `T=$(curl -s -X POST http://127.0.0.1:5000/api/login -H 'Content-Type: application/json' -d '{"username":"admin","password":"free5gc"}' \| python3 -c 'import sys,json;print(json.load(sys.stdin)["access_token"])'); curl -s -H "Token: $T" http://127.0.0.1:5000/api/subscriber/imsi-208930000000001/20893` | no | read-only. Route at `SessionManagementSubscriptionData[0].dnnConfigurations.internet.ipv4FrameRouteList` |
| Test status | `results/<ts>-full/summary.txt` (`PASS  T5  …` lines), `results/<ts>-full/state.txt` (all of the above in one snapshot) | no | each e2e run writes a new directory; `e2e.sh` itself needs root |

**Machine-readable (for a GUI).** Every interface counter is available as JSON:
```bash
# all hops, one line each (root, because of the namespaces); poll every 1 s for a live view
sudo bash -c 'for spec in fr-cpe:fr-v-lan1 fr-cpe:fr-v-lan2 fr-cpe:ueTun0 :upfgtp :fr-dn-h; do
  ns=${spec%%:*}; if=${spec#*:}
  ip ${ns:+-n $ns} -j -s link show $if | jq -c --arg ns "$ns" --arg if "$if" \
    "{ns:\$ns, if:\$if, rx:.[0].stats64.rx.packets, tx:.[0].stats64.tx.packets}"
done'
# DL mark hits (packets bytes)
sudo iptables -t mangle -L PREROUTING -v -n -x | awk '/framed-routing-demo/ && /MARK/ {print $1, $2}'
# configured route, as JSON (no root)
mongosh --quiet free5gc --eval 'print(EJSON.stringify(db["subscriptionData.provisionedData.smData"].findOne({ueId:"imsi-208930000000001"},{_id:0,"dnnConfigurations.internet.ipv4FrameRouteList":1})))'
```
Tested on 2026-12-07 for the host interfaces (`upfgtp`, `fr-dn-h`; no root needed for those). The namespace
part (`ip -n`) needs root and wasn't run by me. Live packets as text: `tcpdump -lnq` (line-buffered, one
packet per line, easy to parse).

Sample (from `results/20261205-141116-full/state.txt`):
```
## mangle
   58  3944 MARK  0 -- * * 0.0.0.0/0  192.168.10.0/24  /* framed-routing-demo */ MARK set 0x80000018
## FORWARD   (policy DROP: Docker)
  655 46084 ACCEPT 0 -- fr-dn-h upfgtp 0.0.0.0/0 0.0.0.0/0 /* framed-routing-demo */
  541 39094 ACCEPT 0 -- upfgtp fr-dn-h 0.0.0.0/0 0.0.0.0/0 /* framed-routing-demo */
-- seid 1 pdr 1              -- seid 1 pdr 2
 PDI UE Addr4: 10.60.0.1      PDI UE Addr4: 10.60.0.1
 PDI TEID: 0x000002           FAR ID: 2
 UL Packet Count: 31          DL Packet Count: 33
 UL Byte Count: 2218          DL Byte Count: 2276
```

## 7. Known limitations

- **One IPv4 framed route per DNN** (SMF "V1"). Two prefixes → the SMF rejects the session with
  `framed route V1 requires exactly one IPv4 prefix`. The UI blocks it before saving.
- **Single UPF** only (no ULCL/I-UPF), **no IPv6** framed routes (not editable in the UI either), and the
  prefix must not contain the UE IP.
- **The DL mark is a manual host step.** The UPF doesn't install `ip route 192.168.10.0/24 dev upfgtp` or the
  mangle `MARK 0x80000018`. `setup-lab.sh upf` (called by start-stack) adds both, tagged.
- The lab is one VM: N2/N3/N4 are on loopback addresses and the "radio" is a veth.
- **Passwordless sudo was removed on 2026-12-07** (`/etc/sudoers.d/framed-demo` no longer exists), so `sudo`
  asks for a password. To allow the five lab scripts without a password for a while:
  `sudo install -m 0440 sudoers.framed-demo /etc/sudoers.d/framed-demo` (edit the user and paths inside on
  another VM). Remove it afterwards with `sudo rm /etc/sudoers.d/framed-demo`. `demo.sh` isn't in that rule,
  so it always asks.
- `env-mode.sh` and `negative.sh` call `sudo -n` internally: run `sudo -v` in the same terminal first.

## 8. Troubleshooting (problems we actually hit)

| Symptom | Cause | Fix |
|---|---|---|
| Everything looks configured, but the SMF/UPF behave like upstream (no Framed-Route IE) | stale `bin/smf`, `bin/upf` (built before the framed-route commits) | `cd ~/free5gc && make -B smf upf` |
| gNB: `initial context setup: missing mandatory IE`, no ueTun0 | a free-ran-ue binary built from locally edited source (NAS Follow-On Request = 0) | `./build-fru.sh`. start-stack refuses any other binary (`build-fru.sh verify`) |
| gNB can't reach the AMF, or GTP-U goes nowhere | free-ran-ue config IPs (`amfN2Ip`, `upfN3Ip`) don't match the core | configs are generated from lab.env by `gen-config.sh`; start-stack checks lab.env against amfcfg/upfcfg/smfcfg |
| LAN ↔ DN ping fails, the UE ping works, FORWARD counters grow in `policy DROP` | Docker sets FORWARD policy DROP | `sudo ./setup-lab.sh base` adds the tagged ACCEPT rules (e2e E3 checks them) |
| LAN → DN requests arrive but replies never come back | DL mark rule missing | `sudo ./setup-lab.sh upf` (e2e E4 checks it) |
| PCF `Can't find UE SM Policy Data in UDR`, SMF 400, AMF `CreateSmContextRequest Error: 403` after saving in the UI | the subscriber was saved by a **newer** WebConsole that writes SM-policy keys as `1-010203`; UDR/PCF read `01010203` | build and run the official branch `framed-route-c40b94b` (`./webconsole.sh build`, which warns on another branch) and save again. One-off repair: `./subscriber.sh policy-compat` |
| `start-stack.sh`: "the lab needs framed mode with matching binaries" | the VM is in stock mode, or someone rebuilt smf/upf/webconsole | `./env-mode.sh framed` (`./env-mode.sh status` shows what differs) |
| e2e E6/P1 fail right after a switch back to framed | the lab subscriber was saved in the stock WebConsole, which drops the framed route | `./ui_acceptance.py lab-set`, then restart the stack |
| `start-stack.sh` seems to hang when piped | background processes hold the pipe | redirect to a file (§3) |
| Session fails right after `negative.sh two-prefixes` was interrupted | two prefixes left in the DB | `./ui_acceptance.py lab-set` (removes extra rows in the UI), then restart |
