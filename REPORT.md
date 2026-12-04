# Framed routing: final report (2026-12-05)

Autonomous run covering Phases 1–5. Paths are relative to `~/framed-routing-demo/` unless absolute.
Detailed chronology: `NOTES.md`.

## 1. Summary

**Works end to end.** A LAN behind the CPE (192.168.10.0/24, hosts fr-lan1 and fr-lan2) reaches the DN
through a single PDU session, in both directions and without NAT. The framed route is configured through
the WebConsole UI and carried by SMF and UPF into gtp5g.

| Item | Result |
|---|---|
| **Final `e2e.sh full`** (route set via UI, fresh stack) | **26 passed / 0 failed**, `results/20261205-023622-full` |
| UI acceptance, subscriber + profile | 16/16, `results/20261205-020028-ui-all` |
| UI loads over-limit data and shows the limit | 3/3, `results/20261205-023438-ui-lab-set` |
| Negative tests (each restored, then 26/26 again) | 3/3 PASS, `results/20261205-022434-negative` |
| Frontend unit tests | 51/51 (26 existing + 25 new); tsc: no new errors (5 pre-existing) |
| Backend `go test ./...` | OK |

**Does not work / caveats**
- **SM-policy key skew (needs your decision, see §4 P6).** Any subscriber saved by this WebConsole branch
  cannot set up a PDU session on this core until `./subscriber.sh policy-compat` adds the key UDR/PCF read.
  This is independent of framed routing. The lab is fixed at the data level and start-stack.sh checks it.
- SMF V1 limits, as designed by your teammate: one IPv4 prefix per DNN, single UPF, no IPv6, no dual
  connectivity. The DL mark rule on the UPF host is still a manual step; negative test N2 shows why.

**End state now:** the stack (core, gNB, UE in fr-cpe) and the WebConsole (pid in `run/webconsole.pid`) are
running. The lab subscriber has `ipv4FrameRouteList: [{ipv4Mask: "192.168.10.0/24"}]`, set through the UI.

## 2. WebConsole changes (`~/free5gc/webconsole`, branch `framed-route`, not pushed)

| Commit | What |
|---|---|
| `0e8d1c9` feat: configure IPv4 framed routes per DNN | the feature |
| `5e75b67` fix(framed-route): unique element ids per slice and DNN | two slices can both have "internet" |
| `c09f65b` fix: do not enable static IPv4 when the stored DNN has none | pre-existing bug that blocked "edit other fields" (§4 P5); separate commit so it can be its own upstream PR |

Files (14 files, +504/−3 vs `20332f4`):
- `frontend/webconsole.yaml`, `frontend/src/api/api.ts`: `FrameRouteInfo`, `DnnConfiguration.ipv4FrameRouteList`.
  The generator isn't installed, so I edited api.ts by hand and kept the spec in sync.
- `frontend/src/lib/dtos/framed-route.ts` (new): validation of canonical IPv4 CIDR (prefix 1–32, host bits
  zero, with a "did you mean" hint) and the cap of 1 with the message *"The current SMF (V1) supports only one
  IPv4 framed route per DNN."* Conversions: DTO→API omits the field when empty; API→DTO keeps every stored
  entry.
- `frontend/src/lib/dtos/subscription.ts`, `profile.ts`: zod schema, DTO, `buildDnnConfiguration()`, the
  reverse mapping and defaults all carry `ipv4FrameRouteList`. A profile's route flows into subscribers
  created from it (SubscriberCreate spreads the profile DTO into the form).
- `frontend/src/pages/{SubscriberCreate,ProfileCreate}/FormFramedRoute.tsx` (new), wired into
  `SubscriberFormSessions.tsx` and `ProfileFormSessions.tsx`: per-DNN rows with +FRAMED ROUTE and DELETE.
  Saving is blocked by the form resolver when there is more than one row.
- `frontend/src/pages/Component/FramedRoutes.tsx` (new) in `SubscriberRead.tsx` and `ProfileRead.tsx`: a
  "Framed Routes (IPv4)" row.
- Tests: `framed-route.test.ts` (24 tests) and 1 regression test in `subscription.test.ts`.
- Backend: no change needed. openapi `Udm_SDM_DnnConfiguration` already has
  `Ipv4FrameRouteList` with json/bson tags; verified through the API and MongoDB.

**UI acceptance evidence.** `ui_acceptance.py` drives the real UI (headless Firefox), then reads MongoDB.

| Step | Evidence |
|---|---|
| S1 create subscriber with 192.168.10.0/24 | `db-S1-after-create.json`: slice 010203 `ipv4FrameRouteList:[{ipv4Mask:"192.168.10.0/24"}]`; the slice without a route has **no** field |
| S2 detail page | `S2-detail-box.png` |
| S3 edit uplink AMBR → 300 Mbps and 5QI → 8 | `db-S3-after-edit.json`: route still present, uplink "300 Mbps", 5qi 8 |
| S4 add a second route, press UPDATE | `S4-cap-blocked-box.png`: both rows plus the red V1 message; stays on the form; DB unchanged |
| S5 enter 192.168.10.5/24 | `S5-invalid-cidr-box.png`: "Host bits must be zero (did you mean 192.168.10.0/24?)" |
| S6 delete the route, save | `db-S6-after-remove.json`: field omitted, other edits kept |
| P1–P4 profile create / detail / edit / cap | `db-P1-after-create.json`, `P2-detail-box.png`, `P4-cap-blocked-box.png` |
| P5 subscriber created from the profile | `db-P5-subscriber-from-profile.json`: route inherited |
| L0 stored 2 prefixes, open edit page | `results/20261205-023438-ui-lab-set/L0-over-limit-loaded-box.png`: both rows and the message |

All of these are in `results/20261205-020028-ui-all/` unless another path is given. Test data
(imsi-…0002, imsi-…0003, profile `framed-route-test`) was deleted through the API afterwards.

## 3. Negative tests (`./negative.sh`, `results/20261205-022434-negative/`)

| Test | Break | Observed | Restore → result |
|---|---|---|---|
| N1 no-route | route removed **in the UI**, stack restarted | e2e 11/26; exactly E6 P1 T2–T9 T.distinct fail; UE's own traffic (T1) OK. 0 Framed-Route IEs on N4. PDR UL count = 3 (UE only). 0 LAN packets at the DN; the mark rule still matched 131 DL packets that gtp5g had no PDR for | route set in the UI → **26/26** (`…-022836-full`) |
| N2 no-mark | `setup-lab.sh unmark` (route to upfgtp stays) | e2e 14/26. The DN receives the LAN's requests (source 192.168.10.11, not NATed), but 0 replies or DN-initiated packets reach the LAN. TCP both ways fails | `setup-lab.sh upf` → **26/26** (`…-022959-full`) |
| N3 two-prefixes | mongosh writes 192.168.10.0/24 + 192.168.20.0/24 | SMF: `apply sm policy decision error: framed route V1 requires exactly one IPv4 prefix`; no session (UE: `error read NAS PDU Session Establishment Accept: EOF`). N4 has 0 Framed-Route IEs; SBI (UDM→SMF) carried both prefixes | UI loads both rows with the message; delete one, save → **26/26** (`…-023338-full`) |

Per-test evidence: `no-route/`, `no-mark/`, `two-prefixes/` (logs, pcaps, DB snapshots, stack logs).

## 4. Problems found

| # | Symptom | Location | Evidence | Fix / recommendation |
|---|---|---|---|---|
| P1 | bin/smf, bin/upf predated the framed-route commits | environment | binaries 2026-09-19 vs commits 2026-10-25 | rebuilt (`make -B smf upf`); old binaries in bin-backup/ |
| P2 | PDU session never set up: gNB "initial context setup: missing mandatory IE" | **free-ran-ue (local binary)** | wire octet 0x71 (FOR=0); in the old binary nas.go:100 compiles to no instruction; ue/nas.go edited 4 min after the build (2026-10-06) | rebuilt HEAD into bin/free-ran-ue. Recommend `make` in ~/free-ran-ue |
| P3 | gNB could not reach AMF; UL would go to the wrong N3 | free-ran-ue config (local edits) | `amfN2Ip 127.0.0.1` vs AMF 127.0.0.18; `upfN3Ip 127.0.0.102` vs UPF 127.0.0.1 | generated from lab.env; start-stack preflight checks amfcfg, upfcfg and smfcfg |
| P4 | DN↔LAN forwarding would be dropped | environment (Docker) | FORWARD policy DROP | tagged ACCEPT rules upfgtp↔fr-dn-h |
| P5 | Editing any subscriber created without a static IP → HTTP 400 "IPv4 address is required" | **WebConsole (pre-existing, also upstream main)** | `staticIpAddress?.length !== 0` with an omitted field; became blocking after backend validation 1e1f5f2 | fixed in `c09f65b` with a regression test. **Recommend a separate upstream PR** |
| P6 | After saving the lab subscriber in the UI: PCF "Can't find UE SM Policy Data in UDR", SMF 400, AMF 403 | **WebConsole base vs UDR/PCF version skew** | branch base 20332f4 includes 7ac565a (issue 1215), which writes `smPolicySnssaiData["1-010203"]`; UDR db69aa0 / PCF eb57557 match `SnssaiModelsToHex` = `"01010203"`. The free5gc root pins WebConsole c40b94b, which is consistent with them. The Profile mapper still writes hex | lab workaround `subscriber.sh policy-compat` plus a start-stack preflight. **Decide:** (a) update UDR/PCF to the issue-1215 versions, or (b) rebase framed-route onto the root-pinned WebConsole, or (c) keep the workaround for the demo |
| P7 | `yarn build` → "command not found: vite" | toolchain | yarn 4 runner vs existing node_modules | used `npx vite build`; a `yarn install` would probably fix it (needs network) |
| P8 | 5 tsc errors | WebConsole (pre-existing) | ListItems, SimpleListMenu, ChangePassword, subscription.ts:426 | untouched; vite doesn't typecheck |
| P9 | DL to the framed prefix needs a host mark rule | UPF/gtp5g design (known) | N2 | still manual (setup-lab.sh upf). Recommend that the UPF install the route and mark, or that gtp5g match framed routes without the mark |
| P10 | Profile → subscriber drops a static IPv4 address | WebConsole (pre-existing) | `mapFromProfile` sets no `staticIpv4Address` | not changed (out of scope) |
| P11 | Several bugs in my own scripts | lab scripts | stdout held open by background jobs, root-owned dirs, subshell counters, pcap check matching SBI, buffered tcpdump | all fixed; see NOTES.md |
| P12 | dmesg "proc_pdr_write: ... not exists" | lab scripts | e2e's best-effort PDR dump | harmless noise |

## 5. Decisions made on your behalf (more conservative option each time)

1. **Option A UI:** the +FRAMED ROUTE button always works, but saving is blocked (resolver) and the message is
   shown as soon as there is more than one row. Stored over-limit data is loaded in full, never truncated.
2. **Strict CIDR:** canonical network address required (192.168.10.5/24 is rejected with a hint), although
   the SMF would mask it. This avoids storing a value that differs from what is enforced.
3. **Cap enforced in the frontend only.** The backend stays generic, and the SMF validates anyway (N3), so the
   V1 limit isn't built into the API.
4. **IPv6 framed routes are not editable.** The SMF V1 rejects them. As with other unmapped fields, a UI save
   does not preserve an `ipv6FrameRouteList` written directly to the DB.
5. **Fixed the static-IP bug (P5)** because the required "edit other fields" acceptance step couldn't pass
   without it. It's a separate commit.
6. **P6 handled in the data, not the code.** I didn't change upstream's key format, rebuild UDR/PCF or rebase.
   The workaround is explicit and checked by a preflight.
7. **UI tests with headless Firefox**, through the snap's geckodriver and a stdlib W3C client. Nothing
   installed and no `yarn install`.
8. **N1 removes the route in the UI** (more realistic than mongosh). N3 uses mongosh, as requested.
9. **Deleted UI test data** (two test subscribers, one profile) through the API after checking it. Snapshots
   are in the results dirs.
10. **Backups instead of deletes:** the previous WebConsole binary and public/ are in bin-backup/. Lab
    subscriber collections are in backups/ (`lab-all-*`). I backed up only smData before the first UI save;
    since then, every collection.

## 6. For you to do manually

- **Push** (nothing was pushed in this run):
  - `~/free5gc/webconsole`: `git push me framed-route` (3 commits).
  - `~/framed-routing-demo`: `git push` (6 local commits since a61b2b7).
- **Decide P6** (UDR/PCF update vs rebase vs workaround) before the demo or a PR. If you keep the workaround,
  run `./subscriber.sh policy-compat` after every UI save of the lab subscriber.
- Optionally open a separate upstream PR for `c09f65b` (static-IP edit fix).
- After the project: `sudo rm /etc/sudoers.d/framed-demo`.
- Optional: `make` in `~/free-ran-ue` to replace the stale `build/free-ran-ue` (the lab uses `bin/free-ran-ue`).
- To stop everything:
  ```bash
  sudo ./stop-stack.sh
  ./webconsole.sh stop
  sudo ./teardown.sh
  ```
- Not touched: the free5gc root repo's pre-existing local modifications (`cert/nrf.pem`,
  `config/smfcfg.yaml`, `config/upfcfg.yaml`, the `config-before-*` dirs) and `config/webuicfg*.yaml`.

## 7. Handover draft (visualization and demo video)

**Bring up** (order matters):
```bash
cd ~/framed-routing-demo
sudo ./setup-lab.sh base          # namespaces fr-cpe, fr-lan1, fr-lan2, fr-dn; veths; FORWARD rules
./webconsole.sh start             # http://127.0.0.1:5000  (admin / free5gc)
./subscriber.sh policy-check      # if it fails: ./subscriber.sh policy-compat
sudo ./start-stack.sh             # core + gNB + UE; adds route + mark; prints UE IP
sudo ./e2e.sh full                # 26 checks, about 1 minute
```
**Bring down:**
```bash
sudo ./stop-stack.sh
./webconsole.sh stop
sudo ./teardown.sh                # removes only what the lab created
```
**Demo moments:**
- Set or remove the route in the UI (Subscribers → edit → Framed Routes), then restart the stack.
- `sudo ./negative.sh no-mark` shows why the mark rule is needed.
- Manual traffic:
  ```bash
  sudo ip netns exec fr-lan1 ping 10.100.0.2
  sudo ip netns exec fr-dn ping 192.168.10.12
  ```

**Data sources for the visualization**

| Source | How | What it shows |
|---|---|---|
| gtp5g PDR counters | `echo "upfgtp <SEID> <PDR>" > /proc/gtp5g/pdr; cat /proc/gtp5g/pdr` (root; SEID 1, PDR 1 = UL in this lab) | UL/DL packet, byte and drop counts, UE IP, TEID |
| DL mark rule counter | `iptables -t mangle -L PREROUTING -v -n -x` (comment `framed-routing-demo`) | DL packets steered to the framed prefix |
| FORWARD counters | `iptables -L FORWARD -v -n -x` | traffic upfgtp ↔ DN |
| Interface counters | `ip -s link show upfgtp`; `ip netns exec fr-cpe ip -s link show ueTun0`; `ip netns exec fr-cpe ip -s link` (per-LAN veths fr-v-lan1/2) | per-hop throughput: LAN → CPE → tunnel → UPF → DN |
| Captures | `results/<ts>-full/`: `n3.pcap` (GTP-U on lo), `n6.pcap` (fr-dn-h), `dn_*.pcap`, `lan_*.pcap`, `pfcp.pcap` (N4 with the Framed-Route IE), `core-cp.pcap` (NGAP+SBI+PFCP) | packet-level flows; the Framed-Route IE; no NAT |
| Logs | `run/current/core/*/free5gc.log` (SMF/UPF/AMF), `run/current/{gnb,ue}.log` | session setup timeline |
| Config / state | MongoDB `subscriptionData.provisionedData.smData` (`./subscriber.sh show`), WebConsole API `GET /api/subscriber/<supi>/<plmn>` (header `Token`) | what is configured |
| Test outcome | `results/<ts>-*/summary.txt` (PASS/FAIL lines) | ready-made status board |

All IPs and names are in `lab.env`. Change them there, not in the scripts.
