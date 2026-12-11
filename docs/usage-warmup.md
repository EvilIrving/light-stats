# 自动续期窗口（Usage Warmup）

对开启「自动续期窗口」开关的 provider，在它的 5h 用量窗口 reset 之后自动发送一条无害短消息——把用户手动等窗口过期后 ping 一次的动作内置化（实现位于 `Light Stats/ViewModels/UsageWarmupManager.swift` 与 `Light Stats/Services/AIUsage/UsageWarmupService.swift`，调度纯策略测试位于 `LightStatsTests/UsageWarmupScheduleTests.swift`）。

- **默认关闭**，干净安装什么都不运行。开关只在该 provider 的用量监控已开启时出现（`Light Stats/Views/Settings/AIUsageDetail.swift`）。
- **只覆盖 Claude Code 和 Codex**（`supportsWarmup == true`，具有 5h 滚动窗口）。Antigravity 等其他 provider 没有此类 CLI 滚动续期语义，不提供 warmup。
- 发送的是**真实最小消息**（`claude -p "ok"` 等），而非只读的 `/usage` 或 `/status` 斜杠命令。

## 行为前提

- **mid-window 发送不会移动 reset。** 活跃窗口内补发消息，`resets_at` 保持不变，只会额外消耗额度；窗口一旦开启就是固定时间块。
- **reset 落在固定时间网格上**（实测为 `:10` 整 5h 一格），发消息不能把网格锚点挪到任意时刻。因此在窗口过期后第一时间触发是唯一有效时机——**warmup 必须是 reset-aware，而不是固定间隔轮询**。
- 调度规则：拿到当前窗口 `resetsAt` → 在 `resetsAt + 60s` 发送 → 重新拉取快照验证 reset 已推进 → 排入下一轮。拿不到 `resetsAt` 时**不盲发**，间隔 2h 重试。

## 架构落点

```
ViewModels/UsageWarmupManager.swift   @MainActor 单例；每 provider 一个循环 Task
  ├─ 订阅 SettingsManager：CombineLatest3($enabledAIProviders, $autoRefreshClaudeEnabled, $autoRefreshCodexEnabled) → syncAll()
  ├─ run(provider)：取快照 → nextFireDate → 睡到 reset+60s → sendWithRetries → verifySend
  └─ 同一 reset 只发一次（lastSentReset 去重）；睡眠唤醒靠 ≤60s 分块休眠自动按墙钟校正
Services/AIUsage/UsageWarmupService.swift  启动子进程发送最小消息
  ├─ claude:  `-p "ok" --allowed-tools ""`
  ├─ codex:   `exec --ignore-user-config --ignore-rules --skip-git-repo-check --ephemeral -s read-only "ok"`
  ├─ 临时空目录运行（避开任何项目 CLAUDE.md / AGENTS.md 上下文）；30s 硬超时；SIGTERM → SIGKILL
  └─ 二进制路径走 CLIBinaryResolver
Views/Settings/AIUsageDetail.swift
  └─ supportsWarmup 的 provider 在监控开启时展示「自动续期窗口」开关，绑定 SettingsManager
```

- `SettingsManager`：`autoRefreshClaudeEnabled` / `autoRefreshCodexEnabled`，默认 `false`，与监控开关同区持久化。
- 开关变化即起/停循环；provider 监控关闭时 warmup 循环同步停止。
- `stopAll()` 在 `applicationWillTerminate` 与开关关闭时立即取消所有循环与发送 Task，不残留子进程或观察者。

## 调度语义

| 情形 | 行为 |
|------|------|
| 已知 `resetsAt`（优先取 label 为 `"5h"` 的窗口，缺省取 `min(resetsAt)`） | `max(now, resetsAt + 60s)` 触发 |
| 该 reset 已发送过（`lastSentReset` 与 reset 相差 `< 1s`） | 不重复发送，等待下一轮快照 |
| 拿不到 `resetsAt` | 不盲发，记录诊断日志，2h 后重试 |
| 发送失败 | 按 30s、120s 重试两次，仍失败仅记日志、不弹窗打扰 |
| 发送成功 | 重新拉取快照验证 `nextReset > previousReset`，否则记日志 |
| 任务取消 / 开关关闭 | 循环与子进程立即终止 |

## 边界与限制

- **额度消耗**：这是应用唯一会按计划主动外发并消耗被监控资源的动作；每窗一发、每发一条最小无工具消息，对订阅制（Claude Pro/Max、ChatGPT）仅消耗极微量限流配额，不产生额外账单。
- **系统睡眠期间不触发**：菜单栏应用无后台守护进程，Mac 睡眠时定时器暂停；唤醒后分块休眠按墙钟自校正，若已越过 reset 点会立即补发。
- **依赖 CLI 登录态**：首次启用时发送一次作为健康检查，未登录或非 0 退出即停掉该 provider 的循环，只记日志，不弹窗、不无限重试。
- **回归测试**：`UsageWarmupScheduleTests` 锁定 `nextFireDate` 纯策略（未来 reset 延时、过期立即触发、同 reset 去重、无 reset 不盲发）。
