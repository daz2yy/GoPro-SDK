# OpenGoPro iOS SDK 需求文档（可迁移版）

> 目标：基于 GoPro 官方 OpenGoPro（BLE + HTTP）最新规范，沉淀一套可复用、可迁移至不同 App 的 iOS SDK。覆盖连接、拍摄、参数设置、媒体浏览与导出等基础能力，并兼容不同机型与固件差异。

---

## 1. 范围与目标
- **支持机型**：HERO9/10/11/11 Mini/12/13、MAX 2（随官方支持列表更新）。
- **连接协议**：BLE（控制/状态/配网）、Wi‑Fi HTTP（AP 模式）、可选 USB（若设备支持，后续扩展）。
- **基础功能**：
  1) 扫描/配对/连接（BLE）
  2) 启用 AP / 连接 STA（Wi‑Fi 配网/连接）
  3) 预览控制（开启/关闭 Preview Stream）
  4) 拍摄控制（快门、模式切换、加载/应用预设）
  5) 参数设置（分辨率、帧率、镜头、稳定、比特率等）
  6) 媒体列表/缩略图/下载/删除
  7) 导出到相册/共享目录
  8) 状态订阅（电量、编码状态、剩余容量等）
- **非目标（V1 之外）**：直播（RTMP/COHN HTTPS 控制）、固件 OTA、Webcam 模式、USB 控制（可做扩展点）。

---

## 2. 架构设计

### 2.1 模块划分
- **CoreBluetooth 层（GoProBleClient）**
  - 扫描/连接/配对
  - GATT Characteristic 订阅（通知/指令）
  - TLV/Protobuf 编解码、分片组包
  - KeepAlive & State 机（Ready/Busy/Encoding）
- **协议层（OpenGoProProtocol）**
  - 命令（Command）/查询（Query）/设置（Setting）ID 映射
  - 预设（Preset）与设置能力（Capabilities）聚合
  - Wi‑Fi 信息读取（SSID/PWD）、启用 AP、STA 扫描/连接
- **HTTP 客户端（GoProHttpClient）**
  - AP: 10.5.5.9:8080 访问
  - 预览控制、媒体接口、状态查询
  - 异常与重试、Keep‑Alive、Camera Control Claim（第三方控制）
- **媒体与导出（MediaCenter）**
  - 媒体列表（分页/过滤/分组）
  - 缩略图/预览图/GPMF/元数据
  - 下载/断点续传（可选）/删除
  - 相册写入（PHPhotoLibrary）与 Files 共享（UIDocumentInteraction）
- **兼容层（CompatibilityLayer）**
  - 机型能力表（Setting 可选项、限制）
  - 固件差异开关（Feature Flags）
- **配置与存储（ConfigStore）**
  - 已配对相机记录、证书/COHN（可选）
  - 最近连接信息、用户偏好
- **SDK 外观（Facade）**
  - 统一 API：连接、拍摄、参数、媒体、导出
  - 异步流（Combine/AsyncSequence）发布状态

### 2.2 线程与并发
- BLE 事件驱动队列，串行写入、并行解析；HTTP 使用 URLSession 并发队列。
- 命令排队与去抖（禁止 Encoding 中修改设置），全局互斥保护 Camera Control。

### 2.3 错误模型
- 分层错误：Transport（BLE/HTTP）、Protocol（非法状态/超时）、Capability（不支持的设置）、UserCancelled。
- 可重试策略：网络抖动重试、状态不就绪退避（指数 backoff）。

---

## 3. 权限与系统要求
- iOS 15+（建议），最低 iOS 13（需降级适配 Combine）。
- **Info.plist**：`NSBluetoothAlwaysUsageDescription`、`NSLocalNetworkUsageDescription`（mDNS 可选）、`NSPhotoLibraryAddUsageDescription`、`NSAppTransportSecurity`（相机 HTTP 明文例外或使用 HTTPS/COHN）。
- **后台模式**（可选）：Bluetooth LE accessories、Audio（若需长连保活）。

---

## 4. 连接流程与状态机

### 4.1 BLE 连接基本流程
1) 扫描 Service UUID（GoPro 自定义服务） → 过滤目标（可使用序列号后四位）。
2) 连接 & 配对（首次）
3) 订阅通知特征（Response/Notify）
4) **Wait Ready**：拉取状态（Ready/Busy/Encoding）
5) 声明第三方控制（Camera Control Claim）
6) 维持 KeepAlive（定时心跳）、掉线重连

### 4.2 AP 模式（Wi‑Fi 直连）
1) 通过 BLE **读取 SSID/PWD** → 启用 AP
2) 系统层连接相机 AP（10.5.5.9）
3) HTTP Keep‑Alive + 控制/媒体操作

### 4.3 STA 模式（相机连路由）
1) BLE 扫描热点 → 选择目标 SSID
2) 写入凭据（分片/加密，取决于协议）
3) 等待 SCANNING_SUCCESS / Provision 成功通知
4) **备注**：STA 下与 App 不在同一网段时，仅保留 BLE 控制通道；COHN（Camera On Home Network）为后续扩展（HTTPS）。

### 4.4 状态机（简化）
- `Disconnected → Connecting → Paired → Ready`（可控）
- `Ready + EncodingActive=true` → 仅允许状态/查询；
- `Busy=true`（加载预设/格式化）→ 阻塞变更类请求；
- 任何物理按键交互可导致相机夺回控制，需监听并重新 Claim。

---

## 5. 拍摄与预览
- **预览**：HTTP 开/关 Preview Stream（仅在 AP/USB 路径可用）。
- **快门**：Start/Stop（含延时/定时拍摄可选）。
- **模式**：Video / Photo / Timelapse（统一枚举，按机型裁剪）。
- **预设**：按 ID 加载（相机内置/自定义），提供查询与更新能力（V1 只读或有限写）。

---

## 6. 参数设置（示例）
- **视频**：分辨率（2/4/5.3K）、帧率（FPS/FrameRate）、宽高比、镜头（FOV/Lens）、比特率、色深、地平线校正、Hypersmooth、HindSight、Max Lens Mod、Performance Mode 等。
- **照片**：镜头、输出格式（RAW/JPEG）、地平线、夜景开关等。
- **系统**：蜂鸣、亮度、语言、自动关机、无线频段（2.4/5GHz）、AP 自动开启等。
- **约束**：Encoding 期间禁止设置写入；跨模式查询返回未定义值（需基于当前 Preset 验证）。

> SDK 提供 **Setting Registry**：
> - `SettingID` → 机型支持矩阵（capabilities）
> - 值域/步进/依赖关系（如分辨率与帧率的联动）
> - 统一类型系统（Int/Enum/Bool/String）和安全写入（状态检查 + 重试）

---

## 7. 媒体浏览与导出
- **获取媒体列表**：文件/分组（章节）、大小、分辨率、时长、时间戳、标签。
- **缩略图/预览图**：按文件路径拉取。
- **下载/导出**：
  - 直接下载到 App 沙盒，再写入相册（照片/视频分目录）
  - 大文件断点续传（V2 可选）
  - 删除单文件/分组/全部
- **命名规范**：保持相机原始命名（GX、GH 前缀等），可选加时间戳/哈希去重。

---

## 8. 兼容性策略
- **机型支持矩阵**（示例）：
  - HERO9：部分高阶设置缺失；
  - HERO10/11：完整基础设置；
  - HERO11 Mini：显示/交互差异但协议一致；
  - HERO12/13：新增 Profiles/BitDepth/VideoPerformanceMode 等；
  - MAX 2：360 特性（扩展设置枚举）。
- **固件依赖**：以“最新固件”为准；发现不兼容时由 Feature Flags 降级（读取版本后动态开关）。
- **网络差异**：5GHz 可用性（区域/相机状态），AP 空闲自动关闭（需每次 BLE 启用检查）。

---

## 9. SDK API 设计（草案）

### 9.1 外观接口（示例，Swift）
```swift
public protocol GoProSDK {
  // 连接
  func scan(filter: ScanFilter?) async throws -> [DiscoveredCamera]
  func connect(to camera: DiscoveredCamera) async throws -> ConnectedCamera
  func claimControl() async throws
  func enableApAndConnect() async throws -> HttpSession // 10.5.5.9
  func connectSta(ssid: String, password: String) async throws

  // 拍摄
  func startPreview() async throws
  func stopPreview() async throws
  func setMode(_ mode: CaptureMode) async throws
  func shutter(start: Bool) async throws
  func loadPreset(id: Int) async throws

  // 参数
  func getSetting(_ id: SettingID) async throws -> SettingValue
  func setSetting(_ id: SettingID, value: SettingValue) async throws

  // 媒体
  func fetchMediaList() async throws -> [MediaItem]
  func thumbnail(for item: MediaItem) async throws -> Data
  func download(_ item: MediaItem, progress: (Double) -> Void) async throws -> URL
  func delete(_ item: MediaItem) async throws

  // 状态/事件
  var state: AnyPublisher<CameraState, Never> { get }
}
```

### 9.2 事件模型
- `CameraState`：连接状态、Ready/Busy/Encoding、Battery%、Wi‑Fi Bars、存储剩余等。
- 异常事件：控制被夺回、AP 关闭、网络切换、低电/过热。

---

## 10. 时序与交互（要点）
- **连接-拍摄**（AP）：
  1) BLE 连接 → Read SSID/PWD → 启用 AP
  2) 连接相机 AP → HTTP Claim Control → Start Preview
  3) Set Mode → Set Settings → Shutter Start/Stop
  4) 媒体列表/下载/导出
- **连接-拍摄**（仅 BLE）：
  - 可进行快门/设置/状态，但无 HTTP 预览与媒体下载（需 AP/USB）。

---

## 11. 稳定性与体验
- **重连策略**：BLE 掉线 → 指数退避 + 最近设备优先；AP 切换引导系统弹窗。
- **保活**：定期 KeepAlive；后台保活受 iOS 策略限制（尽量前台操作）。
- **并发保护**：Busy/Encoding 检测，串行化写操作；设置与预设写入做队列化。
- **用户提示**：AP 密码/SSID 获取/重置、5GHz 不可用提示、SD 卡容量/错误。

---

## 12. 安全与合规
- App 隐私文案：蓝牙、相册、局域网访问用途说明。
- 仅存储必要的相机识别信息；AP 凭据不持久化或加密存储（Keychain）。
- COHN/HTTPS 与证书（后续版本）；ATS 配置最小化放行。

---

## 13. 日志与监控
- 结构化日志（BLE 命令/响应 ID、HTTP 路径、耗时、错误码）。
- 问题采样上传（不含媒体内容），便于现场定位（可开关）。

---

## 14. 交付物
- **SDK**：Swift Package（spm）+ 文档注释
- **示例 App**：演示全链路（连接 → 预览 → 拍摄 → 媒体 → 导出）
- **机型能力库**：JSON/Plist（随固件更新）
- **测试用例**：Mock BLE/HTTP、真机回归清单

---

## 15. 里程碑（建议）
1) V1（3–4 周）：BLE 连接、AP 启用、基本拍摄、媒体列表/缩略图/下载、常用设置；
2) V1.1：能力矩阵完善、断点续传、Files 导出、更多状态订阅；
3) V2：COHN（HTTPS）、USB 控制、直播（RTMP）与高级预设管理。

---

## 附录 A：关键接口映射（速查）
- **BLE**：Pairing/Adv、Characteristic 订阅、TLV/Protobuf、KeepAlive、RequestConnect/RequestPairingFinish 等。
- **HTTP**：
  - 预览：Start/Stop Preview
  - 拍摄：Shutter、Set Camera Control Status
  - 查询：Get State / Hardware Info / OpenGoPro Version
  - 媒体：Get Media List / Thumbnail / Download / Delete
  - 预设：Get/Load Preset(s)、Update Custom Preset（可选）

## 附录 B：能力矩阵（样例，实际以运行时查询为准）
| 机型 | 预览 | Max Lens Mod | BitDepth | VideoPerformanceMode | Wireless Band |
|---|---|---|---|---|---|
| HERO9 | ✅ | ❌ | ❌ | ❌ | 2.4/5GHz（区域限制） |
| HERO10 | ✅ | ⭕︎ | ❌ | ❌ | 2.4/5GHz |
| HERO11 | ✅ | ⭕︎ | ⭕︎ | ❌ | 2.4/5GHz |
| HERO11 Mini | ✅ | ⭕︎ | ⭕︎ | ❌ | 2.4/5GHz |
| HERO12 | ✅ | ⭕︎ | ⭕︎ | ⭕︎ | 2.4/5GHz |
| HERO13 | ✅ | ⭕︎ | ⭕︎ | ⭕︎ | 2.4/5GHz |
| MAX 2 | ✅（360） | - | - | - | 2.4/5GHz |

> 注：具体能力需以相机查询与固件版本为准；SDK 运行时根据设备返回动态裁剪 UI 与可选项。

---

**本文档不含外部链接与引用，所有协议与接口以 SDK 附带注释与示例代码为准。**

