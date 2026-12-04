# framed-route-demo

End-to-end lab for free5GC **framed routing**: one PDU session carries a whole LAN
(192.168.10.0/24) behind a CPE. The CPE, the LAN hosts and the DN are Linux network
namespaces on a single host; the UE/gNB simulator is free-ran-ue.

```
fr-lan1 192.168.10.11 ─┐
fr-lan2 192.168.10.12 ─┴─ [fr-cpe: UE ueTun0, router, no NAT] ── gNB (host) ── UPF upfgtp ── [fr-dn 10.100.0.2]
```

## Requirements
- free5GC with framed-route SMF/UPF (`feature/framed-route-v1`), rebuilt: `make -B smf upf`
- gtp5g >= 0.10.0
- free-ran-ue built from upstream HEAD into `bin/`:
  `(cd $FRU_DIR && go build -o ~/framed-routing-demo/bin/free-ran-ue .)`
- mongosh, tcpdump, nc

All paths, IPs and interface names are in **`lab.env`**. Edit it for your host;
`start-stack.sh` refuses to start if it disagrees with amfcfg/upfcfg/smfcfg.

## Run
```bash
./subscriber.sh set 192.168.10.0/24   # or set it in WebConsole
sudo ./setup-lab.sh base              # namespaces, veths, FORWARD rules
sudo ./start-stack.sh                 # core + gNB + UE, then route + DL mark
sudo ./e2e.sh smoke                   # or: full (both LAN hosts, TCP, per-device replies)
sudo ./stop-stack.sh
sudo ./teardown.sh                    # removes only what setup-lab.sh added
```
Results (PASS/FAIL summary, pcaps, logs, gtp5g state) go to `results/<timestamp>-<mode>/`.

WebConsole and UI tests (normal user, no sudo):
```bash
./webconsole.sh build && ./webconsole.sh start   # framed-route branch -> http://127.0.0.1:5000
./ui_acceptance.py all                           # subscriber + profile UI checks (headless Firefox)
./ui_acceptance.py lab-set                       # set FRAMED_CIDR on the lab subscriber via the UI
./subscriber.sh policy-compat                    # REQUIRED after every UI save (see NOTES.md)
./negative.sh                                    # no-route, no-mark, two-prefixes (+ restore each)
```

> **Policy key skew:** this WebConsole branch writes subscriber SM-policy keys as `1-010203`,
> while the UDR/PCF pinned by this free5gc checkout read `01010203`. After saving the lab
> subscriber in the UI, run `./subscriber.sh policy-compat`; `start-stack.sh` refuses to start
> otherwise.

Optional passwordless sudo for these scripts only: `sudoers.framed-demo`
(install with `visudo -cf` + `install -m 0440` into `/etc/sudoers.d/`).

## Notes
`NOTES.md` is the running log of manual steps, problems found and fixes.
