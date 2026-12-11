# AI 用量架构：编译期 Provider 登记表与熔断机制

AI 用量模块覆盖 15 家主流订阅与预付费服务商，回答且只回答两件事：**还剩多少**、**什么时候重置**（不做成本估算、token 明细、历史图或本地 JSONL 解析）。核心采用 **Services 层编译期 `UsageProviderRegistry` + `UsageProviding` 协议，配合 ViewModels 层只读目录 `AIUsageCatalog`**，默认全关、冷启动零网络请求，凭证读写全程走 `/usr/bin/security` CLI 杜绝系统弹窗与 `argv` 机密泄漏。

## 分层与数据流

Views 只依赖 ViewModels 与 Models，`UsageProviderRegistry` 仅对 ViewModels 和 Services 可见：

```mermaid
flowchart TB
    subgraph Views
      SettingsPage["AIUsageDetail (ForEach catalog)"]
      Card["AIUsageCard / BalanceRow"]
      Overview["OverviewTabView"]
    end
    subgraph ViewModels
      Cat["AIUsageCatalog.providers"]
      Row["AIUsageProviderRow"]
      SM["SettingsManager.enabledAIProviders"]
      Mon["AIUsageMonitor.states"]
      Cred["AIUsageCredentialStore"]
      Warm["UsageWarmupManager"]
    end
    subgraph Services
      Reg["UsageProviderRegistry"]
      Proto["UsageProviding"]
      CB["AIUsageCircuitBreakerPolicy"]
      HTTP["UsageHTTPClient"]
      KR["KeychainCredentialReader"]
      KW["KeychainCredentialWriter"]
      File["LocalAuthFileReader"]
      Svc["{15}UsageService"]
    end
    subgraph Models
      ID["AIProvider"]
      CS["CredentialSource"]
      Snap["ProviderUsageSnapshot"]
      Picker["AIUsageWindowPicker"]
    end
    SettingsPage --> Cat
    SettingsPage --> SM
    SettingsPage --> Cred
    Overview --> Cat
    Overview --> SM
    Overview --> Mon
    Card --> Cat
    Card --> Snap
    Card --> Picker
    Cat --> Row
    Cat --> Reg
    SM --> Mon
    Mon --> Reg
    Mon --> CB
    Warm --> Reg
    Reg --> Svc
    Svc --> Proto
    Svc --> HTTP
    Svc --> KR
    Svc --> KW
    Svc --> File
    Cred --> KW
    Cred --> KR
```

### 核心文件分布

| 文件 | 类型与职责 | 层 |
|---|---|---|
| `Models/AIProvider.swift` | `enum AIProvider`：15 家稳定 ID，顺序即设置页与概览展示顺序（配额窗口型在前，余额型沉底） | Model |
| `Models/CredentialSource.swift` | `enum CredentialSource`：`localDiscovered`、`apiToken`、`ideDatabase`（纯值枚举，无 I/O） | Model |
| `Models/UsageWindow.swift` / `UsageWindowLabel.swift` | `struct UsageWindow: Codable, Equatable, Hashable, Sendable`（`label`、`usedPercent` `0–100`、`resetsAt`） | Model |
| `Models/UsageBalance.swift` | `struct UsageBalance`（`currency`、`total`、`granted`、`toppedUp`、`isAvailable`，保留服务端原始金额字符串） | Model |
| `Models/ProviderUsageSnapshot.swift` | `struct ProviderUsageSnapshot`（同时支持 `windows` 与可选 `balance`） | Model |
| `Models/AIUsageWindowPicker.swift` | `mostStrained`（默认折叠展示 `usedPercent` 最高的最紧窗口）与 `detailWindows`（点击展开全部） | Model |
| `Models/AIUsageError.swift` / `ProviderFetchState.swift` | 6 类错误（`credentialsMissing`、`tokenExpired`、`network`、`decoding`、`endpointNotFound`、`keychainAccessDenied`）与加载态 | Model |
| `Services/AIUsage/UsageProviding.swift` | `protocol UsageProviding`：无状态 `static var id`、`static func fetch()`、`static func resetCredentialCache()` | Service |
| `Services/AIUsage/UsageProviderDescriptor.swift` | `struct UsageProviderDescriptor`：携带元数据、`showsBalance`、可选 `tokenHintKey` 与 `@Sendable` `fetch` / `resetCredentialCache` 闭包 | Service |
| `Services/AIUsage/UsageProviderRegistry.swift` | 编译期登记表 `UsageProviderRegistry.all`（与 `AIProvider.allCases` 严格一一对应并保序） | Service |
| `Services/AIUsage/AIUsageCircuitBreakerPolicy.swift` | 纯函数熔断器：连续瞬态故障退避、鉴权错误长冷却、`keychainAccessDenied` 后台定时器静默 | Service |
| `Services/AIUsage/UsageHTTPClient.swift` | 共享 15s 超时 HTTP 客户端（`get` / `send`），`200..<300` 返回 body，`401/403 → .tokenExpired`，`404 → .endpointNotFound`，不打日志避免泄漏 header | Service |
| `Services/AIUsage/KeychainCredentialReader.swift` | `/usr/bin/security find-generic-password -s <service> [-a <account>] -w`（`stdin = nullDevice`，不触发 `SecItemCopyMatching` 弹窗） | Service |
| `Services/AIUsage/KeychainCredentialWriter.swift` | `/usr/bin/security -i` 交互模式从 `stdin` 写入单引号转义后的 `add-generic-password -U` 命令，`Process.arguments` 仅 `["-i"]` | Service |
| `Services/AIUsage/LocalAuthFileReader.swift` | 只读 `$HOME` 下相对路径 JSON（如 `.grok/auth.json`），不申请 Full Disk Access | Service |
| `Services/{15}UsageService.swift` / `CursorSafeStorage.swift` | 15 家具体抓取与 JSON/PTY/SQLite 解析实现 | Service |
| `ViewModels/AIUsageCatalog.swift` / `AIUsageProviderRow.swift` | 每次访问动态计算 `displayNameKey.localized`（禁止静态缓存字符串，确保运行期切语言立即刷新） | ViewModel |
| `ViewModels/SettingsManager.swift` / `SettingsManager+AIUsage.swift` | `enabledAIProviders: Set<AIProvider>` 与 `isAIProviderEnabled` / `setAIProviderEnabled`（唯一不走逐项 `Key` case 的键控偏好） | ViewModel |
| `ViewModels/AIUsageMonitor.swift` | 按可见性与熔断策略驱动轮询、处理凭证变更与诊断埋点 | ViewModel |
| `ViewModels/AIUsageCredentialStore.swift` | 设置页 token 存在性探测（仅在设置页出现时刷新）与异步保存/清除门面 | ViewModel |
| `Views/Settings/AIUsageDetail.swift` | 遍历 `AIUsageCatalog.providers` 渲染监控开关、`.apiToken` 输入框与 `supportsWarmup` 自动续期子开关 | View |
| `Views/Popover/Components/AIUsageCard.swift` | 窗口型单行折叠/展开进度条与余额型无进度条 `BalanceRow` | View |

## 关键架构不变量

1. **编译期登记表，无运行时插件**：`UsageProviderRegistry.all` 是静态 Swift 数组，由单元测试锁定 `all.map(\.id) == Array(AIProvider.allCases)`。禁止加载外部 JS/JSON 作为解析逻辑。
2. **键控开关与 `@Published` 整值替换**：每个 provider 开关持久化在 `settings.aiMonitor.<id>.enabled`（干净安装不预写 `false`；旧键 `settings.aiMonitor{Claude,Codex,Gemini}` 在新键缺席时自动迁移）。`enabledAIProviders`、`states`、`refreshingProviders`、`tokenPresent` 等所有 `@Published` 集合/字典一律构造新值整体赋回，禁止原地下标或 `insert`/`remove` 变更（避免丢失 `objectWillChange`）。
3. **弹窗可见性门控与熔断退避（`AIUsageMonitor` + `AIUsageCircuitBreakerPolicy`）**：
   - `Timer`（`AppConfig.aiUsageRefreshInterval = 120s`）**仅在 `isPopoverVisible == true` 且存在已启用 provider 时挂载**；弹窗关闭时立即销毁后台轮询定时器。
   - 打开弹窗触发 `refreshIfStale()`（距上次成功超过 `60s` 才拉取）。
   - 瞬态错误（`network`、`decoding`）连续 3 次触发熔断，按 `60s → 180s → 300s → 900s → 1800s` 退避；鉴权/配置错误（`credentialsMissing`、`tokenExpired`、`endpointNotFound`）立即熔断（定时器按 `300s → 900s → 1800s` 退避，开弹窗至少间隔 `60s`）；`keychainAccessDenied` 立即熔断并抑制后台定时器（开弹窗冷却 `300s`）。关闭某个 provider 开关会立即作废其 `requestID`、清除 `inFlight` 与熔断计数，迟到的 in-flight 响应在 `handle` 入口被丢弃。
4. **窗口与余额严格分型，禁止用余额合成百分比进度条**：
   - 配额窗口型返回 `UsageWindow`（Overview 默认通过 `AIUsageWindowPicker.mostStrained` 折叠为单行展示最紧窗口，点击展开全部）。
   - 余额型（`deepseek`、`zai` 纯账户态、`minimax` `sk-api-` 按量 key、`openrouter`、`mimo` 无套餐态）排在列表底部，`BalanceRow` 只渲染货币与金额文本，**绝不**伪造 `0%` 或 `100%` 的 `UsageWindow`。
5. **Keychain 零弹窗与零 `argv` 泄漏**：
   - 严禁调用 `SecItemCopyMatching` / `SecItemAdd` / `SecItemDelete`（会阻塞触发系统钥匙串授权弹窗）。
   - 读取统一经 `KeychainCredentialReader` 调 `/usr/bin/security find-generic-password`（服务名 `cain.com.light-stats.ai-usage`，账号 `ai-usage.<id>.token`；Claude CLI 自有凭证沿用 service-only `"Claude Code-credentials"`，Antigravity 沿用 `service="gemini", account="antigravity"`）。
   - 写入统一经 `KeychainCredentialWriter` 调 `/usr/bin/security -i`，`Process.arguments` 固定为 `["-i"]`，单引号 POSIX 转义后的命令通过 `stdin` 写入并拒绝任何含换行/控制字符或空串的输入，确保 `ps` 进程参数表绝不出现用户密钥。
6. **诊断脱敏**：`DiagnosticReportService` 的设置快照只导出 `"aiEnabled"` ID 列表；`ai.usage.credential` 事件仅记录 `provider` 与动作（`written` / `cleared` / `writeFailed`）；`ai.usage` probe 仅记录窗口数或币种与总额，永不落盘 token、Cookie、Keychain 载荷或完整 `$HOME` 路径。

## 新增一家 Provider 的标准清单

新增 provider 无需改动 `AIUsageMonitor`、`SettingsManager` 属性表或 `UsageWarmupManager`：

1. `Models/AIProvider.swift`：按类型位置增加 `case`（配额窗口型在前，纯余额型在后）。
2. `Services/AIUsage/UsageProviderRegistry.swift`：在 `all` 对应顺序位置登记 `UsageProviderDescriptor`。
3. `Services/<Name>UsageService.swift`：以无状态 `enum` 实现 `UsageProviding`（`.apiToken` 类调用 `KeychainCredentialWriter.loadToken(for:)` 与 `UsageHTTPClient`）。
4. 四语言本地化：在 `en`、`zh-Hans`、`ja`、`ko` 的 `Localizable.strings` 同步添加 `aiUsage.<id>`（如需专属粘贴提示，配置 `tokenHintKey`），并运行 `./script/validate_localization.sh`。
5. 图标资源：在 `Assets.xcassets` 添加 `<id>Logo`（未提供时自动回退 `symbolFallback`）。
6. 单元测试：在 `LightStatsTests/Fixtures/` 添加脱敏响应样本，补齐解析边界测试（余额型必须断言不生成假 `UsageWindow`）并确认 `testRegistryCoversEveryAIProvider` 通过。
7. 真机实测：合入前使用真实凭证调通线上端点，核对概览卡片折叠/展开与错误提示。
