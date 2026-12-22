# Turna 打包、签名与发布边界规范

本文记录 Turna 的代码签名配置、三渠道单 Bundle ID 版本号规则、`CHANGELOG.md` 双语校验流程，以及本机直装（`scripts/package_local.sh`）与公证分发（`scripts/release_notarize.sh`）的职责边界。

> 精确的 SemVer / Build 比较算法、`flat-v1` `updates.json` Schema 与 `AppUpdateKit` 更新器契约统一以 [Packages/AppUpdateKit/README.md](../Packages/AppUpdateKit/README.md) 为单一事实源；项目级配置位于根目录 [update-kit.json](../update-kit.json)。

---

## 一、签名身份与构建基线

| 维度 | 规范值 | 说明 |
| --- | --- | --- |
| Bundle Identifier | `io.github.elijah7x.Turna` | Stable / Preview / Beta 三档公开渠道共用唯一生产身份 |
| Apple Developer Team ID | `5WF7HRPLRX` | 与 `project.yml`、`TurnaUpdates` 验签配置保持严格一致 |
| Release 签名身份 | `Developer ID Application`（`Manual`） | 必须启用 Hardened Runtime 与安全 TSA 时间戳（`--timestamp`） |
| Release Entitlements | `Turna/Resources/Turna.release.entitlements` | 精简空字典，严禁注入 `com.apple.security.get-task-allow` |
| 架构与最低系统 | `arm64` / macOS `15.0+` | 仅交付 Apple Silicon 原生构建 |
| 非源码产物目录 | `<repo>/../private-artifacts/` | 备份与公证 DMG/回执严禁写入 Git 仓库根目录 |

- **严禁 ad-hoc 签名安装**：`Debug` 离线编译检查可使用 `CODE_SIGNING_ALLOWED=NO`，但凡安装到 `/Applications/Turna.app` 或面向真实 Keychain/TCC 环境的 Release 构建，必须使用固定 `Developer ID Application`（Team `5WF7HRPLRX`），防止每次重编译变更签名哈希导致 Keychain 反复弹窗或权限失效。

---

## 二、三渠道单 Bundle ID 与版本号规则

Turna 通过 `AppUpdateKit` 提供 **Stable**、**Preview**、**Beta** 三个累积包含的公开渠道，三者永远共享单一生产 Bundle ID（`io.github.elijah7x.Turna`）与无角标正式 AppIcon，保障跨通道升级时完整保留账号配置、Keychain 凭据与系统权限：

| 渠道 | 版本号格式 | `project.yml` 配置方式 | GitHub `prerelease` 标记 | 静态 `updates.json` |
| --- | --- | --- | --- | --- |
| **Stable** | `X.Y.Z`（严格 3 段，无前导零） | `MARKETING_VERSION` 直接定义 | `false` | 是（`flat-v1`） |
| **Preview** | `X.Y.Z-preview.N`（`N >= 1`，无前导零） | 发布构建时通过 `--release-version` 注入 | `true` | 否（仅 GitHub Prerelease） |
| **Beta** | `X.Y.Z-beta.N`（`N >= 1`，无前导零） | 发布构建时通过 `--release-version` 注入 | `true` | 否（仅 GitHub Prerelease） |

### 版本步进

步进规则全家族统一，以 [`Packages/AppUpdateKit/README.md`](../Packages/AppUpdateKit/README.md) 第 2.5 节为准：

- **版本步进（Hushwood 家族统一）**：
  - 末位（`patch`）：默认档。每次把代码改动合入 `main` 就步进一次（`python3 scripts/bump_version.py patch`），修 bug、小功能、优化都算；只改文档、CI 或脚本不步进。
  - 中间位（`minor`）：积累的变化足够多，或有很明显的新功能、大改动时步进。首位（`major`）：框架逻辑或外观明显重做，或加入非常重磅的功能。这两档由维护者决定，Agent 只建议，不自行步进。
  - 发版直接用 `main` 当前版本号，已发布的版本号不复用。**不能只升 build 就发版**：`build` 随版本自动递增，单独升 `build` 只用于代码没变、因打包或公证失败而重打同一个未发布版本，或同一目标版本的下一个预发布包。

预发布与 build 细则：

- **Prereleases（`X.Y.Z-beta.N` / `X.Y.Z-preview.N`，`N >= 1` 且无前导零）**：面向高风险改动（服务商协议重写、切号文件锁/Keychain 凭据迁移或自更新器变更），在晋升 `Stable` 前先通过发布构建期参数 `--release-version`（或 `TURNA_RELEASE_VERSION`）注入预发布后缀（**严禁写入 `project.yml`**）；仅发布为 GitHub Prerelease（`prerelease = true`），绝不收录进静态 `updates.json`。
- **Build（`CURRENT_PROJECT_VERSION`）**：在共享 `io.github.elijah7x.Turna` 的全渠道与全分支范围内保持**严格单调递增的无前导零正整数**，并开启 `git_tag_check: true` 自动校验新 Build 号严格高于所有历史 `v*` Git 标签中的最高 Build 号；步进版本时 `build` 自动 `+1`。连续发布同一目标版本的预发布包时执行 `python3 scripts/bump_version.py build --prerelease`。

强制不变量：

1. **`TURNA_RELEASE_VERSION` 不硬编码预发布后缀**：`project.yml` 中的 `TURNA_RELEASE_VERSION` 必须保持 `$(MARKETING_VERSION)`；`Turna/Info.plist` 将其展开为 `TurnaReleaseVersion` 键，与数值型 `CFBundleShortVersionString` 和 `CFBundleVersion` 共同校验。
2. **Build 号单调递增**：`CURRENT_PROJECT_VERSION` 必须为无前导零的正整数，且跨分支/跨渠道/跨历史 `v*` Tag 严格递增；通过 `python3 scripts/bump_version.py` 统一读写与递增，永不回退或复用。
3. **DMG 资产命名契约**：所有公证分发的 DMG 必须命名为 **`Turna-<releaseVersion>-<build>.dmg`**（例如 `Turna-1.0.0-10.dmg`、`Turna-1.1.0-preview.1-11.dmg`），不带 `b` 前缀，以确保 `GitHubReleasesFeedParser.parseAssetName` 精确识别版本与构建号。
4. **单向升级、绝不降级**：仅当候选版本严格高于当前版本且落在订阅渠道包含集合内时才提示更新；切回更保守渠道不会触发自动降级。

---

## 三、`CHANGELOG.md` 双语校验与提取

根目录 `CHANGELOG.md` 同时作为 App 内置「更新内容」数据源（通过 `project.yml` 编入资源包）与 GitHub Release / `updates.json` 正文源：

- 必须包含顶部说明、空 `## [Unreleased]` 以及倒序排列的 `## [<version>] - YYYY-MM-DD` 段落；
- 每个版本段内依次包含 `### English` 与 `### 简体中文` 两大块，且每块下使用 4 级标题（`####`）分类：
  - English：`#### New features`、`#### Refinements`、`#### Bug fixes`（空分类省略）；
  - 简体中文：`#### 新功能`、`#### 优化改进`、`#### 问题修复`（空分类省略）；
- 文风面向用户、结果导向，不以机械提交动词起句，不出现内部类名、协议名、CLI 参数或像素尺寸。

常用命令：

```bash
# 校验目标版本段落格式与双语完整性（打包与公证脚本会自动调用）
python3 scripts/build_changelog.py --check 1.0.0

# 提取目标版本双语发布说明（标题自动提升一级，供 GitHub Release 与 make_update_feed.py 使用）
python3 scripts/build_changelog.py --section 1.0.0
python3 scripts/build_changelog.py --section 1.1.0-preview.1
```

---

## 四、`package_local.sh` 与 `release_notarize.sh` 边界

| 维度 | `scripts/package_local.sh`（本地打包直装） | `scripts/release_notarize.sh`（正式公证分发） |
| --- | --- | --- |
| **定位** | 本机快速构建并原子更新 `/Applications/Turna.app` | 正式签发、Apple 公证、staple 与分发归档 |
| **默认产出** | `/Applications/Turna.app`（旧包自动备份至 `../private-artifacts/install-backups/<timestamp>/Turna.app`） | `../private-artifacts/releases/Turna-<releaseVersion>-<build>.dmg`、`.zip` 及 `notarytool` 回执 |
| **版本注入** | 支持 `--release-version <ver>` 与 `TURNA_RELEASE_VERSION` | 支持 `--release-version <ver>` 与 `TURNA_RELEASE_VERSION` |
| **CHANGELOG 预检** | `release_version` 有对应段则校验该段，否则校验 `MARKETING_VERSION` | 严格校验目标 `RELEASE_VERSION` 段落 |
| **签名与元信息校验** | `Developer ID Application` + Hardened Runtime + TSA 时间戳 + 禁 `get-task-allow` + 三键版本核验 | 同左，额外校验 `TeamIdentifier=5WF7HRPLRX`、Apple Notarization、`stapler validate` 与 `spctl` Gatekeeper |
| **运行态与授权边界** | 检测到运行中立即报错退出，绝不强杀，安装后绝不自动拉起 | 须获显式公开发布授权；`--install` 同样拒绝强杀且不自动拉起 |

Stable 公证 DMG 就绪后，可通过薄包装脚本生成 `flat-v1` 静态更新源：

```bash
python3 scripts/make_update_feed.py \
  --dmg ../private-artifacts/releases/Turna-1.0.0-10.dmg \
  --version 1.0.0 \
  --build 10 \
  --base-url https://elijah.ac.cn/turna/releases/v1.0.0-10 \
  --notes-file /tmp/turna-1.0.0-notes.md \
  --output ../private-artifacts/releases/updates.json
```
