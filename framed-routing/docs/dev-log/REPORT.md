# Framed routing: final report (2026-12-05, last updated 2026-12-07 for the handover)

> **Development log, kept as written.** It was produced on the development VM, where the lab lived in a
> separate repo (`~/framed-routing-demo`) next to a free5gc checkout with local config edits, and where
> `env-mode.sh` switched that checkout between the upstream and the framed-routing submodules. That repo's
> history is in `framed-routing/` (git subtree) and on the `legacy-demo` branch. In this repo the lab runs
> from `framed-routing/` against the repo root and the upstream `config/`; see [../../README.md](../../README.md).

Autonomous runs covering Phases 1–5, then the P6 decision (rebase onto c40b94b), the reproducibility work,
the stock/framed mode switch (2026-12-05) and the human-readable demo (2026-12-07).
Paths are relative to `~/framed-routing-demo/` unless absolute. Detailed chronology: `NOTES.md`. For the next
teammate: `handover.md`.

## 1. Summary

**Works end to end.** A LAN behind the CPE (192.168.10.0/24, hosts fr-lan1 and fr-lan2) reaches the DN
through a single PDU session, in both directions and without NAT. The framed route is configured through
the WebConsole UI and carried by SMF and UPF into gtp5g.

Final results, all on the official WebConsole branch **`framed-route-c40b94b` @ `9165e7c`**:

| Item | Result |
|---|---|
| **Final `e2e.sh full`** (route set via UI, fresh stack, no manual policy step) | **26 passed / 0 failed**, `results/20261205-141341-full` |
| Key test: UI save from the broken policy state, no policy-compat, restart, e2e | 26/26, `results/20261205-135221-full` (UI save: `results/20261205-135102-ui-lab-set`) |
| UI acceptance, subscriber + profile | 16/16, `results/20261205-134915-ui-all` |
| Negative tests (each restored through the UI or setup-lab only, then 26/26 again) | 3/3 PASS, `results/20261205-140258-negative` |
| Frontend unit tests | 39/39 (14 on c40b94b + 25 new); tsc 4 errors = c40b94b baseline 4 |
| Backend `go test ./...` | OK |
| **Human-readable demo** `sudo ./demo.sh` (2026-12-07, run by you) | **6/6 claims** (`results/20261207-142254-demo`, `-142312-demo` with `--pause`); **7/7 with `--why`** (`results/20261207-142421-demo`, copy in `docs/demo-transcript-example.txt`) |
| Mode switch `env-mode.sh` (stock ↔ framed) | stock check 27/27 (`results/20261205-144517-envcheck-stock`), framed check 27/27 (`…-144724-envcheck-framed`), framed e2e 26/26 after switching (`results/20261205-144649-full`, `…-145016-full`) |

Earlier results on the old `framed-route` branch (with the policy-compat workaround) are kept for reference:
e2e `results/20261205-023622-full`, UI `results/20261205-020028-ui-all`, negative
`results/20261205-022434-negative`, over-limit UI load `results/20261205-023438-ui-lab-set`.

**Caveats**
- SMF V1 limits, as designed by your teammate: one IPv4 prefix per DNN, single UPF, no IPv6, no dual
  connectivity. The DL mark rule on the UPF host is still a manual step; negative test N2 shows why.
- P6 (SM-policy key skew) is **resolved** by the rebase. Nothing has to be done after a UI save.

**State at handover (2026-12-07):** the lab subscriber has
`ipv4FrameRouteList: [{ipv4Mask: "192.168.10.0/24"}]`, set through the UI, and its policy data holds only the
`01010203` key. Passwordless sudo is not installed; `sudoers.framed-demo.template` has an optional rule.
The project now lives in the free5gc-framed-routing repo, where the lab was re-run against the upstream
config (see the top-level README).

## 2. WebConsole changes (`~/free5gc/webconsole`, pushed to `me` = leeexperience/webconsole)

**Official branch `framed-route-c40b94b`**, based on `c40b94b` (the WebConsole pinned by free5gc root 71e8508):

| Commit | From | What |
|---|---|---|
| `8eb8d52` feat: configure IPv4 framed routes per DNN | `0e8d1c9` | the feature (resolver tests adapted: c40b94b's subscriber form uses `zodResolver`) |
| `38e492b` fix(framed-route): unique element ids per slice and DNN | `5e75b67` | two slices can both have "internet" |
| `9165e7c` fix: do not enable static IPv4 when the stored DNN has none | `c09f65b` | the bug exists on c40b94b too (regression test fails there); kept. Test-file conflict only |

The old branch `framed-route` (`0e8d1c9`, `5e75b67`, `c09f65b` on upstream `20332f4`) is kept and pushed
for reference only. Don't use it with this core (P6).

Files (same content on both branches):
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
The table refers to the first run. The rerun on `framed-route-c40b94b` (`results/20261205-134915-ui-all/`) has
the same steps, files and results.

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
| P5 | Editing any subscriber created without a static IP → HTTP 400 "IPv4 address is required" | **WebConsole (pre-existing: c40b94b and upstream main)** | `staticIpAddress?.length !== 0` with an omitted field; became blocking after backend validation 1e1f5f2 (ancestor of c40b94b) | fixed in `9165e7c` (old branch: `c09f65b`) with a regression test. **Recommend a separate upstream PR** |
| P6 | After saving the lab subscriber in the UI: PCF "Can't find UE SM Policy Data in UDR", SMF 400, AMF 403 | **WebConsole base vs UDR/PCF version skew** | old branch base 20332f4 includes 7ac565a (issue 1215, "wip"), which writes `smPolicySnssaiData["1-010203"]`; UDR db69aa0 / PCF eb57557 match `SnssaiModelsToHex` = `"01010203"` | **Resolved (your decision: stay on pinned versions).** Rebased onto c40b94b. A UI save now replaces the policy document with the `01010203` key only; 26/26 without any manual step. `policy-compat` stays as an optional repair tool; start-stack keeps a read-only check |
| P7 | `yarn build` → "command not found: vite" | toolchain | the installed node_modules match c40b94b's lockfile (zod 3.24.2), not the newer base | `npx vite build` (webconsole.sh). A fresh `yarn install` on c40b94b should make `yarn build` work too (untested here) |
| P8 | 4 tsc errors on c40b94b (5 on the newer base) | WebConsole (pre-existing) | ListItems ×2, SimpleListMenu, ChangePassword | untouched; vite doesn't typecheck; branch adds none |
| P9 | DL to the framed prefix needs a host mark rule | UPF/gtp5g design (known) | N2 | still manual (setup-lab.sh upf). Recommend that the UPF install the route and mark, or that gtp5g match framed routes without the mark |
| P10 | Profile → subscriber drops a static IPv4 address | WebConsole (pre-existing) | `mapFromProfile` sets no `staticIpv4Address` | not changed (out of scope) |
| P11 | Several bugs in my own scripts | lab scripts | stdout held open by background jobs, root-owned dirs, subshell counters, pcap check matching SBI, buffered tcpdump | all fixed; see NOTES.md |
| P12 | dmesg "proc_pdr_write: ... not exists" | lab scripts | e2e's best-effort PDR dump | harmless noise |
| P13 | Under `sudo -u` from root scripts, lab.env resolved paths to /root | lab scripts (my change) | negative run `results/20261205-135715-negative` failed at start-stack's free-ran-ue check (invalid run) | the lab user is now the owner of the repo dir; rerun passed |
| P14 | Fresh machine would need the local free-ran-ue template edits and an unrecorded build | reproducibility | `~/free-ran-ue/config/*.yaml` locally edited; gNB console `api.ip` 10.0.1.2 upstream | gen-config reads templates from `44abc3f` and sets `api.ip`; `build-fru.sh` builds and records 44abc3f; start-stack verifies it |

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
6. **P6:** first handled in the data (policy-compat). After your decision, rebased onto c40b94b. Kept the
   static-IP fix (bug proven on c40b94b). Adapted only the tests, not the feature, to c40b94b's resolver.
   Kept a read-only policy-check preflight in start-stack (it guards against a subscriber saved by another
   WebConsole build).
7. **UI tests with headless Firefox**, through the snap's geckodriver and a stdlib W3C client. Nothing
   installed and no `yarn install`.
8. **N1 removes the route in the UI** (more realistic than mongosh). N3 uses mongosh, as requested.
9. **Deleted UI test data** (two test subscribers, one profile) through the API after checking it. Snapshots
   are in the results dirs.
10. **Backups instead of deletes:** the previous WebConsole binary and public/ are in bin-backup/, and so is
    the previous free-ran-ue binary (`free-ran-ue.44abc3f-20261205-0121`). Lab subscriber collections are in
    backups/ (`lab-all-*`). I backed up only smData before the first UI save; since then, every collection.
11. **Reproducibility:** lab.env paths follow the repo owner's home. free-ran-ue is built from `git archive`
    of 44abc3f with `-trimpath` (local edits can't leak in). The config snapshot contains no keys, and
    webuicfg isn't copied. The free5gc root repo isn't committed or pushed.
12. **Pushes** only to the two allowed remotes, no force, after a secret scan of every tracked file.

## 6. For you to do manually

- Pushes are done: `framed-route-c40b94b` and `framed-route` to `me`, the demo repo to `origin`.
  Nothing else to push. The free5gc root repo isn't committed, by design.
- If you want the free5gc root to record the switched submodules, that's a separate decision. The
  README Versions table records them instead.
- Optionally open a separate upstream PR for the static-IP fix (`9165e7c`; upstream main needs the
  `c09f65b` version).
- ~~After the project: `sudo rm /etc/sudoers.d/framed-demo`~~ done 2026-12-07.
- Pass on [handover.md](../../handover.md) to the visualization teammate. Start them at its "Start here" section.
- Optional: `make` in `~/free-ran-ue` to replace the stale `build/free-ran-ue` (the lab uses `bin/free-ran-ue`
  from `./build-fru.sh`).
- To stop everything:
  ```bash
  sudo ./stop-stack.sh
  ./webconsole.sh stop
  sudo ./teardown.sh
  ```
- Not touched: the free5gc root repo's pre-existing local modifications (`cert/nrf.pem`,
  `config/smfcfg.yaml`, `config/upfcfg.yaml`, the `config-before-*` dirs) and `config/webuicfg*.yaml`.

## 7. Handover (visualization and demo video)

**See the standalone [handover.md](../../handover.md)**, written for the teammate who builds the visualization and
records the video:
- "Start here": the state, their job, the first hour, and root access now that the sudoers rule is gone.
- §0 getting and building the code; §1 the system and topology; §3 bring-up/down with expected output.
- §4 changing the route in the UI.
- §5 **visual demo kit:** demo.sh as the video backbone, cropped UI screenshots in `docs/screenshots/`, the PFCP
  capture for Wireshark, recording tips (**don't show K/OPc**, don't publish `results/`), ideas for the GUI.
- §6 data sources, including **JSON one-liners** for live per-hop counters. `upfgtp` counts only uplink;
  downlink comes from the mark/PDR counters.
- §7 limitations; §8 troubleshooting.

What's **not** done and is theirs: the GUI itself and the video. The free-ran-ue console was not evaluated as
a data source.
