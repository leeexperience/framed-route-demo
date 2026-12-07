# Evidence cited by the report

Curated copies of test results from runs on this repo (2026-12-07). The originals are in
`framed-routing/results/<same name>/`, which is gitignored: it also holds the UE keys (generated configs,
MongoDB dumps, full-page screenshots) and the full control-plane capture (SBI with authentication data).
Only files without keys were copied here. Each was checked for K/OPc before committing.

| Directory | Run | What is here |
|---|---|---|
| `20261207-162044-full/` | `sudo ./e2e.sh full`: 26/26 | `summary.txt`; `interfaces.txt` (`show-interfaces.sh` on this run, all PASS); the pcaps it reads (`pfcp`, `n3`, `n6`, `cpe_*`); `trace-lan1-seq1.txt` (one ping followed through every capture); `sbi-sm-data.pcap` (the 4 SBI frames that carry `ipv4FrameRouteList`, frames 859, 872, 879, 882 of the original capture) |
| `20261207-162159-live/` | `sudo ./show-interfaces.sh --live`: all PASS | `interfaces.txt`, the two pings, the pcaps |
| `20261207-162226-negative/` | `./negative.sh`: OVERALL PASS | `summary.txt`; the SMF's V1 rejection and the UE's error for the two-prefix case |
| `20261207-162409-full/` | e2e during negative N1 (no route): 11/26 | `summary.txt`, `interfaces.txt` (fails as expected) |
| `20261207-162712-full/` | e2e during negative N2 (no DL mark): 14/26 | `summary.txt`, `interfaces.txt` (fails as expected) |
| `20261207-163332-ui-all/` | `./ui_acceptance.py all`: 16/16 | `summary.txt`; the `smData` / profile DNN part of the MongoDB snapshots |
| `20261207-163655-webconsole-checks/` | vitest, tsc, round trip, regression test on `c40b94b` | test output for `c40b94b` and `9165e7c`; S-NSSAI key source; the stored policy key |
| `20261207-163809-validity/` | routing and radio-link checks | `routes.txt` (routes, NAT, route lookups), `radio.pcap` (no plaintext ICMP on the radio veth) |

Open a pcap at the frame numbers `interfaces.txt` lists (Wireshark: Go to packet), or re-run the analysis:
`framed-routing/show-interfaces.sh docs/evidence/20261207-162044-full`.
