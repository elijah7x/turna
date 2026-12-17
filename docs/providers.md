# Turna Provider Protocols, Atomic Switch Transactions & Legacy Importers

> 本文档固化 Turna 对三家模型提供方（**Claude**、**Codex**、**Antigravity**）的底层协议、配额模型、统一自动切换引擎、原子切换锁事务与旧工具只读导入规范。
> 后续开发会话可直接依据本规范实现 `TurnaCore` 各 Provider Adapter，无需重新逆向 `claude-swap`（CSWAP）、`Codex Account Switcher` 与 `Antigravity Tools`。
>
> **安全约定**：本文档中所有账号邮箱、账号 UUID、组织 UUID、设备指纹、OAuth Token 与私有 Client Secret 一律采用 `<PLACEHOLDER>` 占位符表示；除公开非机密的协议常量外，文档与代码仓库严禁出现任何真实凭据明文。

---

## 目录

1. [统一模型与自动切换引擎规范](#1-统一模型与自动切换引擎规范)
2. [Claude 适配器规范（吸收 claude-swap）](#2-claude-适配器规范吸收-claude-swap)
3. [Codex 适配器规范（吸收并改进 Codex Account Switcher）](#3-codex-适配器规范吸收并改进-codex-account-switcher)
4. [Antigravity 适配器规范（聚焦本机 agy CLI）](#4-antigravity-适配器规范聚焦本机-agy-cli)
5. [三家 Provider 协议与切换总览对照表](#5-三家-provider-协议与切换总览对照表)

---

## 1. 统一模型与自动切换引擎规范

### 1.1 统一领域模型

所有 Provider Adapter 对外输出统一数据结构，供 `AutoSwitchEngine`、持久化层与菜单栏 UI 消费。

#### 1.1.1 `ProviderKind`

| 枚举值 | 目标生态 | V1 管辖宿主 | 明确排除范围 |
|---|---|---|---|
| `claude` | Anthropic Claude Code | Claude Code CLI（Keychain + `~/.claude.json` + 可选 `~/.claude/.credentials.json`） | API Console 计费 Key 管理 |
| `codex` | OpenAI Codex | Codex CLI + `/Applications/Codex.app`（`~/.codex/auth.json`） | OpenAI Platform 纯 API Key 池 |
| `antigravity` | Google Antigravity | 本机 `agy` CLI（Keychain `gemini/antigravity` + `~/.gemini/*` + `storage.json`） | 任何反代服务器、Classic IDE `state.vscdb`（暂不纳入 V1） |

#### 1.1.2 `AccountProfile`

`AccountProfile` 描述 Turna 托管库中的一个逻辑账号。**明文 Token 严禁进入索引 JSON**，凭据统一存放在 Turna 托管 Keychain 条目或加密凭据槽位，通过 `credentialSlotId` 关联。

```json
{
  "id": "<TURNA_ACCOUNT_UUID>",
  "provider": "claude | codex | antigravity",
  "providerAccountId": "<PROVIDER_STABLE_ID>",
  "email": "<ACCOUNT_EMAIL>",
  "displayName": "<DISPLAY_NAME>",
  "organizationId": "<ORG_UUID_OR_NULL>",
  "organizationName": "<ORG_NAME_OR_NULL>",
  "subscriptionTier": "pro | max_5x | max_20x | plus | team | enterprise | ultra | ultra_5x | ultra_20x | free | unknown",
  "rawTier": "<RAW_PROVIDER_TIER_STRING>",
  "oauthClientKey": "<ANTIGRAVITY_ONLY: antigravity_enterprise | antigravity_gcp | null>",
  "credentialSlotId": "<KEYCHAIN_OR_VAULT_SLOT_ID>",
  "health": "active | ready | degraded | rate_limited | quarantined | disabled",
  "quarantine": {
    "reasonCode": "invalid_grant | revoked | oauth_client_mismatch | validation_blocked | account_suspended | null",
    "message": "<DIAGNOSTIC_MESSAGE_OR_NULL>",
    "quarantinedAt": "<ISO8601_TIMESTAMP_OR_NULL>"
  },
  "priority": 100,
  "autoSwitchEligible": true,
  "importSource": "manual | live_detected | claude_swap | codex_switcher | antigravity_tools",
  "tokenExpiresAt": "<ISO8601_TIMESTAMP_OR_NULL>",
  "lastRefreshedAt": "<ISO8601_TIMESTAMP_OR_NULL>",
  "lastSwitchedOutAt": "<ISO8601_TIMESTAMP_OR_NULL>",
  "metadata": {
    "deviceProfile": "<ANTIGRAVITY_ONLY_DEVICE_PROFILE_OBJECT_OR_NULL>"
  },
  "createdAt": "<ISO8601_TIMESTAMP>",
  "updatedAt": "<ISO8601_TIMESTAMP>"
}
```

**跨导入去重键（Deduplication Key）**：
- **Claude**：优先 `accountUuid`；缺失时退化为 `lowercase(email) + ":" + organizationUuid`。
- **Codex**：优先 `tokens.account_id` + JWT `sub`（或 `chatgpt_user_id`）；缺失时退化为 `lowercase(email)`。
- **Antigravity**：优先 Google `sub`；缺失时退化为 `lowercase(email)`。

#### 1.1.3 `QuotaSnapshot`

`QuotaSnapshot` 是单次观测的不可变快照，完整覆盖分层窗口、单模型桶、重置信用与观测时效：

```json
{
  "accountId": "<TURNA_ACCOUNT_UUID>",
  "provider": "claude | codex | antigravity",
  "tier": "pro | max_5x | max_20x | plus | team | enterprise | ultra | ultra_5x | ultra_20x | free | unknown",
  "rawTier": "<RAW_TIER_STRING>",
  "fiveHourWindow": {
    "usedPercent": 42.5,
    "remainingPercent": 57.5,
    "windowSeconds": 18000,
    "resetsAt": "<ISO8601_TIMESTAMP_OR_NULL>"
  },
  "sevenDayWindow": {
    "usedPercent": 18.0,
    "remainingPercent": 82.0,
    "windowSeconds": 604800,
    "resetsAt": "<ISO8601_TIMESTAMP_OR_NULL>"
  },
  "modelBuckets": [
    {
      "bucketId": "<e.g. seven_day_sonnet | seven_day_opus | codex_spark | claude_sonnet | gemini_pro>",
      "displayName": "<HUMAN_LABEL>",
      "usedPercent": 35.0,
      "remainingPercent": 65.0,
      "resetsAt": "<ISO8601_TIMESTAMP_OR_NULL>",
      "isDepleted": false
    }
  ],
  "resetCredits": {
    "availableCount": 1,
    "expiresAt": "<ISO8601_TIMESTAMP_OR_NULL>",
    "lastConsumedAt": "<ISO8601_TIMESTAMP_OR_NULL>",
    "autoConsumeEligible": false
  },
  "extraUsage": {
    "isEnabled": false,
    "usedCredits": 0.0,
    "monthlyLimit": 0.0,
    "usedPercent": 0.0
  },
  "observedAt": "<ISO8601_TIMESTAMP>",
  "source": "oauth_usage_api | haiku_header_probe | codex_app_server | cloudcode_summary | cloudcode_models | cached_fallback",
  "partialError": "<NON_FATAL_WARNING_OR_NULL>"
}
```

字段语义约定：
- `usedPercent` 与 `remainingPercent` 均归一化到 `[0.0, 100.0]`；若上游返回剩余比例 `remainingFraction`（如 Antigravity 的 `0.0...1.0`），统一换算为 `remainingPercent = clamp(fraction * 100, 0, 100)`、`usedPercent = 100 - remainingPercent`。
- `fiveHourWindow` / `sevenDayWindow` 在某 Provider 无该维度时可为 `null`（例如 Antigravity 以 `modelBuckets` 为主，`fiveHourWindow` 可由主模型组聚合映射或留空，切换引擎须兼容窗口可空语义）。
- `observedAt` 必须为服务端响应完成时刻的 UTC 时间戳；UI 与引擎计算陈旧度 `staleness = now - observedAt`，超过过期阈值时标记为 stale 而非伪装实时数据。

---

### 1.2 统一 `AutoSwitchEngine` 状态机

三家 Provider 共享同一套 `AutoSwitchEngine` 调度逻辑（按 `ProviderKind` 各自维护独立状态机实例，互不阻塞）。

```mermaid
stateDiagram-v2
    [*] --> Idle
    Idle --> Evaluating : QuotaSnapshotUpdated / HardLimitSignal
    Evaluating --> Idle : BelowThreshold / HysteresisNotMet
    Evaluating --> DegradedNoCandidate : ThresholdBreached & NoEligibleCandidate
    Evaluating --> PreFreshening : CandidateSelected
    PreFreshening --> Switching : TokenFresh / FreshenSucceeded
    PreFreshening --> Evaluating : CandidateFreshenFailed (Quarantine & Re-select)
    Switching --> Cooldown : AtomicSwitchCommitted
    Switching --> Evaluating : SwitchRolledBack (MarkTransientError)
    Cooldown --> Idle : CooldownExpired
    Cooldown --> PreFreshening : EmergencyBypass (ActiveHardExhaustedOrQuarantined)
    DegradedNoCandidate --> Evaluating : NewQuotaOrResetObserved
```

#### 1.2.1 阈值判定（Threshold Evaluation）

每个 Provider 支持独立配置（均给出合理默认值）：

| 参数 | 默认值 | 语义说明 |
|---|---|---|
| `primaryTriggerUsedPercent` | `90.0%` | `fiveHourWindow.usedPercent >= 90%`（即余量 `<= 10%`）触发评估 |
| `secondaryTriggerUsedPercent` | `95.0%` | `sevenDayWindow.usedPercent >= 95%` 触发评估 |
| `criticalBucketTriggerUsedPercent` | `95.0%` | 用户勾选的关键模型桶（如 Opus / Sonnet / Gemini Pro）达到该阈值触发评估 |
| `hardExhaustedPercent` | `99.5%` | 视为彻底耗尽，允许跳过连续采样延迟与常规冷却 |

**候选账号过滤与排序**：
1. **剔除不可用候选**：
   - `autoSwitchEligible == false` 或 `health ∈ {disabled, quarantined}`；
   - 未通过目标阈值（切过去依然会立刻触发切换）；
   - 未满足 **No-Return Bar**（见 1.2.4）；
   - 令牌已过期且刷新不可用。
2. **排序评分（从高到低）**：
   1. `health == ready` 优于 `degraded`；
   2. 有效可用余量（`min(fiveHourRemaining, sevenDayRemaining, criticalBucketRemaining)`）满足 `minGainPercent`；
   3. 用户显式 `priority`（高优先）与策略模式（`balanced`：优先余量最高；`burnSoonestReset`：在余量均充足的候选中优先消耗距离 `resetsAt` 最近的账号，减少浪费）；
   4. `observedAt` 较新者优先。

#### 1.2.2 Hysteresis 防抖（迟滞保护）

为杜绝阈值边界抖动或单次接口毛刺导致频繁切换，强制执行三层防抖：
1. **双阈值迟滞带宽（Trigger vs Recover）**：
   - 触发切换阈值 `triggerUsed`（默认 `90%`）与恢复健康阈值 `recoverUsed`（默认 `80%`）之间至少保留 `10%` 迟滞带；
2. **连续越界确认（Consecutive Breach Samples）**：
   - 软阈值越界须连续观察到 `N = 2` 次独立有效采样均越界才进入切换；
   - 硬耗尽（`>= 99.5%`、明确限额耗尽码或 `quarantined`）允许 `N = 1` 立即触发；
3. **最小收益门槛（`minGainPercent`）**：
   - 目标候选账号的有效剩余配额必须比当前活跃账号高至少 `15%`（默认 `15.0%`），避免在两个仅剩 8% 与 11% 的账号间无意义切换。

#### 1.2.3 Cooldown 冷却

- 每次自动切换提交成功后，状态机进入 `Cooldown`（默认 `300s`，可配置 `60s–900s`）。
- 冷却期内忽略所有软阈值触发，防止短时间连续切换扰动 CLI 会话或触发上游风控。
- **紧急旁路（Emergency Bypass）**：仅当刚切入的当前活跃账号遭遇硬性阻断（`quarantined` / `401` / 实际配额 `>= 99.5%` 耗尽）时，允许打破冷却立即再选候选，同时记录紧急旁路次数（10 分钟内连续紧急旁路 `>= 3` 次则熔断进入 `DegradedNoCandidate` 并告警）。
- **手动切换交互**：用户手动切换不受 `Cooldown` 阻止；手动切换成功后重新启动新一轮 `Cooldown`，防止自动引擎立即把用户手动选定的账号切走。

#### 1.2.4 No-Return Bar（禁返水位线）

防止账号 A → B → A 乒乓震荡：
- 当账号 A 被自动切出时，记录 `lastSwitchedOutAt`、切出时的 `usedPercent` 与当时窗口的 `resetsAt`。
- 在以下**任一条件满足前**，账号 A 不得作为自动切换目标被切回：
  1. 跨过窗口重置点：`now >= previousResetsAt + 15s` 且新采样确认 `usedPercent <= recoverUsed`；
  2. 账号配额发生真实回落（如旧窗口滚动释放或消耗了 `resetCredit`）且最新采样确认剩余配额 `remainingPercent >= noReturnMinRemaining`（默认 `25.0%`）且距 `lastSwitchedOutAt` 已超过 `noReturnMinDuration`（默认 `900s`）。
- 手动切换允许用户显式覆盖 No-Return Bar。

#### 1.2.5 临期 10 分钟预刷新（Pre-Expiry Freshen）

Token 刷新坚持**前置化、单飞化、先验后切**：
1. **后台临期预刷新**：
   - 定时器每 `60s` 扫描所有非 `quarantined` / 非 `disabled` 账号的 `tokenExpiresAt`；
   - 当 `tokenExpiresAt - now <= 600s`（10 分钟）时，主动触发后台静默刷新：
     - **活跃账号**：始终优先预刷新，并同步写回对应 live 凭证存储（遵循各 Provider 锁协议）；
     - **候选账号**：在距过期 `<= 600s` 且近期有轮询/排在候选前列时预刷新，更新 Turna 托管库凭据。
2. **切前强校验（Pre-Switch Freshen Gate）**：
   - 状态机在 `PreFreshening` 阶段检查目标候选账号的 `tokenExpiresAt`；
   - 若已过期或 `tokenExpiresAt - now <= 600s`，**必须先完成刷新并持久化新凭据**，方可进入 `Switching` 锁事务；绝不允许把过期或临期 token 写入全局 live 凭证。
3. **进程内单飞去重（Single-Flight Coalescing）**：
   - 按 `(provider, accountId)` 维护内存 `Task` 映射，同一账号并发触发的刷新请求复用同一个在途刷新任务，彻底避免并发 OAuth refresh_token rotation 互相踢废。

#### 1.2.6 失效 `refresh_token` 隔离（Quarantine）

严格区分**瞬时故障**与**确定性凭据失效**：

| 故障分类 | 典型信号 | 引擎动作 |
|---|---|---|
| **确定性失效（立即 Quarantine）** | OAuth `invalid_grant`、`invalid_token`、`revoked`、`unauthorized_client`（如 Antigravity client 错配）、账号封禁 `account_suspended`、持续 `validation_blocked` | 将 `health` 置为 `quarantined`，写入 `quarantine.reasonCode` 与时间戳 |
| **瞬时故障（退避重试，不隔离）** | DNS/TCP/TLS 超时、HTTP `429`、`500/502/503/504`、本地 CLI 进程超时 | 保持 `degraded` 或 `rate_limited`，走指数退避，不触发隔离 |

**隔离期间行为契约**：
- 立即停止该账号的一切后台配额轮询与临期预刷新（避免无限刷错误触发风控或膨胀日志）；
- 从 `AutoSwitchEngine` 候选池永久剔除；
- 若被隔离的是当前活跃账号，立即触发一次紧急切出评估；
- 菜单栏 UI 标红显示精确错误原因与「重新登录 / 重新导入」入口；仅当重新授权成功或导入新有效凭据并通过一次真实校验后，方可清除 `quarantine` 恢复为 `ready`。

---

### 1.3 「单一全局凭证写入者」上线守则

> **铁律**：在同一台 Mac 上，每个 Provider 的全局 live 凭证文件与系统 Keychain 条目，在任意时刻**只能由 Turna 唯一一个进程写入**。多个切换工具同时轮询刷新会触发 OAuth `refresh_token` 轮换竞态、覆盖机器共享字段、甚至造成跨账号串号。

#### 上线切换标准流程（Cutover Checklist）

1. **只读导入**：Turna 从旧三款工具目录与 Keychain 执行**纯只读导入**，绝不修改旧工具自身数据目录。
2. **核验与试切**：
   - 核对三家 Provider 的导入账号数量、邮箱、订阅 tier、Antigravity `oauth_client_key` 与 `device_profile` 完整性；
   - 验证每家至少成功完成一次真实配额查询与一次受控手动切换。
3. **停用旧三款工具常驻与自启**（验收通过后立即执行）：
   - **`claude-swap`（CSWAP）**：卸载或 `launchctl bootout` 其 LaunchAgent、移除 crontab/shell hook 中的自动轮询与自动切换触发器；
   - **`Codex Account Switcher`**：完全退出应用、在系统设置「登录项」移除自启、关闭应用内后台查额与自动切换/自动消耗开关；
   - **`Antigravity Tools`**：完全退出应用、在系统设置「登录项」移除自启、确认其内置反代服务与定时刷新进程均已终止。
4. **保留只读冷备**：不主动删除旧工具历史目录，保留至少 7 天只读冷备以便回滚排查。
5. **运行期外部写入监测（Split-Brain Guard）**：
   - Turna 记录每次自身提交写入后的目标文件 `mtime` 与内容摘要（SHA-256）；
   - 若在非 Turna 写入窗口检测到全局 live 凭证被外部改动：
     - 区分「CLI 自身静默刷新同账号 token」（账号 ID 不变 -> 静默回写同步最新 token 到 Turna 库）、「Antigravity 切号前常驻旧 `agy` / `agy acp` 会话后台自动刷新同枚 `refresh_token` 并仅回写 Keychain `gemini/antigravity` 与 `~/.gemini/antigravity-cli/antigravity-oauth-token`（而 `google_accounts.json` / `oauth_creds.json` / `storage.json` 仍保持当前活跃号）」（自动将该新鲜 token 收编进对应备选账号库并静默修复全局 live 凭证回当前活跃号，不触发外部切号误报）与「外部工具切换到了另一个账号」（账号 ID 变更 -> 记录审计事件，更新 Turna 活跃指针并在 UI 提醒检查是否有旧切换工具仍在后台运行，绝不盲目覆写）。

---

### 1.4 与 Tivano 内部隔离目录账号的边界

Turna 与 Tivano 在本机共存，必须保持清晰的目录与进程边界：

| 维度 | Turna 管辖域（Global Live） | Tivano 内部隔离域（Isolated Sandbox） |
|---|---|---|
| **Claude 路径** | `~/.claude.json`、`~/.claude/.credentials.json`、Keychain `Claude Code-credentials` | Tivano 通过自定义 `CLAUDE_CONFIG_DIR` 或独立容器目录管理的会话凭据 |
| **Codex 路径** | `~/.codex/auth.json` | Tivano 通过自定义 `CODEX_HOME` 隔离的会话凭据 |
| **Antigravity 路径** | Keychain `gemini/antigravity`、`~/.gemini/*`、`~/Library/Application Support/antigravity/User/globalStorage/storage.json` | Tivano 独立隔离的 `HOME` / 沙箱目录凭据 |
| **写入权限** | Turna 为唯一全局写入者 | **Turna 严禁读取、扫描、锁定或修改** |
| **进程控制** | 默认不强杀任何运行中的 `claude` / `codex` / `agy acp` 进程 | Tivano 自行管理其子进程与后台任务生命周期 |

**关键协同守则**：
1. 当 Tivano 会话复用全局默认路径时，可无感享受 Turna 的免重启原子切换；
2. 当 Tivano 使用隔离目录绑定专属账号时，该目录与 Turna 完全解耦，Turna 绝不干预；
3. Turna 执行任何切换动作时，**严禁执行全局 `pkill`/`killall`**（尤其禁止触碰 `agy acp`、`claude`、`codex` 后台子进程），确保正在执行的 Tivano 后台任务与 Hydra 并发会话绝不被意外打断。

---

## 2. Claude 适配器规范（吸收 `claude-swap`）

### 2.1 查额与刷新接口

#### 2.1.1 配额查询：`GET /api/oauth/usage`

- **URL**：`https://api.anthropic.com/api/oauth/usage`
- **Method**：`GET`
- **必需请求头**：
  ```http
  Authorization: Bearer <ACCESS_TOKEN>
  anthropic-beta: oauth-2025-04-20
  Accept: application/json
  User-Agent: claude-code/<CLAUDE_CODE_VERSION>
  ```
- **响应结构（占位符示例）**：
  ```json
  {
    "five_hour": {
      "utilization": 34.0,
      "resets_at": "<ISO8601_TIMESTAMP>"
    },
    "seven_day": {
      "utilization": 12.0,
      "resets_at": "<ISO8601_TIMESTAMP>"
    },
    "seven_day_opus": {
      "utilization": 5.0,
      "resets_at": "<ISO8601_TIMESTAMP>"
    },
    "seven_day_sonnet": {
      "utilization": 18.0,
      "resets_at": "<ISO8601_TIMESTAMP>"
    },
    "seven_day_oauth_apps": {
      "utilization": 0.0,
      "resets_at": "<ISO8601_TIMESTAMP_OR_NULL>"
    },
    "extra_usage": {
      "is_enabled": true,
      "monthly_limit": 5000,
      "used_credits": 120.5,
      "utilization": 2.41
    }
  }
  ```
- **解析要求**：
  - `five_hour` → `QuotaSnapshot.fiveHourWindow`（`windowSeconds = 18000`）；
  - `seven_day` → `QuotaSnapshot.sevenDayWindow`（`windowSeconds = 604800`）；
  - `seven_day_opus`、`seven_day_sonnet`、`seven_day_oauth_apps` 以及**任意未知的 `{utilization, resets_at}` 顶层桶字段**（前向兼容 Anthropic 新增的实验/模型桶）统一解析进 `QuotaSnapshot.modelBuckets`；
  - 字段可为 `null` 时不得抛出解码异常。

#### 2.1.2 账号资料与组织查询：`GET /api/oauth/profile`（6h 缓存）

- **URL**：`https://api.anthropic.com/api/oauth/profile`
- **Method**：`GET`
- **必需请求头**：
  ```http
  Authorization: Bearer <ACCESS_TOKEN>
  anthropic-beta: oauth-2025-04-20
  Accept: application/json
  ```
- **响应结构（占位符示例）**：
  ```json
  {
    "account": {
      "uuid": "<ACCOUNT_UUID>",
      "email": "<ACCOUNT_EMAIL>",
      "full_name": "<FULL_NAME>",
      "display_name": "<DISPLAY_NAME>",
      "has_claude_max": true,
      "has_claude_pro": false
    },
    "organization": {
      "uuid": "<ORG_UUID>",
      "name": "<ORG_NAME>",
      "organization_type": "claude_max | claude_pro | claude_team | claude_enterprise",
      "billing_type": "<BILLING_TYPE>",
      "rate_limit_tier": "<RATE_LIMIT_TIER_STRING>"
    }
  }
  ```
- **缓存策略**：
  - 每个账号的 profile 结果本地缓存 **6 小时（`21600s`）**；
  - 仅在首次导入/新增账号、缓存超时、账号切换后缺少 `oauthAccount` 必要字段，或用户主动点击「刷新资料」时发起请求；日常配额轮询严禁附带调用 `/api/oauth/profile`。

#### 2.1.3 OAuth Token 刷新：`POST /v1/oauth/token`

- **URL**：`https://platform.claude.com/v1/oauth/token`
- **Method**：`POST`
- **请求头**：`Content-Type: application/json`、`Accept: application/json`
- **请求体**：
  ```json
  {
    "grant_type": "refresh_token",
    "refresh_token": "<REFRESH_TOKEN>",
    "client_id": "9d1c250a-e61b-44d9-88ed-5944d1962f5e"
  }
  ```
  > 注：`9d1c250a-e61b-44d9-88ed-5944d1962f5e` 为 Claude Code 客户端公开固定 `client_id`。
- **响应体**：
  ```json
  {
    "access_token": "<NEW_ACCESS_TOKEN>",
    "refresh_token": "<NEW_OR_SAME_REFRESH_TOKEN>",
    "expires_in": 28800,
    "token_type": "Bearer",
    "scope": "user:inference user:profile ..."
  }
  ```
- **刷新防竞态协议**：
  1. 若刷新目标为**当前全局活跃账号**，必须先获取 `~/.claude/.oauth_refresh.lock`（60s stale）；
  2. 获锁后立即二次读取 live Keychain（Double-Check）：若 live `expiresAt` 已比内存更新且距过期 `> 600s`，说明正在运行的 Claude Code 已替我们完成了刷新，**直接回写该新 token 到 Turna 库并放弃本次远端请求**；
  3. 远端刷新返回若包含新 `refresh_token`（OAuth rotation），必须立即持久化到 Turna 凭据库；若该账号当前活跃，需同步经 2.2 事务写回 Keychain（及存在的 `.credentials.json`）；
  4. 若返回 HTTP `400` / `401` 且错误体包含 `invalid_grant` / `invalid_token`，立即将该账号转入 `quarantined`。

#### 2.1.4 可选 1-Token Haiku Header Probe 兜底

当 `/api/oauth/usage` 持续遭遇 `429`、接口变更或服务端异常，且用户在高级设置中显式开启兜底探针时启用：
- **请求**：`POST https://api.anthropic.com/v1/messages`
- **Headers**：`Authorization: Bearer <ACCESS_TOKEN>`、`anthropic-version: 2023-06-01`、`anthropic-beta: oauth-2025-04-20`、`Content-Type: application/json`
- **Body**：最小载荷（选当前最新低成本 Haiku 模型，`max_tokens: 1`，单字符用户消息 `"."`）。
- **提取响应头**：解析 `anthropic-ratelimit-unified-*` 系列响应头（如 `anthropic-ratelimit-unified-5h-utilization`、`anthropic-ratelimit-unified-5h-reset`、`anthropic-ratelimit-unified-7d-utilization`、`anthropic-ratelimit-unified-7d-reset`、`anthropic-ratelimit-unified-status`、`anthropic-ratelimit-unified-representative-claim`），映射为 `QuotaSnapshot`（`source = haiku_header_probe`）。
- **严格护栏**：
  - 默认关闭，绝不替代 `/api/oauth/usage` 作为主轮询通道；
  - 单账号最短冷却间隔 `>= 300s`，且仅在 `/api/oauth/usage` 不可用且需要做切换决策时触发。

#### 2.1.5 频控与轮询策略（严守 `~28-30 req/60m` 上限）

Anthropic `/api/oauth/usage` 存在约 **28–30 req / 60 分钟** 的单账号滑动窗口限流，且与本机运行中的 Claude Code 进程共享该额度。Turna 必须按每账号维护本地 60 分钟滑动预算账本（安全上限设为 `<= 22 req/60m`）：

| 账号状态 / 场景 | 轮询间隔 | 抖动与补充规则 |
|---|---|---|
| **活跃账号（常规）** | `180s – 300s`（默认 `240s`） | 附加 `±10%` 随机抖动 |
| **活跃账号（临近阈值）** | `60s` | 仅当 `usedPercent >= trigger - 15%` 且当前 60m 预算余量 `>= 6` 时启用；预算紧张时自动退回 `180s` |
| **候选账号（非活跃）** | `300s – 600s`（默认 `420s`） | 若已知该候选账号耗尽且 `resetsAt` 在未来，跳过中间轮询，直接调度到 `resetsAt + 15s` 后查询 |
| **收到 HTTP `429`** | 指数退避 | 若存在 `Retry-After` 响应头则取 `max(Retry-After, 60s)`；否则按 `60s → 120s → 240s → 480s → 900s`（上限 `1800s`）退避 + 10% 抖动；退避期内禁止并发重试 |

---

### 2.2 免重启原子切换事务

Claude Code 在会话运行期间会动态重读 Keychain / `.credentials.json` 与 `~/.claude.json` 中的认证状态。按以下锁顺序与合并规则提交写入，可实现**不重启 Claude Code 会话**的无感切换。

#### 2.2.1 严格锁顺序（Deadlock-Free Lock Hierarchy）

必须严格按 **1 → 2 → 3** 顺序加锁，异常或正常结束时按 **3 → 2 → 1** 逆序释放：

| 顺序 | 锁路径 | Stale 判定超时 | 保护作用域 |
|---|---|---|---|
| 1 | `~/.claude/.oauth_refresh.lock` | **60s** | 互斥 Claude Code / Turna 的 OAuth token 刷新流程 |
| 2 | `~/.claude.lock` | **60s** | 互斥账号切换全局事务（兼容 `claude-swap` 锁协议） |
| 3 | `~/.claude.json.lock` | **10s** | 互斥 `~/.claude.json` 的读-改-写原子替换 |

**锁实现细节**：
- 使用原子目录创建 `mkdir(lockPath, 0o700)`（或 `O_CREAT | O_EXCL` 文件锁），并在锁内写入 `pid` 与 UNIX 时间戳；
- **Stale 回收条件**：仅当 `now - lockMtime > staleSeconds`，且（若存在有效 `pid` 文件）`kill(pid, 0) == ESRCH` 时才允许强制清理接管；若锁未过期则轮询退避等待直至总等待超时（如 `15s`）并中止本次切换。

#### 2.2.2 事务步骤与回滚

```mermaid
flowchart TD
    A["1. Pre-Switch Freshen 目标账号 (过期或<=10m先刷新)"] --> B["2. 顺序获锁: .oauth_refresh.lock -> .claude.lock -> .claude.json.lock"]
    B --> C["3. 读取 live Keychain & ~/.claude.json, 回写当前账号最新 token"]
    C --> D["4. 合并保留机器共享字段 + 目标 claudeAiOauth"]
    D --> E["5. 经 /usr/bin/security -i 更新 Keychain 'Claude Code-credentials'"]
    E --> F{"~/.claude/.credentials.json 是否存在?"}
    F -- 是 --> G["6. 0600 临时文件 + fsync + rename 覆盖并刷新 mtime"]
    F -- 否 --> H["6. 跳过创建明文文件"]
    G --> I["7. 读取 ~/.claude.json, 仅替换顶层 oauthAccount 并清理冲突 managed primaryApiKey"]
    H --> I
    I --> J["8. 0600 临时文件 + fsync + rename 原子替换 ~/.claude.json"]
    J --> K["9. 校验落盘状态, 逆序释锁 3 -> 2 -> 1"]
    E -. 失败 .-> R["回滚 Keychain / .credentials.json / ~/.claude.json 并逆序释锁"]
    G -. 失败 .-> R
    J -. 失败 .-> R
```

#### 2.2.3 机器共享字段保留与 Keychain 安全写入

1. **必须保留的机器共享字段**：
   读取现有 Keychain `service='Claude Code-credentials', account=$USER` 的 JSON 对象时，**必须完整保留以下机器级共享顶层字段**（并且透传所有非 `claudeAiOauth` 的未知顶层键，防未来字段丢失）：
   - `mcpOAuth`
   - `mcpOAuthClientConfig`
   - `mcpXaaIdp`
   - `mcpXaaIdpConfig`
   - `pluginSecrets`
2. **仅替换 `claudeAiOauth` 节点**（占位符结构）：
   ```json
   {
     "claudeAiOauth": {
       "accessToken": "<ACCESS_TOKEN>",
       "refreshToken": "<REFRESH_TOKEN>",
       "expiresAt": 1796600000000,
       "scopes": ["user:inference", "user:profile"],
       "subscriptionType": "<SUBSCRIPTION_TYPE>",
       "rateLimitTier": "<RATE_LIMIT_TIER>"
     },
     "mcpOAuth": "<PRESERVED_AS_IS>",
     "mcpOAuthClientConfig": "<PRESERVED_AS_IS>",
     "mcpXaaIdp": "<PRESERVED_AS_IS>",
     "mcpXaaIdpConfig": "<PRESERVED_AS_IS>",
     "pluginSecrets": "<PRESERVED_AS_IS>"
   }
   ```
3. **经 `/usr/bin/security -i` 写入 Keychain**：
   - 目标：`service = "Claude Code-credentials"`，`account = $USER`（当前 macOS 用户名）。
   - **严禁通过命令行参数 `-w <secret>` 传参**（避免 `ps` / 审计日志泄漏 token）。
   - 必须通过子进程 `stdin` 向 `/usr/bin/security -i` 管道送入命令：
     ```text
     add-generic-password -U -s "Claude Code-credentials" -a "<MACOS_USER>" -X "<HEX_ENCODED_UTF8_JSON>"
     ```
     > 说明：使用 `-X <HEX>` 编码 UTF-8 JSON 字节流，彻底规避 JSON 内双引号、反斜杠、换行符在 `security -i` 交互解析器中的转义边界问题，且写入后 Keychain 读取与原生 UTF-8 字符串字节级完全一致。写入完成后必须立即向 `stdin` 发送 EOF 并校验退出码为 `0`。

#### 2.2.4 `~/.claude/.credentials.json` 同步规则

- 执行 `stat("~/.claude/.credentials.json")`：
  - **若存在**：将与 Keychain 完全一致的合并 JSON 写入同目录临时文件 `~/.claude/.credentials.json.turna.tmp.<pid>.<nonce>`，`chmod 0600` + `fsync` + `rename` 原子覆盖，同时确保 `mtime` 刷新至当前时间（触发依赖文件 mtime 判定缓存失效的客户端重读）；
  - **若不存在**：严禁主动创建该文件，避免无故增加磁盘明文凭据面。

#### 2.2.5 `~/.claude.json` 原子更新与冲突 `primaryApiKey` 清理

- 在持有 `~/.claude.json.lock` 期间读取完整 `~/.claude.json` 为保留未知键的任意 JSON 对象（`[String: Any]` / AST 级保留）。
- **仅替换顶层 `oauthAccount` 键**：
  ```json
  {
    "oauthAccount": {
      "accountUuid": "<ACCOUNT_UUID>",
      "emailAddress": "<ACCOUNT_EMAIL>",
      "organizationUuid": "<ORG_UUID>",
      "organizationRole": "<ORG_ROLE>",
      "workspaceRole": "<WORKSPACE_ROLE_OR_NULL>",
      "organizationName": "<ORG_NAME>",
      "displayName": "<DISPLAY_NAME>"
    }
  }
  ```
- **清理冲突的 managed `primaryApiKey`**：
  - 检查 `~/.claude.json` 顶层是否存在由旧切换器或托管配置注入且会抢占 OAuth 登录态的 `primaryApiKey`（当切换到 OAuth 订阅账号时，残留的 `primaryApiKey` 会导致 Claude Code 走 API 计费或认证冲突）；
  - 若检测到冲突的 managed `primaryApiKey`，先在 Turna 审计日志记录备份摘要（不记录明文 key），再从待写 JSON 中移除该键；
- 以 `0600` 权限写入同目录临时文件 `~/.claude.json.turna.tmp.<pid>.<nonce>`，`fsync` 后经 POSIX `rename(2)` 原子替换 `~/.claude.json`。

---

### 2.3 旧工具导入（`claude-swap` 只读导入）

导入过程对源路径与源 Keychain 条目**严格只读**：

| 来源 | 路径 / Keychain 定位 | 提取字段与处理 |
|---|---|---|
| **序列索引** | `~/.claude-swap-backup/sequence.json` | 读取 `activeAccountNumber`、`sequence`、`accounts.<num>`（`email`、`uuid` / `accountUuid`、`organizationUuid`、`organizationName` 等） |
| **Keychain 凭据** | `service = "claude-swap"`（遍历对应 `account` 槽位名称） | 提取各账号备份的 `claudeAiOauth`（`accessToken`、`refreshToken`、`expiresAt`、`subscriptionType`、`rateLimitTier`） |
| **加密文件凭据（回退）** | `~/.claude-swap-backup/credentials/.creds-<ID>.enc` | 当 Keychain 未命中时检查该目录；若存在且可按 `claude-swap` 本机既有密钥格式只读解密，则提取 `claudeAiOauth`；若因本机缺少解密上下文无法解密，则标记该条目需重新登录而不阻断其余账号导入 |
| **当前 live 兜底** | Keychain `Claude Code-credentials` + `~/.claude.json` | 合并当前本机正在使用的活跃账号，按 `accountUuid` / `email` 去重，保留 `expiresAt` 最新的一份凭据 |

---

## 3. Codex 适配器规范（吸收并改进 `Codex Account Switcher`）

### 3.1 CLI 解析与最小化探活 `CODEX_HOME`

#### 3.1.1 确定性 CLI 路径解析（禁止慢速交互式 Shell）

**严禁**调用 `zsh -ilc "which codex"` / `bash -ilc ...`：交互式登录 shell 启动缓慢（常达 0.5s–3s），且易受用户 shell 插件、主题、stdin 提示阻塞或标准输出污染影响。

Turna 采用纯文件系统确定性探测顺序（均校验 `isRegularFile` 或有效 symlink 且具备可执行权限 `X_OK`）：
1. 用户显式配置的自定义二进制路径（若设置）；
2. 固定高优路径白名单：
   - `/opt/homebrew/bin/codex`（Apple Silicon Homebrew）
   - `/usr/local/bin/codex`（Intel Homebrew / 通用本地安装）
   - `~/.local/bin/codex`（用户本地工具目录）
   - `~/.npm-global/bin/codex`、`~/.volta/bin/codex`、`~/.bun/bin/codex`
   - `~/.nvm/versions/node/<SEMVER_DESC>/bin/codex`（纯目录枚举按版本降序取首个命中）
   - `/Applications/Codex.app/Contents/Resources/codex`（如桌面端内置 CLI）
3. 当前进程 `PATH` 环境变量按 `:` 分割逐项 `stat` 探测；
4. 验证所选二进制可执行且支持 `app-server` 子命令，缓存路径与文件 `mtime`，仅在 `mtime` 变更或执行 `ENOENT` 时重新解析。

#### 3.1.2 最小化探活 `CODEX_HOME` 与 `logs_2.sqlite` 清理

为避免后台查额干扰用户全局 `~/.codex` 状态或触发无关远程加载，每次后台查额/登录探活必须在隔离的最小 `CODEX_HOME` 中运行：

```text
<PROBES_ROOT>/<ACCOUNT_ID_OR_EPHEMERAL_UUID>/
├── auth.json                           # 权限 0600，仅目标账号 OAuth 凭据
├── config.toml                         # 极简配置，指向本地模型桩路径，关闭无关扩展
└── switcher-quota-model-catalog.json   # 极简本地模型桩（满足启动依赖，零额外网络拉取）
```

**极简 `switcher-quota-model-catalog.json` 模型桩结构示例**：
```json
{
  "models": [
    {
      "slug": "gpt-5-codex",
      "display_name": "GPT-5 Codex",
      "default_reasoning_level": "medium",
      "supported_reasoning_levels": ["low", "medium", "high"],
      "shell_type": "shell_command",
      "visibility": "list",
      "minimal_client_version": "0.1.0",
      "supports_reasoning_summaries": true
    }
  ]
}
```
> 注：具体字段按当前本机 `codex` CLI 版本所需最小 schema 兼容生成；若某版本 `codex` 对 `config.toml` 中 `model_catalog_json` 字段名有兼容差异，Adapter 启动时做版本适配。

**`logs_2.sqlite` 清理/截断强制规范（针对旧工具磁盘膨胀痛点的核心改进）**：
- `codex app-server` 每次启动都会在 `CODEX_HOME` 下创建或追加写入 `logs_2.sqlite`（含 `-wal`、`-shm`），长期高频探活会产生数百 MB 乃至 GB 级垃圾日志；
- **探活生命周期约束**：
  1. 进程结束后，先检查 `auth.json` 是否被 `codex app-server` 自动刷新过（比较内容哈希或 `last_refresh`），若有更新先回写至 Turna 托管库；
  2. 立即删除或截断该探活目录下的 `logs_2.sqlite`、`logs_2.sqlite-wal`、`logs_2.sqlite-shm`（及任意遗留临时 sqlite/log 文件）；
  3. 推荐默认采用**单次探活后即删的临时目录**（位于 `~/Library/Caches/com.turna.app/codex-probes/<EPHEMERAL_UUID>/`），并在 Turna 启动时顺带清扫崩溃遗留的超过 1 小时的孤儿探活目录。

---

### 3.2 `codex app-server` stdio JSON-RPC 与订阅查询

#### 3.2.1 进程与 JSON-RPC 2.0 传输协议

- **启动命令**：`<RESOLVED_CODEX_BIN> app-server`
- **环境变量**：仅注入必要最小集（`CODEX_HOME=<PROBE_DIR>`、`PATH`、`HOME`、`NO_COLOR=1`），避免宿主机多余代理或配置污染。
- **帧格式**：`stdin` / `stdout` 按换行分隔的 JSON-RPC 2.0（NDJSON）；`stderr` 异步单独收集（上限 64KB 环形缓冲，用于诊断）。
- **超时与进程回收**：
  - 握手与普通读取 RPC 超时 `15s`（`account/login/start` 等交互式登录流单独设长超时如 `300s` 并支持取消）；
  - 请求完成后主动关闭 `stdin`，等待优雅退出最多 `2s`，仍未退出则 `SIGTERM`，再等 `1s` 兜底 `SIGKILL` 并 `waitpid` 回收，严防僵尸进程。

#### 3.2.2 标准交互时序与 RPC 方法

1. **会话初始化**：
   - Request `initialize`：
     ```json
     {
       "jsonrpc": "2.0",
       "id": 1,
       "method": "initialize",
       "params": {
         "clientInfo": {
           "name": "turna",
           "version": "<TURNA_VERSION>"
         }
       }
     }
     ```
   - 收到 `initialize` 响应后发送 Notification `initialized`：`{"jsonrpc":"2.0","method":"initialized"}`。

2. **`account/read`**（读取账号与登录态）：
   - Request：`{"jsonrpc":"2.0","id":2,"method":"account/read","params":{"refreshToken":false}}`（临期 `<= 600s` 预刷新时可设 `refreshToken: true`）。
   - 响应提取：`account`（`type`、`email`、`planType`、`accountId`）与 `requiresOpenaiAuth`。
   - 若返回 `refresh_token` 失效 / 登录态吊销错误，映射为 `quarantined`。

3. **`account/rateLimits/read`**（读取精确配额与 Reset Credits）：
   - Request：`{"jsonrpc":"2.0","id":3,"method":"account/rateLimits/read","params":{}}`
   - 响应映射：
     - `rateLimits.primary` → `QuotaSnapshot.fiveHourWindow`（`usedPercent`、`windowDurationMins * 60`、`resetsAt`）；
     - `rateLimits.secondary` → `QuotaSnapshot.sevenDayWindow`；
     - `rateLimitsByLimitId`（字典：如特定模型/代码子桶）→ 遍历映射为 `QuotaSnapshot.modelBuckets`；
     - `rateLimits.credits` / `resetCredit`（若有剩余额度重置信用及过期时间）→ 映射为 `QuotaSnapshot.resetCredits`；
     - `rateLimits.planType` → 更新 `QuotaSnapshot.tier` 与 `rawTier`。

4. **`account/login/start` & `account/login/completed`**（新增/重新授权账号）：
   - Request `account/login/start`：`{"jsonrpc":"2.0","id":4,"method":"account/login/start","params":{"type":"chatgpt"}}`（触发 OAuth 浏览器登录流，服务端返回 `authUrl` 与 `loginId`）；
   - Turna 在用户默认浏览器打开 `authUrl`，持续读取 `stdout` 通知流等待 `account/login/completed`：
     ```json
     {
       "jsonrpc": "2.0",
       "method": "account/login/completed",
       "params": {
         "loginId": "<LOGIN_ID>",
         "success": true,
         "error": null
       }
     }
     ```
   - 收到 `success: true` 后，立即从隔离 `CODEX_HOME/auth.json` 读取新生成的凭据并加密入库，随后清理探活目录。

5. **`account/rateLimitResetCredit/consume`**（可选临期自动消耗）：
   - Request：`{"jsonrpc":"2.0","id":5,"method":"account/rateLimitResetCredit/consume","params":{}}`
   - **过期前 10 分钟可选自动消耗规则**：
     - 前置门禁（须全部满足）：
       1. 用户在设置中**显式开启**「Reset Credit 过期前自动消耗」；
       2. `resetCredits.availableCount > 0` 且 `0 < (resetCredits.expiresAt - now) <= 600s`；
       3. 目标账号健康（非 `quarantined` / `disabled`）；
       4. 当前窗口确有实质已用量（例如 `fiveHourWindow.usedPercent >= 20%` 或满足用户配置的最小已用门槛，避免对几乎未使用的空窗口浪费信用）；
     - 幂等防重：按 `(accountId, expiresAt)` 持久化消费锁与已尝试记录，同一期 credit 最多自动触发一次，完成后立即重查 `account/rateLimits/read` 更新快照并记录审计日志。

#### 3.2.3 订阅详情 HTTP 查询：`GET /backend-api/subscriptions`

- **URL**：`https://chatgpt.com/backend-api/subscriptions`
- **Method**：`GET`
- **必需请求头**：
  ```http
  Authorization: Bearer <ACCESS_TOKEN>
  ChatGPT-Account-ID: <CHATGPT_ACCOUNT_ID>
  Accept: application/json
  ```
- **用途与缓存**：
  - 补全精确订阅档位（`plan_type`）、计费周期到期日（`active_until`）、是否 `will_renew` 与 workspace/team 名称；
  - 本地缓存 **6 小时（`21600s`）**；若该接口返回 `403`（Cloudflare/风控挑战）或 `429`，视为非致命降级（写入 `partialError`），**绝不阻断** `codex app-server` 主查额与切换流程。

---

### 3.3 切换事务与桌面端处理

#### 3.3.1 `~/.codex/auth.json` 标准结构（占位符）

```json
{
  "auth_mode": "chatgpt",
  "OPENAI_API_KEY": null,
  "tokens": {
    "id_token": "<JWT_ID_TOKEN>",
    "access_token": "<JWT_ACCESS_TOKEN>",
    "refresh_token": "<REFRESH_TOKEN>",
    "account_id": "<CHATGPT_ACCOUNT_ID>"
  },
  "last_refresh": "<ISO8601_TIMESTAMP>"
}
```

#### 3.3.2 防串号回写 + 0600 原子替换事务

1. 获取 Turna 内部 Codex 切换互斥锁（`~/Library/Application Support/Turna/locks/codex-switch.lock`，60s stale）；
2. **Pre-Switch Freshen**：若目标候选账号 token 已过期或 `<= 600s` 过期，先通过隔离 `CODEX_HOME` 调用 `account/read (refreshToken: true)` 刷新并入库；
3. **当前 live 校验与防串号回写（Save-Before-Switch）**：
   - 读取当前 `~/.codex/auth.json`（若存在），解析 `tokens.account_id` 以及 `tokens.id_token`（JWT payload Base64URL 解码，仅本地解析 claims）中的 `email`、`sub` 与 `https://api.openai.com/auth` 命名空间字段；
   - **若匹配到 Turna 已知账号**：比较 `last_refresh` / token 指纹，若 live 版本更新，先将其回写保存到 Turna 托管库中对应的**原账号槽位**，严防把 A 账号的新 token 错写到 B 账号（防串号）或丢失 CLI 刚刷新的 token；
   - **若为 Turna 尚未收录的未知账号**：自动以 `live_detected` 快照形式导入托管库（或先写入隔离备份文件），绝不静默丢弃用户原有登录态；
4. **原子替换与失败回滚**：
   - 将当前 `~/.codex/auth.json` 内容保存在内存快照并写入同目录 `.auth.json.turna.bak`（权限 `0600`）；
   - 将目标账号 `auth.json` 写入同目录临时文件 `~/.codex/.auth.json.turna.tmp.<pid>.<nonce>`，执行 `chmod 0600` + `fsync`；
   - 调用 POSIX `rename(2)` 原子替换 `~/.codex/auth.json`；
   - **事后校验**：立即重读 `~/.codex/auth.json`，验证 JSON 可解析且 `tokens.account_id` 等于目标账号；若任意步骤失败，立即用备份原子恢复原 `~/.codex/auth.json` 并返回失败；校验通过后删除 `.auth.json.turna.bak` 并释放切换锁。

#### 3.3.3 CLI 与 `/Applications/Codex.app` 桌面端处理

- **Codex CLI**：新启动会话立即读取新的 `~/.codex/auth.json` 生效，无需额外进程操作。
- **Codex 桌面端（`/Applications/Codex.app`，Bundle ID `com.openai.codex`）**：
  - 切换完成后通过 `NSRunningApplication.runningApplications(withBundleIdentifier: "com.openai.codex")` 检测桌面端是否在运行；
  - 若未运行：无额外动作；
  - 若正在运行，严格遵循用户配置策略（默认不未经允许强杀桌面端）：
    - **`notify_only`（默认）**：推送本地通知并在菜单栏显示「Codex.app 仍在运行旧账号」横幅与一键「优雅重启 Codex.app」按钮；
    - **`graceful_restart`（用户显式开启）**：先向 `com.openai.codex` 发送 `terminate()`（优雅退出，等待最多 `8s` 轮询 `isTerminated`）；确认完全退出后通过 `NSWorkspace.shared.openApplication(at: URL(fileURLWithPath: "/Applications/Codex.app"))` 重新拉起；若 `8s` 内未退出（例如桌面端有未保存弹窗拦截），**禁止静默升级 `SIGKILL`**，改为提示用户手动关闭重启。

---

### 3.4 旧工具导入（`Codex Account Switcher` 只读导入）

导入过程严格只读，绝不写入旧工具目录：

| 来源 | 路径 | 提取内容 |
|---|---|---|
| **账号索引** | `~/Library/Application Support/Codex Account Switcher/accounts.json` | 账号列表、展示名/标签、邮箱、`account_id`、子目录 `<ACCOUNT_UUID>` 映射、排序信息 |
| **账号凭据** | `~/Library/Application Support/Codex Account Switcher/accounts/<ACCOUNT_UUID>/auth.json` | 完整 `auth_mode`、`tokens`（`id_token`、`access_token`、`refresh_token`、`account_id`）、`last_refresh` |
| **当前 live 兜底** | `~/.codex/auth.json` | 若当前登录账号不在旧工具索引中，一并纳入；若重复则比较 `last_refresh` 保留较新凭据 |

---

## 4. Antigravity 适配器规范（聚焦本机 `agy` CLI）

> **架构裁切声明**：Turna 的 Antigravity 适配器**彻底剔除** `Antigravity Tools` 中的本地 HTTP/OpenAI/Anthropic 反代服务、端口监听、多号流量转发与网关路由逻辑；只保留本机 `agy` CLI 所需的 OAuth 授权刷新、Cloud Code 查额、原子切换与 `device_profile` 防风控同步。

### 4.1 Google OAuth 2.0 环回授权与刷新

#### 4.1.1 OAuth 端点

| 用途 | Method & URL | 关键参数 / 请求头 |
|---|---|---|
| **交互授权** | `GET https://accounts.google.com/o/oauth2/v2/auth` | `client_id=<BOUND_CLIENT_ID>`、`redirect_uri=http://127.0.0.1:<EPHEMERAL_PORT>/callback`、`response_type=code`、`scope=<ANTIGRAVITY_SCOPES>`、`access_type=offline`、`prompt=consent`、`state=<RANDOM_NONCE>`、`code_challenge=<PKCE_S256>`、`code_challenge_method=S256` |
| **换取/刷新 Token** | `POST https://oauth2.googleapis.com/token` | `Content-Type: application/x-www-form-urlencoded`；刷新时携带 `grant_type=refresh_token`、`refresh_token=<REFRESH_TOKEN>`、`client_id=<BOUND_CLIENT_ID>`、`client_secret=<BOUND_CLIENT_SECRET>` |
| **获取用户资料** | `GET https://www.googleapis.com/oauth2/v2/userinfo` | `Authorization: Bearer <ACCESS_TOKEN>`；解析 `id`（即 `sub`）、`email`、`name`、`verified_email` |

#### 4.1.2 强约束：`refresh_token` 严格绑定原签发 `oauth_client_key`

Antigravity 生态存在两套彼此独立的 Google OAuth Client 通道：
- **`antigravity_enterprise`**：对应 `<ENTERPRISE_CLIENT_ID>` / `<ENTERPRISE_CLIENT_SECRET>`
- **`antigravity_gcp`**：对应 `<GCP_CLIENT_ID>` / `<GCP_CLIENT_SECRET>`

> **强制不变量**：
> 1. Google OAuth 服务端将每枚 `refresh_token` 与签发它的 `client_id` 强绑定；**`antigravity_enterprise` 与 `antigravity_gcp` 严禁混用**！使用错误的 client 刷新会直接返回 `unauthorized_client` / `invalid_client` / `invalid_grant`。
> 2. 每个 Antigravity `AccountProfile` 必须在入库时持久化不可变的 `oauthClientKey`（取值仅限 `antigravity_enterprise` 或 `antigravity_gcp`）。
> 3. 刷新执行前，Adapter 必须按该账号记录的 `oauthClientKey` 精确加载对应的 Client 配置（从本机安全配置/Keychain 或授权通道配置注入，绝不把私有 `client_secret` 硬编码进文档或仓库明文）。
> 4. 若刷新返回 `unauthorized_client`，视为 `oauth_client_mismatch` 隔离错误（写入 `quarantine.reasonCode = "oauth_client_mismatch"`），**绝不自动遍历另一个 client 重试覆盖原绑定**，避免污染通道或触发异常风控。

#### 4.1.3 隔离 `agy` CLI 浏览器登录与后台刷新（`AGY_CLI_FORCE_FILE_TOKEN_STORAGE=1` + `AGY_UNIFIED_LOGIN=0`）

当未配置自定义 Google OAuth Client 时，Turna 可直接复用本机 `agy` CLI 执行交互式浏览器登录与后台临期刷新，并强制在隔离环境中同时设置 **`AGY_CLI_FORCE_FILE_TOKEN_STORAGE=1`**、**`AGY_UNIFIED_LOGIN=0`** 与临时隔离 `HOME`（及 `XDG_CONFIG_HOME`）：

- **隔离 `agy login` 交互式浏览器登录**：在临时 `0700` 隔离 `HOME` 下运行 `agy login`，同时注入 `AGY_CLI_FORCE_FILE_TOKEN_STORAGE=1` 与 `AGY_UNIFIED_LOGIN=0`——前者使 `agy` 将新登录凭据仅落盘于隔离目录的文件 token 存储而不访问 macOS Keychain（彻底杜绝隔离 `HOME` 下因找不到用户钥匙串而触发的 macOS Keychain 缺失弹窗），后者确保 `agy 1.5.30+` 使用标准个人消费级（consumer）Cloud Code OAuth 客户端，而非仅面向 flexible-api 的统一登录（unified login）轨道；全程**完全不触碰**宿主全局 `~/.gemini/*` 与 Keychain `gemini/antigravity`，登录完成后读取隔离凭据（必要时调用 `userinfo` 补齐邮箱与 `sub`）入库，并立即覆写擦除临时目录。
- **隔离 `agy models` 后台刷新**：后台无 OAuth Client 的临期刷新回退同样在临时 `0700` 隔离 `HOME` 中同时注入 `AGY_CLI_FORCE_FILE_TOKEN_STORAGE=1` 与 `AGY_UNIFIED_LOGIN=0` 运行 `agy models`，使 `agy 1.5.30+` 保持在标准消费级 Cloud Code OAuth 客户端通道（不落入 flexible-api 专属 unified login 轨道），同时避免触发 macOS Keychain 缺失钥匙串弹窗，并确保正在使用的全局 `~/.gemini/*` 与 Keychain `gemini/antigravity` 不被后台刷新污染。

---

### 4.2 Cloud Code 三段查额接口与降级链

#### 4.2.1 端点降级链（Endpoint Fallback Chain）

所有 Cloud Code `v1internal` 请求按以下固定顺序执行降级链：

```text
1. https://daily-cloudcode-pa.googleapis.com        (首选主端点)
      │ 仅在网络异常 / 超时 / 5xx / 端点不可用时降级
      ▼
2. https://sandbox-cloudcode-pa.googleapis.com      (次级降级端点)
      │ 仅在网络异常 / 超时 / 5xx / 端点不可用时降级
      ▼
3. https://cloudcode-pa.googleapis.com              (生产兜底端点)
```

- **禁止盲目降级的情形**：HTTP `401`（先走单飞 OAuth 刷新，刷新失败则隔离）、HTTP `403`（检查是否 `validation_blocked` / 资格缺失）不向后续端点盲目重放。
- **端点健康偏好**：若主端点连续 2 次网络/5xx 失败，可将成功降级端点置为短时偏好（`10–15 分钟`），到期后自动探回 `daily-cloudcode-pa.googleapis.com`。

#### 4.2.2 强制 Hub User-Agent 规范

所有请求**必须携带官方形态 Hub User-Agent**：

```http
Authorization: Bearer <ACCESS_TOKEN>
Content-Type: application/json
Accept: application/json
User-Agent: vscode/<VSCODE_VERSION> (Antigravity/<ANTIGRAVITY_VERSION>)
```

- 形态约束：严格符合 `vscode/1.X.X (Antigravity/...)`（版本号优先从本机已安装的 `agy` / Antigravity 元信息动态探测，探测不到时回退至经核实的兼容模板常量，绝不使用 `URLSession`、`CFNetwork` 或自定义 `Turna/...` UA）。

#### 4.2.3 三段查额接口规范

1. **第一段：`POST /v1internal:loadCodeAssist`**
   - 请求体（占位符示例）：
     ```json
     {
       "metadata": {
         "ideType": "IDE_UNSPECIFIED",
         "platform": "PLATFORM_UNSPECIFIED",
         "pluginType": "GEMINI"
       }
     }
     ```
   - 响应提取与验证判定：
     - **先解析并缓存，再做验证检查**：HTTP 200 返回有效 JSON 后，先解析 `cloudaicompanionProject`（兼容字符串 `<GCP_PROJECT_ID>` 或对象 `{ "id": "<GCP_PROJECT_ID>" }`）与 `currentTier` / `paidTier`（`id`、`name`，归一化为 `QuotaSnapshot.tier`，如 `free` / `pro` / `ultra` / `ultra_5x` / `ultra_20x` / `enterprise`；其中 `g1-ultra-lite-tier` → `ultra_5x`（`Ultra 5×`）、`g1-ultra-tier` → `ultra_20x`（`Ultra 20×`），未细分倍率的通用 Ultra 标识映射为 `ultra`（`Ultra`））并写入内存缓存，确保即便后续 Stage 1 或 Stage 2/3 命中 `validation_blocked`，仍保留权威最新档位用于自愈回写；
     - **客户端通道错配（`GOOGLE_TOS_NOT_SUPPORTED_BY_CLIENT` / `UNSUPPORTED_CLIENT`）与封禁判定边界**：`ineligibleTiers`（含 HTTP 200 与 HTTP 403 响应）中的 `GOOGLE_TOS_NOT_SUPPORTED_BY_CLIENT` 或 `UNSUPPORTED_CLIENT` 表示当前令牌签发自不兼容的 OAuth 客户端（如 unified login flexible-api 客户端访问个人消费级账号），**绝不因字符串含 `TOS` 误判为 `account_suspended`**；当响应中不存在可用的个人消费级 tier 或 `cloudaicompanionProject` 时，映射为 `quarantined`（`reasonCode = "oauth_client_mismatch"`），且忽略客户端错配响应中 `allowedTiers` 回退暴露的 `standard-tier`（绝不将 `standard-tier` 误持久化为 `Enterprise` / `enterprise`）；
     - **HTTP 200 验证拦截边界**：`location_unsupported` 与真实账号封禁信号（`account_suspended`）无条件生效；顶层显式 `validationBlocked` / `validation_blocked == true` 或顶层直接 `validationUrl` / `appealUrl` 仍立即触发 `validation_blocked` 隔离；但若响应中存在可用 `paidTier`、`currentTier`、`cloudaicompanionProject` 或 `allowedTiers` 中的有效消费级默认 / `free-tier` 项（排除上述客户端错配下的 `standard-tier`），则不因 `ineligibleTiers` 或嵌套 `validationUrl` 在 Stage 1 提前阻断，而是继续进入 Stage 2/3——若 Stage 2/3 实返 HTTP 403 `VALIDATION_REQUIRED`，再由 403 分类器触发 `quarantined`（`reasonCode = "validation_blocked"`）并在 UI 透出诊断提示，同时保留第一段解析出的最新档位；仅当响应完全无可用消费级层级/项目时，才由 `ineligibleTiers` / 嵌套 `validationUrl` 在 Stage 1 直接触发对应隔离（客户端不匹配触发 `oauth_client_mismatch`，验证挑战触发 `validation_blocked`）。
   - 缓存与陈旧项目回退：`cloudaicompanionProject` 与档位信息随账号缓存（网络异常时作为回退，失效或 Stage 2/3 遇到 `400/404` 时强制不带持久化回退重查 `loadCodeAssist`；若带陈旧 `projectID` 在 Stage 2/3 仍命中 `400/404` 或无权威摘要的通用 `403`，则以空对象 `{}` 回退重试一次，成功后清除陈旧 `projectID`）。

2. **第二段：`POST /v1internal:retrieveUserQuotaSummary`**
   - 请求体（占位符示例）：
     ```json
     {
       "project": "<CLOUDAICOMPANION_PROJECT_ID>"
     }
     ```
   - 响应提取：账号级聚合配额摘要、周期状态、全局重置时间或限流标记。若某层级/端点暂不返回完整摘要或返回空体，视为可降级字段，无缝由第三段模型级配额接口补齐。

3. **第三段：`POST /v1internal:fetchAvailableModels`**
   - 请求体（占位符示例）：
     ```json
     {
       "project": "<CLOUDAICOMPANION_PROJECT_ID>"
     }
     ```
   - 响应提取（占位符结构）：
     ```json
     {
       "models": {
         "<MODEL_ID>": {
           "displayName": "<MODEL_DISPLAY_NAME>",
           "quotaInfo": {
             "remainingFraction": 0.85,
             "resetTime": "<ISO8601_TIMESTAMP>"
           }
         }
       }
     }
     ```
   - 归一化映射与可见性过滤：
     - 可见性白名单与辅助排除（与 `agy models` 可见列表保持一致）：优先解析顶层 `agentModelSorts`（若为空则回退 `clientModelSorts`）中的 `groups[].modelIds` / `modelIds` 作为可见模型白名单；同时合并顶层排除集合 `imageGenerationModelIds`、`tabModelIds`、`commandModelIds`、`webSearchModelIds`、`deprecatedModelIds`、`tieredModelIds`（含对应 snake_case 字段），并过滤 `isInternal` / `is_internal`、`deprecated` / `isDeprecated`、`disabled`、内部 provider 及无 `quotaInfo` 条目；当两类 sort 列表均缺失时，额外按模型 ID 后缀排除 `-image` / `_image`、`-sonar` / `_sonar`、`-tiered` / `_tiered` 辅助模型。
     - 将过滤后的模型按模型族聚合映射为 `QuotaSnapshot.modelBuckets`：
       - `remainingPercent = clamp(remainingFraction * 100, 0, 100)`
       - `usedPercent = 100 - remainingPercent`
       - `resetsAt = resetTime`
       - `isDepleted = (remainingFraction <= 0.005)`
     - 若模型数量多，按官方共享配额组（如同一 `resetTime` 与同族前缀：Claude 组、Gemini Pro 组、Gemini Flash 组等）在 UI 折叠展示，同时在 `modelBuckets` 保留完整桶明细供 `AutoSwitchEngine` 精确评估。

#### 4.2.4 1P Gemini 与 3P 第三方配额池分离（`QuotaPoolSnapshot`）

Antigravity 账号的额度按模型归属拆分为 **1P Gemini 池（`QuotaPoolKind.gemini`）** 与 **3P 第三方池（`QuotaPoolKind.thirdParty`，覆盖 Claude / GPT / OpenAI / Anthropic / OSS 及 `third_party` / `3p` 标识）**，`AntigravityAdapter` 通过 `QuotaSnapshot.poolQuotas: [QuotaPoolSnapshot]` 向 UI 暴露分池快照（顺序固定为 `.gemini` 在前、`.thirdParty` 在后）：

- **分池窗口与成员模型**：对每个至少包含一个存活摘要桶或可见模型桶的配额池，独立选取该池的 `primaryWindow`（优先该池摘要桶的 `5h → shortOther → unknown → weekly`，若该池无摘要桶则回退至该池最紧模型桶）与 `secondaryWindow`（仅当 `primaryWindow` 非 `weekly` 时取该池 `weekly` 摘要桶），并收集该池可见 `modelsOutcome.buckets` 的去重排序 `displayName` 作为 `memberModels`（池展示名固定为 `"Gemini"` / `"Third-Party"`）。
- **顶层窗口兼容**：`QuotaSnapshot.primaryWindow` 与 `secondaryWindow` 优先锚定 `.gemini` 配额池（仅当账号不存在 `.gemini` 池时回退至 `.thirdParty` 池；若 `poolQuotas` 为空如旧版扁平摘要则沿用原摘要/模型桶回退），且单池可见模型全耗尽（`<= 0.005`）时的 0% 封顶仅作用于各自配额池内，防止 3P 第三方额度耗尽污染紧凑视图或触发 `AutoSwitchEngine` 误切号；同时 `poolQuotas` 完整保留 `.gemini` 与 `.thirdParty` 双池明细供详情视图展示，`state.json` 缺失 `poolQuotas` 字段时仍自动解码为空数组以保持向后兼容。
- **`[3P ISOLATION]` 与无 `quotaInfo` 保护**：当 `fetchAvailableModels` 返回非空模型映射且零 3P 模型时，丢弃 3P 摘要桶，`poolQuotas` 仅包含 `[.gemini]`；当 `fetchAvailableModels` 中存在可见 3P 模型但未附带 `quotaInfo` 时，保留存活的 3P 摘要桶至 `poolQuotas` 与 `modelBuckets`，避免 3P 额度被静默丢弃。

---

### 4.3 `agy` 原子切换与避坑指南

#### 4.3.1 切换前准备与全局锁

1. 获取 Turna 内部 Antigravity 切换锁（`~/Library/Application Support/Turna/locks/antigravity-switch.lock`，60s stale）；
2. **Pre-Switch Freshen**：若目标账号 token 过期或距过期 `<= 600s`，按其绑定的 `oauthClientKey` 完成 OAuth 刷新并入库；
3. **回写当前本机 live 状态（磁盘优先免弹窗）**：仅从磁盘文件（`~/.gemini/google_accounts.json`、`~/.gemini/antigravity-cli/antigravity-oauth-token`、`~/.gemini/antigravity/antigravity-oauth-token`、`~/.gemini/jetski-standalone-oauth-token`、`~/.gemini/oauth_creds.json`）读取当前活跃邮箱与最新 token，后台观测、活跃刷新同步及切换前保存均不调用 `security find-generic-password -w` 解密 Keychain `gemini/antigravity`（彻底消除 macOS 钥匙串访问弹窗）；若对应已知账号且 token 更新鲜，先回写 Turna 托管库；同时若当前账号尚无持久化 `device_profile`，先抓取当前 `storage.json` 对应 5 个指纹字段保存。

#### 4.3.2 四处凭据联动原子写入（缺一不可）

切换目标账号时，须在持锁状态下按以下顺序更新全部 4 处认证存储 + 1 处设备指纹文件，任一失败均按切换前备份完整回滚：

1. **macOS Keychain（`svce='gemini', acct='antigravity'`，带 `-A` 免弹窗与 `apple-tool:` XARA 分区）**：
   - 更新指令须确保授权 ACL 允许 `agy` CLI 免弹 macOS Keychain 授权确认框（**带 `-A` 参数**），且条目必须通过 `/usr/bin/security -i` 创建以保留 `apple-tool:` XARA 分区；
   - 写入方式：从本机磁盘 live token 文件编码生成 `rollbackBackupData`（不触发 Keychain 解密读取），调用 `SharedKeychainBridge.writeSecret(..., allowAllApplications: true, skipLiveBackupRead: true, rollbackBackupData: previousKeychainBackup)`，通过 `/usr/bin/security -i`（stdin 管道，绝不在命令行暴露 token 明文）先删除旧项重置 ACL，再写入带 `-A` 的新项；命令长度 `<= 3,900` 字节时优先使用 `-X "<HEX>"`，当 2.0–3.8KB 的可打印 UTF-8 载荷（如含 `id_token` 的 `go-keyring-base64:`）经 `-X` 十六进制膨胀后超过 `3,900` 字节时，自动改用 `-w "<ESCAPED_UTF8>"` 继续留在 `/usr/bin/security -i` 写入（回滚写入同样走此路径并传入 `skipLiveBackupRead: true, rollbackBackupData: nil`，全程零 `find-generic-password -w` 弹窗）：
     ```text
     delete-generic-password -s "gemini" -a "antigravity"
     add-generic-password -A -s "gemini" -a "antigravity" -X "<HEX_ENCODED_PAYLOAD>"
     # 或对 2.0–3.8KB 可打印 UTF-8 载荷：
     add-generic-password -A -s "gemini" -a "antigravity" -w "<ESCAPED_PRINTABLE_PAYLOAD>"
     ```
     > **避坑要点**：
     > - **必须走 `/usr/bin/security -i`（`-X` / `-w`），严禁回落到进程内 `SecItemAdd`**：`agy` CLI 使用 `go-keyring` 调用 `/usr/bin/security` 读取 `gemini/antigravity`；若改由 Turna 进程内 `SecItemAdd` 写入，macOS Keychain 会将条目的 XARA 分区列表设为 Turna 签名分区（`teamid:<TEAM_ID>`）而非 `apple-tool:`，导致即便设置了 `-A` 或用户反复点击「始终允许」，`agy` / `go-keyring` 读取时仍会因 XARA 分区不匹配（`client apple-tool: ACL ("teamid:<TEAM_ID>")`）持续弹出钥匙串密码框。为此 `SharedKeychainBridge` 对 2.0–3.8KB 可打印载荷通过 `-w` 保持在 `/usr/bin/security -i` 内写入，同时 `AntigravityAdapter.encodeAgyKeychainPayload` 设定 `3,700` 字节安全上限（超限时自动省略 `id_token` 并保留 `id_token_email`，与 `agy` CLI 原生 `compositeTokenStorage` schema 对齐），确保 Antigravity Keychain 写入永不溢出至进程内 `SecItemAdd`。
     > - **删除重建 + 磁盘备份回滚**：仅使用 `-U` 更新已有条目时，macOS Keychain 可能保留旧条目的受限 ACL 导致 `agy` 后续读取弹窗；使用磁盘 live token 预编码 `rollbackBackupData` 配合 `skipLiveBackupRead: true` 执行 `delete-generic-password` + `add-generic-password -A`，既可避免 `security find-generic-password -w` 触发 macOS 钥匙串解密弹窗，又能在 `add-generic-password` 或后续磁盘步骤失败时完整回滚原条目。

2. **`~/.gemini/antigravity-cli/antigravity-oauth-token`（0600 原子写）**：
   - 确保父目录 `~/.gemini/antigravity-cli` 存在（权限 `0700`）；
   - 以 `0600` 临时文件 + `fsync` + POSIX `rename(2)` 原子写入目标账号 OAuth token 结构（占位符示例）：
     ```json
     {
       "access_token": "<ACCESS_TOKEN>",
       "refresh_token": "<REFRESH_TOKEN>",
       "token_type": "Bearer",
       "expiry": "<ISO8601_TIMESTAMP>",
       "scope": "<OAUTH_SCOPES>"
     }
     ```
     > 注：字段格式与本机 `agy` CLI 现行读取格式严格对齐（导入/首次探测时校验本机实际 schema 键名，兼容 `expiry` / `expiry_date`）。

3. **`~/.gemini/google_accounts.json`（0600 原子写）**：
   - 读取现有文件内容（若存在），将原 `active` 邮箱（非空且不等于新目标邮箱时）去重加入 `old` 数组，将 `active` 更新为目标账号邮箱：
     ```json
     {
       "active": "<TARGET_ACCOUNT_EMAIL>",
       "old": ["<PREVIOUS_ACCOUNT_EMAIL_1>", "<PREVIOUS_ACCOUNT_EMAIL_2>"]
     }
     ```
   - 经同目录临时文件 `0600` + `fsync` + `rename` 原子替换。

4. **`~/.gemini/oauth_creds.json`（0600 原子写）**：
   - 同步原子写入与 Gemini/agy CLI 兼容的凭据文件（占位符结构）：
     ```json
     {
       "access_token": "<ACCESS_TOKEN>",
       "refresh_token": "<REFRESH_TOKEN>",
       "scope": "<OAUTH_SCOPES>",
       "token_type": "Bearer",
       "id_token": "<ID_TOKEN_OR_NULL>",
       "expiry_date": 1796600000000
     }
     ```
   - 经同目录临时文件 `0600` + `fsync` + `rename` 原子替换。

5. **同步账号专属 `device_profile` 至 `storage.json`（防 `validation_blocked`）**：
   - **目标文件**：`~/Library/Application Support/antigravity/User/globalStorage/storage.json`
   - **必须同步的 5 个字段**（其余所有顶层字段原样透传保留，严禁清空或改写无关配置）：
     ```json
     {
       "telemetry.machineId": "<HEX_64_CHAR_MACHINE_ID>",
       "telemetry.macMachineId": "<HEX_64_CHAR_MAC_MACHINE_ID>",
       "telemetry.devDeviceId": "<UUID_V4_DEV_DEVICE_ID>",
       "telemetry.sqmId": "{<UPPERCASE_UUID_V4_SQM_ID>}",
       "storage.serviceMachineId": "<UUID_V4_SERVICE_MACHINE_ID>"
     }
     ```
   - **归属规则**：
     - 每个 Antigravity 账号在 Turna 中永久绑定自己独立的 `device_profile`；
     - 从 `Antigravity Tools` 导入时原样继承其已绑定的 5 个字段；
     - 新登录账号若无既有 `device_profile`，首次纳管时一次性生成合规随机值并永久持久化到该账号，**禁止多个账号共享同一份设备指纹**；
   - 若 `storage.json` 所在父目录尚不存在，先创建目录再写入最小合法 JSON；修改采用同目录临时文件 + `fsync` + `rename` 原子替换。

6. **清理统一登录（Unified Login）残留产物与运行中会话提示**：
   - `agy 1.5.30+` 在 unified login 模式下除文件模式的 `~/.gemini/antigravity-cli/antigravity-oauth-token-unified-session` 与 `~/.gemini/antigravity-cli/antigravity-oauth-token-unified` 外，还会在 keyring 模式下使用 `~/.gemini/antigravity-unified-session` 标记文件与 macOS Keychain `gemini/antigravity-unified` 槽位；
   - 原子切换持锁期间若检测到磁盘存在任一统一登录产物，须同步：
     1. 先读取并备份 Keychain `gemini/antigravity-unified`（读取失败则 fail-closed 中止切换），若其对应的统一登录账号尚未纳管，先保存入 Turna 私有凭据库并随 `newlyDetectedAccounts` 返回（落库失败亦 fail-closed 中止），防止未导入账号凭据丢失；
     2. 对全部统一登录磁盘产物（`~/.gemini/antigravity-unified-session`、`~/.gemini/antigravity-cli/antigravity-oauth-token-unified-session`、`~/.gemini/antigravity-cli/antigravity-oauth-token-unified`）留存回滚快照后予以清理，并删除 Keychain `gemini/antigravity-unified`；若切换或后续状态持久化失败触发回滚，同时恢复统一登录磁盘文件与 Keychain `gemini/antigravity-unified` 条目；
     3. 无统一登录磁盘产物时保持零 Keychain 解密读取，避免常规切号触发钥匙串弹窗；
   - 切换提交完成后探测本机是否存在活跃的 `agy` / `agy acp` 进程：若存在，返回 `requiresDesktopRestartAdvisory = true` 供 UI 展示非破坏性可忽略提示，**绝不强杀或重启任何进程**。

#### 4.3.3 进程安全铁律、外部 Unified 脑裂监测与 V1 范围边界

1. **默认绝不强杀运行中的 `agy` / `agy acp` 进程**：
   - Tivano 等工具常驻运行 `agy acp` 子进程执行长耗时后台任务；
   - Turna 在自动切换与常规手动切换完成后，**严禁终止、重启或向任何 `agy` / `agy acp` 进程发送 `SIGTERM`/`SIGKILL`**，UI 亦**不提供任何杀进程或强制退出 `agy` 的按钮**；
   - 新启动的 `agy` 命令或新会话将自动读取切换后的 Keychain 与 `~/.gemini/*` 凭据；
   - 若切号时检测到仍有运行中的 `agy` / `agy acp` 进程，`performAtomicSwitch` 返回 `requiresDesktopRestartAdvisory = true`，仅在菜单栏与主窗口展示可忽略的非破坏性提示（告知用户运行中的 `agy` 会话将继续使用旧账号，直至用户自行重启对应应用或重开会话后生效）；
   - **旧会话刷新回写收编与静默修复**：当切号前已常驻运行的旧 `agy` / `agy acp` 会话在后台自动刷新其同枚 `refresh_token` 并仅回写 Keychain `gemini/antigravity` 与 `~/.gemini/antigravity-cli/antigravity-oauth-token`（而 `google_accounts.json` / `oauth_creds.json` / `storage.json` 仍保持当前活跃号）时，Turna 基于切号落盘水位线（`preSwitchLiveExpiresAt`，含淘汰最早摘要时的单调推进）与有界历史 live access token 摘要记录（`seenLiveTokens`）校验连续性——即使 Turna 自身的备用账号静默查额刷新或被跳过的活跃同步已先行推进私有凭据库过期时间，也不会阻塞自愈，同时对外部工具重放任何历史保存凭据仍严格判定为外部切换——校验通过后自动保留/收编更新鲜的备选账号 token，并静默修复全局 live 凭证回当前活跃号，不触发外部切号误报；
   - **外部统一登录（Unified Session）脑裂监测**：后台外部写入/脑裂监测同时监控两处统一登录会话标记路径——keyring 模式的 `~/.gemini/antigravity-unified-session` 与文件模式的 `~/.gemini/antigravity-cli/antigravity-oauth-token-unified-session`。一旦检测到外部出现任一 unified session 标记，Turna 立即清空当前 Antigravity 活跃账号指针、暂停 Antigravity 自动切号，并在 UI 展示外部统一登录会话告警（提示用户可在 Turna 重新切号接管或同步当前 CLI 登录），绝不静默覆写外部登录态。
2. **Classic IDE `state.vscdb` 暂不纳入 V1**：
   - Antigravity Classic IDE（桌面应用）依赖 SQLite 数据库 `~/Library/Application Support/Antigravity/User/globalStorage/state.vscdb`（含 protobuf/base64 编码的认证状态同步键），写入涉及 SQLite 锁竞争、强杀 IDE 进程与版本 schema 漂移风险；
   - **V1 明确边界**：Turna V1 不触碰、不写入 `state.vscdb`，不重启 Classic IDE；如未来 V2 需要支持桌面 Classic IDE，再作为独立可选扩展模块接入。

---

### 4.4 旧工具导入（`Antigravity Tools` + 本机 `agy` 只读导入）

导入过程对所有源路径**严格只读**：

| 来源 | 路径 / Keychain 定位 | 必须提取与保留的字段 | 明确丢弃内容 |
|---|---|---|---|
| **Antigravity Tools 索引** | `~/.antigravity_tools/accounts.json` | 账号列表、邮箱、UUID 索引、当前活跃标记、备注标签 | 代理路由配置、端口设置、反代开关 |
| **Antigravity Tools 单账号** | `~/.antigravity_tools/accounts/<ACCOUNT_UUID>.json` | `email`、`access_token`、`refresh_token`、`expires_at`、**`oauth_client_key`**（`antigravity_enterprise` / `antigravity_gcp`）、**`device_profile`**（全部 5 个指纹字段）、`project_id`、`tier` | 本地反代统计、代理权重/黑名单、网关密钥 |
| **本机当前 `agy` 登录态** | **显式同步当前 CLI 登录（`scanLiveCandidateOnly(preferAuthoritativeKeychain: true)`）**：先依据 `agy 1.5.30+` 两处统一会话标记路径——keyring 模式 `~/.gemini/antigravity-unified-session` 与文件模式 `~/.gemini/antigravity-cli/antigravity-oauth-token-unified-session`——判定活跃槽位，优先权威读取对应 Keychain 槽位（`gemini/antigravity-unified` 或 `gemini/antigravity`）与对应 `agy` 磁盘令牌（`~/.gemini/antigravity-cli/antigravity-oauth-token-unified` / `antigravity-oauth-token` / `jetski-standalone-oauth-token`），不回退到可能残留的 Gemini CLI `~/.gemini/oauth_creds.json`，也不将未验证的 `google_accounts.json` 邮箱赋给无内嵌身份的令牌；**被动/旧工具批量扫描**：仍保持磁盘文件优先（活跃 `agy` 令牌、`jetski-standalone-oauth-token`、`oauth_creds.json`、`~/.gemini/antigravity/antigravity-oauth-token`、`google_accounts.json`、`storage.json`），仅当磁盘零有效 token 时回退 Keychain | 当前活跃邮箱、最新 OAuth 凭据、对应当前 5 个 `device_profile` 字段（并推断或绑定其 `oauth_client_key`） | — |

**显式同步当前 CLI 登录的权威性规则**：
- 当用户在终端执行 `agy logout` 并重新登录新账号时，`agy` 仅更新当前活跃槽位的 macOS Keychain（`gemini/antigravity-unified` 或 `gemini/antigravity`）、对应统一会话标记（keyring 模式 `~/.gemini/antigravity-unified-session` 或文件模式 `~/.gemini/antigravity-cli/antigravity-oauth-token-unified-session`）与 `antigravity-cli` 令牌文件（`antigravity-oauth-token-unified` / `antigravity-oauth-token`），不改动 Gemini CLI 遗留文件 `~/.gemini/google_accounts.json` 与 `~/.gemini/oauth_creds.json`；
- 因此在用户主动点击「同步当前 CLI 登录」时，Turna 仅接受 `agy` 自身令牌源（若 `agy` 已登出则直接返回空而非误认 Gemini CLI 凭据），并同时检测 `~/.gemini/antigravity-unified-session` 与 `~/.gemini/antigravity-cli/antigravity-oauth-token-unified-session` 判定活跃槽位；若权威凭据未内嵌邮箱或 Google `sub`，先保持身份为空待 `access_token` 调用 Google `userinfo` 验证后再补齐 `email`、`providerAccountID` 与默认标签；入库去重在任一方缺少 `providerAccountID` 时按已验证 `email` 与既有账号对齐合并，不产生重复账号。
- 后台静默观测、活跃刷新同步与切号前保存仍严格维持 4.3.1 的磁盘优先策略，避免后台触发 macOS Keychain 弹窗。

**导入去重与完整性校验**：
- 按 Google `sub`（若已解析）或标准化小写 `email` 去重合并；
- 若同一账号在 `Antigravity Tools` 与本机 `agy` 均存在：
  - 优先保留已明确记录的 `oauth_client_key` 与账号专属 `device_profile`；
  - 若两边 `oauth_client_key` 一致，比较 token `expires_at` 保留更新鲜的凭据；
  - 若某导入记录缺失 `oauth_client_key`，在导入报告中显式标记需用户确认所属通道（`antigravity_enterprise` 或 `antigravity_gcp`），严禁猜测混用。

---

## 5. 三家 Provider 协议与切换总览对照表

| 维度 | Claude | Codex | Antigravity (`agy` CLI) |
|---|---|---|---|
| **配额主通道** | `GET api.anthropic.com/api/oauth/usage`（`anthropic-beta: oauth-2025-04-20`） | `codex app-server` stdio JSON-RPC `account/rateLimits/read` | Cloud Code 降级链 `loadCodeAssist` → `retrieveUserQuotaSummary` → `fetchAvailableModels` |
| **资料 / 订阅通道** | `GET /api/oauth/profile`（6h 缓存） | `GET chatgpt.com/backend-api/subscriptions`（Bearer + `ChatGPT-Account-ID`，6h 缓存） | `GET googleapis.com/oauth2/v2/userinfo` + `loadCodeAssist` |
| **Token 刷新** | `POST platform.claude.com/v1/oauth/token`（固定 `client_id=9d1c250a-e61b-44d9-88ed-5944d1962f5e`） | 隔离 `CODEX_HOME` 下 `account/read (refreshToken: true)` | `POST oauth2.googleapis.com/token`（严格按原签发 `oauth_client_key`） |
| **频控 / 隔离特征** | `~28-30 req/60m`；活跃 180-300s / 临近 60s / 候选 300-600s / 429 退避 | 最小化探活 `CODEX_HOME`（`auth.json` + 模型桩）；探活后清理/截断 `logs_2.sqlite` | 必须带 `vscode/1.X.X (Antigravity/...)` UA；三段端点降级链 |
| **切换锁** | `.oauth_refresh.lock`(60s) → `.claude.lock`(60s) → `.claude.json.lock`(10s) | Turna `codex-switch.lock`(60s) | Turna `antigravity-switch.lock`(60s) |
| **全局 live 写入面** | Keychain `Claude Code-credentials`（保留 5 类机器共享字段，`-i` 写）+ 存在的 `.credentials.json` + `~/.claude.json` 仅换 `oauthAccount` 并清冲突 `primaryApiKey` | 先回写防串号，再 `0600` 原子替换 `~/.codex/auth.json`（失败回滚） | Keychain `gemini/antigravity`（带 `-A`）+ `~/.gemini/antigravity-cli/antigravity-oauth-token` + `google_accounts.json` + `oauth_creds.json` + `storage.json` 5 项 `device_profile` |
| **进程影响策略** | 免重启生效，绝不强杀 CLI | CLI 新会话生效；`/Applications/Codex.app` 按策略提示或优雅重启 | 新会话生效；**绝不强杀 `agy acp`**；Classic IDE `state.vscdb` 暂不纳入 V1 |
| **旧工具只读导入** | `~/.claude-swap-backup/sequence.json` + Keychain `claude-swap` / `.creds-*.enc` | `~/Library/Application Support/Codex Account Switcher/accounts.json` + `accounts/<UUID>/auth.json` | `~/.antigravity_tools/accounts.json` + `accounts/<UUID>.json` + 当前本机 `agy` |
