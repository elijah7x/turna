# Turna 架构规范（500 小时稳态版）

本文沉淀 Turna 的系统工程架构、并发边界、内存与进程护栏。所有面向 `TurnaCore` 与 `Turna` App 的实现必须遵守本文约束；三家服务商（Claude / Codex / Antigravity）的底层协议、锁文件与旧工具导入细则另见 [providers.md](providers.md)，界面与交互约束见 [design-contract.md](design-contract.md)。

---

## 一、工程北极星与稳态预算

Turna 定位为「Alfred 级」常驻菜单栏工具：开机常驻数百小时无体感、点击即亮、切换即落、绝不拖慢整机。

| 指标 | 目标预算 | 说明与基线约束 |
| --- | --- | --- |
| 连续常驻周期 | `>= 500 h` | 无内存爬坡、无 FD 泄漏、无僵尸/孤儿进程、无日志磁盘膨胀、无 Keychain 弹窗风暴 |
| 菜单栏点击首帧 | `< 16 ms`（常态 / 压缩唤醒后 `2–6 ms`） | 从 `NSStatusItem` 点击到毛玻璃面板首帧点亮；热路径零磁盘/零网络/零 Keychain 阻塞 |
| 账号切换响应 | `< 1 ms`（UI 乐观切换） | 内存激活态同帧生效；真实文件与凭据写入由后台 `SwitchActor` 串行事务提交 |
| 稳态物理内存 | `~25–35 MB` | 纯菜单栏常驻态 footprint；关闭主窗口销毁 SwiftUI 视图树后应快速回落至此区间 |
| 空闲 CPU 占用 | `0.0%` | 静止状态无忙等、无多定时器分散唤醒、无隐藏视图布局循环 |
| 磁盘日志上限 | `<= 2 MB`（`1 MB × 2`） | 封顶轮转，禁止随运行时间线性增长 |

---

## 二、总体管线与模块分层

### 2.1 系统管线总览

```text
  [NSStatusItem 点击]       [单一 tolerance 定时器]       [休眠/唤醒 · 网络变更]
          |                            |                             |
          v                            +-------------+---------------+
  +-----------------------+                          v
  |  MenuBarPanel (AppKit)|             +-------------------------+
  |  预热无边框 NSPanel     |<-- 快照 ----|  RefreshScheduler       |
  |  NSVisualEffectView   |             |  防抖 · 单飞去重         |
  +-----------+-----------+             +------------+------------+
              |                                      |
      <1ms 乐观点击 / 自动切号                         v
              |                         +-------------------------+
              v                         |  ProviderAdapter (×3)   |
  +-----------------------+             |  Claude/Codex/Antigrav  |
  |     SwitchActor       |             +------------+------------+
  | 目录锁 -> 原子替换 ->  |                          |
  | Keychain -> 回滚保护  |                          v
  +-----------+-----------+             +-------------------------+
              |                         |  SubprocessRunner       |
              +------------------------>|  独立进程组 · 8s 硬超时   |
                                        |  waitUntilExit · 关 FD  |
                                        +-------------------------+
  [按需打开主窗口]
          |
          v
  +-----------------------+
  | MainWindowController  |  .accessory -> .regular；关闭即销毁 NSWindow/NSHostingView
  | (SwiftUI 按需装载)     |  -> 切回 .accessory -> malloc_zone_pressure_relief(nil, 0)
  +-----------------------+
```

### 2.2 模块分层与依赖方向

依赖方向严格单向：**`Turna`（App） → `TurnaCore`（SwiftPM Library） + `AppUpdateKit`（本地同步 SwiftPM Library）**。`TurnaCore` 与 `AppUpdateKit` 均禁止依赖 App Target 或 UI 框架（`TurnaCore` 不得 `import AppKit` / `import SwiftUI`），所有核心逻辑均可在无头环境下通过纯 `swift test` 确定性验证。

| 层级 | 目标 | 目录 / 子模块 | 职责边界 | 允许依赖框架 |
| --- | --- | --- | --- | --- |
| Core | `TurnaCore` | `Packages/TurnaCore/Sources/TurnaCore/` | 纯领域逻辑、状态机、凭据抽象、子进程护栏与调度核心 | `Foundation`, `Darwin`, `OSLog`, `Network`, `Security`（经协议隔离） |
| — | — | `Models/` | 账号、Provider 类型、额度窗口（5h / 7d / 多池 / 单模型细分）、状态枚举、菜单栏显示配置、切换事务结果、导入摘要；全量 `Sendable`、`Codable`、`Equatable` | 同上 |
| — | — | `Providers/` | `ProviderAdapter` 协议与 Claude / Codex / Antigravity 三家适配器（解析额度、读取当前生效态、执行切换钩子）；外部 IO 通过协议注入支持单测桩 | 同上 |
| — | — | `Credentials/` | 自有 Keychain 仓（`io.github.elijah7x.Turna`）与跨工具共享凭据桥接（单次 `/usr/bin/security -i` stdin 管道客户端） | 同上 |
| — | — | `AutoSwitch/` | 优先级顺位、阈值与冷却期判定策略，以及全局串行事务执行器 `SwitchActor`（锁、快照、原子替换、回滚） | 同上 |
| — | — | `Subprocess/` | 统一 `SubprocessRunner`（独立进程组、8s 超时两段强杀、必调回收、Pipe FD 清理、输出字节封顶） | 同上 |
| — | — | `Scheduler/` | 单一 `tolerance` 节拍器、单飞（single-flight）去重、防抖与退避策略、电源/网络事件收敛入口 | 同上 |
| — | — | `Importers/` | 旧工具账号与本地配置只读发现、解析、去重与校验；严禁修改或删除源工具原始文件 | 同上 |
| — | — | `Diagnostics/` | `LogRedactor` 全量脱敏与 `TurnaLogger`（OSLog + `minimumDiskLevel` 过滤 + `1 MB × 2` 定额轮转磁盘日志 + 内存环形缓冲） | 同上 |
| Kit | `AppUpdateKit` | `Packages/AppUpdateKit/` | 零第三方依赖、零 UI 依赖的自更新基础库（版本解析、双源 Feed 合并、fail-closed 下载/验签/原子替换安装与双语 `ReleaseNotesDigest`）；同步自上游 Tag，禁止就地打补丁 | `Foundation`, `Security`, `CryptoKit` |
| App | `Turna` | `Turna/Entry/` | **纯 AppKit 常驻层**：`NSStatusItem`（跟随服务商图标与 5h/周/仅图标读数）、预热无边框 `NSPanel`、原生 AppKit/CA 视图层、右键菜单与系统事件监听 | `TurnaCore`, `AppUpdateKit`, `AppKit`, `QuartzCore`, `Network` |
| App | `Turna` | `Turna/Updates/` | `TurnaUpdates` 配置桥接（`UpdateChecker` / `AppUpdater` / 内置 `CHANGELOG.md` 缓存）与 `UpdateChannel+Display` 双语状态/错误映射 | `AppUpdateKit`, `TurnaCore`, `Foundation` |
| App | `Turna` | `Turna/MainWindow/` | **按需 SwiftUI 主窗口层**：`MainWindowCoordinator`、悬浮胶囊左轨、同心双环多池总览/三家管理页、二级平铺设置与更新页、拖拽排序、首次只读导入向导；关闭即彻底卸载 | `TurnaCore`, `AppUpdateKit`, `AppKit`, `SwiftUI` |

---

## 三、进程形态与内存生命周期

### 3.1 默认后台常驻态（`.accessory`）

- `Info.plist` 默认配置 `LSUIElement = YES`，启动时进程策略为 `NSApplication.ActivationPolicy.accessory`。
- 常驻态下不显示 Dock 图标、不进入 `⌘Tab` 切换列表、不抢占用户当前应用的键盘焦点与系统顶栏菜单。
- 启动阶段仅初始化 `TurnaCore` 运行时、加载内存快照、注册状态栏入口并预热原生菜单栏面板；**绝不**在启动时初始化任何主窗口 SwiftUI 视图树。

### 3.2 主窗口按需提升与销毁回收闭环

主窗口严格保持**单实例**。用户点击菜单栏「打开主窗口」或通过快捷动作唤起时，按以下状态机流转：

1. **打开主窗口**：
   - 若窗口控制器已存在，直接激活并前置；否则实例化 `MainWindowController` 及其内部的 SwiftUI `NSHostingView`。
   - 调用 `NSApp.setActivationPolicy(.regular)`，随后 `NSApp.activate(ignoringOtherApps: true)` 并前置窗口，提供完整原生 macOS 窗口体验（含 Dock 图标与标准窗口快捷键）。
2. **关闭主窗口（`windowWillClose`）**：
   - 取消主窗口专属的 UI 观察订阅，将 `window.contentViewController = nil` / `window.contentView = nil`，彻底断开 `NSHostingView` 与 `NSWindow` 的强引用，使整个 SwiftUI AttributeGraph、状态观察与 Metal/CA 后备表面随控制器同步 deinit。
   - 立即将激活策略切回 `NSApp.setActivationPolicy(.accessory)`，使进程退回无 Dock 图标的轻量菜单栏态。
   - 在当前关闭事件结束、对象释放完成后（例如下一轮 RunLoop 或短暂延迟 250ms 后，确认无新主窗口被重新打开），异步调用 `malloc_zone_pressure_relief(nil, 0)`，通知 Darwin `libmalloc` 立即向内核归还主窗口期间分配的空闲堆页，防止 RSS 长期停留在 60–100 MB+ 的高水位。
3. **应用退出（`applicationWillTerminate`）**：
   - 停止调度器，向 `SubprocessRunner` 登记的所有在途子进程组广播取消与回收，等待在途 `SwitchActor` 关键原子步骤收束（设短上限避免阻塞系统关机），最后刷新并关闭本地诊断日志句柄。

---

## 四、菜单栏秒开管线（`< 16 ms`）

### 4.1 架构禁令：坚决不用 SwiftUI `MenuBarExtra(.window)`

Turna 明确禁止使用 SwiftUI `MenuBarExtra(.window)` 实现菜单栏弹窗，原因如下：

- SwiftUI `MenuBarExtra(.window)` 在长时间常驻、经历内存压缩或合盖唤醒后，首次弹出常触发昂贵的视图树重建、环境继承校验与约束求解，易出现 80–300 ms 延迟、首帧白闪或窗口锚点漂移。
- 常驻 SwiftUI 运行时与隐藏视图状态树会使常驻内存难以压在 `25–35 MB` 目标内。

### 4.2 原生 AppKit 预热面板管线

为保证经历数百小时待机、系统压缩内存或休眠唤醒后仍能在 **2–6 ms 内一帧点亮**，菜单栏采用全原生 AppKit 管线：

1. **入口与定位**：
   - 使用 `NSStatusBar.system.statusItem(withLength: .variableLength)` 绑定直接 `action` 回调，零 SwiftUI 桥接。
   - 点击时读取 `statusItem.button?.window?.frame` 计算面板锚点坐标，确保在多屏与刘海屏边缘自动做水平夹逼（不裁出屏幕外）。
2. **启动预热的无边框 `NSPanel`**：
   - 启动完成即创建并保留单一 `MenuBarPanel` 实例（`NSPanel` 子类），配置如下不变式：
     - `styleMask = [.borderless, .nonactivatingPanel]`：弹出与交互不抢占当前前台 App 的焦点，用户正在输入的终端/编辑器不断流。
     - `isReleasedWhenClosed = false`：关闭仅执行 `orderOut(nil)`，保留窗口句柄与底层结构，消除反复向 WindowServer 申请/销毁窗口的延迟。
     - `collectionBehavior = [.canJoinAllSpaces, .fullScreenAuxiliary, .transient, .ignoresCycle]`：在任意桌面空间与全屏应用之上立即可见，不混入 `⌘Tab` 与调度中心。
     - `level = .statusBar`（或 `.popUpMenu`）：稳居状态栏浮层层级，且 `isOpaque = false`、`backgroundColor = .clear`。
3. **WindowServer 硬件合成毛玻璃**：
   - 根内容容器采用系统 `NSVisualEffectView`（`material = .popover`，`blendingMode = .behindWindow`，`state = .active`），配合连续圆角蒙版与系统级阴影，全部由 WindowServer 硬件合成器执行，零 CPU 离屏模糊。
4. **轻量原生 AppKit / Core Animation 视图层**：
   - 面板内部所有 Provider 分段、细进度条（`CALayer` 宽度/几何直驱）、等宽数字读数（`NSTextField`）、同组候选切换药丸按钮、悬停细分视图与底栏，全部以原生 `NSView` / `CALayer` 构建，采用快照差异刷新（仅在绑定字段变化时更新对应控件）。
   - **热路径零 I/O**：点击菜单栏图标时绝不等待网络、磁盘读取、Keychain 访问或子进程探活，直接渲染内存中最新状态快照并 `orderFrontRegardless()`。
   - **不可见即静默**：面板 `orderOut` 隐藏期间，停止一切悬停态跟踪与面板内局部刷新计时，确保隐藏态零 CPU 开销。
5. **自动收起策略**：
   - 面板展示时注册轻量全局/本地鼠标点击监听、`Esc` 快捷键与 `NSWorkspace.didActivateApplicationNotification` / 屏幕配置变化监听；退后台或点击面板外任意区域立即收起并注销瞬态监听器，避免全局事件钩子常驻泄漏。

---

## 五、乐观秒切与 `SwitchActor` 串行事务

用户点击切换账号（或自动切号引擎触发换号）时，系统将「界面响应」与「持久化事务」解耦：

### 5.1 `< 1 ms` 乐观切号路径（MainActor）

1. 用户点击菜单栏或主窗口中的候选账号药丸。
2. `AppState` 在 `@MainActor` 内同步完成内存激活态切换：`activeAccountID[provider] = targetID`，并将对应 Provider 标记为 `switching(targetID, generation)`。
3. 原生菜单栏视图在**同一帧内（< 1 ms）**更新选中药丸与主读数，不锁 UI、不弹阻塞进度框。
4. 连续快速点击同一 Provider 下的多个候选账号时，通过递增 `generation` 序号管理：后台若当前事务尚未进入落盘临界区则折叠为最新目标；若已有事务在途，则等待其安全提交/收尾后只执行最后一次目标，绝不出现旧切号覆盖新切号的乱序落盘。

### 5.2 后台串行事务（`SwitchActor`）

所有修改本机工具配置或凭据的写操作，统一收敛至 `TurnaCore.SwitchActor` 串行执行，禁止任何模块绕过事务直接写目标配置目录。

单次切换事务严格遵循五步协议：

```text
1. 获取目录锁 (flock / atomic lock dir，带陈旧锁超时判定)
       │
       ▼
2. 读取并保存当前回滚快照 (目标配置文件原内容 + 目标 Keychain 原值)
       │
       ▼
3. 临时文件写入 (权限 0600) -> fsync(fileFD) -> rename() 原子替换 -> fsync(dirFD)
       │
       ▼
4. 更新 Keychain (自有仓元信息 + 跨工具共享条目经 /usr/bin/security -i 管道)
       │
       ▼
5. 释放目录锁
   ├─ 成功：校验 generation 匹配后清除 switching 标记，触发一次防抖校验刷新
   └─ 失败：逆序回滚 Keychain 与配置文件 -> 释放锁 -> MainActor 回滚内存激活态并平静报错
```

关键不变式：

- **绝不半写损坏配置**：所有磁盘配置写入必须在**目标文件所在同一文件系统**创建 `.turna-tmp-<uuid>` 临时文件，设置权限 `0600`，执行 `fsync()` 后调用 `rename()` 原子替换，杜绝断电或进程中断留下截断 JSON。
- **异常必回滚**：步骤 3 或步骤 4 任一环节失败（磁盘满、权限受限、锁争用超时、Keychain 写入拒绝），必须在释放目录锁之前尝试按逆序恢复步骤 2 的备份快照，并向 UI 汇报确切失败原因；UI 立即将高亮激活态回滚至真实生效账号，保证「界面显示即磁盘真实状态」。
- **绝不静默杀进程**：事务层只做配置与凭据的原子切换，绝不向正在运行的 Claude Code / Codex / Antigravity / Tivano Agent 进程发送终止信号。

---

## 六、五项 500 小时防漏护栏

长时间常驻应用的主要崩溃与劣化来源集中在：僵尸进程与 FD 泄漏、外部探活副产物磁盘膨胀、Keychain ACL 弹窗、定时器/唤醒风暴与日志膨胀。Turna 以五项强制工程护栏逐一封死：

### 护栏 1：SubprocessRunner 统一进程组 + 8s 硬超时 + 必调回收防僵尸

- **统一入口**：全仓禁止业务代码直接实例化裸 `Foundation.Process`，所有外部 CLI 探活与工具调用必须经由 `TurnaCore.SubprocessRunner`。
- **进程组隔离**：子进程启动时强制置于独立进程组（`setpgid` / `posix_spawn` 独立 PGID），确保外部工具二次拉起的孙进程（如 Node runtime、辅助脚本）归属同一进程组，收尾时可整组清除，杜绝孤儿进程驻留内存。
- **8s 硬超时两段终止**：默认硬超时 `8s`（可由适配器传入更短上限，禁止无限等待）。超时或上游 Swift `Task` 取消时：
  1. 先向整个进程组发送 `SIGTERM`（`kill(-pgid, SIGTERM)`），给予 `2s` 优雅退出宽限期；
  2. `2s` 后进程仍未退出，立即向进程组发送 `SIGKILL`（`kill(-pgid, SIGKILL)`）。
- **确定性回收与 Pipe FD 防泄漏**：
  - 任何退出路径（正常、失败、超时、任务取消）都**必须调用 `waitUntilExit()`**（在后台并发池执行，不阻塞 MainActor），确保内核进程表不积累 `<defunct>` 僵尸进程。
  - 所有为 stdout / stderr / stdin 创建的 `Pipe` 必须在 `defer` 中显式调用 `closeFile()` 关闭读写端文件句柄；并对 stdout/stderr 读取实施硬字节上限（默认 `1 MB`），防止异常输出冲爆常驻内存。

### 护栏 2：Codex 探活隔离桩目录与 `logs_2.sqlite` 清理

- **问题根因**：直接指向用户日常 `CODEX_HOME` 做周期性探活，会导致 Codex CLI 不断向会话日志与 `logs_2.sqlite`（含 `-wal` / `-shm`）写入记录，500 小时运行后不仅污染用户真实工作目录，还会造成数百 MB 级磁盘泄漏。
- **架构约束**：
  - Codex 探活必须使用 Turna 托管的**临时或精简桩目录**（位于 `~/Library/Caches/Turna/probe-codex/` 或单次隔离临时目录），仅投影探活所需的最小凭据与配置，严禁把探活写操作落入用户真实日常工作区。
  - 若使用单次临时目录，探活结束在 `defer` 中整目录删除；若复用精简桩目录，每次探活结束（无论成功或失败）必须在 `defer` 中**清理或截断 `logs_2.sqlite` 及其 `-wal` / `-shm` 伴生文件**，并定期校验桩目录总占用处于 KB 级基线。

### 护栏 3：Keychain 凭据收归与无弹窗跨工具访问

- **自有凭据统一收归**：Turna 自身存储的账号副本、导入凭据快照及同步校验元数据，统一收归单一 Keychain Service：**`io.github.elijah7x.Turna`**，按 `account` 键区隔 Provider 与账号 UUID，不散落多余 service 条目。
- **跨工具共享条目走单次 `/usr/bin/security -i` stdin 管道**：
  - 当读取或更新由外部 CLI 创建的共享 Keychain 条目时，直接调用 Security.framework C API 在 Turna 每次本地重新编译、更新签名或升级版本后，极易因 macOS Keychain ACL 签名校验变更触发系统授权弹窗，严重破坏静默常驻体验。
  - 统一通过 `SubprocessRunner` 启动单次 `/usr/bin/security -i` 交互子进程，将批处理读写指令经 **stdin 管道**送入（单次交互耗时约 `~5 ms`），借用系统自带且签名长期稳定的 `/usr/bin/security` 访问共享条目，规避二进制升级后的 ACL 弹窗。
  - **机密安全红线**：凭据明文严禁出现在命令行参数（`argv`）或环境变量中，只能通过 stdin 管道传输，写入完毕立即关闭 stdin 并回收缓冲区内存。

### 护栏 4：休眠/唤醒 + 网络防抖单飞刷新 + 单一 `tolerance` 定时器（0.0% 空闲 CPU）

- **电源生命周期收敛**：监听 `NSWorkspace.willSleepNotification` 与 `NSWorkspace.didWakeNotification`。
  - `willSleep` 触发时立即暂停定时节拍器并取消在途探活任务，避免合盖瞬间因网络中断写入虚假离线/超时状态。
  - `didWake` 触发后不立即并发轰炸，而是启动防抖窗口（默认 `2–3 s`）等待网卡与系统服务恢复后再合批触发一次刷新。
- **网络状态感知**：由 `NWPathMonitor` 持续低开销监听路径状态；网络 `.unsatisfied` 时挂起后台周期探活，避免离线状态下反复起子进程做无效重试；网络恢复 `.satisfied` 时同样走防抖后触发一次单飞刷新。
- **单飞（Single-Flight）合并**：同一 Provider 任意时刻至多允许 **1 个**探活任务在途。在途期间若再次收到定时、唤醒、联网或手动刷新信号，不并发启动第二个任务，而是复用当前在途任务或在完成后合并为至多 1 次尾随刷新。
- **单一 `tolerance` 定时器**：整个应用只维护**唯一一只**后台周期定时器（`DispatchSourceTimer` / `Timer`），显式设置宽松 `tolerance`（不低于刷新周期的 `15%–20%`），配合 macOS 定时合并与 App Nap 机制；禁止按账号或按 Provider 各自创建独立定时器。静止空闲态下目标 CPU 占用为 **`0.0%`**。

### 护栏 5：OSLog 脱敏日志 + `minimumDiskLevel` 分级落盘 + 封顶 `1 MB × 2` 轮转

- **OSLog 脱敏与 `LogRedactor` 规则**：
  - 统一使用 `os.Logger(subsystem: "io.github.elijah7x.Turna", category: ...)`，OSLog 参数默认保持 `.private`。
  - 落盘日志与 OSLog 共享同一套 `LogRedactor`，在写入内存缓冲、OSLog 或磁盘前自动抹除以下敏感信息：
    1. access token、refresh token、id token、API key、client secret、cookie、session 凭据、原始 HTTP `Authorization` / `Set-Cookie` 头与 `/usr/bin/security -X` / `-w` 密码负载；
    2. 独立 JWT 及三家服务商凭据特征前缀（`sk-ant-`、`sk-`、`sess-`、`ya29.`、`1//`、`GOCSPX-`）；
    3. OAuth 回调与交换链路中的**授权码与临时态参数**（如 `code=...`、`authorization_code`、`state` / `code_verifier` 等敏感查询与 JSON 字段）；
    4. 完整用户邮箱地址（统一替换为 `<redacted-email>`）以及本机个人家目录路径（`/Users/<username>` 统一折叠为 `~`）。
- **磁盘落盘级别（`minimumDiskLevel`）与封顶轮转**：
  - `TurnaLogger` 支持 `minimumDiskLevel`（默认仅将达到磁盘门槛的重要运行事件与告警/错误写入磁盘，避免高频 `.debug` 探活噪音快速冲刷轮转文件，同时内存有界环形缓冲与 OSLog 仍保留细粒度诊断）。
  - 本地诊断日志落盘至 `~/Library/Logs/Turna/turna.log`（当前份）与 `turna.log.1`（历史份），目录权限 `0700`、文件权限 `0600`，由独立低优先级串行写队列异步追加，永不阻塞 MainActor。
  - 严格执行 **`1 MB × 2` 硬封顶**：当 `turna.log` 体积即将超过 `1,048,576` 字节时，关闭当前句柄、`fsync` 后执行 `rename("turna.log", "turna.log.1")` 原子轮转覆盖旧份并重建新文件；两份合计永不超过 `2 MB`。
  - 自动脱敏的有界日志仅在后台静默落盘维护于 `~/Library/Logs/Turna/`（`1 MB × 2` 硬上限轮转），面向日常用户的「设置」界面不暴露日志导出、在 Finder 中显示或清空日志等开发者诊断控件。

---

## 七、双源安全更新架构（`AppUpdateKit`）

Turna 接入本地同步的 `Packages/AppUpdateKit`（权威协议与安全细节见 [Packages/AppUpdateKit/README.md](../Packages/AppUpdateKit/README.md)），采用无提权、非沙盒、整包公证 DMG 的 fail-closed 自更新架构：

- **单生产身份与累积三通道**：公开 `Stable`（`X.Y.Z`）、`Preview`（`X.Y.Z-preview.N`）与 `Beta`（`X.Y.Z-beta.N`）三档通道共享唯一 Bundle ID `io.github.elijah7x.Turna` 与无角标正式图标，升级与切通道保留全部本地账号数据、Keychain 凭据与系统授权。频道遵循累积包含关系（`Stable < Preview < Beta`），且**仅允许严格向前升级，绝不自动降级**。
- **双源检查与跨源一致性**：
  - `Stable` 优先检查三路冗余静态 `flat-v1` `updates.json` 镜像（`elijah.ac.cn`、`elijah7x.github.io`、`raw.githubusercontent.com`），并与 GitHub Releases API 协同校验；
  - `Preview` / `Beta` 通过 GitHub Releases API 按资产名 `Turna-<releaseVersion>-<build>.dmg` 与 `prerelease` 对称标志严格筛选（标志不匹配一律拒推）；
  - 多源回报同一版本时，必须 `sha256` 与 `size` 完全一致方合并备用镜像 URL，冲突整组丢弃。
- **Fail-Closed 下载、验签与原子替换**：
  - 仅允许 HTTPS 默认 443 端口及 `update-kit.json` 中白名单主机，Feed 拉取锁定同源重定向；
  - 下载至 `~/Library/Application Support/Turna/Updates/`（`0700` 私有暂存目录），完成精确字节数与流式 SHA-256 校验、只读私有 `hdiutil` 挂载、`ditto` 提取；
  - 严格执行 `SecStaticCode` 签名验证（锁定 Apple 锚点 + `io.github.elijah7x.Turna` + Developer ID OID + Team ID `5WF7HRPLRX`）、`Info.plist` 版本核对（`CFBundleShortVersionString` / `TurnaReleaseVersion` / `CFBundleVersion`）及 `spctl` Gatekeeper 评估；
  - 仅在全部通过后执行同卷备份、原子替换、清除隔离属性与失败回滚；`DEBUG` 构建与非 Developer ID 签名环境自动处于 `.unsupported`，绝不执行越权自改写。
- **内置双语发版说明**：根目录 `CHANGELOG.md` 随 App 打包入资源目录，`ReleaseNotesDigest` 优先按当前系统语言解析更新源或内置日志，自动跳过 `## [Unreleased]` 段落。

---

## 八、并发模型与本地数据布局

### 8.1 Swift 6 并发边界

- **`Turna` App Target**：UI 控制器、状态栏面板、主窗口状态绑定隔离在 `@MainActor`，遵循严格并发检查（Swift 6 language mode）。
- **`SwitchActor` / `StoreActor` / `RefreshScheduler`**：在 `TurnaCore` 内以独立 `actor` 封装可变状态，所有跨 actor 传递的数据模型均符合 `Sendable`。
- **阻塞 I/O 与子进程**：文件系统原子替换、`flock` 锁等待、Pipe 读取与 `waitUntilExit()` 绝不占用 `@MainActor`，统一运行在后台队列 / 并发执行器上。

### 8.2 本地存储布局

```text
~/Library/Application Support/Turna/
  accounts.json                     # 账号元数据、Provider 归属与自动切号顺位（不含明文凭据，原子写入）
  state.json                        # 最近额度快照与非敏感运行态缓存（供冷启动秒现，原子写入）
  locks/                            # Provider 级目录锁 / flock 文件（退出与异常可安全回收）
  Updates/                          # AppUpdateKit 0700 私有更新暂存与安装交接目录

~/Library/Caches/Turna/
  probe-codex/                      # Codex 精简探活桩目录（每次探活后清理/截断 logs_2.sqlite）

~/Library/Logs/Turna/
  turna.log                         # 当前脱敏诊断日志（<= 1 MB，0600）
  turna.log.1                       # 上一轮转归档（<= 1 MB，0600）
```

> 说明：明文凭据不写入 `accounts.json` 或 `state.json`，统一收归 Keychain `io.github.elijah7x.Turna`；三家外部工具真实配置路径及锁协议详见 [providers.md](providers.md)。

---

## 九、稳态验收观测方法

在每次重大架构变更或发版前，应结合以下本地手段核验是否守住 500 小时基线：

1. **菜单栏秒开打点**：在 `NSStatusItem` action 入口与面板首帧 `CATransaction` 提交回调之间记录单调时钟耗时，分别测量常态、切换空间、全屏应用上层及模拟内存压力后的首帧延迟（目标 `< 16 ms`，常态 `2–6 ms`）。
2. **主窗口销毁回落核验**：通过 `footprint` / `vmmap` 对比「启动常驻 → 打开主窗口并浏览各页 → 关闭主窗口后 3 秒」三阶段物理内存，确认 `NSHostingView` 实例计数归零且 RSS 回落至 `~25–35 MB` 区间。
3. **FD 与僵尸进程巡检**：连续高频触发多轮探活与超时注入后，执行 `lsof -p <pid>` 与 `ps -o pid,ppid,stat,comm` 检查无持续增长的 Pipe FD、无 `<defunct>` 僵尸进程、无残留探活孙进程。
4. **空闲 CPU 与磁盘增长检查**：静止运行数小时后核验进程累计 CPU 增量趋近 `0.0%`，检查 `~/Library/Logs/Turna/` 总大小 `<= 2 MB` 且 Codex 桩目录下 `logs_2.sqlite` 未持续膨胀。
