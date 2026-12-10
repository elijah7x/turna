# Changelog

All notable changes to Turna are documented in this file.

## [Unreleased]

## [0.2.0] - 2026-12-10

### English

#### New features

- Menu bar quota monitoring opens a split-rail inspector for Claude, Codex, and Antigravity, with a status bar readout that follows the active provider across icon-only, 5h window, and weekly usage modes.
- Concentric dual-ring cards in the main window pair 5h and weekly headroom at a glance, showing separate Gemini and third-party pools alongside per-model remaining chips when available.
- Automatic account switching monitors each provider independently with customizable threshold, minimum headroom gain, cooldown, and candidate ranking rules, plus drag-to-reorder priority.
- Read-only account import discovers existing accounts from Claude Swap, Codex Account Switcher, Antigravity Tools, and local logins without modifying or deleting original files.
- Built-in software updates cover Stable, Preview, and Beta channels with signed, verified installation and bilingual What's New notes right inside Settings.

#### Refinements

- Switching accounts updates the displayed state immediately while completing atomic writes in the background, leaving active coding sessions running and restoring the previous account if a write fails.
- Local diagnostic logs stay strictly bounded with automatic rotation and strip tokens, credentials, email addresses, and personal home paths before writing or exporting.
- The main window loads on demand and releases its resources on close, keeping Turna lightweight in the menu bar across long-running sessions.
- Launch at Login, optional switch and quarantine notifications, and automatic pause when an external CLI switches to an unmanaged account keep Turna aligned with your active workflow.
- Native Apple Silicon support covers both macOS 15 Sequoia and macOS 26 Tahoe out of the box.

### 简体中文

#### 新功能

- 菜单栏分栏审视器一屏汇总 Claude、Codex 与 Antigravity 的当前额度与备用账号，状态栏图标与读数跟随当前停留的服务商，并可在仅图标、5h 窗口与周额度之间切换。
- 主窗口以同心双环直观呈现 5h 与周额度余量，在 Antigravity 下分列 Gemini 与第三方双池，并按需展示各模型余量芯片与重置倒计时。
- 自动切号按服务商独立生效，可按需调整触发阈值、最小余量增益、冷却间隔与候选排序，并直接通过拖拽列表调整切号顺位。
- 只读导入向导可发现 Claude Swap、Codex Account Switcher、Antigravity Tools 及本机既有登录账号，仅做只读复制，不改动或删除原工具文件与登录状态。
- 应用内置稳定版、预览版与测试版三通道自动更新，完成签名校验后原地更新，并可在设置中随时查看中英双语更新内容。

#### 优化改进

- 手动与自动切号即点即响并在后台原子落盘，绝不中断正在进行的会话；若写入受阻，会自动恢复原账号并给出清晰提示。
- 本地诊断日志采用定额轮转并自动脱敏，写入与导出前一律剔除令牌、凭据、邮箱与本机个人路径，可在设置中查看目录或一键清空。
- 主窗口按需加载并在关闭后释放资源，长时间常驻菜单栏依然保持轻盈低占用。
- 支持开机自动启动、可选的切号与隔离通知，并在检测到外部工具切换至未托管账号时自动暂停切号，避免覆盖当前工作流。
- 面向 Apple Silicon Mac 提供原生支持，完整兼容 macOS 15 Sequoia 与 macOS 26 Tahoe。
