# script/ — 仓库脚本统一目录

所有可执行脚本（构建、压测、本地化校验、工程维护）统一放在这里。
脚本内部已 `cd` 回仓库根目录，从任意位置以 `./script/<name>` 调用即可。

| 脚本 | 作用 |
|------|------|
| `build.sh` | 发布 DMG 构建（版本号来自 git tag；CI 在 `build.yml` / `release.yml` 中调用） |
| `dev-run.sh` | 本地隔离开发包：构建 `Light Stats Dev.app`（`cain.com.light-stats.dev` + 独立 App Group/IPC/目录），用 `~/.config/light-stats-dev/` 持久本地证书签名并安装到 `/Applications/Light Stats Dev.app`，与生产版并排运行且跨重编保留 TCC 权限（支持 `--release`、`--no-launch`、`--sync-prod-prefs`） |
| `local-run.sh` | 本地生产同构验证：需本机存在 Developer ID 证书，构建签名 Release 覆盖 `/Applications/Light Stats.app` |
| `test.sh` | 跑 XCTest 单元测试，结束后自动注销 DerivedData 中重复注册的 `FinderMenuExtension.appex` |
| `check.sh` | 本地质量门禁汇总：依次执行 `swiftlint lint --strict`、`validate_localization.sh` 与 `test.sh`（支持 `--lint-only`） |
| `verify-footprint.py` | 对 `/Applications/Light Stats.app` 实测后台静默、打开浮层、关窗回收三态的 `footprint`、`heap` 活跃对象与 `top` CPU，校验 `KeyablePanel` 驻留与释放 |
| `compare-perf.py` | 对比两份 `PerformanceLogService` JSONL 录制日志的 CPU、物理内存与唤醒率分位数差异 |
| `skillmesh.sh` | 把 `.agents/skills` 的 Skill 以软链同步到 Claude / Codex / Cursor / Pi / Grok |
| `validate_localization.sh` | 校验 en / zh-Hans / ja / ko 四份 `Localizable.strings` key 一致（CI 在 `quality.yml` 中调用） |
| `gen-changelog.sh` | 优先读取 `docs/releases/<tag>.md`，缺省从 git 提交生成 GitHub Release 说明（CI 在 `release.yml` 中输出为临时构建产物，不回写仓库） |
| `upload-r2.sh` | 把公证 DMG 传到 Cloudflare R2；维护 `latest-stable.json` / `latest-beta.json` 渠道标记（含发布说明，应用内自动更新读取）与 `.sha256` 校验文件 |
| `download-redirect/` | Cloudflare Worker：`/stable` 与 `/beta` 302 到带版本号的 DMG |
| `add_test_target.rb` | pbxproj 重建后重新接线 XCTest target（`ruby script/add_test_target.rb`） |
| `add_finder_extension_target.rb` | pbxproj 重建后重新接线 FinderSync extension target |
| `generate_finder_templates.py` | 用 Python 标准库生成 Word / Excel / PowerPoint 空白模板；`python3 script/generate_finder_templates.py --check` 检查产物一致性 |
| `stress-cpu.sh [秒数]` | 打满所有 CPU 核心（压测健康分） |
| `stress-memory.sh [GB] [秒数]` | 分配并触碰大块内存（压测健康分） |
| `license-tool/` | 离线激活码发码器（SwiftPM 包：`generate-keypair` / `issue` / `verify`），私钥不进 repo |

## 压测脚本

用于验证健康分（`HealthScoreService`）在系统真正受压时能否如期掉分。
评分逻辑见 `AGENTS.md`（`CLAUDE.md` 软链同源）的 **Health Score** 一节（含瓶颈封顶机制）。

| 脚本 | 作用 | 影响的健康分维度 |
|------|------|------------------|
| `stress-cpu.sh [秒数]` | 打满所有 CPU 核心 | `cpu`、`load`，连带 `temperature`（升温/降频） |
| `stress-memory.sh [GB] [秒数]` | 分配并触碰大块内存 | `memory`（内存压力 + swap） |

## 用法

```bash
./script/stress-cpu.sh 60          # CPU 满载 60 秒
./script/stress-memory.sh          # 默认占用物理内存的 90%，45 秒
./script/stress-memory.sh 28 30    # 指定占用 28GB、30 秒
```

压测期间，在菜单栏**按住 ⌥Option 点图标**可把面板快照导出到 `/tmp/popover-overview.png`
（仅 DEBUG 构建提供此入口），用于对比分数变化。

## 注意

- 两个压测脚本都注册了清理 trap：`Ctrl-C` 或脚本结束会立即终止 worker / 释放内存。
- `stress-memory.sh` 占用接近物理内存时系统会明显卡顿，**可能有 App 被系统终止**，
  运行前请保存工作。Apple Silicon 会压缩非活跃页，占用不够高时压力等级仍是「正常」、
  swap 为 0——这是预期，说明内存维度不会因为「占用高但不颠簸」而误报。
