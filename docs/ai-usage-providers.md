# AI 用量监控：15 家 Provider 选型依据与接口规格

产品目标：**只告诉用户「我还剩多少」和「什么时候重置」**。不做成本统计、不做 token 明细、不做历史图表、不做本地 JSONL 解析。每个 provider 独立开关、默认关闭（关闭时不轮询、不读凭证、零请求），不申请辅助功能或 Full Disk Access，不自动抓取系统浏览器 Cookie 库，凭证读写通过 `/usr/bin/security` 子进程完成。

## 选型原则与客观度量

1. **按订阅配额语义选，不追逐脆弱壳品牌**：IDE 与工具品牌更迭频繁（例如 Codeium → Windsurf → 2026-06-02 改名 Devin Desktop，`windsurf.com` 308 跳转 `devin.ai/desktop`；阿里云「智能编码助手通义灵码」于 2026-05-20 官方更名为 **Qoder CN**；智谱 `zai-org/CodeGeeX` 自 2024-08-13 起停更，重心转向 GLM Coding Plan）。而「5h 限流窗口」「周配额」「预付 API 余额」语义稳定。
2. **多口径交叉验证，区分讨论声量与真实装机**（npm registry、VS Code `extensionquery` API 与 GitHub API 实测对照）：
   - **npm 周下载量**：`@openai/codex` 13,156,260 · `@anthropic-ai/claude-code` 8,554,147 · `@github/copilot` 1,929,664 · `opencode-ai` 1,310,980 · `@google/gemini-cli` 237,533 · `@qwen-code/qwen-code` 36,604 · `cline` 29,643。
   - **VS Code 扩展安装量**：`GitHub.copilot-chat` 78,165,145 · `anthropic.claude-code` 25,269,060 · `saoudrizwan.claude-dev` 5,278,770 · `Google.geminicodeassist` 5,237,823 · `Continue.continue` 4,113,970 · `Codeium.codeium` 3,977,309 · `Alibaba-Cloud.tongyi-lingma`（Qoder CN）2,695,015 · `RooVeterinaryInc.roo-cline` 1,997,604 · `aminer.codegeex` 1,353,584 · `Tencent-Cloud.coding-copilot`（CodeBuddy）621,568 · `BaiduComate.comate` 396,078。
   - **关键判断**：GitHub star 排名与实际下载量可能相差一个数量级；同时装机量不等于可支持性——核心判据是**该服务是否有明确的配额窗口或余额接口可供程序读取**。

---

## 现行 15 家 Provider 规格总表

登记顺序与 `AIProvider.allCases` 及 `UsageProviderRegistry.all` 完全一致（前 10 家为配额窗口优先，后 5 家为沉底展示的余额型）：

| 顺序 | `AIProvider` | 显示名 Key | `CredentialSource` | 凭证获取方式 | 请求端点与解析口径 |
|---:|---|---|---|---|---|
| 1 | `claude` | `aiUsage.claude` | `localDiscovered` | `~/.claude/.credentials.json` 或 Keychain `Claude Code-credentials` | `GET api.anthropic.com/api/oauth/usage`（5h / 7d 窗口），401 时走 `ClaudeTokenCache` 重读 + Messages 响应头 + CLI PTY 三级降级；支持 5h 自动续期 warmup |
| 2 | `codex` | `aiUsage.codex` | `localDiscovered` | `~/.codex/auth.json` | `GET chatgpt.com/backend-api/wham/usage`（401 重读重试 + CLI PTY 兜底）；支持 5h 自动续期 warmup |
| 3 | `antigravity` | `aiUsage.antigravity` | `localDiscovered` | Keychain (`service=gemini`, `account=antigravity`) 与 `~/.gemini/antigravity-cli/antigravity-oauth-token` 双源取 `expiry` 较新者 | `POST daily-cloudcode-pa.googleapis.com/v1internal:retrieveUserQuotaSummary` + `retrieveUserQuota` + `agy -p "/usage"` PTY（10 分钟单飞缓存补齐 Gemini 7d），`User-Agent` 必须为 `antigravity-cli` |
| 4 | `grok` | `aiUsage.grok` | `localDiscovered` | `~/.grok/auth.json`（`LocalAuthFileReader`） | `GET cli-chat-proxy.grok.com/v1/billing?format=credits`（带 `x-xai-token-auth: xai-grok-cli`）；回退 `/v1/billing`；SuperGrok 统一计费在活跃周期省略 `creditUsagePercent` 时按 `0%` 已用处理 |
| 5 | `warp` | `aiUsage.warp` | `apiToken` | 设置页粘贴 Bearer token（存 Keychain） | `POST app.warp.dev/graphql/v2?op=GetRequestLimitInfo`（`requestsUsedSinceLastRefresh / requestLimit`，`isUnlimited` 映射 `0%`） |
| 6 | `trae` | `aiUsage.trae` | `apiToken` | 设置页粘贴 `Cloud-IDE-Token` JWT（存 Keychain） | `POST api.trae.cn/trae/api/v2/pay/user_current_entitlement_list`（`Authorization: Cloud-IDE-JWT <token>`、`X-User-Region: cn`、持久化生成的 16 位纯数字 `x-device-id`），汇总有效包 `credits_amount / credits_limit` |
| 7 | `opencodego` | `aiUsage.opencodego` | `apiToken` | 设置页粘贴 Bearer token（存 Keychain） | `GET opencode.ai/zen/go/v1/usage`（解析 `rolling` 5h、`weekly` 7d 与可选 `monthly` 窗口） |
| 8 | `cursor` | `aiUsage.cursor` | `ideDatabase` | `~/Library/Application Support/Cursor/User/globalStorage/state.vscdb` `cursorAuth/accessToken` + Keychain `Cursor Safe Storage` 解密 | Connect RPC `POST api2.cursor.sh/aiserver.v1.DashboardService/GetCurrentPeriodUsage` 与 `GetPlanInfo`（见下文专项说明） |
| 9 | `kimi` | `aiUsage.kimi` | `apiToken` | 设置页粘贴 Kimi For Coding Bearer token（存 Keychain） | `GET api.kimi.com/coding/v1/usages`（解析 `usage` 7d 周配额与 `limits[]` 5h 限流窗口，区别于 Moonshot 按量开放平台余额） |
| 10 | `qoder` | `aiUsage.qoder` | `apiToken` | 设置页粘贴控制台 `Cookie` 串（存 Keychain，带 `aiUsage.qoder.tokenHint`） | 依次尝试 `qoder.com` 与 `qoder.com.cn` 的 `GET /api/v2/me/usages/big_model_credits`，合并 `totalQuota` 与 `sharedQuota` 积分池及 `next_reset_at` |
| 11 | `deepseek` | `aiUsage.deepseek` | `apiToken` | 设置页粘贴 API key（存 Keychain） | `GET api.deepseek.com/user/balance`（多币种优先正余额 CNY → 首个正余额 → CNY → 首项；`showsBalance = true`，`windows = []`） |
| 12 | `zai` | `aiUsage.zai` | `apiToken` | 设置页粘贴 token（优先）或回退读取 `~/.claude/settings.json` 中指向 `api.z.ai` / `open.bigmodel.cn` 的 `ANTHROPIC_AUTH_TOKEN` | 依次请求 `api.z.ai` 与 `open.bigmodel.cn` 的 `/api/monitor/usage/quota/limit`（带 `percentage` 的项映射 `5h`/`7d`/`MCP`/配额窗口，带金额与币种的项映射 `UsageBalance`）；均不可用时回退 `www.bigmodel.cn/api/biz/account/query-customer-account-report` 账户余额 |
| 13 | `minimax` | `aiUsage.minimax` | `apiToken` | 设置页粘贴 key（存 Keychain） | 按官方 `mmx` CLI 分流：`sk-api-` 前缀请求 `api.minimax.io` / `api.minimaxi.com` `/account/query_balance` 返回按量余额（站点决定 USD/CNY）；订阅 key 请求 `coding_plan/remains` / `token_plan/remains` 返回配额窗口 |
| 14 | `openrouter` | `aiUsage.openrouter` | `apiToken` | 设置页粘贴 API key（存 Keychain） | `GET openrouter.ai/api/v1/credits`（`total_credits - total_usage` 映射 USD `UsageBalance`，`windows = []`） |
| 15 | `mimo` | `aiUsage.mimo` | `apiToken` | 设置页粘贴小米 MiMo 控制台 `Cookie` 串（存 Keychain，带 `aiUsage.mimo.tokenHint`） | `GET platform.xiaomimimo.com/api/v1/balance` 解析现金/赠送 CNY 余额，并可选附加 `tokenPlan/detail` + `tokenPlan/usage` 的 Token Plan 额度窗口 |

---

## 重点 Provider 关键机制

### Antigravity CLI（Google Cloud Code Assist 配额）

`gemini-cli` 与 `agy` 共享同一套 Google Cloud Code Assist 配额，客户端统一通过 `AntigravityUsageService` 采集：

- **双存储竞态选优**：`agy` 1.5+ 采用 composite storage，在 Keychain（`service=gemini`, `account=antigravity`，`go-keyring-base64:` 信封）与 `~/.gemini/antigravity-cli/antigravity-oauth-token`（`0600` 纯 JSON）之间切换写入。服务同时读取两处并选取 `expiry` 更晚的一份；OAuth 刷新使用公开 Cloud Code Assist client，刷新结果只缓存在进程内（`AntigravityTokenCache`），绝不写回磁盘或 Keychain 干扰 `agy`。
- **`User-Agent` 硬约束**：请求头 `User-Agent` 必须包含 `antigravity-cli`，否则服务端直接返回 `403 not have a valid license of this product`。
- **三路合并**：`retrieveUserQuotaSummary` 提供 Claude/GPT 组摘要，`retrieveUserQuota` 按模型桶补齐 `gemini-*` / `claude-*` / `gpt-*` 的 5h 最紧余量（跳过 `chat_*` / `tab_*`），`agy -p "/usage"` PTY 抓取（10 分钟 TTL 单飞缓存）补齐 REST 接口不返回的 `Gemini Models` 7d 周限额。`Gemini` 池与 `Other`（Claude/GPT）池各自独立展示。

### Cursor（Electron `safeStorage` 解密与 Connect RPC）

- **凭据解密（`CursorSafeStorage`）**：Cursor 3.27+ 在 `state.vscdb` 中将 `cursorAuth/accessToken` 存为 `cursor-safe-storage:v1:` 前缀的 Chromium macOS `v10` 密文（PBKDF2-HMAC-SHA1，salt `saltysalt`，1003 轮，AES-128-CBC，16 空格 IV；3.27 之前为明文 JWT）。解密密码位于 Keychain `service = "Cursor Safe Storage"`（实测 account 为 `"Cursor Key"` 而非 `"Cursor"`，因此只按 service 查询并逐条尝试）。解密结果按密文指纹在内存缓存；若用户拒绝钥匙串访问则抛出 `keychainAccessDenied`，由熔断器抑制后台轮询。
- **Dashboard Connect RPC**：直接携带 Bearer token 调用 `POST api2.cursor.sh/aiserver.v1.DashboardService/GetCurrentPeriodUsage` 与 `GetPlanInfo`（`Connect-Protocol-Version: 1`）。统一计费套餐展示单一周期窗口；传统双池套餐以 `autoPercentUsed`（Cursor Models）为主窗口，API 池独立为第二行。

### Trae CN（`x-device-id` 风控约束）

- `api.trae.cn` 要求请求头 `x-device-id` 必须是 **16 位纯数字** Aha 设备号；传入 UUID/GUID 会触发风控错误码 `9074`。`TraeUsageService.deviceId` 首次生成 16 位随机数字后持久化于 `UserDefaults`（`ai.usage.trae.deviceId`）复用。每日签到（`checkin_credits/*`）不属于用量读取，明确不做。

---

## 明确排除与暂未接入的边界

| 对象 | 结论与依据 |
|---|---|
| 系统浏览器 Cookie 库抓取（Safari / Chrome SQLite 直读） | **永久不做**：需要 Full Disk Access + 浏览器钥匙串解密，违反权限红线且随浏览器版本频繁失效 |
| **CodeBuddy / WorkBuddy**（腾讯） | **排除**：官方文档核实 `codebuddy --serve` 仅有本机 token 统计 `/api/v1/stats`，无账户积分余额 API（积分仅在网页个人中心可见） |
| **Comate（文心快码）**（百度） | **排除**：无可用额度查询接口，仅网页个人中心可见 |
| **CodeGeeX**（智谱） | **排除**：仓库自 2024-08 起停止维护，编程订阅已由 `zai`（GLM Coding Plan）承接 |
| **Windsurf** | **排除**：品牌已于 2026-06 改名为 Devin Desktop，且认证依赖浏览器本地会话 |
| **GitHub Copilot** | **暂未接入**：个人版需额外实现 GitHub OAuth device flow 授权交互 UI |
