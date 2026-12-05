# free5gc config snapshot

These are the free5gc configs the lab was tested with (free5gc root `71e8508`, 2026-12-05). They contain
file paths to TLS material but no keys or certificates.

| File | State vs upstream `71e8508` |
|---|---|
| `amfcfg.yaml` | unchanged (copied for reference) |
| `smfcfg.yaml` | 1 change (below) |
| `upfcfg.yaml` | 3 changes (below) |
| `free5gc-config.patch` | the exact diff for smfcfg + upfcfg; apply with `git -C ~/free5gc apply` |

The WebConsole config (`webconsole/config/webuicfg.yaml`) is used unchanged from the WebConsole branch,
so it is not copied here. `cert/nrf.pem` shows as modified in the free5gc root repo only because the NRF
rewrites it each time it starts. The lab doesn't depend on it.

## Values that differ from upstream

| File / key | Upstream | Lab | Why |
|---|---|---|---|
| smfcfg `userplaneInformation.upNodes.UPF.interfaces[N3].endpoints` | `127.0.0.8` | `127.0.0.1` | N3 address the SMF tells the gNB to send GTP-U to. Must equal the UPF's `gtpu.ifList.addr` and `UPF_N3_IP` in lab.env. start-stack.sh checks both; e2e T.n3 checks the capture |
| upfcfg `gtpu.ifList[0].addr` | `127.0.0.8` | `127.0.0.1` | where the UPF listens for GTP-U (N3); same value as above |
| upfcfg `dnnList[*].natifname` (both entries) | commented out | `enp1s0` | the VM's uplink, so the UE pool can reach the Internet. **The lab doesn't need it.** It only adds MASQUERADE on `enp1s0`, never on the DN veth (e2e T.n6). **Per machine:** use your uplink name (`ip route get 1.1.1.1`) or keep it commented out. A name that doesn't exist may stop the UPF |

## Values the lab depends on (all upstream defaults unless listed above)

| Value | Where | lab.env |
|---|---|---|
| AMF N2 `127.0.0.18` | amfcfg `ngapIpList` | `AMF_N2_IP` (preflight checks) |
| PLMN 208/93 | amfcfg `servedGuamiList`, `supportTaiList`, `plmnSupportList`; smfcfg `plmnList` | `SUPI`/`SERVING_PLMN` (imsi-20893…) |
| S-NSSAI 1/010203, DNN `internet` | amfcfg `plmnSupportList.snssaiList`; smfcfg `snssaiInfos`, `upNodes.UPF.sNssaiUpfInfos` | `SNSSAI_SST`, `SNSSAI_SD`, `DNN` |
| UE pool `10.60.0.0/16` (static `10.60.100.0/24`) | smfcfg `dnnUpfInfoList.pools`; upfcfg `dnnList.cidr` | `UE_POOL` (the DL mark rule must never match it, e2e E4) |
| N4: SMF `127.0.0.1`, UPF `127.0.0.8` | smfcfg `pfcp.nodeID`, `upNodes.UPF.addr`; upfcfg `pfcp.addr` | not used by the scripts; e2e P1 filters PFCP by port 8805 |
| N3 `127.0.0.1` | see above | `UPF_N3_IP` |
| a single UPF in `upNodes`, no ULCL | smfcfg | required by SMF V1 framed routing |
| NRF `127.0.0.10:8000` | every NF; webuicfg `nrfUri` | not used by the scripts |

## Applying on a fresh machine

```bash
cd ~/free5gc
git apply --check ~/framed-routing-demo/config-snapshot/free5gc-config.patch &&
  git apply ~/framed-routing-demo/config-snapshot/free5gc-config.patch
# then edit natifname in config/upfcfg.yaml for your machine (see the table above)
```
