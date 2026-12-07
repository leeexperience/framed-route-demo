# free5GC config used by the lab

**The lab runs on the unmodified upstream config of free5GC `71e8508`** (`../../config/` in this repo). No
patch is needed and none is applied. This file lists the config values the lab depends on and where
`lab.env` mirrors them. `start-stack.sh` checks the mirrored values against `config/` before it starts
anything.

| Value (upstream default) | Where in `config/` | lab.env |
|---|---|---|
| AMF N2 `127.0.0.18` | amfcfg `ngapIpList` | `AMF_N2_IP` (checked by start-stack) |
| UPF N3 `127.0.0.8` | upfcfg `gtpu.ifList[0].addr`; smfcfg `upNodes.UPF.interfaces[N3].endpoints` | `UPF_N3_IP` (both checked by start-stack; e2e T.n3 checks the capture) |
| N4: SMF `127.0.0.1`, UPF `127.0.0.8` | smfcfg `pfcp.nodeID`, `upNodes.UPF.addr`; upfcfg `pfcp.addr` | not used by the scripts; e2e P1 filters PFCP by port 8805 |
| PLMN 208/93 | amfcfg `servedGuamiList`, `supportTaiList`, `plmnSupportList`; smfcfg `plmnList` | `SUPI`, `SERVING_PLMN` (imsi-20893…) |
| S-NSSAI 1/010203, DNN `internet` | amfcfg `plmnSupportList.snssaiList`; smfcfg `snssaiInfos`, `upNodes.UPF.sNssaiUpfInfos` | `SNSSAI_SST`, `SNSSAI_SD`, `DNN` |
| UE pool `10.60.0.0/16` (static `10.60.100.0/24`) | smfcfg `dnnUpfInfoList.pools`; upfcfg `dnnList.cidr` | `UE_POOL` (the DL mark rule must never match it, e2e E4) |
| a single UPF in `upNodes`, no ULCL | smfcfg | required by SMF V1 framed routing |
| NRF `127.0.0.10:8000` | every NF; webuicfg `nrfUri` | not used by the scripts |
| (host, not config) DL GTP-U source towards the gNB | `setup-lab.sh base` adds `local 127.0.0.2/32 dev lo src 127.0.0.8 table local` | `GNB_N3_IP`, `UPF_N3_IP`. gtp5g picks the kernel's source address (`127.0.0.1` on lo); free-ran-ue's gNB uses a connected UDP socket to `upfN3Ip` and drops anything else. Without this route, uplink works but no downlink arrives (e2e T1, T3, T5 fail). Removed by `teardown.sh`; start-stack checks it |
| `natifname` commented out (no NAT) | upfcfg `dnnList` | the lab needs no NAT: LAN ↔ DN traffic is routed (e2e T.n6 checks there is no MASQUERADE) |

The free-ran-ue gNB/UE configs are generated from `lab.env` by `gen-config.sh` into `generated/`
(gitignored: they contain the UE's K/OPc).

History: the lab was first developed on a VM whose `config/` had local edits (N3 on `127.0.0.1`, a
`natifname`). Those were never needed by the lab and are not part of this repo; they remain on the
`legacy-demo` branch.
