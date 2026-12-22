# AGENTS.md

Turna 源码仓库判决层入口（每次新会话必读）。可复用协议、设计细则与操作步骤均下沉到 `docs/` 与各子目录 `README.md`，本文件只保留边界、依赖方向、常用命令与铁律。

## 产品定位与非目标

- **定位**：macOS 原生轻量级多账号额度呈现与手动/自动切换工具，覆盖 **Claude**、**Codex**、**Antigravity（`agy` CLI）** 三家 Provider。
- **非目标**：
  - 不做反代/转发网关（不拦截或代理任何模型流量）。
  - 不做历史 Token 账本、消费统计或账单分析。
  - V1 不支持 Antigravity Classic IDE（`state.vscdb`）。

## 技术栈与单向依赖

- **平台与工具链**：Swift 6.0、`arm64`、macOS 15.0+；`project.yml` 是 XcodeGen 单一事实源，严禁手改或提交 `Turna.xcodeproj`。
- **单向依赖**：`Turna (App) -> Packages/TurnaCore`（零外部依赖本地 Swift Package）与 `Packages/AppUpdateKit`（同步自上游 Tag 的本地自更新基础库，含 `lock.json` 完整性清单）。`TurnaCore` 禁止反向依赖 App Target、AppKit 或 SwiftUI；能下沉到 `TurnaCore` 的逻辑一律放在 `TurnaCore`；**禁止就地修改 `Packages/AppUpdateKit`**（所有变更须走上游 Tag 同步）。
- **UI 分层硬约束**：
  - 菜单栏严格使用纯 AppKit：`NSStatusItem` + 预热 `NSPanel` + `NSVisualEffectView` 毛玻璃，零常驻 SwiftUI 渲染树。
  - 主窗口（账号管理、导入、偏好设置）按需加载 SwiftUI，窗口关闭时必须销毁 `NSWindow` / `NSHostingController` 彻底释放内存。
- **本地化与发版日志**：`Turna/Resources/Localizable.xcstrings` 维护英文与简体中文（`zh-Hans`）；根目录 `CHANGELOG.md` 为中英双语发版日志单一事实源并打入 App 资源包，配置见 `update-kit.json`。
- **版本递增策略（SemVer）**：正式版本号遵循 Hushwood 家族 `1.0.0` 后统一三段式 `X.Y.Z` 规则——`1.0.0` 稳态里程碑起，`major`（`X.0.0`）仅用于跨代架构/界面重构或破坏性本地存储/配置迁移，`minor`（`+0.1.0`）用于用户可见新能力、重大交互重构或移除/替换可见功能，`patch`（`+0.0.1`）用于缺陷修复、性能/内存优化与文案/视觉精修；预发布后缀（`-preview.N` / `-beta.N`）仅在发布构建期经 `--release-version` 注入（严禁硬编码于 `project.yml`），升版通常由用户明确指令触发，`CURRENT_PROJECT_VERSION`（Build 号）跨全渠道与历史 `v*` Tag 严格单调递增（详规见 [docs/packaging.md](docs/packaging.md)）。

## 常用命令

- 生成 Xcode 工程：`xcodegen generate`
- 核心包单元测试：`swift test --package-path Packages/TurnaCore`
- Debug 离线编译检查：`xcodebuild -project Turna.xcodeproj -scheme Turna -configuration Debug -destination 'platform=macOS,arch=arm64' CODE_SIGNING_ALLOWED=NO build`
- 版本读写与递增：`python3 scripts/bump_version.py --show` / `patch` / `minor` / `major` / `build`
- 发版日志校验与提取：`python3 scripts/build_changelog.py --check <ver>` / `--section <ver>`
- 生成 Stable 更新源：`python3 scripts/make_update_feed.py --dmg <path> --version <X.Y.Z> --build <N> --base-url <https-url> --output <path>`
- 本机打包直装：`./scripts/package_local.sh [--release-version <ver>]`（构建并直接安装/更新至 `/Applications/Turna.app`，默认不制 DMG、不公证、不自动拉起）
- 正式公证打包：`./scripts/release_notarize.sh [--release-version <ver>] [--install] [--no-dmg]`（输出 `Turna-<releaseVersion>-<build>.dmg` 至仓库外层产物目录，须先获显式发版授权）

## 铁律与禁区

- **版本步进（Hushwood 家族统一）**：
  - 末位（`patch`）：默认档。每次把代码改动合入 `main` 就步进一次（`python3 scripts/bump_version.py patch`），修 bug、小功能、优化都算；只改文档、CI 或脚本不步进。
  - 中间位（`minor`）：积累的变化足够多，或有很明显的新功能、大改动时步进。首位（`major`）：框架逻辑或外观明显重做，或加入非常重磅的功能。这两档由维护者决定，Agent 只建议，不自行步进。
  - 发版直接用 `main` 当前版本号，已发布的版本号不复用。**不能只升 build 就发版**：`build` 随版本自动递增，单独升 `build` 只用于代码没变、因打包或公证失败而重打同一个未发布版本，或同一目标版本的下一个预发布包。
- **500 小时零泄漏**：常驻内存保持稳态，禁止随轮询、休眠唤醒或面板开关累积对象、Timer、Observer、FD 或 SwiftUI 状态。
- **点击 `<16ms` 瞬开**：点击菜单栏仅呈现预热 `NSPanel` 并读取内存快照；主线程严禁执行磁盘、Keychain、子进程或网络 I/O。
- **切换 `<1ms` 乐观响应 + 后台串行原子落盘**：切号立即在内存更新展示状态，后台串行队列获取跨进程锁后执行原子替换（写临时文件 → `fsync` → 原子 `rename` / Keychain 原子更新）；落盘失败必须回滚并显式提示。
- **子进程硬超时与 `waitpid` 回收**：所有外部 CLI / 探测子进程必须配置硬超时、及时关闭管道并调用 `waitpid` 回收，禁止遗留僵尸或孤儿进程。
- **零 SQLite / 零日志无限膨胀**：不引入 SQLite 或持续增长的本地数据库/日志文件；诊断日志须为有界环形缓冲或受硬上限约束。
- **绝不静默强杀活跃会话**：切号或异常处理时绝不静默 `kill` 正在运行的 `agy acp` 或 `claude` 活跃会话。
- **零明文凭证与公开仓安全**：本仓库按公开仓库维护；绝不记录、打印、写入日志或提交任何明文 token、refresh token、Keychain secret、用户邮箱或本机个人绝对路径。非源码产物一律放父目录外层产物根（本机 `../AGENTS.md`，不入 Git）。
- **本机覆盖更新与授权边界**：在本机完成代码或界面修改并通过编译与测试后，默认直接通过 `./scripts/package_local.sh` 覆盖更新 `/Applications/Turna.app`（若更新前 Turna 已在运行，先优雅退出旧实例，安装完成后用 `open -g /Applications/Turna.app` 静默恢复菜单栏常驻，不抢前台焦点），无需每次停下询问；未经用户明确授权，禁止执行 `git commit` / `git push`、公开公证 DMG 发布、主动抢占前台 GUI 焦点或触发系统权限弹窗。

## 文档指针

- 500 小时稳态架构与并发/内存规范：[docs/architecture.md](docs/architecture.md)
- 三家 Provider 底层协议、切换锁事务与旧工具只读导入：[docs/providers.md](docs/providers.md)
- 纯 AppKit 菜单栏与按需主窗口视觉交互契约：[docs/design-contract.md](docs/design-contract.md)
- M1–M5 研发路线图与阶段验收标准：[docs/roadmap.md](docs/roadmap.md)
- 打包签名、三渠道版本规则与公证边界：[docs/packaging.md](docs/packaging.md)
- 自更新基础库与版本/Feed 规范：[Packages/AppUpdateKit/README.md](Packages/AppUpdateKit/README.md)
- 核心包模块划分与测试约定：[Packages/TurnaCore/README.md](Packages/TurnaCore/README.md)
- 打包与脚本使用说明：[scripts/README.md](scripts/README.md)
