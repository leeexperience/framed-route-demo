# free5GC Framed Routing：讓一個 PDU session 承載 CPE 後方整個 LAN

| 學號 | 姓名 |
|---|---|
| 414551016 | 劉順松 |
| 314551133 | 李京諺 |
| 315551116 | 沈宇倫 |
| 315554034 | 李玠廷 |

**相關連結：** [Demo 影片](docs/video.md) · [Slides](docs/slides/) · [重現方式](#10-重現方式) · [Lab 說明](framed-routing/README.md) · [Handover](framed-routing/handover.md) · Dev log（[REPORT](framed-routing/docs/dev-log/REPORT.md) / [NOTES](framed-routing/docs/dev-log/NOTES.md)） · [原 free5GC README](docs/free5gc-README.md)

> 報告中的測試數據與封包紀錄皆來自本 repo 的實測結果；原始檔案因含 UE 金鑰而未進 git，去敏後的證據已整理在 [`docs/evidence/`](docs/evidence/)。

---

## 1. 摘要

企業分店常透過一台 5G CPE 讓後方整個區域網路（LAN）上網，但原版 free5GC 只會把流量導向 UE 自己的 IP，導致 LAN 裝置只能靠 CPE 做 NAT，總部也無法主動連入分店設備。

我們依 3GPP TS 23.501 §5.6.14 為 free5GC 補上 IPv4 Framed Routing 支援：透過 WebConsole 設定 subscriber 的 framed route，由 SMF 在 PFCP Create PDR 帶入 `Framed-Route IE` 下發給 UPF（gtp5g），讓 `192.168.10.0/24` 整個網段能透過 CPE 的單一 PDU session 與總部雙向直連，不經 NAT。

實測結果（單一 VM 以 network namespace 模擬分店與總部）：
- **E2E 測試 26/26 通過**：兩台 LAN 裝置共用同一組 GTP-U tunnel（UL TEID `0x00000002`、DL TEID `0x00000001`）。
- **Negative tests 3/3 符合預期**：移除 route、移除 DL mark 或寫入兩個 prefix 時皆如預期失敗，復原後回到 26/26。
- **WebConsole UI 驗收 16/16 通過**。

---

## 2. 背景與動機

### 2.1 Framed Routing 是什麼

依據 TS 23.501 §5.6.14，Framed Routing 允許 UE 後方連接一個或多個 IP 網段（framed route），並經由該 UE 的 PDU session 傳送封包。設定寫在 UDM 的 subscription（`ipv4FrameRouteList`），SMF 讀取後透過 PFCP `Framed-Route IE` 交給 UPF，讓 UPF 放行來自該網段的 uplink，並將目標為該網段的 downlink 送進對應的 session。

### 2.2 方案比較

| | CPE 做 NAT | 每台裝置各建 PDU session | **Framed Routing** |
|---|---|---|---|
| DN 看到的來源 IP | 全部是 UE IP | 各自獨立的 UE IP | **裝置真實的 LAN IP** |
| DN 主動連入 LAN 裝置 | 不可（需設 port forwarding） | 可以 | **可以** |
| 每台裝置需 5G 模組 / SIM | 不需要 | 需要 | **不需要** |
| 佔用的 PDU session 數 | 1 | 等於裝置數 | **1** |
| LAN 網段決定權 | CPE 自訂 | 由 SMF 動態分配 | 由 subscription 指定 |

### 2.3 應用情境與實作缺口

企業分店的 POS 機、監視器或印表機透過 5G CPE 連回總部時，總部需要能主動連線管理這些設備，並在 log 中看到真實的裝置 IP。讓每台設備插 SIM 卡成本太高，做 NAT 又無法從總部主動連入，Framed Routing 正好解決這個問題。

本專案基於 free5GC v4.3.0（`71e8508`）。雖然底層的 `gtp5g` 從 v0.10.0（`cd33e7e`）起就已支援 framed route，但上游的 SMF（`9b8ac73`）、UPF（`616a4ff`）與 WebConsole（`c40b94b`）都還沒有相關實作，因此我們補齊了這三塊。

---

## 3. 系統設計

### 3.1 整體架構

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

### 3.2 Session 建立流程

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

上述流程皆有實測封包對應（run `20261207-162044-full`）：
- **SBI**：SMF/UDM/UDR 間傳輸 `ipv4FrameRouteList` 的紀錄見 [`sbi-sm-data.pcap`](docs/evidence/20261207-162044-full/sbi-sm-data.pcap)。
- **PFCP**：Establishment 與 Modification 交換見 [`pfcp.pcap`](docs/evidence/20261207-162044-full/pfcp.pcap)（frame 5–8，SMF `127.0.0.1` ↔ UPF `127.0.0.8`）。

### 3.3 封包轉發路徑（Data Path）

**Uplink（LAN → DN）**
1. `fr-lan1`（`192.168.10.11`）將封包送往預設閘道 CPE（`192.168.10.1`）。
2. CPE 依一般路由表將封包直接轉進 `ueTun0`，不做 NAT。
3. UE 經由 veth 模擬的無線介面交給 gNB，gNB 封裝成 GTP-U（TEID `0x00000002`）送往 UPF（`127.0.0.8`）。
4. gtp5g 依 TEID 找到 UL PDR，並比對其中的 framed route 放行 `192.168.10.11`。
5. 解封裝後從 `upfgtp` 送達 DN，DN 收到的來源 IP 維持 `192.168.10.11`。

**Downlink（DN → LAN）**
1. DN 送封包給 `192.168.10.12`，經 host 路由導向 `upfgtp`。
2. `iptables` mangle `PREROUTING` 先為封包打上 mark `0x80000018`。
3. gtp5g 依 framed route 查得 DL PDR，封裝 GTP-U（TEID `0x00000001`）送給 gNB（`127.0.0.2`）。
4. gNB 轉交 UE，封包從 `ueTun0` 出來後由 CPE 送達 `fr-lan2`。

### 3.4 為什麼 Downlink 需要 iptables mark

gtp5g 處理 downlink 封包時，預設會以目的 IP 去查 UE IP 的 hash table；只有當 `skb->mark` 的 bit 31 被設為 `1`（`0x80000000`），且低 6 bits 帶上 prefix 長度時（`/24` = `0x18`，合計 `0x80000018`），gtp5g 才會改用 framed route 表來查 PDR。

沒有這條 mark 時，往 `192.168.10.0/24` 的封包會找不到 PDR 而被丟棄（詳見 Negative test N2）。目前由 lab 的 `setup-lab.sh upf` 自動設定：

```bash
ip route replace 192.168.10.0/24 dev upfgtp
iptables -t mangle -I PREROUTING 1 -d 192.168.10.0/24 -j MARK --set-mark 0x80000018 \
         -m comment --comment framed-routing-demo
```

### 3.5 相關規格對應

| 規格 | 規範內容 | 本專案對應 |
|---|---|---|
| TS 23.501 §5.6.14 | Framed Routing 架構與行為 | 整體設計 |
| TS 29.244 §5.16 | PFCP PDI 的 Framed-Route IE | PFCP Create PDR 帶出 IE Type 153 |
| TS 29.503 `FrameRouteInfo` | `DnnConfiguration.ipv4FrameRouteList[].ipv4Mask` | WebConsole 寫入、UDR/UDM 傳遞欄位 |
| RFC 2865 Framed-Route | 格式為 `"<prefix> <gateway> <metric>"` | `"192.168.10.0/24 0.0.0.0 1"`（`0.0.0.0` 代表經由該用戶位址） |

---

## 4. 各元件實作

### 4.1 SMF

本節對應 commit [`80c4fb6`](https://github.com/joshhandsome/smf/commit/80c4fb65b313953226b2c0b3a2adf7886ac467cd)。先看大方向：**SMF 從 UE 的訂閱設定讀出「UE 後方的分店網段」，檢查後放入上下行規則，再透過 PFCP 告訴 UPF。**

例如，本實驗中 UE 自己的 5G IP 是 `10.60.0.1`，後方分店網段是 `192.168.10.0/24`，裡面有電腦 A（`192.168.10.11`）與 B（`192.168.10.12`）。總公司送給 A 的封包，目的 IP 是 `192.168.10.11`，並不是 UE 的 `10.60.0.1`。因此，SMF 下發的規則也需要帶上「這條 UE 連線後方還有哪個網段」的資訊。

```text
這個 UE 的訂閱設定：192.168.10.0/24
                  ↓
datapath.go：讀取、檢查網段，填入上下行 PDI
                  ↓
pfcp_rules.go 的 PDI.FramedRoutes：在記憶體中保存網段
                  ↓
build_establishment.go：組成 PFCP 的 Framed-Route 欄位
                  ↓
既有 PFCP 流程送給 UPF，由 UPF／gtp5g 處理封包
```

正式功能的修改集中在三個檔案：

| 檔案 | 白話說明 |
|---|---|
| `internal/context/pfcp_rules.go` | 增加一個欄位，讓 PDI 能記住 UE 後方的網段。 |
| `internal/context/datapath.go` | 從訂閱讀取網段、檢查 V1 限制，再填進上下行 PDI。 |
| `internal/pfcp/message/build_establishment.go` | 把記憶體中的網段組成 PFCP 欄位，交給既有傳送流程。 |

#### 4.1.1 先理解 PDR、PDI 與 FAR

可以把一條 PDR 理解成「符合哪些條件的封包，要交給哪些處理規則」：

| 名稱 | 全名 | 在這裡的角色 |
|---|---|---|
| PDR | Packet Detection Rule | 一條封包辨識規則，包含 PDI，並關聯到 FAR 等處理規則。 |
| PDI | Packet Detection Information | 存放這條 PDR 的**封包比對條件**，例如封包來自哪一側、UE IP、UE 後方網段。 |
| FAR | Forwarding Action Rule | 指定命中規則後如何處理封包，例如轉送或丟棄，以及往哪裡轉送。 |

所以「PDI 是 PDR 中實際比較的東西」可以再說精確一點：**PDI 存的是拿來比對的條件；真正拿封包去比較的是 UPF／gtp5g。** SMF 負責建立這些規則，不會在這裡逐包轉送資料。

#### 4.1.2 第一個檔案：pfcp_rules.go，讓規則能存網段

[查看程式碼](https://github.com/joshhandsome/smf/blob/80c4fb65b313953226b2c0b3a2adf7886ac467cd/internal/context/pfcp_rules.go)

![PDI 結構新增 FramedRoutes 欄位](docs/images/smf/01-pdi-framed-routes.png)

在既有的 `PDI` struct 中新增：

```go
// FramedRoutes contains canonical IPv4 CIDRs behind the UE (not UE addresses).
FramedRoutes []string
```

`[]string` 是字串清單。例如這次會存：

```go
[]string{"192.168.10.0/24"}
```

這個欄位存的是 **UE 後方 LAN 的網段**；UE 自己的 IP 仍由原本的欄位保存。這一步只是讓 SMF 記憶體中的規則有地方放網段，還沒有產生或送出 PFCP 訊息。

雖然型別是清單，V1 的檢查仍限制只能設定一個網段，並不代表目前已支援多網段。

#### 4.1.3 第二個檔案：datapath.go，讀取訂閱並填入規則

[查看程式碼](https://github.com/joshhandsome/smf/blob/80c4fb65b313953226b2c0b3a2adf7886ac467cd/internal/context/datapath.go)

**第一步：新增 ipv4FramedRoutes()，從這條連線的資料讀出網段。**

![ipv4FramedRoutes 讀取訂閱並檢查 V1 限制](docs/images/smf/02-read-and-validate-subscription.png)

```go
func (dataPath *DataPath) ipv4FramedRoutes(smContext *SMContext) ([]string, error) {
    dnn := smContext.DnnConfiguration
    // 後續檢查與回傳，見下方說明。
}
```

上面是省略函式內容的節錄。`smContext` 可以理解成「SMF 保存這個 UE 的**這一條 PDU session** 資料的 struct」，裡面有 UE IP、所選 DNN 的設定等資訊。同一個 UE 可以有多條 PDU session，因此這裡不是存放該 UE 所有連線的大資料夾。

DNN（Data Network Name）是 UE 要連線的資料網路名稱，例如 `internet`。但這行的變數 `dnn`：

```go
dnn := smContext.DnnConfiguration
```

存的並不是名稱字串，而是**這個 UE 在所選 DNN 下的訂閱設定物件**。可以用以下方式理解資料關係：

```text
這個 UE 的這條 PDU session
  ├─ UE IP：10.60.0.1
  ├─ 選擇的 DNN：internet
  └─ 該 UE 在這個 DNN 下的訂閱設定
       └─ Ipv4FrameRouteList
            └─ Ipv4Mask："192.168.10.0/24"
```

因此，「拿這個網路有哪些網段可以使用 Framed Route」應改成：**拿這個 UE 在這個 DNN 的訂閱中，配置給它的後方網段。** 兩個 UE 即使使用相同的 DNN，也可以有不同的分店網段。

`DnnConfiguration.Ipv4FrameRouteList` 是既有 OpenAPI 資料模型就有的欄位；這次新增的是讀取與處理它的邏輯，以及 SMF 內部的 `PDI.FramedRoutes` 欄位。[既有 DnnConfiguration 模型](https://github.com/free5gc/openapi/blob/89accd9890ce/models/model_udm_sdm_dnn_configuration.go)

**第二步：取出網段文字，解析並整理成標準格式。**

```go
route := dnn.Ipv4FrameRouteList[0]
prefix, err := netip.ParsePrefix(route.Ipv4Mask)
```

在這兩行之前，函式已檢查清單只能有一筆，因此 `[0]` 就是取出唯一那筆設定。不是任意忽略其他筆：如果設定了兩筆，前面的檢查就會回傳錯誤。

`route.Ipv4Mask` 雖然名稱有 Mask，在此存放的是完整 CIDR 網段文字，例如 `"192.168.10.0/24"`。`ParsePrefix()` 將它解析成程式可以檢查、操作的 IP 網段；格式錯誤時會取得 `err`，由後續檢查拒絕。

```go
prefix = prefix.Masked()
```

這行把主機位元清掉。例如輸入 `192.168.10.11/24`，會整理成 `192.168.10.0/24`。這是 SMF 的處理方式；本專案 WebConsole 的前端驗證更嚴格，會先要求使用者填標準網段。

**第三步：檢查分店網段不能包含 UE 自己的 5G IP。**

```go
ueAddr, _ := netip.AddrFromSlice(smContext.PDUAddress.To4())
if prefix.Contains(ueAddr) {
    return nil, fmt.Errorf("framed route V1 must not contain the UE address: %s", prefix)
}
```

逐段理解：

- `smContext.PDUAddress`：這條 PDU session 的 UE IP，本實驗是 `10.60.0.1`。
- `.To4()`：取出 IPv4 表示；函式前面已確認它確實是 IPv4。
- `netip.AddrFromSlice(...)`：轉成可與 `prefix` 搭配檢查的位址型別，**IP 本身沒有改變**。第二個回傳值是轉換是否成功；`_` 表示此處不接收它。
- `prefix.Contains(ueAddr)`：問「這個分店網段有沒有包含 UE 自己的 IP？」有的話就回傳錯誤。

| UE 自己的 IP | 訂閱填入的分店網段 | 這項檢查的結果 |
|---|---|---|
| `10.60.0.1` | `192.168.10.0/24` | 沒有包含 UE IP，通過。 |
| `10.60.0.1` | `10.60.0.0/24` | 包含 UE IP，拒絕。 |

這是**本專案 V1 刻意加入的限制**，讓 UE 自己的位址與後方 LAN 網段分開；不是宣稱 Framed Routing 標準一律禁止這種配置。

**第四步：回傳整理好的網段。**

```go
return []string{prefix.String()}, nil
```

回傳兩個值：網段字串清單，以及錯誤。`nil` 表示沒有錯誤。以本實驗為例，結果就是 `[]string{"192.168.10.0/24"}`。

如果訂閱根本沒有設定 IPv4 Framed Route，且沒有 IPv6 Framed Route，函式會提早回傳 `nil, nil`：代表「沒有需要加入的網段，也沒有錯誤」，讓一般 UE 繼續走原本流程。

**第五步：呼叫函式，把網段填進上下行的 PDI。**

![建立規則前檢查 Framed Route，並填入上下行 PDI](docs/images/smf/03-fill-uplink-downlink-pdi.png)

在 `ActivateTunnelAndPDR()` 開頭新增：

```go
framedRoutes, err := dataPath.ipv4FramedRoutes(smContext)
if err != nil {
    return err
}
```

意思是「先讀取與檢查訂閱；設定不符合 V1 就停止，還不要分配後續 tunnel／PDR 資源」。成功後，`framedRoutes` 就保存剛才回傳的網段清單。

接著在原本建立 `ULPDR.PDI` 與 `DLPDR.PDI` 的 struct 初始化中，都加入：

```go
FramedRoutes: framedRoutes,
```

冒號左側是 PDI 的欄位名稱，右側是剛才取得的變數。白話就是：「把讀到的分店網段放進這條規則。」

| 方向 | 例子 | 網段在封包辨識上的用途 |
|---|---|---|
| 上行 UL：分店 → 總公司 | A 送出封包，來源 IP 是 `192.168.10.11`。 | 讓 UPF／gtp5g 能依後方網段處理來源為分店設備的封包。 |
| 下行 DL：總公司 → 分店 | 總公司送給 A，目的 IP 是 `192.168.10.11`。 | 讓 UPF／gtp5g 能把送往分店網段的封包對應到這條 UE session。 |

這裡只是補入網段資訊，原本 PDI 中的來源介面、tunnel 等條件仍然存在。

#### 4.1.4 第三個檔案：build_establishment.go，組成 PFCP 欄位

[查看程式碼](https://github.com/joshhandsome/smf/blob/80c4fb65b313953226b2c0b3a2adf7886ac467cd/internal/pfcp/message/build_establishment.go)

PFCP 是 SMF 與 UPF 溝通規則的協定。前面得到的是 **SMF 程式記憶體中的資料**；這一步要把資料組成 PFCP 能表示的欄位。

![newPDIIE 將網段包成 Framed-Route IE 並加入 PDI](docs/images/smf/04-encode-pfcp-framed-route.png)

在 `newPDIIE()` 中新增：

```go
for _, prefix := range pdi.FramedRoutes {
    // RFC 2865 section 5.22: use this session's UE as gateway, metric 1.
    children = append(children, ie.NewFramedRoute(prefix+" 0.0.0.0 1"))
}
```

可以拆成三個動作來看。

**動作一：從 PDI 拿出每一個網段。**

```go
for _, prefix := range pdi.FramedRoutes
```

`range` 逐筆讀取清單；`_` 表示不需要該筆的索引，`prefix` 是該筆網段字串。V1 只有一筆，所以這次的 `prefix` 就是 `"192.168.10.0/24"`。若沒有設定 Framed Route，清單為空，這段迴圈就不會新增任何欄位。

**動作二：組出 Framed Route 的內容，再建立對應欄位。**

```go
ie.NewFramedRoute(prefix + " 0.0.0.0 1")
```

字串相加後變成：

```text
192.168.10.0/24 0.0.0.0 1
└─目的網段─────┘ └─閘道─┘ └metric
```

- `192.168.10.0/24`：UE 後方的分店網段。
- `0.0.0.0`：此 Framed-Route 格式中表示使用該用戶的位址作為 gateway；在這裡對應這條 session 的 UE。不是把目的網段改成預設路由。
- `1`：路由 metric（路由成本值），不是 QoS 等級。

IE（Information Element）可以理解成「訊息裡的一個欄位」。`ie.NewFramedRoute(...)` 用既有的函式，建立一個型別為 Framed-Route、內容為上述字串的 PFCP IE。**呼叫這個函式還不會送出訊息，也不會直接執行 Linux 路由設定。**

**動作三：把新欄位加入 PDI 的內容清單。**

```go
children = append(children, ...)
```

`children` 是「這個 PDI 內含哪些 IE」的清單，原本就可能有來源介面、UE IP 等欄位。`append` 是將新的 Framed-Route IE 加到清單尾端。

原始程式把動作二、三寫在同一行。若只為了方便閱讀，可等價拆成以下教學寫法：

```go
routeText := prefix + " 0.0.0.0 1"
routeIE := ie.NewFramedRoute(routeText)
children = append(children, routeIE)
```

最後沿用原本這行：

```go
return ie.NewPDI(children...), nil
```

`ie.NewPDI(...)` 把清單中的小欄位包成一個 PDI 大欄位；`children...` 是 Go 語法，意思是將清單展開成函式參數。`nil` 表示沒有錯誤。

```text
PDI（組合型欄位）
  ├─ 原有的來源介面等欄位
  ├─ 原有的 UE IP／tunnel 等欄位（依該條規則而定）
  └─ 新增 Framed-Route："192.168.10.0/24 0.0.0.0 1"
                  ↓
放進 PDR，組成完整 PFCP 訊息
                  ↓
由既有傳送流程送到 UPF
```

`newPDIIE()` 是共用的 PDI 建構函式，建立或更新 PDR 時可沿用這段組裝邏輯。但這**不等於已實作訂閱變更即時同步**：目前修改訂閱網段後仍需重建 session。

#### 4.1.5 V1 的檢查範圍與責任邊界

以下是這一版實作的限制，不是 Framed Routing 標準的全部能力：

| 項目 | V1 行為 |
|---|---|
| 未設定 Framed Route | 沒有 IPv4／IPv6 route 時回到原本流程。 |
| 網段數量 | 啟用時恰好一個 IPv4 prefix，超過一個就拒絕。 |
| 位址版本 | UE 必須有 IPv4 位址；不接受 IPv6 Framed Route。 |
| 網段格式 | 必須可解析為 IPv4 CIDR，拒絕 `/0`，並用 `Masked()` 整理主機位元。 |
| 網段位址檢查 | 對整理後的網路位址呼叫 `IsGlobalUnicast()`；私有位址如 `192.168.10.0` 也可以通過，不是限定公網 IP。 |
| 與 UE IP 的關係 | 後方網段不能包含 UE 自己的 PDU session IP。 |
| UPF 路徑 | 限單一 UPF；不處理多 UPF／ULCL 路徑。 |
| Dual Connectivity | `ActivateDcTunnelAndPDR()` 偵測到 Framed Route 設定時直接拒絕，V1 不支援雙重連線流程。 |

SMF 這三個檔案完成的是「**從訂閱取得網段 → 建立規則內容 → 透過 PFCP 傳給 UPF**」。LAN 裝置的 IP 配置、CPE 的 Linux 轉送、DN／host 路由與 downlink mark，仍由實驗環境設定；不是新增這個欄位後就會自動配置。實際環境與封包路徑見本報告第 3、5 節。


### 4.2 UPF

> **TODO（UPF 負責組員撰寫）**
> 建議涵蓋：改了什麼、為什麼、關鍵函式與檔案、V1 限制、commit 連結。
> 目前使用的 commit：[`355eff6`](https://github.com/joshhandsome/go-upf/commit/355eff6dc6905cfd95d4156560a2dcbf316063e8)

`gtp5g` 自 v0.10.0（`cd33e7e`）起已支援 framed route，本專案直接沿用（測試版本為 0.10.2），無需修改。

### 4.3 WebConsole

修改分支為 [`leeexperience/webconsole` (`framed-route-c40b94b`)](https://github.com/leeexperience/webconsole/tree/framed-route-c40b94b)，在 free5GC 釘選的 `c40b94b` 上新增 3 個 commit：

- [`8eb8d52`](https://github.com/leeexperience/webconsole/commit/8eb8d52c142e0356184de6e431982263d7944eb9)：新增各 DNN 的 IPv4 framed routes 設定介面與資料轉換。
- [`38e492b`](https://github.com/leeexperience/webconsole/commit/38e492bf8b07df116bf143964bf7ed74425bdc24)：修正多 slice / DNN 時元件 DOM id 重複的問題。
- [`9165e7c`](https://github.com/leeexperience/webconsole/commit/9165e7ccd4e006fc8851d12f4a174c674912cbbd)：修復儲存未設 static IPv4 的 DNN 時誤啟用開關的 bug。

#### 解決的問題與設計決策

原版 WebConsole 不僅沒有 framed route 欄位，且在儲存表單時會從 DTO 重新組裝整份 `DnnConfiguration`，導致就算用 `mongosh` 手動寫入 `ipv4FrameRouteList`，只要透過 UI 打開並儲存（哪怕只改別的欄位），該設定就會被清空。修正後可完整保留（測試：[`roundtrip.test.ts`](docs/evidence/20261207-163655-webconsole-checks/roundtrip.test.ts)，結果：[`roundtrip-9165e7c.txt`](docs/evidence/20261207-163655-webconsole-checks/roundtrip-9165e7c.txt)）。

主要設計考量如下：
- **List UI 與前端上限 1**：資料結構依 TS 29.503 維持為 list，配合 SMF V1 目前在前端限制最多輸入 1 筆（日後 SMF 支援多筆時只要放寬上限即可）。若資料庫原本有超過 1 筆（如 N3 測試），載入時會完整顯示並跳出提示，讓使用者決定要刪哪筆，不主動截斷資料。
- **嚴格 CIDR 驗證與省略空值**：只接受 host bits 為 0 的標準格式（例如 `192.168.10.5/24` 會被阻擋並提示修正）；若無設定任何 route，則直接省略 `ipv4FrameRouteList` 欄位而非寫入空陣列 `[]`。
- **Subscriber 與 Profile 同步支援**：兩邊頁面皆支援設定與檢視，且從 Profile 建立 Subscriber 時會自動繼承 framed route。
- **Backend 不需修改**：`free5gc/openapi` v1.3.0 的 Go model 已內建 `Ipv4FrameRouteList`，前端送出的 JSON 會直接存入 MongoDB `smData`（實測結構見 [`db-S1-after-create.json`](docs/evidence/20261207-163332-ui-all/db-S1-after-create.json)）。
- **為何選 `c40b94b` 而非新版 main**：新版 WebConsole（`20332f4`）將 `smPolicySnssaiData` 的 key 寫成 `1-010203`，但釘選的 PCF/UDR 只認 hex 格式的 `01010203`，會導致 PDU session 建立失敗（見 [`snssai-key-source.txt`](docs/evidence/20261207-163655-webconsole-checks/snssai-key-source.txt)）。因此以 `c40b94b` 為基底。
- **附帶修復 static IPv4 bug（`9165e7c`）**：原版用 `value.staticIpAddress?.length !== 0` 判斷開關，當欄位為 `undefined` 時會誤判為 `true`，導致沒有 static IP 的 DNN 在編輯儲存時被後端退回 HTTP 400。改為 `(value.staticIpAddress?.length ?? 0) > 0` 後解決，並附上 regression test（[`regression-on-c40b94b.txt`](docs/evidence/20261207-163655-webconsole-checks/regression-on-c40b94b.txt)）。

<details>
<summary>主要修改檔案一覽</summary>

| 檔案 | 說明 |
|---|---|
| `frontend/src/lib/dtos/framed-route.ts` | 新增：上限檢查、嚴格 CIDR 驗證、zod schema 與轉換函式 |
| `frontend/src/lib/dtos/subscription.ts` / `profile.ts` | DTO 加入 `ipv4FrameRouteList` 轉換與 static IPv4 修正 |
| `FormFramedRoute.tsx`（SubscriberCreate / ProfileCreate） | 編輯介面：輸入框、刪除、新增按鈕與上限提示 |
| `SubscriberFormSessions.tsx` / `ProfileFormSessions.tsx` | 將設定元件嵌入各 DNN 區塊 |
| `FramedRoutes.tsx`、`SubscriberRead.tsx`、`ProfileRead.tsx` | 詳細頁顯示 Framed Routes (IPv4) |
| `frontend/src/api/api.ts`、`frontend/webconsole.yaml` | API model 補上 `FrameRouteInfo` |
| `framed-route.test.ts`、`subscription.test.ts` | 單元測試 |

</details>

#### 單元測試與截圖

`vitest` 由原本的 14 passed 增加至 **39 passed**（覆蓋空值省略、CIDR 與上限阻擋、roundtrip、profile 繼承與 static IPv4 regression）；`tsc --noEmit` 維持原有的 4 個既有錯誤，無新增（紀錄見 [`webconsole-checks/`](docs/evidence/20261207-163655-webconsole-checks/)）。

| 建立頁（S1） | 詳細頁（S2） |
|---|---|
| ![create](docs/images/webconsole-S1-create-form.png) | ![detail](docs/images/webconsole-S2-detail.png) |
| **編輯頁：第二個 route 被擋（S4）** | **編輯頁：CIDR 格式提示（S5）** |
| ![cap](docs/images/webconsole-S4-cap-blocked.png) | ![cidr](docs/images/webconsole-S5-invalid-cidr.png) |

---

## 5. 測試環境設計

### 5.1 拓樸與模擬架構

為了在單一 VM 上驗證真實路徑，我們用 Linux network namespace 隔離出分店 LAN、CPE、核心網與總部 DN，確保每個成功的封包都是真的走過 UE → gNB → N3 → UPF → N6，而不是從 host kernel 直接繞路。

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

| 位置 / Namespace | 對應真實角色 | 關鍵設定（完整變數見 [`lab.env`](framed-routing/lab.env)） |
|---|---|---|
| `fr-lan1`、`fr-lan2` | 分店 LAN 裝置 | 預設閘道指向 `192.168.10.1` |
| `fr-cpe` | 分店 5G CPE（含 UE） | Bridge `fr-br-lan` (`192.168.10.1/24`)、`default dev ueTun0`、無 NAT、`rp_filter=0` |
| host | gNB 與 5G 核心網 | `192.168.10.0/24 dev upfgtp`、DL mark `0x80000018`、N3 source route |
| `fr-dn` | 總部 DN | `10.100.0.2` 經 `fr-dn-h` (`10.100.0.1`) 接上 UPF N6 |

### 5.2 關鍵隔離與單機問題處理

- **把 UE 放進 `fr-cpe` 的原因**：若讓 `ueTun0` 和 `upfgtp` 待在同一個 host routing table，封包可能在 kernel 內部直接互通而繞過核心網。隔離後，`fr-cpe` 只能從 `ueTun0` 送出，host 往 LAN 也只有 `upfgtp` 一條路徑。
- **Radio 模擬**：採用 `free-ran-ue`（`44abc3f`），gNB 跑在 host、UE 跑在 `fr-cpe`，兩者間以 veth（`10.200.1.2 ↔ 10.200.1.1`）承載 UDP 封包。
- **單機 loopback 的 N3 來源位址問題**：free5GC 預設 UPF N3 位址是 `127.0.0.8`，但 gtp5g 回傳 downlink 封包時，kernel 在 loopback 上預設會挑 `127.0.0.1` 當來源 IP，導致 `free-ran-ue` gNB 的 connected UDP socket 拒收（早期因此出現 uplink 正常、downlink 全斷的 14/26 現象）。我們透過 `ip route add local 127.0.0.2/32 dev lo src 127.0.0.8 table local` 修正，同時為 Docker 環境補上 `FORWARD` ACCEPT 規則，完全不需修改 `config/`。

### 5.3 避免「假成功」的驗證檢查

我們在測試中同步驗證路由與封包內容，排除「Linux 繞路」或「暗中 NAT」的可能（證據見 [`routes.txt`](docs/evidence/20261207-163809-validity/routes.txt) 與 [`radio.pcap`](docs/evidence/20261207-163809-validity/radio.pcap)）：
1. **路由隔離**：在 `fr-cpe` 查詢往 `10.100.0.2` 必走 `ueTun0`；在 host 查詢往 `192.168.10.11` 必走 `upfgtp`，經 `fr-cpe-h` 往 LAN 的路由為 0 條。
2. **無明文繞路**：在無線模擬介面 `fr-cpe-h` 抓取 `lan1` 的 3 次 ping，僅見 ARP 與 free-ran-ue 的 UDP 封包，明文 ICMP 為 **0 個**。
3. **無 NAT**：`fr-cpe` NAT 表為空，DN 收到的來源位址確為 `192.168.10.11` / `.12`。
4. **逐跳時間遞增**：追蹤同一顆 ICMP request/reply（`id 34577 seq 1`），依序經過 `fr-v-lan1` → `ueTun0` → N3（UL TEID `0x00000002`）→ N6 → N6 → N3（DL TEID `0x00000001`）→ `ueTun0` → `fr-v-lan1` 的時間戳嚴格遞增（見 [`trace-lan1-seq1.txt`](docs/evidence/20261207-162044-full/trace-lan1-seq1.txt)）。

### 5.4 可重現性與主要腳本

版本皆已釘選（submodule commit、`free-ran-ue` 由 [`build-fru.sh`](framed-routing/build-fru.sh) 驗證 sha256、`gtp5g` ≥ 0.10.0）。啟動腳本 `start-stack.sh` 內建 preflight checks，會檢查設定檔一致、binary 對應當前 submodule commit、以及 subscriber policy key 是否正確，任一不符便拒絕啟動；`teardown.sh` 則依 comment `framed-routing-demo` 乾淨移除資源。

| 腳本 | 用途 |
|---|---|
| `setup-lab.sh` / `teardown.sh` | 建立或清理 namespace、veth、bridge、路由與 DL mark（支援 `base`/`upf`/`cpe`/`unmark`） |
| `start-stack.sh` / `stop-stack.sh` | 執行 preflight checks 並啟停 free5GC、gNB 與 UE |
| `webconsole.sh` | 建置與啟停 WebConsole |
| `e2e.sh` / `negative.sh` | 執行 26 項完整 E2E 測試 / 3 項破壞與復原測試 |
| `show-interfaces.sh` | 解析 pcap（或 `--live` 即時抓包），逐一驗證 N4、N3、N6 與 CPE |
| `demo.sh` | 互動式 6 步驟展示腳本（`--pause`、`--why`） |
| `ui_acceptance.py` | Headless Firefox WebConsole UI 自動化驗收測試 |

---

## 6. 驗證結果

### 6.1 E2E 測試（26/26 通過）

Run [`20261207-162044-full`](docs/evidence/20261207-162044-full/summary.txt) 全數 **26 passed, 0 failed**（Negative test 每次復原後重跑也皆為 26/26）：

| 群組 | 測項內容 | 結果 |
|---|---|---|
| 環境檢查（E1–E7） | `ip_forward`、`rp_filter`、`FORWARD` rule、精確的 DL mark、MongoDB 與 UE 設定一致、CPE 無 NAT | 7/7 |
| Control Plane（P1–P2） | PFCP Establishment 帶出 Framed-Route、UE 成功取得 IP `10.60.0.1` | 2/2 |
| UE 基準（T1） | UE 本身 ping DN 成功（區分 session 問題與 framed route 問題） | 1/1 |
| 雙向流量（T2–T9） | 兩台 LAN 裝置各自執行 UL/DL ping 與 TCP 連線、DN 與裝置皆看到對方真實 IP | 12/12 |
| 多裝置辨識（T.distinct） | DN 主動連線兩台裝置，收到各自不同的回應內容 | 1/1 |
| 介面檢查（T.n3 / T.n6） | UL GTP-U 僅送往 `127.0.0.8:2152`、N6 只出現 DN / UE / LAN 網段流量 | 3/3 |

### 6.2 各介面封包驗證（`show-interfaces.sh`）

以下摘要來自 [`20261207-162044-full/interfaces.txt`](docs/evidence/20261207-162044-full/interfaces.txt)（`--live` 即時實測結果見 [`20261207-162159-live/interfaces.txt`](docs/evidence/20261207-162159-live/interfaces.txt)），四段全數 **PASS**：

- **N4（PFCP）**：Session Establishment Request 的 UL PDR 1 與 DL PDR 2、4 皆帶入 `Framed-Route '192.168.10.0/24 0.0.0.0 1'`，Establishment 與 Modification 回應皆為 `cause 1 (Request accepted)`。
- **N3（GTP-U）**：UE（`10.60.0.1`）與兩台 LAN 裝置（`192.168.10.11`、`.12`）的 uplink 皆使用 TEID **`0x00000002`**（共 31 封包），downlink 皆使用 **`0x00000001`**（共 32 封包），證明全部流量承載於同一個 PDU session。
- **N6（`fr-dn-h`）**：DN 與兩台裝置之間全為明文 IP 雙向傳輸（ICMP 與 TCP），GTP-U 封包數為 `0`，無任何 NAT 轉換。
- **CPE / LAN**：`fr-v-lan1` 與 `fr-v-lan2` 各自只出現該裝置的封包，且 `ueTun0` 雙向封包數（`lan1` 14 UL / 15 DL、`lan2` 14 UL / 14 DL）與 LAN port 及 N3 完全吻合。

### 6.3 Negative Tests（3/3 符合預期）

Run [`20261207-162226-negative`](docs/evidence/20261207-162226-negative/summary.txt) 皆按照「破壞 → 確認特定項目失敗 → 恢復 → 重跑 E2E 回到 26/26」流程驗證因果關係：

| 測項 | 破壞方式 | 預期失敗現象 | 恢復後 |
|---|---|---|---|
| **N1 no-route** | 從 UI 刪除 framed route 並重建 session | E2E 降至 11/26（只剩 UE 自己通）；PFCP 無 Framed-Route，N3 上沒有 LAN 裝置的流量（UE 自身流量仍正常，T1 通過）（[interfaces](docs/evidence/20261207-162409-full/interfaces.txt)） | 加回 route → 26/26 |
| **N2 no-mark** | 執行 `setup-lab.sh unmark` 僅移除 DL mark | E2E 降至 14/26；LAN UL 可達 DN 且來源正確，但 DL 全斷（[interfaces](docs/evidence/20261207-162712-full/interfaces.txt)） | `setup-lab.sh upf` → 26/26 |
| **N3 two-prefixes** | 用 `mongosh` 寫入兩個網段（`.10.0/24` 與 `.20.0/24`） | SMF 報 `framed route V1 requires exactly one IPv4 prefix` 並拒絕建 session（[SMF log](docs/evidence/20261207-162226-negative/smf-framed-route.log)、[UE log](docs/evidence/20261207-162226-negative/ue-errors.log)） | UI 刪除多餘一列並儲存 → 26/26 |

### 6.4 WebConsole UI 驗收（16/16 通過）

Run [`20261207-163332-ui-all`](docs/evidence/20261207-163332-ui-all/summary.txt) 全數 **16 passed, 0 failed**：涵蓋登入（UI0）、Subscriber 的建立/讀取/編輯保留其他欄位/刪除 route/刪除用戶（S1–S7）、阻擋第 2 筆與非 canonical CIDR（S4–S5）、以及 Profile 的同樣操作與新建 Subscriber 時的繼承驗證（P1–P6）。

### 6.5 實驗限制（Threats to Validity）

- **單機模擬環境**：N2/N3/N4 走 loopback、無線介面走 veth，未納入實體無線掉包、延遲或 MTU 影響，且需額外處理 N3 source route。
- **模擬 RAN 與規模**：`free-ran-ue` 不涵蓋移動性與 handover；測試僅涵蓋 2 台裝置與短連線，未進行吞吐量或大量 session 壓測。
- **功能範圍**：SMF V1 僅支援單一 IPv4 prefix，且 downlink 的 `iptables` mark 目前由 lab 腳本代為設定。

---

## 7. Demo

影片連結待補（見 [docs/video.md](docs/video.md)），展示流程包含：
1. 介紹分店 LAN、CPE、核心網與總部 DN 拓樸。
2. 於 WebConsole 設定 `imsi-208930000000001` 的 `internet` DNN route 為 `192.168.10.0/24`，並展示上限與 CIDR 驗證提示。
3. 啟動 lab 與核心網。
4. 執行 `sudo ./demo.sh --pause`：逐步驗證 PFCP IE、路由/mark、UL/DL 雙向直連與裝置獨立回應。
5. 執行 `sudo ./show-interfaces.sh --live`：即時顯示 N4、N3（共用 TEID）、N6、CPE 全數 PASS，並搭配 Wireshark 檢視封包。
6. 執行 `sudo ./demo.sh --why`：示範移除 DL mark 後下行中斷、加回即恢復的效果。

錄影環境細節見 [handover.md §5](framed-routing/handover.md)。

---

## 8. 開發遇到的問題與解法

| 症狀 | 原因 | 解法 |
|---|---|---|
| 設定無誤，PFCP 卻沒有 Framed-Route | 跑到了切換 submodule 前建置的舊 `bin/smf` / `bin/upf` | 重新 `make -B smf upf`；在 `start-stack.sh` 加入 commit 檢查 |
| gNB 連不上 AMF 或 GTP-U 送錯位址 | `free-ran-ue` 設定與核心網不一致 | 統一由 `lab.env` 透過 `gen-config.sh` 產生設定並在啟動前檢查 |
| gNB 報 `missing mandatory IE` 且沒有 `ueTun0` | 誤用了帶本地修改的 `free-ran-ue` 原始碼建置 | 改用 `build-fru.sh` 從 `44abc3f` 的 `git archive` 建置並鎖定 sha256 |
| UE 可通但 LAN ↔ DN 不通，且 `FORWARD` DROP 增加 | VM 上的 Docker 將預設 `FORWARD` policy 設為 DROP | 加上標記 `framed-routing-demo` 的 `upfgtp ↔ fr-dn-h` ACCEPT 規則 |
| UL 到得了 DN，但完全沒有回應 | gtp5g DL 查詢 framed route 必須依賴 `skb->mark` | `setup-lab.sh upf` 自動加上路由與 mark `0x80000018` |
| 用新版 UI 儲存後 PCF 報找不到 SM Policy（SMF 400） | 新版 UI 寫入 key `1-010203`，與 PCF 預期的 `01010203` 不符 | WebConsole 改回以 `c40b94b` 為基底，啟動前以 `policy-check` 驗證 |
| 換成 upstream N3 IP 後僅 UL 通、DL 全斷（14/26） | gtp5g loopback 送出來源為 `127.0.0.1`，gNB connected socket 只收 `127.0.0.8` | 新增 host local route 指定往 `127.0.0.2` 的來源位址為 `127.0.0.8` |

詳細排查紀錄見 [REPORT.md §4](framed-routing/docs/dev-log/REPORT.md) 與 [NOTES.md](framed-routing/docs/dev-log/NOTES.md)。

---

## 9. 限制與未來工作

| 項目 | 現況 | 未來改進方向 |
|---|---|---|
| 多個 prefix | SMF V1 僅支援 1 個 IPv4 prefix；UI 上限為 1 | SMF 擴充支援後，UI 僅需調整上限常數 |
| IPv6 支援 | 尚未支援 | 補上 IPv6 framed route（`Framed-IPv6-Route`） |
| 多 UPF / ULCL | 僅支援單一 UPF | 於 ULCL / I-UPF 架構下選擇正確的 PSA 下發 |
| Route 與 mark 設定 | 目前由 host lab 腳本建立 | 由 UPF 隨 session 動態維護，或讓 gtp5g 免 mark 查詢 |
| Subscription 動態更新 | 修改 route 後需重建 session 才生效 | SMF 收到 UDM 通知後發送 PFCP Session Modification |
| PCF / DN-AAA 整合 | 僅從 UDM subscription 讀取 | 支援從 PCF policy 或 DN-AAA 取得 framed route |

---

## 10. 重現方式

**環境需求：** Ubuntu 24.04（實測）、Go、Node 20（corepack）、MongoDB、[free5GC 基礎套件](https://free5gc.org/guide/)、gtp5g **≥ 0.10.0**（實測 0.10.2）、`tcpdump`、`tshark`、`nc`、`rsync`、`jq`，以及 [free-ran-ue](https://github.com/free-ran-ue/free-ran-ue)（預設放於 `~/free-ran-ue`）；若需跑 UI 測試另需 Firefox 與 geckodriver。

```bash
git clone --recursive https://github.com/leeexperience/free5gc-framed-routing.git
cd free5gc-framed-routing
make                                            # 建置所有核心網 NF

# 若尚未安裝 gtp5g >= 0.10.0（檢查：modinfo gtp5g | grep ^version；4d3c39b / v0.10.2+4 為實測版本，亦為 kernel 7.0 所需）
git clone https://github.com/free5gc/gtp5g.git ~/gtp5g && (cd ~/gtp5g && git checkout 4d3c39b && make && sudo make install) && sudo modprobe gtp5g

cd framed-routing
git clone https://github.com/free-ran-ue/free-ran-ue.git ~/free-ran-ue   # 若尚未下載
./build-fru.sh                                  # 建置 free-ran-ue 44abc3f -> framed-routing/bin/
(cd ../webconsole/frontend && corepack enable && yarn install)
./webconsole.sh build && ./webconsole.sh start  # 預設位址 http://127.0.0.1:5000 (admin / free5gc)

sudo ./setup-lab.sh base
./ui_acceptance.py lab-set                      # 經 UI 設定 lab subscriber 的 framed route（subscriber 需先建立）
sudo ./start-stack.sh > /tmp/start.log 2>&1; tail -1 /tmp/start.log

# 執行完整測試、介面檢查或互動式 Demo
sudo ./e2e.sh full                              # 預期：TOTAL: 26 passed, 0 failed
./show-interfaces.sh results/<結果目錄>         # 或使用 sudo ./show-interfaces.sh --live
sudo ./demo.sh --pause

# 結束與清理環境
sudo ./stop-stack.sh && ./webconsole.sh stop && sudo ./teardown.sh
```

Lab subscriber（`imsi-208930000000001`、PLMN 20893、S-NSSAI 1/010203、DNN `internet`）的建立細節與常見問題請見 [framed-routing/README.md](framed-routing/README.md#first-run) 與 [handover.md](framed-routing/handover.md)。

---

## 11. Repo 結構與改動範圍

相對於 upstream free5GC `71e8508`，本專案僅更新 `.gitmodules` 讓三個 submodule 指向我們的 fork，並新增 `framed-routing/` 與 `docs/`；其餘 NF、`config/`、`Makefile` 等皆未修改，原版 README 完整保留於 [docs/free5gc-README.md](docs/free5gc-README.md)。

```text
.
├── README.md                 本專題報告
├── .gitmodules               NFs/smf、NFs/upf、webconsole 改指向 fork（其餘維持 upstream 71e8508）
├── NFs/smf                   -> joshhandsome/smf (80c4fb6, feature/framed-route-v1)
├── NFs/upf                   -> joshhandsome/go-upf (355eff6, feature/framed-route-v1)
├── webconsole                -> leeexperience/webconsole (9165e7c, framed-route-c40b94b)
├── framed-routing/           測試 lab 腳本、E2E/UI 測試、handover 與 dev log
└── docs/
    ├── free5gc-README.md     原版 free5GC README
    ├── evidence/             去敏後的測試結果與封包證據
    ├── images/               WebConsole 截圖
    └── report/  slides/  video.md
```

> SMF 與 UPF 的修改建立在較新的 upstream main 上（SMF `270e703`、UPF `6b71f51`），其餘 NF 維持 v4.3.0（`71e8508`）釘選版本。

---

## 12. 分工

| 組員 | 負責項目 |
|---|---|
| 414551016 劉順松 | 測試 |
| 314551133 李京諺 | 測試 ＋ WebConsole 改動 |
| 315551116 沈宇倫 | SMF ＋ UPF 改動 |
| 315554034 李玠廷 | 視覺化呈現 ＋ Demo 影片 |

---

## 13. 參考資料

- 3GPP TS 23.501, *System architecture for the 5G System*, §5.6.14 Support of Framed Routing.
- 3GPP TS 29.244, *Interface between the Control Plane and the User Plane nodes* (PFCP), §5.16 與 Framed-Route IE.
- 3GPP TS 29.503, *Unified Data Management Services* (`DnnConfiguration`、`FrameRouteInfo`).
- IETF RFC 2865, *Remote Authentication Dial In User Service (RADIUS)*, Framed-Route attribute.
- free5GC gtp5g：[github.com/free5gc/gtp5g](https://github.com/free5gc/gtp5g)（framed route 支援：commit `cd33e7e`，v0.10.0 起）。
- Open5GS：[open5gs.org](https://open5gs.org)（framed routing 設計參考）。
- 課程專題頁面：[cndi-free5gc.github.io/doc-project/fp](https://cndi-free5gc.github.io/doc-project/fp/)
- free5GC：[github.com/free5gc/free5gc](https://github.com/free5gc/free5gc)；free-ran-ue：[github.com/free-ran-ue/free-ran-ue](https://github.com/free-ran-ue/free-ran-ue)
