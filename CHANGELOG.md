# Changelog

All notable changes to Turna are documented in this file.

## [Unreleased]

### English

#### Refinements

- The installer window has a new look: a sheet peeling back between Turna and Applications.

#### Bug fixes

- In-app updates now prefer GitHub when it responds in time and switch mirrors automatically if a download slows to a crawl.

### 简体中文

#### 优化改进

- 安装窗口换了新设计：Turna 与「应用程序」之间，一页纸正轻轻掀开。

#### 问题修复

- 应用内更新在 GitHub 可访问时不再被慢速镜像拖慢，下载持续过慢时也会自动切换备用源。

## [1.2.0] - 2026-12-22

### English

#### Refinements

- Settings now uses a clean single-page layout uniting General, Auto-Switch with collapsible Switching Rules, and About without a separate left sidebar.
- The About section adopts a refreshed colophon with MITNC-1.0 license details, alongside a top-right hushwood studio entry showcasing the Hushwood app family.
- Account setup is more direct: overview cards offer quick `+` triggers to add accounts, Antigravity OAuth client configuration lives inside Add Account, and legacy local login scanning along with redundant provider toggles have been retired.

#### Bug fixes

- Updates now install on any Mac without Apple's developer tools. If this update doesn't finish on its own, download it once and replace the app in Applications; your settings stay in place.

### 简体中文

#### 优化改进

- 「设置」改为居中单页布局，将「通用」、「自动切号」（含可折叠的「切号规则」）与「关于」整合为一页，移除原有左侧栏。
- 「关于」区域换上新版版式与 MITNC-1.0 许可说明，并在设置右上角新增 hushwood studio 品牌页入口。
- 账号添加路径更为直接：总览卡片支持点击 `+` 直接添加账号，Antigravity OAuth 客户端配置并入「添加账号」表单，同时移除旧版扫描本机登录界面与冗余开关。

#### 问题修复

- 未安装 Apple 开发者工具的 Mac 现已支持正常完成自动更新。如果这次更新没有自动完成，请手动下载一次并替换「应用程序」里的旧版，设置会保留。

## [1.1.0] - 2026-12-19

### English

#### New features

- Menu Bar Providers in Settings › General and the menu bar right-click menu lets you check multiple providers to show their icons and quota readouts side by side in the menu bar while keeping a single focused provider by default. Clicking any displayed provider icon opens the menu bar panel directly to that provider.

### 简体中文

#### 新功能

- 「设置 › 通用」与菜单栏右键菜单支持勾选多家「菜单栏显示服务商」，默认仍仅显示当前聚焦的一家；多选后可在菜单栏并排呈现各自图标与额度读数，点击对应图标即可直达该服务商。

## [1.0.0] - 2026-12-18

### English

#### Refinements

- Turna 1.0.0 debuts a peeled porcelain card app icon aligned with the Hushwood app family.
- The About page in Settings pairs top version and update status pills with expandable What's New release summaries, a compact Update channel menu, and background auto-update details.
- Settings stays focused on everyday preferences without developer diagnostic log tools, while Scan Local Logins & Supported Tools now lives under Providers & Sign-In.

### 简体中文

#### 优化改进

- Turna 1.0.0 换上与 Hushwood 应用家族一致的卷角白瓷卡片新图标。
- 「设置」中的「关于」页面采用精简布局，顶部并列展示版本与更新状态胶囊，整合可展开的「更新内容」版本摘要、紧凑的「更新通道」菜单与后台自动更新说明。
- 「设置」聚焦日常使用偏好而不再保留开发调试向的诊断日志工具，「扫描本机登录与兼容工具」现归入「服务商与接入」。

## [0.3.1] - 2026-12-17

### English

#### Bug fixes

- Switching Antigravity accounts now clears lingering unified-login sessions so newly started Antigravity tools actually use the selected account instead of silently staying on the previous one. Any unmanaged login found there is backed up into Turna before switching and restored if the switch rolls back.
- External unified-login sessions are now detected automatically instead of leaving Turna showing a stale active badge, and using Sync Current CLI Login cleanly adopts that active session without triggering repeat warnings.
- When active Antigravity sessions are already running during a switch, Turna now displays a calm dismissible reminder that existing sessions keep the previous account until restarted, without interrupting ongoing work.

### 简体中文

#### 问题修复

- 切换 Antigravity 账号时会自动接管并清理残留的统一登录会话，确保新启动的工具真正使用刚切到的账号，不再静默停留在旧号；若检测到未纳管账号会先备份入库，并在回滚时完整恢复。
- 外部通过统一登录切换账号时会自动触发告警并清除过期活跃标记，点击「同步当前 CLI 登录」接管该会话后也不会再反复误报。
- 切号时若检测到仍有运行中的 Antigravity 会话，界面会展示可关闭的温和提示，说明现有会话需重启后才生效，且绝不中断正在进行的任务。

## [0.3.0] - 2026-12-14

### English

#### New features

- Antigravity Ultra accounts now distinguish Ultra 5× and Ultra 20× plan badges across both the main window and the menu bar, mirroring Claude's Max 5× and Max 20× presentation.

#### Bug fixes

- Antigravity browser sign-in now always uses the standard consumer session, preventing freshly added Ultra accounts from showing an Enterprise badge or getting falsely marked as unavailable for automatic switching.
- Accounts signed in on an incompatible channel now show a clear channel mismatch prompt for one-click re-authorization instead of a suspension warning, and manual refresh immediately re-checks restricted accounts.
- Clearing accounts and signing back in right away no longer races with pending removal cleanup.

### 简体中文

#### 新功能

- Antigravity Ultra 账号现已在主窗口与菜单栏区分显示 Ultra 5× 与 Ultra 20× 徽标，与 Claude 的 Max 5× / Max 20× 呈现保持一致。

#### 问题修复

- Antigravity「使用浏览器登录」现固定采用标准消费者会话，避免新添加的 Ultra 账号误显示为 Enterprise 徽标或被误判为「该账号当前不可用于自动切号」。
- 此前通过不兼容通道登录的账号会明确提示通道不匹配并引导一键重新授权，不再误报受限；手动刷新也会立即重查受限账号状态。
- 清空账号后立刻重新添加或同步不再与后台删除清理产生竞态。

## [0.2.3] - 2026-12-14

### English

#### New features

- Antigravity accounts can now be added directly through Sign in with Browser whenever the Antigravity CLI is installed, letting you sign in to multiple accounts repeatedly without configuring a custom OAuth client or signing out your current CLI session.

#### Bug fixes

- Background Antigravity refreshes no longer trigger repeated macOS "Keychain Not Found" dialogs when refreshing credentials in an isolated environment.
- Sync Current CLI Login now reliably picks up the active Antigravity CLI account after switching or re-signing in, updates matching accounts in place without duplicates, and stays clear of unrelated credentials after signing out.

### 简体中文

#### 新功能

- 本机已安装 Antigravity CLI 时，Antigravity「添加账号」可直接点击「使用浏览器登录」反复添加多个账号，无需手动配置自定义 OAuth 客户端，也不必先登出当前 CLI 会话。

#### 问题修复

- 后台隔离刷新 Antigravity 凭据时不再反复弹出 macOS「找不到用于储存“antigravity”的钥匙串」系统提示框。
- 退出并重新登录 Antigravity CLI 后，点击「同步当前 CLI 登录」可准确同步当前活跃账号并与既有账号原地合并去重，登出后也不会误认其他遗留登录态。

## [0.2.2] - 2026-12-14

### English

#### Refinements

- Auto-switch is now controlled directly by each provider's own switch across Claude, Codex, and Antigravity, without a separate Global Auto-Switch setting in General that could silently pause active provider rules.

#### Bug fixes

- Background quota refreshes now follow system-wide keyboard and mouse activity instead of only clicks inside Turna, preventing long uninterrupted coding sessions from throttling polling and missing automatic account switches.

### 简体中文

#### 优化改进

- 自动切号回归由 Claude、Codex 与 Antigravity 各自的开关独立控制，不再额外设置容易遮蔽单服务商开关状态的「全局自动切号」总开关。

#### 问题修复

- 后台轮询改为依据系统级键鼠活跃状态判定空闲，在代码工具中长时间专注工作、未点击 Turna 界面时不再误降轮询频率或跳过备用账号刷新。

## [0.2.1] - 2026-12-12

### English

#### Bug fixes

- Antigravity accounts that downgrade to the Free plan keep refreshing quota normally and update their plan badge to Free instead of getting stuck behind a false account verification prompt.
- Clicking Open Verification on a Google verification prompt now targets the matching account in browsers signed in to multiple Google accounts, and manual refresh immediately re-checks verification status without waiting out the background cooldown.

### 简体中文

#### 问题修复

- Antigravity 账号降级为 Free 方案后可继续正常刷新配额并将徽标更新为 Free，不再误陷账号验证提示。
- 多 Google 账号登录的浏览器中点击「打开验证」会直接定位到对应账号，完成验证后点击手动刷新即可立即重查恢复，无需等待后台冷却结束。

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
