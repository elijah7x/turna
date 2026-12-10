# Turna Roadmap (M1–M5)

本路线图将 Turna V1 拆解为 5 个可独立验证的里程碑。在 `turna/turna/` 下开启新对话推进研发时，请先阅读 [AGENTS.md](../AGENTS.md) 与对应设计文档，再按当前里程碑顺序落地并逐项勾校验收门禁。

## 总览

| 阶段 | 名称 | 核心承载层 | 状态 | 验收门禁 |
| --- | --- | --- | --- | --- |
| M0 | 建仓、工程契约与可编译骨架 | 仓库根 / `TurnaCore` / `Turna` 壳 | `done` | `xcodegen generate`、`swift test`、`xcodebuild Debug` 通过 |
| M1 | TurnaCore 基础锁、Keychain、子进程与调度单测 | `Packages/TurnaCore` | `done` | 全离线单测通过，无僵尸进程、无锁泄漏、原子落盘故障注入通过 |
| M2 | Claude / Codex / Antigravity 三套 Adapter 与旧工具只读导入 | `Packages/TurnaCore` | `done` | 三家协议解析/切号/导入单测覆盖，绝不破坏旧工具原配置，不强杀活跃会话 |
| M3 | 统一 `AutoSwitchEngine` 与休眠/网络单飞调度 | `Packages/TurnaCore` | `done` | 状态机切换、防抖/冷却、乐观回滚与休眠唤醒单飞去重单测全绿 |
| M4 | 纯 AppKit 毛玻璃菜单栏秒开面板与菜单栏模板图标 | `Turna` (AppKit) | `done` | 离线编译、菜单栏零 SwiftUI 审计与 `MenuBarGlyph` 模板图标已完成；前台 GUI 交互冒烟验收待用户指定执行机器 |
| M5 | 按需主窗口、「晴空素瓷」App 图标与 `/Applications` 打包验收 | `Turna` (SwiftUI 按需) / `../design-archive` / `scripts` | `done` | 离线单测、10 槽位 sRGB AppIcon 导出、中英双语 String Catalog 与 `/Applications/Turna.app` Release 打包安装已完成；前台 GUI 交互冒烟验收待用户指定执行机器 |

> V1 明确不包含：反代/转发网关、历史 Token 账本、Antigravity Classic IDE（`state.vscdb`）。

---

## M1：TurnaCore 基础锁、Keychain、子进程与调度单测

参考规范：[architecture.md](architecture.md)、[providers.md](providers.md)

### 核心交付
- **跨进程文件锁（`CrossProcessLock`）**：基于 POSIX `flock` / 锁文件的非阻塞与超时获取机制，确保切号事务与外部 CLI 不并发写坏配置。
- **原子文件落盘（`AtomicFileStore`）**：同目录临时文件写入 → `fsync` → 原子 `rename`，保留权限位（敏感凭证目录/文件 `0700`/`0600`）。
- **Keychain 访问抽象（`KeychainStore`）**：协议化抽象 + 内存假实现（供单测）+ macOS Security.framework 真实实现；严格避免日志泄密。
- **受控子进程执行器（`SubprocessRunner`）**：支持硬超时、输出字节上限、主动取消、`SIGTERM -> SIGKILL` 兜底与严格 `waitpid` 回收，关闭全部管道 FD。
- **单飞调度与有界缓冲基元**：`SingleFlightCoordinator`、串行写队列与有界内存诊断环形缓冲（零 SQLite、零无限日志）。

### 验收标准
- `swift test --package-path Packages/TurnaCore` 全量通过。
- 锁测试覆盖：同进程重入/竞争超时、释放后可立即复得、异常退出不死锁。
- 原子写测试覆盖：中途失败不破坏旧文件、目标文件权限符合 `0600` 约束。
- 子进程测试覆盖：正常退出、超长输出截断、超时强停且 `waitpid` 完整回收（零僵尸子进程）。
- 全程零明文 secret/token 输出到 stdout/stderr 或诊断环形缓冲。

---

## M2：Claude / Codex / Antigravity 三套 Adapter 与旧工具一键只读导入

参考规范：[providers.md](providers.md)

### 核心交付
- **Claude Adapter**：本地凭证发现、额度状态探测、基于跨进程锁与原子落盘的账号切换，以及活跃 `claude` 会话检测/保护（绝不静默强杀）。
- **Codex Adapter**：Codex 账号配置/认证存储读写、额度获取与原子切换。
- **Antigravity (`agy` CLI) Adapter**：遵循 `agy` CLI 凭证与状态协议的额度探测与切号；显式检测并保护活跃 `agy acp` 会话，明确排除 Classic IDE `state.vscdb`。
- **旧工具一键只读导入（`LegacyImporter`）**：只读扫描受支持的旧账号切换工具/本机现有配置，校验去重后导入 Turna 托管槽位，输出结构化导入摘要（成功/跳过/脱敏标识）。

### 验收标准
- 三家 Adapter 均通过协议与夹具单测（夹具为合成/彻底脱敏数据，不含任何真实 token 或邮箱）。
- 切换事务遵循“拿锁 → 校验目标槽位 → 原子替换 → 验证落盘 → 释放锁”，失败时原活跃配置完好无损。
- 活跃会话保护测试覆盖：检测到运行中的 `agy acp` 或 `claude` 会话时按契约处理，绝不静默 `kill`。
- 只读导入测试覆盖：多次重复导入幂等、源目录/源文件字节级零改动（只读验证）。

---

## M3：统一 `AutoSwitchEngine` 与休眠/网络单飞调度

参考规范：[architecture.md](architecture.md)、[providers.md](providers.md)

### 核心交付
- **统一自动切换引擎（`AutoSwitchEngine`）**：跨三家 Provider 统一的阈值判定、候选账号排序（可用额度 / 重置时间 / 健康度）、冷却窗口防抖（防止两账号来回乒乓切换）。
- **乐观切换与回滚编排**：对外暴露 `<1ms` 内存态乐观更新接口，后台串行执行真实 Adapter 落盘；落盘失败自动回滚内存快照并产生可观测错误事件。
- **系统生命周期与网络单飞调度（`RefreshScheduler`）**：接管定时轮询、macOS 休眠/唤醒（`NSWorkspace` 通知抽象）与网络恢复（`NWPathMonitor` 抽象）信号，将突发并发刷新合并为单飞请求，支持指数退避与休眠期暂停。

### 验收标准
- 确定性虚拟时钟单测覆盖：阈值触发自动切号、所有账号耗尽时安全降级不反复抖动、冷却期内抑制重复切号。
- 并发压测单测覆盖：快速连续手动切号 + 自动刷新交错时，后台写队列严格串行，最终磁盘态与内存态一致；注入落盘失败时内存态准确回滚。
- 休眠唤醒与网络抖动模拟测试：短时间多次唤醒/断网重连仅触发一次单飞探测，不堆叠 Timer 或 Task。

---

## M4：纯 AppKit 毛玻璃菜单栏秒开面板

参考规范：[design-contract.md](design-contract.md)、[architecture.md](architecture.md)

### 核心交付
- **`NSStatusItem` 菜单栏入口**：极简状态呈现与左键弹出/右键快捷菜单。
- **预热 `NSPanel` + `NSVisualEffectView` 毛玻璃面板**：启动后完成轻量预热；点击直接展示并从内存快照 O(1) 更新纯 AppKit 视图，主线程零 I/O。
- **三家 Provider 额度卡片与一键切换交互**：展示当前账号、各窗口剩余额度与重置倒计时、自动切换状态标识；点击账号 `<1ms` 乐观切换并展示轻量落盘态/失败回滚提示。
- **无焦点抢占与外部点击收起**：遵守浮动面板交互契约，不破坏用户当前前台工作流。

### 验收标准
- 代码审计确认菜单栏路径零 `SwiftUI` / `NSHostingView` 常驻依赖，所有面板渲染为纯 AppKit。
- 本地测量：预热后面板点击打开延迟 `<16ms`，切号 UI 乐观反馈 `<1ms`。
- 稳态压力检查：连续开关面板数百次及模拟多轮刷新后，对象引用、Observer 与内存占用无持续增长（符合 500 小时稳态要求）。
- 前台 GUI 实测前先向用户确认执行机器并获授权。

> 当前状态（`done`）：纯 AppKit 菜单栏入口、预热毛玻璃 `NSPanel`、`MenuBarGlyph` 模板图标与菜单栏零 SwiftUI 代码审计及离线编译已完成；前台 GUI 交互冒烟与真机观感实测待用户按工作区规则指定执行机器后进行。

---

## M5：按需主窗口与 `/Applications` 打包验收

参考规范：[design-contract.md](design-contract.md)、[scripts/README.md](../scripts/README.md)

### 核心交付
- **「晴空素瓷」App 图标（独立设计子代理并行交付）**：遵循 Oort 家族 `Clear-Sky Satin Ceramic Glaze` 规范，在仓库外 `../design-archive/icon-v1/` 完成多候选探索、对比画廊与 `SELECTION.md` 归档（复用家族 WebGL2 3D SDF 渲染管线产出 `1024×1024` 透明外圈 `824×824 / r=185` 主稿与 `small` 小尺寸光学主稿），经 `sips` 嵌入 sRGB Profile 导出 10 槽位 PNG 入库至 `Turna/Resources/Assets.xcassets/AppIcon.appiconset/`，源码仓不混入设计过程稿。
- **按需 SwiftUI 主窗口控制器（`MainWindowController`）**：承载账号管理（新增/重命名/禁用/排序）、旧工具一键只读导入向导、自动切换策略配置、受控诊断信息导出（强制脱敏）。
- **关闭即销毁机制**：主窗口关闭时立即卸载 `NSHostingController`、切断订阅、置空窗口与视图模型引用，释放全部 SwiftUI 内存。
- **完整中英双语本地化**：核验 `Turna/Resources/Localizable.xcstrings` 覆盖所有界面文案与错误提示（`en` / `zh-Hans`）。
- **本机打包直装验收**：通过 `./scripts/package_local.sh` 构建 Release 产物并直装 `/Applications/Turna.app`。

### 验收标准
- 生命周期验证：打开主窗口 → 操作各页签 → 关闭窗口后，主窗口对象与 SwiftUI ViewModel 引用计数归零（可由弱引用断言或 Instruments 验证）。
- 离线验证全通过：`xcodegen generate`、`swift test --package-path Packages/TurnaCore`、`xcodebuild` Release 构建与 `./scripts/package_local.sh` 安装 `/Applications/Turna.app` 成功且产物签名/Info.plist 完整。
- 真机交互验收（需先征询用户指定机器并获授权）：验证三家账号只读导入、手动切换、面板毛玻璃观感与关闭主窗口后的常驻内存回落。

> 当前状态（`done`）：按需 SwiftUI 主窗口（关闭即销毁并释放堆页）、10 槽位 sRGB「晴空素瓷」AppIcon 导出、中英双语 `Localizable.xcstrings`、离线单测与本机 `/Applications/Turna.app` Release 打包安装已完成；前台 GUI 交互冒烟与真机内存回落验收待用户按工作区规则指定执行机器后进行。

---

## 新会话推进约定

1. 新会话开启后，先读 [AGENTS.md](../AGENTS.md) 与当前目标里程碑引用的 `docs/*.md`。
2. 每次优先完成一个完整里程碑或清晰子切片，并补充对应 `Packages/TurnaCore/Tests/TurnaCoreTests/` 单测。
3. 完成后跑通离线门禁（`xcodegen generate`、`swift test --package-path Packages/TurnaCore`、`xcodebuild` Debug），并同步更新本文件里程碑状态。
4. 涉及前台真机验证、`git commit` 或 `git push` 时，停下说明影响并等待明确授权。
