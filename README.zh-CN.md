# Turna

[English](README.md) | 简体中文

常驻菜单栏，多模型服务商轻巧切号——macOS 原生多账号额度监控与手动/自动切换工具，面向 **Claude**（Claude Code）、**Codex**（Codex CLI 与 `Codex.app`）及 **Antigravity**（`agy` CLI），**100% 本地直连、零反代网关、零流量劫持**。

> **系统要求：** **macOS 15.0+（Sequoia 及更高版本）· 仅支持 Apple Silicon（`arm64`）。** 不支持 macOS 14 及更早系统，不支持 Intel Mac。

![Turna — 面向 Claude、Codex 与 Antigravity 的原生 macOS 多账号额度呈现与原子切号](docs/assets/turna-hero.png)

## 产品概览

**Turna** 源自 **turn**（轮值换班）。当某个账号接近额度上限时，Turna 通过原地原子更新本机 CLI 凭据，安静、确定地将值守交接给下一个健康账号。

- **100% 本地直连**：所有编码工具始终直连 Anthropic、OpenAI 与 Google 官方端点。Turna 不启动本地反代服务、不改写接口地址、不拦截或转发任何模型流量。
- **克制边界**：专注于多账号实时额度呈现、一键手动切号、策略驱动自动轮换与本地只读导入；不做 API 反代网关，不做历史 Token 消费或账单统计，V1 不改写 Antigravity Classic IDE 的 `state.vscdb` 数据库。

## 核心能力

- **`<16 ms` 预热纯 AppKit 菜单栏审视器**：基于 `NSStatusItem` + 预热无边框 `NSPanel` + 硬件合成 `NSVisualEffectView` 毛玻璃，菜单栏零常驻 SwiftUI 渲染树（常驻物理内存 `~25–35 MB`，静止空闲 CPU `0.0%`）。顶栏图标与读数跟随当前服务商，支持仅图标、5h 窗口与周额度模式；SwiftUI 主窗口按需装载，关闭即彻底销毁释放。
- **`<1 ms` 乐观秒切与跨进程锁原子事务**：点击切号在内存同帧即时生效，后台 `SwitchActor` 串行获取跨进程锁，经 `0600` 临时文件 + `fsync` + POSIX `rename` 及 `/usr/bin/security -i` 管道原子提交；落盘异常自动回滚，且**绝不强杀正在运行的 `claude`、`codex` 或 `agy acp` 活跃会话**（检测到 `Codex.app` 运行时默认温和提示或按设置优雅重启）。
- **Gemini 优先的 Antigravity 双池追踪（1P/3P 完整可见）**：统一呈现 5 小时与周额度余量，并将 Antigravity 额度精细拆分为 **1P Gemini 池**与 **3P 第三方池**，同步展示单模型余量芯片与重置倒计时。紧凑视图与自动切号优先锚定 Gemini 主池，避免第三方模型池耗尽引发误切号。
- **策略驱动自动切号与防乒乓震荡保护**：各服务商独立运行状态机，内置过期前 10 分钟自动预刷新与切前强校验门禁、双阈值迟滞（Hysteresis）与连续越界确认、最小余量收益门槛、切后冷却（Cooldown），以及防止 `A → B → A` 反复横跳的 **No-Return Bar（禁返水位线）**——仅在窗口真实重置或额度实质回落后才允许切回。
- **500 小时稳态护栏、`1 MB × 2` 脱敏诊断与签名自更新**：所有外部子进程均纳入独立进程组执行硬超时与 `waitpid` 回收；Codex 探活运行于隔离临时桩目录，彻底杜绝 `logs_2.sqlite` 磁盘膨胀。本地诊断日志严格封顶 `1 MB × 2` 定额轮转，写入与导出前自动抹除令牌、凭据、邮箱地址与本机个人家目录路径。内置 `AppUpdateKit` 自更新支持 `Stable`、`Preview`、`Beta` 三通道验签原子升级（共用唯一 Bundle ID `io.github.elijah7x.Turna`），并附带内置中英双语更新说明。

## 快速上手

### 1. 发现本机既有 CLI 登录态与旧切换工具

首次启动（或随时通过主窗口导入向导）时，Turna 会以**纯只读方式**扫描并导入既有账号，绝不修改或删除原工具文件：

- **本机 CLI 既有登录态**：
  - **Claude Code（`claude`）**：macOS 钥匙串（`Claude Code-credentials`）、`~/.claude.json` 及可选 `~/.claude/.credentials.json`（切号时完整保留机器级共享 MCP 与插件字段）。
  - **Codex（`codex` CLI 与 `Codex.app`）**：`~/.codex/auth.json`。
  - **Antigravity（`agy` CLI）**：`~/.gemini/*` 令牌与账号文件、`storage.json` 账号专属设备指纹字段及钥匙串（`gemini/antigravity`）。
- **旧款切换工具只读导入**：
  - **`claude-swap`**：`~/.claude-swap-backup/sequence.json` 与 `claude-swap` 钥匙串/备份槽位。
  - **`Codex Account Switcher`**：`~/Library/Application Support/Codex Account Switcher/accounts.json` 与各账号 `auth.json` 快照。
  - **`Antigravity Tools`**：`~/.antigravity_tools/accounts.json` 与单账号 JSON 记录（完整继承 OAuth 通道绑定与设备指纹，自动丢弃反代网关配置）。

> **单一全局切换器原则：** 迁移至 Turna 后，请退出旧款切换工具并停用其 LaunchAgent 或后台轮询/自动切号任务。多个工具同时轮询刷新同一份全局凭据可能触发 OAuth `refresh_token` 轮换竞态；若 Turna 检测到外部工具变更了当前登录账号，会安全同步现有状态而不会盲目覆盖。

### 2. 关于 Antigravity 登录方式

- **开箱即用（同步本机 `agy` CLI 登录）**：先在终端通过 `agy` 完成登录，再由 Turna 同步/导入本机登录态即可直接使用，**无需配置任何 OAuth 客户端文件**。
- **可选应用内浏览器直接 OAuth**：仅面向自备 OAuth 客户端配置的用户——在 Turna 的 Antigravity 设置中填写或导入自己的 Antigravity OAuth 客户端配置 JSON 后，即可直接在应用内发起浏览器 OAuth 授权新增账号。

## 从源码构建

### 构建依赖

- **macOS 15.0+（Sequoia 及更高版本）**，**Apple Silicon `arm64`**
- 含 **Swift 6.0** 工具链的 **Xcode**
- **[XcodeGen](https://github.com/yonaskolb/XcodeGen)**（`brew install xcodegen`）——`project.yml` 为单一事实源，请勿手工修改 `Turna.xcodeproj`

### 常用命令

```bash
# 1. 从单一事实源 project.yml 生成 Turna.xcodeproj
xcodegen generate

# 2. 运行零外部依赖核心包 TurnaCore 单元测试
swift test --package-path Packages/TurnaCore

# 3. 离线 Debug 编译检查（无需签名证书）
xcodebuild \
  -project Turna.xcodeproj \
  -scheme Turna \
  -configuration Debug \
  -destination 'platform=macOS,arch=arm64' \
  CODE_SIGNING_ALLOWED=NO \
  build

# 4. 构建 Release 并直装至 /Applications/Turna.app
#    （需本机配置 Developer ID Application 签名证书以保持钥匙串 ACL 稳定不弹窗）
./scripts/package_local.sh
```

## 文档导航

- 工程判决层规则与边界：[AGENTS.md](AGENTS.md)
- 500 小时稳态架构规范：[docs/architecture.md](docs/architecture.md)
- 三家 Provider 底层协议、锁顺序与旧工具只读导入：[docs/providers.md](docs/providers.md)
- 菜单栏与主窗口视觉交互契约：[docs/design-contract.md](docs/design-contract.md)
- 代码签名、三通道版本规则与打包边界：[docs/packaging.md](docs/packaging.md)
- M1–M5 研发路线图与阶段验收标准：[docs/roadmap.md](docs/roadmap.md)
- 核心领域包说明（`TurnaCore`）：[Packages/TurnaCore/README.md](Packages/TurnaCore/README.md)
- 自更新基础库规范（`AppUpdateKit`）：[Packages/AppUpdateKit/README.md](Packages/AppUpdateKit/README.md)
- 版本管理与打包脚本说明：[scripts/README.md](scripts/README.md)
- 中英双语发版日志：[CHANGELOG.md](CHANGELOG.md)

## 开源许可

本项目基于 [MITNC-1.0 License](LICENSE)（[https://github.com/the-shop/mitnc](https://github.com/the-shop/mitnc)）发布。Copyright © 2026 elijah7x。
