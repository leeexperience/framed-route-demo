# free5GC Framed Routing：讓一個 PDU session 承載 CPE 後方整個 LAN

| 學號 | 姓名 |
|---|---|
| 414551016 | 劉順松 |
| 314551133 | 李京諺 |
| 315551116 | 沈宇倫 |
| 315554034 | 李玠廷 |

**連結：** [Demo 影片](docs/video.md) · [Slides](docs/slides/) · [重現方式](#11-重現方式) · [Lab 說明](framed-routing/README.md) · [Handover](framed-routing/handover.md) · Dev log：[REPORT.md](framed-routing/docs/dev-log/REPORT.md)、[NOTES.md](framed-routing/docs/dev-log/NOTES.md) · [原 free5GC README](docs/free5gc-README.md)

> 本報告所有數字、TEID、封包與測試結果都來自在本 repo 上實際執行的結果目錄。結果目錄原本在
> `framed-routing/results/<名稱>/`（含 UE 金鑰，不進 git）；報告引用的檔案已挑出、確認沒有金鑰，複製到
> [`docs/evidence/<同名>/`](docs/evidence/)。

---

## 2. 摘要

企業分店常見的情境是一台 5G CPE 後面接一整個 LAN。free5GC 原本只把流量路由到 UE 自己的 IP，LAN 裝置只能靠 CPE 做 NAT，總部也無法主動連到分店裝置。我們依 TS 23.501 §5.6.14 為 free5GC 加上 IPv4 framed routing：在 WebConsole 為 subscriber 的 DNN 設定 framed route，SMF 在 PFCP Create PDR 帶出 Framed-Route IE，UPF 交給 gtp5g，讓 192.168.10.0/24 整段經由 CPE 的單一 PDU session 雙向通訊，不做 NAT。在單一 VM 上以 network namespace 模擬分店與總部，e2e test 26/26 通過，兩台 LAN 裝置的 uplink 都用 TEID `0x00000002`、downlink 都用 `0x00000001`。3 個 negative test（拿掉 route、拿掉 DL mark、兩個 prefix）都如預期失敗，恢復後回到 26/26；WebConsole UI acceptance 16/16。

## 3. 背景與動機

### 3.1 Framed routing 是什麼

TS 23.501 §5.6.14 定義 framed routing：UE 後方有一個或多個 IP 網路（framed route），這些網路的封包經由該 UE 的 PDU session 傳送。Framed route 可以來自 subscription（UDM 的 `DnnConfiguration.ipv4FrameRouteList`，TS 29.503 `FrameRouteInfo`）。SMF 把它交給 UPF（TS 29.244 Framed-Route IE），UPF 依此接受 source 在該網段的 uplink，並把 destination 在該網段的 downlink 送進這個 session。

### 3.2 和其他做法的比較

| | CPE 後 NAT | 每台裝置一個 PDU session | **Framed routing** |
|---|---|---|---|
| DN 看到的 source IP | 全部是 UE IP | 每台裝置各自的 UE IP | **裝置自己的 LAN IP** |
| DN 主動連入 LAN 裝置 | 不行（要做 port forwarding） | 可以 | **可以** |
| 裝置需要 5G 模組 / SIM | 不需要 | 每台都需要 | **不需要** |
| PDU session 數 | 1 | 裝置數 | **1** |
| 核心網看得到 LAN 位址 | 看不到 | 看得到 | **看得到** |
| LAN 位址 | CPE 自訂（可與他處重疊） | 由 SMF 分配 | 由 subscription 指定 |

### 3.3 Use case：企業分店

分店 LAN（POS、監視器、印表機…）經 5G CPE 接到總部 DN。總部要能直接連到每台裝置（管理、收資料），也要在 log 中看到真實的裝置位址。NAT 無法讓總部主動連入；每台裝置一張 SIM 不實際。Framed routing 讓整個分店 LAN 只用一個 PDU session，又保留每台裝置的位址。

### 3.4 為什麼 free5GC 需要它

本 repo 的 upstream base 是 free5GC v4.3.0（`71e8508`）。它釘選的 SMF `9b8ac73` 與 UPF `616a4ff` 的 Go 原始碼中，沒有任何檔案提到 framed route（`git grep -ilE 'framed.?route'` 0 個檔案；我們的 fork 分別有 5 與 3 個）。WebConsole `c40b94b` 也沒有對應欄位。gtp5g 從 v0.10.0 起支援 framed route（commit `cd33e7e` "support framedRoute (#165)"），所以缺的是 control plane、UPF 與 UI 這三段。

## 4. 系統設計

### 4.1 架構

```mermaid
flowchart LR
  WC["WebConsole<br/>Framed Routes UI"] -->|"PUT subscriber"| DB[("MongoDB<br/>smData.dnnConfigurations<br/>.ipv4FrameRouteList")]
  DB --> UDR["UDR"]
  UDR -->|"Nudr sm-data"| UDM["UDM"]
  UDM -->|"Nudm_SDM sm-data"| SMF["SMF<br/>framed route V1"]
  UDR -->|"policy-data"| PCF["PCF"]
  PCF -->|"SM policy"| SMF
  SMF -->|"N4 PFCP<br/>Create PDR + Framed-Route IE"| UPF["UPF"]
  UPF -->|"netlink"| G5["gtp5g<br/>upfgtp"]
  AMF["AMF"] -->|"N11"| SMF
  GNB["gNB<br/>free-ran-ue"] -->|"N2"| AMF
  GNB <-->|"N3 GTP-U"| G5
  CPE["CPE = UE<br/>free-ran-ue in fr-cpe"] <-->|"radio (veth)"| GNB
  LAN["LAN 192.168.10.0/24<br/>fr-lan1, fr-lan2"] <--> CPE
  G5 <-->|"N6"| DN["DN 10.100.0.2<br/>fr-dn"]
```

### 4.2 PDU session 建立時 framed route 的路徑

```mermaid
sequenceDiagram
  autonumber
  participant WC as WebConsole
  participant DB as MongoDB
  participant UE as UE (CPE)
  participant GNB as gNB
  participant AMF
  participant SMF
  participant UDM
  participant UDR
  participant UPF
  participant G as gtp5g
  WC->>DB: smData ... ipv4FrameRouteList = [{ipv4Mask: 192.168.10.0/24}]
  UE->>GNB: PDU Session Establishment Request (NAS)
  GNB->>AMF: N2
  AMF->>SMF: Nsmf_PDUSession_CreateSMContext
  SMF->>UDM: GET /nudm-sdm/v2/{supi}/sm-data
  UDM->>UDR: GET /nudr-dr/v2/subscription-data/{supi}/20893/provisioned-data/sm-data
  UDR-->>UDM: 200 ... "ipv4FrameRouteList":[{"ipv4Mask":"192.168.10.0/24"}]
  UDM-->>SMF: 200 (same)
  Note over SMF: V1 check: exactly one IPv4 prefix
  SMF->>UPF: PFCP Session Establishment Request<br/>Create PDR 1 (UL, F-TEID 0x2), PDR 2 and 4 (DL)<br/>each with Framed-Route "192.168.10.0/24 0.0.0.0 1"
  UPF->>G: netlink: PDR with framed route
  UPF-->>SMF: Response, cause 1 (Request accepted)
  SMF->>AMF: N1N2 message (UL TEID 0x2)
  AMF->>GNB: PDU Session Resource Setup
  GNB-->>AMF: response (gNB DL TEID 0x1)
  AMF->>SMF: UpdateSMContext
  SMF->>UPF: PFCP Session Modification Request<br/>Update FAR: outer header TEID 0x1 to 127.0.0.2
  UPF-->>SMF: Response, cause 1
```

圖中有實際封包對應的步驟（run `20261207-162044-full`）：

- **SBI：** SMF→UDM 的 `GET .../sm-data`、UDM→UDR 的 `GET .../provisioned-data/sm-data`，以及兩個帶 `"ipv4FrameRouteList":[{"ipv4Mask":"192.168.10.0/24"}]` 的回應，是原始 control-plane capture 的 frame 859、872、879、882。這 4 個 frame 另存為 [`sbi-sm-data.pcap`](docs/evidence/20261207-162044-full/sbi-sm-data.pcap)（frame 1–4）；完整 capture 含認證資料，不放進 repo。
- **PFCP：** [`pfcp.pcap`](docs/evidence/20261207-162044-full/pfcp.pcap) frame 5（Establishment Request，capture 開始後 4.4188 s）、6（Response，cause 1）、7（Modification Request，outer header TEID `0x00000001` → 127.0.0.2）、8（Response，cause 1）。SMF N4 是 127.0.0.1，UPF 是 127.0.0.8。

### 4.3 Data path（逐跳）

**Uplink（LAN → DN）**

1. `fr-lan1`（192.168.10.11）的 default gateway 是 CPE 的 `fr-br-lan`（192.168.10.1）。
2. CPE 依 routing table 的 `default dev ueTun0` 把封包送進 `ueTun0`，不做 NAT（`fr-cpe` 的 nat table 是空的）。這是一般的 destination routing，沒有用 policy routing：CPE 只有這一個出口。
3. free-ran-ue 的 UE 經 radio（veth 上的 UDP）把封包交給 gNB；gNB 包成 GTP-U，TEID `0x00000002`，送到 UPF N3 127.0.0.8。
4. gtp5g 以 TEID 找到 UL PDR。PDI 除了 UE IP 還帶 framed route，source 比對時也比 framed route（`src/pfcp/pdr.c` 的 `ip_match_with_framed_routes`），所以 source 192.168.10.11 符合。
5. 解封裝後從 `upfgtp` 出來，經 host routing 到 `fr-dn-h`，DN 收到的 source 仍是 192.168.10.11。

**Downlink（DN → LAN）**

1. DN 送往 192.168.10.12；host routing：`192.168.10.0/24 dev upfgtp`。
2. mangle PREROUTING 先標上 mark `0x80000018`（4.4）。
3. gtp5g 依 framed route 找到 DL PDR，FAR 加上 outer header：TEID `0x00000001`，送到 gNB 127.0.0.2。
4. gNB → UE → `ueTun0`；CPE 依 `192.168.10.0/24 dev fr-br-lan` 送到 `fr-lan2`。

### 4.4 為什麼 downlink 需要 mark

gtp5g 處理 downlink（`src/gtpu/encap.c` 的 `gtp5g_handle_skb_ipv4`）時，預設用 destination IP 在 UE IP 的 hash table 找 PDR。只有 `skb->mark` 的 bit 31 被設起時，才改用 framed route 查詢，並以 mark 的低 6 bits 當 prefix 長度（`include/util.h`：`FRAMED_ROUTE_MARK_FLAG 0x80000000`，註解寫「For prefix /24, set mark to 0x80000018」）。沒有 mark 時，往 192.168.10.x 的封包找不到 PDR，不會被送出。

Lab 由 `setup-lab.sh upf`（`start-stack.sh` 會呼叫）設定：

```bash
ip route replace 192.168.10.0/24 dev upfgtp
iptables -t mangle -I PREROUTING 1 -d 192.168.10.0/24 -j MARK --set-mark 0x80000018 \
         -m comment --comment framed-routing-demo
```

Negative test N2 證明這一步是必要的（7.4）。目前由 host 設定，而不是 UPF 自動安裝，這是已知限制（10）。

### 4.5 相關規格

| 規格 | 內容 | 本專案對應 |
|---|---|---|
| TS 23.501 §5.6.14 | Framed routing 的架構與行為 | 整體設計 |
| TS 29.244 §5.16、Framed-Route IE | SMF 在 PDI 帶 framed route 給 UPF | PFCP Create PDR 的 Framed-Route IE（tshark 解為 IE Type 153） |
| TS 29.503 `FrameRouteInfo` | `DnnConfiguration.ipv4FrameRouteList[].ipv4Mask` | WebConsole 寫入、UDR/UDM 傳遞的欄位 |
| RFC 2865 Framed-Route | route 字串 `"<prefix> <gateway> <metric>"` | `"192.168.10.0/24 0.0.0.0 1"`；gateway `0.0.0.0` 表示以使用者自己的位址為 gateway |

## 5. 實作

### 5.1 SMF

> **TODO（SMF 負責組員撰寫）**
> 建議涵蓋：改了什麼、為什麼、關鍵函式與檔案、V1 限制、commit 連結。
> 目前使用的 commit：[`80c4fb6`](https://github.com/joshhandsome/smf/commit/80c4fb65b313953226b2c0b3a2adf7886ac467cd)

### 5.2 UPF

> **TODO（UPF 負責組員撰寫）**
> 建議涵蓋：改了什麼、為什麼、關鍵函式與檔案、V1 限制、commit 連結。
> 目前使用的 commit：[`355eff6`](https://github.com/joshhandsome/go-upf/commit/355eff6dc6905cfd95d4156560a2dcbf316063e8)

gtp5g 不需修改：framed route 從 v0.10.0 起就支援（`cd33e7e`），lab 使用 0.10.2。

### 5.3 WebConsole

分支 [`leeexperience/webconsole` `framed-route-c40b94b`](https://github.com/leeexperience/webconsole/tree/framed-route-c40b94b)：在 free5GC 釘選的 `c40b94b` 上加 3 個 commit。

| Commit | 內容 |
|---|---|
| [`8eb8d52`](https://github.com/leeexperience/webconsole/commit/8eb8d52c142e0356184de6e431982263d7944eb9) | feat: configure IPv4 framed routes per DNN |
| [`38e492b`](https://github.com/leeexperience/webconsole/commit/38e492bf8b07df116bf143964bf7ed74425bdc24) | fix(framed-route): unique element ids per slice and DNN |
| [`9165e7c`](https://github.com/leeexperience/webconsole/commit/9165e7ccd4e006fc8851d12f4a174c674912cbbd) | fix: do not enable static IPv4 when the stored DNN has none |

#### 問題

1. 原版 UI 沒有 framed route 欄位，只能用 mongosh 寫入。
2. 手動寫入的值會被 UI 清掉。UI 載入時把 API 物件轉成 form DTO（`mapFromSubscription`），儲存時用 `buildDnnConfiguration` 從 DTO **重建**整個 `DnnConfiguration`。原版 DTO 沒有這個欄位，所以只要在 UI 打開該 subscriber 並儲存（即使只改別的欄位），`ipv4FrameRouteList` 就消失。

實測（[`webconsole-checks`](docs/evidence/20261207-163655-webconsole-checks/)）：把帶 `ipv4FrameRouteList` 的已儲存 subscription 走一次「載入 → 儲存」，各版本用自己的 mapper（[`roundtrip.test.ts`](docs/evidence/20261207-163655-webconsole-checks/roundtrip.test.ts)）：

```
c40b94b: ROUNDTRIP before=[{"ipv4Mask":"192.168.10.0/24"}] after=null
9165e7c: ROUNDTRIP before=[{"ipv4Mask":"192.168.10.0/24"}] after=[{"ipv4Mask":"192.168.10.0/24"}]
```

#### 設計決策與理由

| 決策 | 理由 |
|---|---|
| **List UI，上限 1（option A）** | 資料模型本來就是 list（TS 29.503）。UI 做成 list，日後 SMF 支援多個 prefix 時只要改上限。上限 1 配合 SMF V1：超過時顯示 *"The current SMF (V1) supports only one IPv4 framed route per DNN."* 並擋下儲存（[截圖](#截圖)；UI 測試 S4、P4）。 |
| **Strict CIDR** | 只接受 canonical 形式，host bits 必須為 0。`192.168.10.5/24` 顯示 *"Host bits must be zero (did you mean 192.168.10.0/24?)"*（S5）。避免 SMF / gtp5g 對非 canonical 字串的處理不一致。 |
| **空值時省略欄位** | 沒有 route 時不寫 `[]`，直接省略 `ipv4FrameRouteList`（`buildIpv4FrameRouteList` 回傳 `undefined`）。資料與原版一致，SMF 不會看到空 list（S1b、S6）。 |
| **超過上限的資料完整顯示** | 載入時 `parseIpv4FrameRouteList` 保留所有已存項目，不截斷。DB 若有 2 個 prefix（例如 mongosh 寫入），UI 顯示 2 列和上限訊息，由使用者決定刪哪一個，不會默默丟資料。Negative test N3 的恢復步驟就是這樣做。 |
| **上限只在 frontend** | 上限是目前 SMF 的限制，不是資料模型的限制。Backend 照存，SMF 自己會拒絕（N3 證明 SMF 會擋）。 |
| **Backend 不改** | WebConsole backend 用 free5gc/openapi v1.3.0 的 model 解 JSON，`models/model_udm_sdm_dnn_configuration.go` 已有 `Ipv4FrameRouteList []Udm_SDM_FrameRouteInfo`（`json:"ipv4FrameRouteList,omitempty"`）。驗證：`git diff c40b94b 9165e7c -- backend` 為空；UI 測試 S1 經未修改的 backend 存入後，MongoDB 讀回 `['192.168.10.0/24']`。 |
| **Subscriber 與 profile 都支援** | Profile 是建立 subscriber 的範本；只做 subscriber 的話，從 profile 建出的 subscriber 會少了 route（P1–P4）。 |
| **從 profile 建立 subscriber 時繼承** | P5：由 profile 建立的 `imsi-208930000000003` 帶有 `['192.168.10.0/24']`。 |

#### 資料流

```
UI form（FormFramedRoute.tsx，每個 S-NSSAI × DNN 一組）
  → DTO：dnnConfigurations[dnn].ipv4FrameRouteList = [{ ipv4Mask: "192.168.10.0/24" }]（zod 驗證 CIDR 與上限）
  → buildDnnConfiguration → buildIpv4FrameRouteList（空則省略）
  → API JSON（webconsole.yaml / api.ts 的 FrameRouteInfo）
  → backend（openapi model，原樣存入）
  → MongoDB subscriptionData.provisionedData.smData
  → UDR → UDM（Nudm_SDM sm-data）→ SMF
```

MongoDB 中的實際內容（UI 測試 S1 存入後，[`db-S1-after-create.json`](docs/evidence/20261207-163332-ui-all/db-S1-after-create.json) 節錄）：

```json
"dnnConfigurations": { "internet": {
  "pduSessionTypes": { "defaultSessionType": "IPV4", ... },
  "sessionAmbr": { "uplink": "1000 Mbps", "downlink": "1000 Mbps" },
  "ipv4FrameRouteList": [ { "ipv4Mask": "192.168.10.0/24" } ] } }
```

SMF 收到的是同樣的 JSON 片段（4.2 的 SBI frame）。

#### 修改檔案

| 檔案 | 作用 |
|---|---|
| `frontend/src/lib/dtos/framed-route.ts` | 新增：上限常數與訊息、`ipv4CidrError`（strict CIDR）、zod schema、`buildIpv4FrameRouteList`、`parseIpv4FrameRouteList` |
| `frontend/src/lib/dtos/subscription.ts` | DTO 加欄位；`mapFromSubscription` 解析、`buildDnnConfiguration` 寫回；static IPv4 修正 |
| `frontend/src/lib/dtos/profile.ts` | 同上（profile）；static IPv4 修正 |
| `frontend/src/pages/SubscriberCreate/FormFramedRoute.tsx`、`ProfileCreate/FormFramedRoute.tsx` | 編輯 UI：每列一個 CIDR、DELETE、+FRAMED ROUTE、上限訊息 |
| `SubscriberFormSessions.tsx`、`ProfileFormSessions.tsx` | 把上面的元件放進每個 DNN 區塊 |
| `frontend/src/pages/Component/FramedRoutes.tsx`、`SubscriberRead.tsx`、`ProfileRead.tsx` | 詳細頁顯示 "Framed Routes (IPv4)" |
| `frontend/src/api/api.ts`、`frontend/webconsole.yaml` | API model 加 `ipv4FrameRouteList` / `FrameRouteInfo` |
| `frontend/src/lib/dtos/framed-route.test.ts`、`subscription.test.ts` | 單元測試 |

`38e492b`：subscriber 有多個 slice / DNN 時，元件的 DOM id 原本會重複，改為依 slice 與 DNN 產生。

#### 版本選擇：為什麼以 `c40b94b` 為基底

free5GC `71e8508` 釘選 WebConsole `c40b94b`。我們不用 upstream main（`20332f4`），因為兩者寫入 SM-policy 的 S-NSSAI key 格式不同（原始碼節錄：[`snssai-key-source.txt`](docs/evidence/20261207-163655-webconsole-checks/snssai-key-source.txt)）：

| 版本 | `smPolicySnssaiData` key 的產生方式 | sst=1, sd=010203 |
|---|---|---|
| WebConsole `c40b94b` | `s.sst.toString().padStart(2, "0") + s.sd` | `01010203` |
| WebConsole upstream main `20332f4` | `formatSMPolicySnssaiKey`：`` `${s.sst}-${sd}` `` | `1-010203` |
| 釘選的 PCF `GetSMPolicyDnnData` | 與 `SnssaiModelsToHex(snssai)` 比對（不分大小寫） | 只認 `01010203` |

症狀（開發期間在舊 base 上觀察到，見 [REPORT.md P6](framed-routing/docs/dev-log/REPORT.md)）：用新版 UI 存過 subscriber 後，PCF 報 "Can't find UE SM Policy Data in UDR"，SMF 回 400，AMF 回 403，PDU session 建不起來。改以 `c40b94b` 為基底後，lab subscriber 的 policy key 是 `01010203`（[`policy-key-db.txt`](docs/evidence/20261207-163655-webconsole-checks/policy-key-db.txt)），`start-stack.sh` 每次啟動都用 `policy-check` 檢查。

#### 附帶修正：static IPv4（`9165e7c`）

原版載入 DNN 時用 `enableStaticIpv4Address: value.staticIpAddress?.length !== 0`。沒有 static IP 的 DNN 存回後，`staticIpAddress` 不會出現在資料中；讀回時 `undefined !== 0` 為 true，於是一打開編輯頁，static IPv4 開關就被打開而位址為空，儲存時 backend 回 HTTP 400 "IPv4 address is required"（[REPORT.md P5](framed-routing/docs/dev-log/REPORT.md)）。這會擋住「編輯其他欄位後 route 仍保留」這個必要情境（UI 測試 S3），所以必須修。改為 `(value.staticIpAddress?.length ?? 0) > 0`。

驗證 bug 存在於 `c40b94b`：把 `9165e7c` 新增的 regression test 放到 `c40b94b` 上執行，結果 `1 failed`（`AssertionError: expected true to be false`，[`regression-on-c40b94b.txt`](docs/evidence/20261207-163655-webconsole-checks/regression-on-c40b94b.txt)）；在 `9165e7c` 上通過。

#### 單元測試（vitest）與 tsc

| | `c40b94b` | `9165e7c`（本專案） |
|---|---|---|
| vitest | 14 passed（2 個檔案） | **39 passed**（3 個檔案：framed-route 24、subscription 9、profile 6） |
| `tsc --noEmit` 錯誤 | 4 | 4（同樣 4 個，皆為既有：`ListItems.tsx` ×2、`SimpleListMenu.tsx`、`ChangePassword.tsx`） |

新增的測試涵蓋：空 list 省略、`[{ ipv4Mask }]` 格式、超過上限的資料完整保留、寫入 smData、編輯其他欄位時 route 保留（API → form → API）、resolver 接受 1 個 / 擋第 2 個 / 擋非法 CIDR、round trip、profile 繼承、static IPv4 regression。兩版的 `package.json` 與 `yarn.lock` 相同，兩次執行共用同一份 `node_modules`。輸出：[`vitest-9165e7c.txt`](docs/evidence/20261207-163655-webconsole-checks/vitest-9165e7c.txt)、[`vitest-c40b94b.txt`](docs/evidence/20261207-163655-webconsole-checks/vitest-c40b94b.txt)、[`tsc-9165e7c.txt`](docs/evidence/20261207-163655-webconsole-checks/tsc-9165e7c.txt)、[`tsc-c40b94b.txt`](docs/evidence/20261207-163655-webconsole-checks/tsc-c40b94b.txt)。

#### 截圖

取自 UI acceptance run `20261207-163332-ui-all`，只裁切 Framed Routes 區塊（不含 K/OPc）。

| 建立頁（S1） | 詳細頁（S2） |
|---|---|
| ![create](docs/images/webconsole-S1-create-form.png) | ![detail](docs/images/webconsole-S2-detail.png) |
| **編輯頁：第二個 route 被擋（S4）** | **編輯頁：CIDR 提示（S5）** |
| ![cap](docs/images/webconsole-S4-cap-blocked.png) | ![cidr](docs/images/webconsole-S5-invalid-cidr.png) |

## 6. 測試環境設計（模擬方法）

### 6.1 目標

在單一 VM 上重現「分店 CPE 後多台裝置 ↔ 總部 DN」，並讓結果可信：每個成功都必須是封包真的經過 UE、gNB、N3、UPF、N6，而不是 Linux 從旁邊繞過去。

### 6.2 拓樸與位址

```mermaid
flowchart LR
  subgraph LAN1["fr-lan1 (branch device)"]
    L1["fr-v-lan1-n<br/>192.168.10.11"]
  end
  subgraph LAN2["fr-lan2 (branch device)"]
    L2["fr-v-lan2-n<br/>192.168.10.12"]
  end
  subgraph CPE["fr-cpe (CPE = UE router)"]
    BR["fr-br-lan<br/>192.168.10.1"]
    TUN["ueTun0<br/>UE IP 10.60.0.1"]
    RN["fr-cpe-n<br/>10.200.1.2"]
    BR -->|"default dev ueTun0"| TUN
  end
  subgraph HOST["host (gNB + 5GC)"]
    RH["fr-cpe-h<br/>10.200.1.1"]
    GNB["gNB free-ran-ue<br/>N2/N3 127.0.0.2"]
    AMF["AMF N2<br/>127.0.0.18"]
    SMF["SMF N4<br/>127.0.0.1"]
    UPF["UPF + gtp5g<br/>N3/N4 127.0.0.8<br/>upfgtp"]
    DH["fr-dn-h<br/>10.100.0.1"]
  end
  subgraph DN["fr-dn (HQ DN)"]
    D["fr-dn-n<br/>10.100.0.2"]
  end
  L1 --- BR
  L2 --- BR
  TUN -.->|"UE traffic (UDP)"| RN
  RN ---|"veth = radio"| RH
  RH --- GNB
  GNB ---|"N2 SCTP"| AMF
  GNB ---|"N3 GTP-U"| UPF
  SMF ---|"N4 PFCP"| UPF
  UPF ---|"N6"| DH
  DH --- D
```

文字版：

```
fr-lan1 192.168.10.11 ─┐  ┌──────────── fr-cpe（CPE = UE router）────────────┐
fr-lan2 192.168.10.12 ─┴──┤ fr-br-lan 192.168.10.1 ── ueTun0 (UE 10.60.0.1)   │
                          │                 fr-cpe-n 10.200.1.2               │
                          └──────────────────────┬───────────────────────────┘
                                                 │ veth（radio）
host: fr-cpe-h 10.200.1.1 ── gNB 127.0.0.2 ──N2──> AMF 127.0.0.18
                                       └──N3 GTP-U──> UPF 127.0.0.8 (gtp5g upfgtp) <──N4── SMF 127.0.0.1
                                                      │ 192.168.10.0/24 dev upfgtp + mark 0x80000018
host: fr-dn-h 10.100.0.1 ──────────────────────────── fr-dn（總部 DN）10.100.0.2
```

| Namespace / 位置 | 真實世界的角色 |
|---|---|
| `fr-lan1`、`fr-lan2` | 分店 LAN 裡的裝置 |
| `fr-cpe` | 分店的 5G CPE：LAN gateway、router，同時是 UE |
| host | 基地台（gNB）與 5G 核心網（AMF、SMF、UPF、UDM、UDR、PCF…） |
| `fr-dn` | 總部網路（DN） |

所有名稱與位址都在 [`framed-routing/lab.env`](framed-routing/lab.env)。

### 6.3 模擬元件

- **free-ran-ue（`44abc3f`）** 同時提供 UE 與 gNB。gNB 在 host，N2 連 AMF、N3 連 UPF；UE 跑在 `fr-cpe` namespace，建立 `ueTun0`。
- **為什麼 UE 要放在 `fr-cpe`：** 如果 `ueTun0` 和 UPF 的 `upfgtp` 在同一個 routing table（host），兩邊都有往 192.168.10.0/24 或 DN 的路徑，封包可能在 kernel 內直接繞過核心網。UE 放進 `fr-cpe` 後，CPE 的 routing table 只有 LAN 與 `ueTun0` 兩個出口，host 往 LAN 只有 `upfgtp`。
- **Radio link 用 veth 模擬：** `fr-cpe-n`（10.200.1.2）↔ `fr-cpe-h`（10.200.1.1）。UE 與 gNB 間的使用者資料在這條 veth 上是 free-ran-ue 自己的 UDP（6.6 有實測）。

### 6.4 CPE router 設定（`setup-lab.sh base` 與 `cpe`）

| 設定 | 值 |
|---|---|
| LAN bridge 與 gateway | `fr-br-lan` 192.168.10.1/24；`fr-v-lan1`、`fr-v-lan2` 是 bridge port |
| LAN 裝置 | `default via 192.168.10.1` |
| 轉送 | `net.ipv4.ip_forward = 1` |
| 進 UE tunnel | `ip route replace default dev ueTun0`（UE 起來後設定） |
| NAT | 無（`iptables -t nat -S` 只有預設 policy；e2e E7 檢查） |
| rp_filter | `all`、`default`、`fr-br-lan`、`fr-cpe-n`、`ueTun0` 設為 0（e2e E2 檢查 0 或 2） |

### 6.5 Host 端設定

| 設定 | 原因 |
|---|---|
| `ip route 192.168.10.0/24 dev upfgtp` + mangle `MARK 0x80000018`（`setup-lab.sh upf`） | DL 進 gtp5g，並以 framed route 查 PDR（4.4） |
| `FORWARD` 加上 `upfgtp ↔ fr-dn-h` 的 ACCEPT（帶 comment `framed-routing-demo`） | VM 上有 Docker，FORWARD policy 是 DROP |
| `ip route add local 127.0.0.2/32 dev lo src 127.0.0.8 table local`（`setup-lab.sh base`） | 單機 loopback 的 N3 source address 問題，見下 |

**單機 N3 的 source address：** upstream config 的 UPF N3 是 127.0.0.8。gtp5g 送 DL GTP-U 時使用 kernel route 選的 source，在 loopback 上預設是 127.0.0.1。free-ran-ue gNB 的 N3 socket 是 `net.DialUDP` 連到 `upfN3Ip` 的 connected socket，只收來自 127.0.0.8 的封包，所以 DL 全部被丟掉：第一次在本 repo 跑 e2e 是 14/26，uplink 正常、沒有任何 downlink（`framed-routing/results/20261207-155535-full`，N3 capture 中 DL 的 outer source 是 127.0.0.1）。加上這條 local route 後，往 127.0.0.2 的封包以 127.0.0.8 為 source。這只是單機 lab 的問題，`config/` 沒有修改。

### 6.6 為什麼結果可信（防止「假成功」）

| 風險 | 檢查 | 結果（[`20261207-163809-validity`](docs/evidence/20261207-163809-validity/routes.txt)） |
|---|---|---|
| CPE 不經 UE，直接把封包送給 host | `fr-cpe` 的 route 與 route lookup | 只有 `default dev ueTun0`；`ip route get 10.100.0.2 from 192.168.10.11 iif fr-br-lan` → `dev ueTun0` |
| Host 不經 UPF，直接把 DN 的回應送給 LAN | host route lookup | `ip route get 192.168.10.11 from 10.100.0.2 iif fr-dn-h` → `dev upfgtp`；經 `fr-cpe-h` 往 192.168.10.x 的 route：0 條 |
| Radio veth 上出現明文 LAN 流量（表示繞過 UE/gNB） | 在 `fr-cpe-h` 上抓 lan1 的 3 次 ping | 8 個封包：2 個 ARP、6 個 UDP（10.200.1.2 ↔ 10.200.1.1:31414），**明文 ICMP 0 個**（[`radio.pcap`](docs/evidence/20261207-163809-validity/radio.pcap)） |
| 有人做 NAT | `fr-cpe` nat table、host POSTROUTING、DN 看到的 source | `fr-cpe` 無 NAT rule；host 只有 Docker 的 `-s 172.17.0.0/16 ... MASQUERADE`；DN 看到 192.168.10.11 / .12（7.2） |
| N3 的 GTP 封包與 DN 收到的封包其實無關 | 同一個 ICMP（id 34577 seq 1）在 4 個 capture 的時間 | 下表：時間嚴格遞增，request 與 reply 各對應一個 GTP 封包 |

同一個 ping 依序經過各 capture 點（[`trace-lan1-seq1.txt`](docs/evidence/20261207-162044-full/trace-lan1-seq1.txt)；時間是 epoch 秒 1796631653.xxx）：

| 位置 | frame | 時間（.xxx） | 封包 | TEID | 與上一跳相差 |
|---|---|---|---|---|---|
| `fr-v-lan1`（CPE LAN port） | 1 | .849051 | 192.168.10.11 → 10.100.0.2 request | – | – |
| `ueTun0` | 7 | .849065 | 同上 | – | 14 µs |
| N3 | 7 | .849496 | 同上（在 GTP-U 內） | `0x00000002` | 431 µs |
| N6 `fr-dn-h` | 8 | .849556 | 同上（明文） | – | 60 µs |
| N6 `fr-dn-h` | 9 | .852339 | 10.100.0.2 → 192.168.10.11 reply | – | 2783 µs |
| N3 | 8 | .852381 | 同上（在 GTP-U 內） | `0x00000001` | 42 µs |
| `ueTun0` | 8 | .852716 | 同上 | – | 335 µs |
| `fr-v-lan1` | 2 | .852746 | 同上 | – | 30 µs |

### 6.7 可重現性

- **版本固定：** submodule 釘在確切 commit（12）；free-ran-ue 由 [`build-fru.sh`](framed-routing/build-fru.sh) 用 `git archive` 從 `44abc3f` 建置並記錄 sha256；gtp5g ≥ 0.10.0（測試用 0.10.2）。完整版本表見 [framed-routing/README.md](framed-routing/README.md#versions)。
- **設定由 `lab.env` 產生：** [`gen-config.sh`](framed-routing/gen-config.sh) 從 free-ran-ue 的 template 產生 gNB / UE 設定，放在 gitignored 的 `generated/`（含 K/OPc）。Lab 使用 upstream `config/`，不需要 patch（[config-snapshot/README.md](framed-routing/config-snapshot/README.md)）。
- **`start-stack.sh` 的 preflight checks**（任一項不符就拒絕啟動）：
  1. `lab.env` 與 `config/amfcfg.yaml`（N2）、`upfcfg.yaml` 與 `smfcfg.yaml`（N3）一致；
  2. 核心網沒有在跑、lab namespace 已建立、N3 source route 存在；
  3. `bin/smf`、`bin/upf`、WebConsole 是用 repo 目前的 submodule commit 建置（比對 `make` 寫進 binary 的 commit），`public/` 含 Framed Routes UI；
  4. free-ran-ue binary 是 `44abc3f` 的建置（`build-fru.sh verify`）；
  5. subscriber 的 SM policy data 能被 UDR/PCF 讀到（`subscriber.sh policy-check`）。
- **乾淨 teardown：** 所有 iptables rule 都帶 comment `framed-routing-demo`，`teardown.sh` 逐條刪除、從不 flush table；namespace、veth 與 local route 也一併移除。

### 6.8 腳本一覽

| 腳本 | 說明 |
|---|---|
| `lab.env`、`lib.sh` | 所有名稱、位址、路徑；共用函式（含 build check、N3 source route） |
| `setup-lab.sh` | `base`：namespace、veth、bridge、sysctl、FORWARD、N3 source route；`upf`：route + DL mark；`cpe`：CPE 進 `ueTun0` 的 route；`unmark`：只拿掉 mark（negative test 用） |
| `teardown.sh` | 只移除 lab 建立的東西 |
| `start-stack.sh`、`stop-stack.sh` | 啟動 / 停止核心網（`run.sh`，含 control-plane pcap）、gNB、UE；preflight checks |
| `gen-config.sh`、`build-fru.sh` | 產生 free-ran-ue 設定；建置固定版本的 free-ran-ue |
| `subscriber.sh` | 查看 / 備份 lab subscriber；`policy-check` |
| `webconsole.sh` | 建置 / 啟動 / 停止 WebConsole |
| `e2e.sh` | 26 項 e2e test；存 PFCP、N3、N6、CPE LAN port、`ueTun0` 的 pcap 與系統狀態 |
| `negative.sh` | N1 no-route、N2 no-mark、N3 two-prefixes：破壞 → 檢查失敗 → 恢復 → e2e 26/26 |
| `show-interfaces.sh` | 讀一個 run 的 pcap，逐 interface（N4、N3、N6、CPE）列出證據與 PASS/FAIL；`--live` 現場抓 |
| `demo.sh` | 給人看的 6 步驟證明（`--pause`、`--why`） |
| `ui_acceptance.py`、`webdriver.py` | WebConsole UI acceptance（headless Firefox + geckodriver，不用 Selenium） |

## 7. 驗證與有效性

### 7.1 驗證主張

| # | 主張 | 證據 | 測試 |
|---|---|---|---|
| C1 | 設定經 UI 寫入 subscription | MongoDB smData 有 `ipv4FrameRouteList`；UI 測試的 DB snapshot | E6；UI S1、S3、P1、P5 |
| C2 | N4 帶 Framed-Route | PFCP Create PDR 1（UL）、2、4（DL）都帶 `192.168.10.0/24 0.0.0.0 1`；cause 1 | P1；`show-interfaces.sh` N4 |
| C3 | LAN 的 UL / DL 經 N3 | N3 capture 中 inner 為 192.168.10.11 / .12 的雙向 GTP-U 封包 | T.n3、T.n3b；N3 段 |
| C4 | 同一個 TEID = 單一 PDU session | 兩台裝置 UL 都是 `0x00000002`、DL 都是 `0x00000001`，且等於 N4 的 F-TEID 與 outer header TEID | N3 段 |
| C5 | N6 無 NAT | DN 看到 192.168.10.x；N6 上沒有 GTP-U；DN 的對端只有 UE 與 192.168.10.x | T2.nat、T6.nat、T.n6；N6 段 |
| C6 | DN 可以主動連入 | DN 發起的 ping 與 TCP 成功 | T3、T5、T7、T9 |
| C7 | 多台裝置各自可達 | DN 對每台裝置的 TCP 連線收到各自不同的回應 | T.distinct |
| C8 | CPE 是 router 而不是 NAT | 每個 LAN port 只有自己的裝置；兩台裝置以自己的位址經過 `ueTun0` | E7；CPE 段 |
| C9 | 這個功能是成功的原因（causality） | 拿掉 route 或 mark 就失敗，加回來就成功 | negative N1、N2、N3（7.4） |

### 7.2 各 interface 結果

以下是 `./show-interfaces.sh` 對 e2e run `20261207-162044-full` 的輸出節錄（完整輸出：[`interfaces.txt`](docs/evidence/20261207-162044-full/interfaces.txt)；pcap 在同一目錄）。四段全部 PASS。

**N4（PFCP）** — 預期：Establishment Request 的 UL 與 DL Create PDR 都帶 Framed-Route，Response cause 1。

```
  Session Establishment Request (frame 5), Create PDRs:
    PDR  direction  F-TEID       UE IP       SDF filter                           Framed-Route
    1    UL(Access) 0x00000002   10.60.0.1   permit out ip from any to assigned   192.168.10.0/24 0.0.0.0 1
    2    DL(Core)   -            10.60.0.1   permit out ip from any to assigned   192.168.10.0/24 0.0.0.0 1
    4    DL(Core)   -            10.60.0.1   permit out ip from 1.1.1.1/32 to assigned 192.168.10.0/24 0.0.0.0 1
  Session Establishment Response (frame 6): cause 1 (Request accepted)
  Session Modification Request  (frame 7): DL FAR outer header -> gNB 127.0.0.2, TEID 0x00000001
  Session Modification Response (frame 8): cause 1 (Request accepted)
  PASS  Framed-Route '192.168.10.0/24 0.0.0.0 1' in the UL and DL Create PDRs; session accepted
  pcap: .../pfcp.pcap   frames: 5,6,7,8
```

PDR 4 對應 subscriber 的 flow rule `1.1.1.1/32`，同樣帶 framed route。

**N3（GTP-U）** — 預期：兩台裝置的流量都在 GTP-U 內，而且**共用同一組 TEID**。

```
    dir TEID        outer src > dst           inner src > dst               pkts  frames
    UL  0x00000002  127.0.0.2 > 127.0.0.8     10.60.0.1 > 10.100.0.2           3  1,3,5
    UL  0x00000002  127.0.0.2 > 127.0.0.8     192.168.10.11 > 10.100.0.2      14  7,9,11,14,16,18,19,21,… (+6)
    UL  0x00000002  127.0.0.2 > 127.0.0.8     192.168.10.12 > 10.100.0.2      14  36,38,40,43,45,47,48,50,… (+6)
    DL  0x00000001  127.0.0.8 > 127.0.0.2     10.100.0.2 > 10.60.0.1           3  2,4,6
    DL  0x00000001  127.0.0.8 > 127.0.0.2     10.100.0.2 > 192.168.10.11      15  8,10,12,13,15,17,20,22,… (+7)
    DL  0x00000001  127.0.0.8 > 127.0.0.2     10.100.0.2 > 192.168.10.12      14  37,39,41,42,44,46,49,52,… (+6)
    fr-lan1  192.168.10.11  UL TEID 0x00000002   DL TEID 0x00000001
    fr-lan2  192.168.10.12  UL TEID 0x00000002   DL TEID 0x00000001
    SAME TEID for every LAN device: UL 0x00000002, DL 0x00000001 -> one PDU session carries all of them
    UL TEID = N4 UL PDR F-TEID 0x00000002. DL TEID = N4 outer header TEID 0x00000001.
  PASS  LAN traffic in both directions inside GTP-U; all devices share one UL and one DL TEID
```

UE 自己（10.60.0.1）和兩台 LAN 裝置用同一組 TEID，也就是同一個 PDU session。我們也用 tcpdump 直接看原始位元組核對：frame 7 的 GTP header 是 `32ff 0058 0000 0002`（TEID `0x00000002`）；送往 UPF 的 GTP-U 共 31 個（3 + 14 + 14），送往 gNB 的共 32 個（3 + 15 + 14）。

**N6（`fr-dn-h`）** — 預期：裝置 ↔ DN 是明文 IP、用裝置自己的位址，沒有 GTP header，也沒有被換成 UE IP。

```
    src > dst (as seen on N6)       proto  pkts  frames
    10.60.0.1 > 10.100.0.2          ICMP      3  2,4,6
    10.100.0.2 > 10.60.0.1          ICMP      3  3,5,7
    192.168.10.11 > 10.100.0.2      ICMP      6  8,10,12,15,17,19
    10.100.0.2 > 192.168.10.11      ICMP      6  9,11,13,14,16,18
    192.168.10.11 > 10.100.0.2      TCP       8  20,22,24,25,28,30,33,35
    10.100.0.2 > 192.168.10.11      TCP       9  21,23,26,27,29,31,32,34,… (+1)
    192.168.10.12 > 10.100.0.2      ICMP      6  38,40,42,45,47,49
    10.100.0.2 > 192.168.10.12      ICMP      6  39,41,43,44,46,48
    192.168.10.12 > 10.100.0.2      TCP       8  50,52,53,55,57,59,62,64
    10.100.0.2 > 192.168.10.12      TCP       8  51,54,56,58,60,61,63,65
    GTP-U packets on N6: 0.  Peers of the DN other than UE / 192.168.10.x: none
    (2 packet(s) not to/from the DN, e.g. the host's own mDNS, ignored)
  PASS  every LAN device <-> DN in plain IP with its own address: no GTP header, no NAT to the UE IP
```

**CPE / LAN** — 預期：每個 LAN port 只有自己的裝置；兩台裝置都以自己的位址經過 `ueTun0`。

```
    fr-v-lan1   (fr-lan1 192.168.10.11)  to DN  14 pkts, from DN  15 pkts   frames 1,3,5,8,10,12,13,15,… (+21)
    fr-v-lan2   (fr-lan2 192.168.10.12)  to DN  14 pkts, from DN  14 pkts   frames 1,3,5,8,10,12,13,15,… (+20)
    ueTun0 (the UE's tunnel; every packet here goes through the one PDU session):
      192.168.10.11 > 10.100.0.2        14  7,9,11,14,16,18,19,21,… (+6)
      10.100.0.2 > 192.168.10.11        15  8,10,12,13,15,17,20,24,… (+7)
      192.168.10.12 > 10.100.0.2        14  36,38,40,43,45,47,48,50,… (+6)
      10.100.0.2 > 192.168.10.12        14  37,39,41,42,44,46,49,53,… (+6)
  PASS  each LAN port carries only its device; both devices' packets cross ueTun0 with their own addresses (routed, no NAT)
```

各段封包數互相吻合，例如 fr-lan1 的 UL：LAN port 14、`ueTun0` 14、N3 14。`--live` 模式（一次 lan1 → DN、一次 DN → lan2）同樣四段 PASS，兩台裝置的 UL 都是 `0x00000002`、DL 都是 `0x00000001`：[`20261207-162159-live/interfaces.txt`](docs/evidence/20261207-162159-live/interfaces.txt)。

### 7.3 e2e test：26 項

Run `20261207-162044-full`：**26 passed, 0 failed**（[`summary.txt`](docs/evidence/20261207-162044-full/summary.txt)）。Negative test 每次恢復後的 e2e 也都是 26/26（`20261207-162635-full`、`20261207-162810-full`、`20261207-163157-full`）。

| 群組 | 項目 | 目的 | 結果 |
|---|---|---|---|
| 環境 | E1 host ip_forward、E2 rp_filter、E3 FORWARD ACCEPT、E4 恰好一條 DL mark rule（只針對 192.168.10.0/24，不含 UE pool 10.60.0.0/16）、E5 UE 設定與 subscriber 一致、E6 MongoDB 有 route、E7 CPE 無 NAT | 確認測試前提成立，避免環境問題造成假成功或假失敗 | 7/7 |
| Control plane | P1 PFCP Establishment 帶 Framed-Route、P2 PDU session 建立（UE IP 10.60.0.1） | C2 | 2/2 |
| UE 基準 | T1 UE → DN ping | 確認 session 本身正常，用來區分「session 壞」與「framed route 壞」 | 1/1 |
| LAN 裝置（2 台各一組） | T2/T6 UL ping、T2.nat/T6.nat DN 看到裝置位址、T3/T7 DN 主動 ping、T3.src/T7.src 裝置看到 DN 位址、T4/T8 UL TCP、T5/T9 DN 主動 TCP（回應帶裝置身分） | C3、C5、C6 | 12/12 |
| 多裝置 | T.distinct DN 收到每台裝置不同的回應（2/2） | C7 | 1/1 |
| Interface | T.n3 UL GTP-U 送到 127.0.0.8:2152、T.n3b 沒有送到其他 UPF 位址、T.n6 N6 只出現 DN / UE / framed 位址 | C3、C5 | 3/3 |

### 7.4 Negative tests

Run `20261207-162226-negative`：**OVERALL: PASS**（[`summary.txt`](docs/evidence/20261207-162226-negative/summary.txt)）。每一項都是：破壞 → 確認預期的項目失敗、其餘仍通過 → 恢復 → e2e 26/26。

| 測試 | 破壞方式 | 觀察到的失敗 | 恢復後 |
|---|---|---|---|
| **N1 no-route** | 在 UI 刪除 framed route，重建 session | e2e 11/26（`20261207-162409-full`）。失敗：E6、P1、T2–T9 及其 .nat / .src、T.distinct；T1（UE 自己）仍通過。PFCP 中 Framed-Route 0 次；DN 收到 LAN 封包 0 個。`show-interfaces.sh`：N4 FAIL（PDR 沒有 Framed-Route），N3 只有 LAN 的 UL、沒有 DL，N6 FAIL，CPE FAIL（[interfaces.txt](docs/evidence/20261207-162409-full/interfaces.txt)） | 在 UI 加回 route → 26/26 |
| **N2 no-mark** | `setup-lab.sh unmark`（route 保留，只拿掉 mark） | e2e 14/26（`20261207-162712-full`）。失敗：E4、T2、T3、T3.src、T4–T9、T7.src、T.distinct。DN 收到 LAN 的 echo request 3 個（T2.nat / T6.nat 通過，source 正確），但 lan1 收到 DN 主動的封包 0 個。`show-interfaces.sh`：N4 PASS、N6 PASS，N3 只有 LAN 的 UL、DL TEID none（[interfaces.txt](docs/evidence/20261207-162712-full/interfaces.txt)） | `setup-lab.sh upf` → 26/26 |
| **N3 two-prefixes** | 用 mongosh 寫入 192.168.10.0/24 與 192.168.20.0/24 | SMF：`apply sm policy decision error: framed route V1 requires exactly one IPv4 prefix`；UE：`error read NAS PDU Session Establishment Accept: EOF`；PFCP Framed-Route IE 0 個；SBI 中 192.168.20.0/24 出現 2 次（資料確實送到 SMF）。（[SMF log](docs/evidence/20261207-162226-negative/smf-framed-route.log)、[UE log](docs/evidence/20261207-162226-negative/ue-errors.log)） | 在 UI 打開 subscriber（顯示 2 列與上限訊息），刪掉多的一列並儲存 → 26/26 |

這三項證明兩件事：

1. **Causality：** 同一個環境、同一個 session，只要拿掉 framed route（N1）或 DL mark（N2），LAN 流量就斷；加回來就通。成功是這個功能造成的，不是環境中的其他路徑。而且失敗範圍和設計預期一致：N1 中 UE 自己的流量仍正常，N2 中 UL 仍到得了 DN。
2. **測試本身會失敗：** e2e 不是永遠通過，它偵測得到 route、mark 與 SMF 限制的問題。

### 7.5 UI acceptance：16 項

Run `20261207-163332-ui-all`：**16 passed, 0 failed**（[`summary.txt`](docs/evidence/20261207-163332-ui-all/summary.txt)）。

| 項目 | 內容 |
|---|---|
| UI0 | 以 admin 登入 |
| S1、S1b | 經 UI 建立 subscriber，smData 有 `['192.168.10.0/24']`；沒有 route 的 DNN 不出現該欄位 |
| S2 | 詳細頁顯示 route |
| S3 | 編輯 AMBR 與 5QI 後 route 保留（uplink 300 Mbps、5QI 8） |
| S4 | 第二個 route 被擋：顯示上限訊息、停在表單、DB 不變 |
| S5 | 非 canonical CIDR 被擋：提示 `did you mean 192.168.10.0/24?`，DB 不變 |
| S6 | 在 UI 刪除 route 後欄位被省略，其他修改保留 |
| S7 | 刪除測試 subscriber |
| P1–P4 | Profile 的建立、詳細頁、編輯後 route 保留、上限 |
| P5 | 由 profile 建立的 subscriber 繼承 route |
| P6 ×2 | 刪除測試 subscriber 與 profile |

截圖見 [5.3](#截圖)。

### 7.6 有效性的限制（threats to validity）

- **單機 loopback，不是實體網路：** N2 / N3 / N4 都在 127.0.0.x，radio 是 veth，沒有 MTU、延遲、掉包等實體網路因素；也因此需要 6.5 的 N3 source route。
- **模擬 RAN：** free-ran-ue 不是真的 UE / gNB，沒有無線、mobility、handover。
- **未測效能與規模：** 只有 2 台 LAN 裝置、ping 與短 TCP 連線；沒有 throughput、大量裝置或多 session 的測試。
- **只測 IPv4、單一 prefix：** 這是 SMF V1 的限制；多 prefix 只測了「會被拒絕」（N3）。
- **DL mark 由 lab 設定：** 正式部署需要由 UPF 或 gtp5g 處理（10）。

## 8. Demo

**影片：** [docs/video.md](docs/video.md)（連結待補；影片不放進 git）。

影片預定內容：

1. 拓樸介紹（6.2）：分店 LAN、CPE、gNB 與核心網、總部 DN。
2. WebConsole：打開 subscriber `imsi-208930000000001`，在 DNN `internet` 設定 Framed Routes `192.168.10.0/24`；示範上限訊息與 CIDR 提示。錄影時不顯示 K/OPc。
3. 啟動 lab 與核心網。
4. `sudo ./demo.sh --pause`：逐步顯示設定、PFCP IE、route 與 mark、UL（DN 看到裝置位址）、DL（DN 主動連入）、每台裝置不同的回應。
5. `sudo ./show-interfaces.sh --live`：逐 interface 顯示 N4、N3（兩台裝置同一個 TEID）、N6、CPE，全部 PASS；在 Wireshark 打開列出的 frame。
6. `sudo ./demo.sh --why`：拿掉 mark → DL 斷 → 恢復。

現場重現（在 `framed-routing/` 下，WebConsole 已建置）：

```bash
sudo ./setup-lab.sh base
./webconsole.sh start
sudo ./start-stack.sh > /tmp/start.log 2>&1; tail -1 /tmp/start.log
sudo ./demo.sh --pause
sudo ./show-interfaces.sh --live
sudo ./e2e.sh full
sudo ./stop-stack.sh && ./webconsole.sh stop && sudo ./teardown.sh
```

錄影細節（終端機、Wireshark、資料來源）見 [handover.md §5](framed-routing/handover.md)。

## 9. 遇到的問題與解法

| 症狀 | 根因 | 解法 |
|---|---|---|
| 設定都對，SMF / UPF 卻和 upstream 一樣，PFCP 沒有 Framed-Route | `bin/smf`、`bin/upf` 是切換 submodule 之前建置的舊 binary | `make -B smf upf`；`start-stack.sh` 比對 binary 內的 commit 與 submodule，不符就拒絕啟動 |
| gNB 連不到 AMF，或 GTP-U 送到錯的位址 | free-ran-ue 設定的 `amfN2Ip`、`upfN3Ip` 與核心網不一致 | 由 `lab.env` 經 `gen-config.sh` 產生設定；`start-stack.sh` 檢查與 `config/` 一致 |
| gNB：`initial context setup: missing mandatory IE`，沒有 `ueTun0` | free-ran-ue binary 是由有本地修改的原始碼建置（NAS Follow-On Request = 0） | `build-fru.sh` 從 `44abc3f` 的 `git archive` 乾淨建置並記錄 sha256；其他 binary 一律拒絕 |
| UE ping 正常，LAN ↔ DN 不通，FORWARD 的 policy DROP 計數增加 | VM 上的 Docker 把 FORWARD policy 設成 DROP | 加上帶 tag 的 `upfgtp ↔ fr-dn-h` ACCEPT rule（e2e E3 檢查） |
| LAN → DN 的 request 到得了，回應回不來 | gtp5g 的 DL framed route 查詢需要 `skb->mark`（4.4） | `setup-lab.sh upf` 加 route 與 mark（e2e E4、negative N2） |
| 在 UI 存過 subscriber 後：PCF "Can't find UE SM Policy Data in UDR"，SMF 400，AMF 403 | 新版 WebConsole 寫 `1-010203`，釘選的 UDR / PCF 只認 `01010203` | WebConsole 改以 `c40b94b` 為基底（5.3）；`start-stack.sh` 的 `policy-check` |
| 換成 upstream N3 位址後，uplink 正常、完全沒有 downlink（e2e 14/26） | gtp5g DL 的 source 是 127.0.0.1，gNB 的 connected UDP socket 只收 127.0.0.8 | host local route 讓往 127.0.0.2 的封包以 127.0.0.8 為 source（6.5） |

詳細過程見 [REPORT.md §4](framed-routing/docs/dev-log/REPORT.md) 與 [NOTES.md](framed-routing/docs/dev-log/NOTES.md)。

## 10. 限制與未來工作

| 項目 | 現況 | 未來 |
|---|---|---|
| 多個 prefix | SMF V1 只接受一個 IPv4 prefix；UI 上限 1 | SMF 支援多個 prefix 後，UI 只需調整上限 |
| IPv6 | 不支援（`ipv6Prefix` 欄位存在但未使用） | IPv6 framed route（Framed-IPv6-Route） |
| 多個 UPF / ULCL | 只支援單一 UPF | 在 ULCL / I-UPF 拓樸中選對 PSA 並下發 framed route |
| Route 與 mark | 由 host（lab script）設定 | 由 UPF 隨 session 安裝 / 移除，或讓 gtp5g 不需 mark 就能以 framed route 查 DL |
| Subscription 變更 | 在 UI 修改 route 後要重建 session 才生效 | SMF 收到 UDM 通知後送 PFCP Session Modification |
| PCF 整合 | Framed route 只來自 UDM subscription | 由 PCF policy 或 DN-AAA 提供 framed route |

## 11. 重現方式

需求：Ubuntu 22.04 / 24.04、Go、Node 20（corepack）、MongoDB、[free5GC 的一般需求](https://free5gc.org/guide/)；gtp5g **≥ 0.10.0**（測試用 0.10.2）；lab 另需 tcpdump、tshark、nc、rsync、jq，以及另外 clone 的 [free-ran-ue](https://github.com/free-ran-ue/free-ran-ue)（預設 `~/free-ran-ue`）。UI 測試需要 Firefox 與 geckodriver。

```bash
git clone --recursive https://github.com/leeexperience/free5gc-framed-routing.git
cd free5gc-framed-routing
make                                            # 所有 NF（預設 target；WebConsole 在下面建置）

# gtp5g >= 0.10.0（已安裝可略過：modinfo gtp5g | grep ^version）
git clone https://github.com/free5gc/gtp5g.git ~/gtp5g && (cd ~/gtp5g && make && sudo make install) && sudo modprobe gtp5g

cd framed-routing
git clone https://github.com/free-ran-ue/free-ran-ue.git ~/free-ran-ue   # 若還沒有
./build-fru.sh                                  # free-ran-ue 44abc3f -> framed-routing/bin/
(cd ../webconsole/frontend && corepack enable && yarn install)
./webconsole.sh build && ./webconsole.sh start  # http://127.0.0.1:5000（admin / free5gc）

sudo ./setup-lab.sh base
./ui_acceptance.py lab-set                      # 經 UI 設定 lab subscriber 的 framed route（subscriber 需先存在）
sudo ./start-stack.sh > /tmp/start.log 2>&1; tail -1 /tmp/start.log
sudo ./e2e.sh full                              # 預期：TOTAL: 26 passed, 0 failed  (<results 目錄>)
./show-interfaces.sh results/<該目錄>           # 或：sudo ./show-interfaces.sh --live
sudo ./stop-stack.sh && ./webconsole.sh stop && sudo ./teardown.sh
```

Lab subscriber（`imsi-208930000000001`、PLMN 20893、S-NSSAI 1/010203、DNN `internet`、K/OPc 取自 free-ran-ue 的 `config/ue.yaml`）的建立方式、版本表與常見問題：[framed-routing/README.md](framed-routing/README.md#first-run)、[handover.md](framed-routing/handover.md)。

## 12. Repo 結構與相對 upstream `71e8508` 的改動

```
.
├── README.md                 本報告（upstream README 移到 docs/free5gc-README.md）
├── .gitmodules               NFs/smf、NFs/upf、webconsole 改指向 fork
├── NFs/smf     → joshhandsome/smf          80c4fb6
├── NFs/upf     → joshhandsome/go-upf       355eff6
├── webconsole  → leeexperience/webconsole  9165e7c
├── NFs/*（其他）、config/、cert/、Makefile、run.sh …   upstream 71e8508，未修改
├── framed-routing/           測試 lab：腳本、測試、handover、dev log（git subtree，保留開發歷史）
└── docs/
    ├── free5gc-README.md     upstream 原 README
    ├── evidence/             本報告引用的測試結果（已確認無金鑰）
    ├── images/               WebConsole 截圖
    └── report/  slides/  video.md
```

`git diff --stat 71e8508..HEAD -- . ':!framed-routing' ':!docs'`：

```
 .gitmodules |   9 +-
 NFs/smf     |   2 +-
 NFs/upf     |   2 +-
 README.md   | 715 +++++++++++++++++++++++++++++++++++++++++++++++++++++++++++++++++++++++++++++---
 webconsole  |   2 +-
 5 files changed, 699 insertions(+), 31 deletions(-)
```

| 檔案 | 說明 |
|---|---|
| `.gitmodules` | 三個 submodule 的 `url` 改為 fork（https），並加上 `branch`（`feature/framed-route-v1` ×2、`framed-route-c40b94b`） |
| `NFs/smf` | gitlink 從 `9b8ac73` 改為 `80c4fb6` |
| `NFs/upf` | gitlink 從 `616a4ff` 改為 `355eff6` |
| `webconsole` | gitlink 從 `c40b94b` 改為 `9165e7c` |
| `README.md` | 本報告；upstream 版本完整保留在 [docs/free5gc-README.md](docs/free5gc-README.md) |

SMF 與 UPF 的 framed route commit 建立在較新的 upstream main 上（SMF `270e703`、UPF `6b71f51`），所以這兩個 submodule 也包含 v4.3.0 釘選版本之後的 upstream 修正；其他 NF 都維持 `71e8508` 的釘選。

## 13. 分工

| 組員 | 貢獻 |
|---|---|
| 414551016 劉順松 | TODO |
| 314551133 李京諺 | TODO |
| 315551116 沈宇倫 | TODO |
| 315554034 李玠廷 | TODO |

## 14. 參考資料

- 3GPP TS 23.501, *System architecture for the 5G System*, §5.6.14 Support of Framed Routing.
- 3GPP TS 29.244, *Interface between the Control Plane and the User Plane nodes*（PFCP），§5.16 與 Framed-Route IE.
- 3GPP TS 29.503, *Unified Data Management Services*（`DnnConfiguration`、`FrameRouteInfo`）.
- IETF RFC 2865, *Remote Authentication Dial In User Service (RADIUS)*, Framed-Route attribute.
- free5GC gtp5g：[github.com/free5gc/gtp5g](https://github.com/free5gc/gtp5g)（framed route 支援：commit `cd33e7e` "support framedRoute (#165)"，v0.10.0）.
- Open5GS：[open5gs.org](https://open5gs.org)（framed routing 的設計參考）.
- 課程專題頁面：[cndi-free5gc.github.io/doc-project/fp](https://cndi-free5gc.github.io/doc-project/fp/)
- free5GC：[github.com/free5gc/free5gc](https://github.com/free5gc/free5gc)；free-ran-ue：[github.com/free-ran-ue/free-ran-ue](https://github.com/free-ran-ue/free-ran-ue)
