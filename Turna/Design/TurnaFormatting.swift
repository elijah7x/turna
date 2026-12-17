import Foundation
import TurnaCore

public struct FoldedModelQuotaGroup: Equatable, Identifiable, Sendable {
    public let id: String
    public let displayName: String
    public let shortDisplayName: String
    public let remainingFraction: Double
    public let isDepleted: Bool
    public let memberNames: [String]

    public init(
        id: String,
        displayName: String,
        shortDisplayName: String,
        remainingFraction: Double,
        isDepleted: Bool,
        memberNames: [String]
    ) {
        self.id = id
        self.displayName = displayName
        self.shortDisplayName = shortDisplayName
        self.remainingFraction = remainingFraction
        self.isDepleted = isDepleted
        self.memberNames = memberNames
    }

    public var tooltipText: String {
        if memberNames.count > 1 {
            return memberNames.joined(separator: " · ")
        }
        return displayName
    }
}

public enum QuotaWindowLabelStyle: Sendable {
    case full
    case compact
}

public enum TurnaFormatting: Sendable {
    /// Formats a unified short localized label for a quota window shared across Main Window and Menu Bar.
    ///
    /// Rules:
    /// - 5h window (`18_000 ± 3_600` seconds, or `windowSeconds == nil` with `resetsAt` within `<= 8h` on primary) -> `"5h"`
    /// - Weekly window (`6d...8d` seconds, or `windowSeconds == nil` with `resetsAt >= 24h`, or `windowSeconds == nil && !isPrimary`) -> localized `"WeeklyPeriodShort"` (`"7d"` / `"周"`)
    /// - Other explicit day/hour/minute durations -> `"\(days)d"` / `"\(hours)h"` / `"\(minutes)m"`
    /// - Unknown primary window without short-period traits -> localized `"WindowShort"` (`"Win"` / `"周期"`)
    public static func unifiedShortWindowLabel(
        for window: QuotaWindow,
        isPrimary: Bool,
        now: Date = Date()
    ) -> String {
        if let seconds = window.windowSeconds, seconds > 0 {
            if seconds >= 6 * 86_400 && seconds <= 8 * 86_400 {
                return String(localized: "WeeklyPeriodShort")
            }
            if abs(seconds - 18_000) <= 3_600 {
                return "5h"
            }
            if seconds >= 2 * 86_400 {
                let days = max(1, Int((Double(seconds) / 86_400.0).rounded()))
                return "\(days)d"
            }
            if seconds < 3_600 {
                let minutes = max(1, Int((Double(seconds) / 60.0).rounded()))
                return "\(minutes)m"
            }
            let hours = max(1, Int((Double(seconds) / 3_600.0).rounded()))
            return "\(hours)h"
        }

        if !isPrimary {
            return String(localized: "WeeklyPeriodShort")
        }

        if let resetsAt = window.resetsAt {
            let remaining = resetsAt.timeIntervalSince(now)
            if remaining.isFinite {
                if remaining <= 8 * 3_600 {
                    return String(localized: "5h")
                }
                if remaining >= 24 * 3_600 {
                    return String(localized: "WeeklyPeriodShort")
                }
            }
        }

        return String(localized: "WindowShort")
    }

    /// Returns `true` when `window` represents a weekly quota period by explicit duration, secondary slot, or >=24h reset horizon.
    public static func isWeeklyPeriodWindow(
        _ window: QuotaWindow,
        isPrimary: Bool,
        now: Date = Date()
    ) -> Bool {
        if let seconds = window.windowSeconds, seconds > 0 {
            return seconds >= 6 * 86_400 && seconds <= 8 * 86_400
        }
        if !isPrimary {
            return true
        }
        if let resetsAt = window.resetsAt {
            let remaining = resetsAt.timeIntervalSince(now)
            return remaining.isFinite && remaining >= 24 * 3_600
        }
        return false
    }

    /// Formats a localized label for a quota window, unified across `.full` and `.compact` styles
    /// so Main Window and Menu Bar never mix `"5h Window"`, `"Weekly"`, `"7d"`, and `"周"`.
    public static func windowDisplayLabel(
        for window: QuotaWindow,
        isPrimary: Bool,
        style: QuotaWindowLabelStyle,
        now: Date = Date()
    ) -> String {
        _ = style
        return unifiedShortWindowLabel(for: window, isPrimary: isPrimary, now: now)
    }

    /// Formats a compact countdown duration until `resetsAt` without prefix or suffix
    /// (e.g. `"2h 15m"`, `"6d 20h"`, or localized `"Soon"`).
    /// Returns `nil` when `resetsAt` is absent or non-finite.
    public static func compactResetDuration(until resetsAt: Date?, now: Date = Date()) -> String? {
        guard let resetsAt else { return nil }
        let remainingSeconds = resetsAt.timeIntervalSince(now)
        guard remainingSeconds.isFinite else { return nil }

        if remainingSeconds <= 60.0 {
            return String(localized: "Soon")
        }

        let totalMinutes = max(1, Int((remainingSeconds / 60.0).rounded(.down)))
        let days = totalMinutes / (24 * 60)
        let hours = (totalMinutes % (24 * 60)) / 60
        let minutes = totalMinutes % 60

        if days > 0 {
            if hours > 0 {
                return "\(days)d \(hours)h"
            }
            return "\(days)d"
        }

        if hours > 0 {
            if minutes > 0 {
                return "\(hours)h \(minutes)m"
            }
            return "\(hours)h"
        }

        return "\(minutes)m"
    }

    /// Formats a concise, tabular-friendly relative countdown until `resetsAt`.
    /// Returns `nil` when `resetsAt` is absent or non-finite, and a localized
    /// "Resetting soon" label when 60 seconds or fewer remain.
    public static func relativeResetText(until resetsAt: Date?, now: Date = Date()) -> String? {
        guard let resetsAt else { return nil }
        let remainingSeconds = resetsAt.timeIntervalSince(now)
        guard remainingSeconds.isFinite else { return nil }

        if remainingSeconds <= 60.0 {
            return String(localized: "Resetting soon")
        }

        let totalMinutes = max(1, Int((remainingSeconds / 60.0).rounded(.down)))
        let days = totalMinutes / (24 * 60)
        let hours = (totalMinutes % (24 * 60)) / 60
        let minutes = totalMinutes % 60

        if days > 0 {
            if hours > 0 {
                return String(localized: "Resets in \(days)d \(hours)h")
            }
            return String(localized: "Resets in \(days)d")
        }

        if hours > 0 {
            if minutes > 0 {
                return String(localized: "Resets in \(hours)h \(minutes)m")
            }
            return String(localized: "Resets in \(hours)h")
        }

        return String(localized: "Resets in \(minutes)m")
    }

    /// Clamps `remainingFraction` into `[0, 1]` and formats a compact whole percentage (e.g. `"72%"`, or `"<1%"` when `0 < remainingFraction < 0.01`).
    public static func compactPercentText(remainingFraction: Double) -> String {
        let clamped: Double
        if remainingFraction.isNaN {
            clamped = 0.0
        } else {
            clamped = min(max(remainingFraction, 0.0), 1.0)
        }
        if clamped > 0.0 && clamped < 0.01 {
            return "<1%"
        }
        let percent = Int((clamped * 100.0).rounded())
        return "\(percent)%"
    }

    public static func percentString(remainingFraction: Double) -> String {
        compactPercentText(remainingFraction: remainingFraction)
    }

    public static func resetCountdownString(until resetsAt: Date, now: Date = Date()) -> String {
        relativeResetText(until: resetsAt, now: now) ?? String(localized: "Reset time unavailable")
    }

    /// Combines a quota window's compact remaining percentage with its relative reset countdown when known.
    public static func windowDetailText(window: QuotaWindow, now: Date = Date()) -> String {
        let percentText = compactPercentText(remainingFraction: window.remainingFraction)
        if let resetText = relativeResetText(until: window.resetsAt, now: now) {
            return "\(percentText) · \(resetText)"
        }
        return percentText
    }

    /// Maps a quarantine reason to calm, plain-language localized text without engineering jargon.
    public static func calmQuarantineText(for info: QuarantineInfo) -> String {
        calmQuarantineText(for: info.reasonCode)
    }

    public static func calmQuarantineText(for reasonCode: QuarantineReasonCode) -> String {
        switch reasonCode {
        case .invalidGrant:
            return String(localized: "Session expired, re-authorization needed")
        case .invalidToken:
            return String(localized: "Credentials expired, re-authorization needed")
        case .revoked:
            return String(localized: "Access was revoked, re-authorization needed")
        case .oauthClientMismatch:
            return String(localized: "Sign-in channel mismatch, re-authorization needed")
        case .validationBlocked:
            return String(localized: "Account verification required by provider")
        case .accountSuspended:
            return String(localized: "Account is currently restricted by provider")
        }
    }

    /// Maps an account's subscription tier to a clean badge label, or `nil` for `.unknown`.
    public static func tierBadgeText(for profile: AccountProfile) -> String? {
        tierBadgeText(for: profile.subscriptionTier.refined(withRawTier: profile.rawTier))
    }

    public static func tierBadgeText(for tier: SubscriptionTier) -> String? {
        switch tier {
        case .pro:
            return "Pro"
        case .max5x:
            return "Max 5×"
        case .max20x:
            return "Max 20×"
        case .plus:
            return "Plus"
        case .go:
            return "Go"
        case .team:
            return "Team"
        case .enterprise:
            return "Enterprise"
        case .ultra:
            return "Ultra"
        case .ultra5x:
            return "Ultra 5×"
        case .ultra20x:
            return "Ultra 20×"
        case .free:
            return "Free"
        case .unknown:
            return nil
        }
    }

    /// Resolves the effective tier by preferring a known quota tier and falling back to the stored profile tier.
    public static func resolvedTier(
        snapshot: QuotaSnapshot?,
        account: AccountProfile
    ) -> (tier: SubscriptionTier, rawTier: String?) {
        let tier: SubscriptionTier
        if let quotaTier = snapshot?.tier, quotaTier != .unknown {
            tier = quotaTier
        } else {
            tier = account.subscriptionTier
        }
        let snapshotRaw = snapshot?.rawTier?.trimmingCharacters(in: .whitespacesAndNewlines)
        let rawTier = (snapshotRaw?.isEmpty == false) ? snapshotRaw : account.rawTier
        return (tier.refined(withRawTier: rawTier), rawTier)
    }

    /// Formats the degraded status message when no quota snapshot exists yet.
    public static func localizedDegradedNoQuotaText(accountError: String?) -> String {
        if let err = accountError?.trimmingCharacters(in: .whitespacesAndNewlines), !err.isEmpty {
            return String(localized: "Unable to read quota right now: \(err)")
        }
        return String(localized: "Unable to read quota right now")
    }

    /// Maps raw provider partialError diagnostics to calm, localized user-facing copy.
    public static func localizedPartialError(_ raw: String?) -> String? {
        guard let trimmed = raw?.trimmingCharacters(in: .whitespacesAndNewlines), !trimmed.isEmpty else {
            return nil
        }
        let lower = trimmed.lowercased()
        if lower.contains("five_hour") || lower.contains("5h") {
            return String(localized: "5h window data is temporarily unavailable.")
        }
        if lower.contains("seven_day") || lower.contains("7d") {
            return String(localized: "7d window data is temporarily unavailable.")
        }
        if lower.contains("rate limit") || lower.contains("429") || lower.contains("too many requests") {
            return String(localized: "Temporarily rate-limited — showing latest available quota.")
        }
        if lower.contains("cached") || lower.contains("fallback") {
            return String(localized: "Live quota unavailable — showing cached quota.")
        }
        if lower.contains("haiku") || lower.contains("header") {
            return String(localized: "Estimated from response headers; full breakdown unavailable.")
        }
        if lower.contains("timeout") || lower.contains("network") {
            return String(localized: "Partial quota refresh timed out.")
        }
        if lower.contains("model") || lower.contains("bucket") {
            return String(localized: "Some quota window details are temporarily unavailable.")
        }
        return String(localized: "Some quota details are temporarily unavailable.")
    }

    /// Maps `ProviderAdapterError` to calm, sanitized, localized text.
    public static func localizedErrorMessage(for error: ProviderAdapterError) -> String {
        switch error {
        case .missingCredentials:
            return String(localized: "Missing stored credentials. Please re-authorize this account.")
        case .mismatchedProvider:
            return String(localized: "Account provider mismatch. Please re-add this account.")
        case let .quarantinable(reason, _):
            return calmQuarantineText(for: reason)
        case let .rateLimited(retryAfterSeconds, _):
            if let retryAfterSeconds, retryAfterSeconds > 0 {
                let seconds = Int(retryAfterSeconds.rounded(.up))
                return String(localized: "Temporarily rate-limited. Retry in \(seconds)s.")
            }
            return String(localized: "Temporarily rate-limited — Turna will check again automatically.")
        case .transientNetwork:
            return String(localized: "Network request failed. Turna will retry automatically.")
        case .invalidResponse:
            return String(localized: "Could not read quota response from provider.")
        case let .binaryNotFound(name, _):
            return String(localized: "Required tool \(name) was not found.")
        case let .switchTransactionFailed(_, rolledBack, _):
            if rolledBack {
                return String(localized: "Switch failed; previous account restored.")
            }
            return String(localized: "Switch failed and rollback was incomplete. Please inspect your local login.")
        case .unsupportedOperation:
            return String(localized: "This operation is not supported for this provider.")
        }
    }

    /// Maps any runtime or Core error to calm, sanitized, localized text without exposing raw English debug output.
    public static func localizedErrorMessage(for error: Error) -> String {
        if let adapterError = error as? ProviderAdapterError {
            return localizedErrorMessage(for: adapterError)
        }
        if let switchError = error as? SwitchActorError {
            switch switchError {
            case let .adapterNotRegistered(provider):
                return String(localized: "Provider \(provider.displayName) is not available.")
            case .targetAccountNotFound:
                return String(localized: "Selected account was not found.")
            case .targetAccountDisabled:
                return String(localized: "Disabled accounts cannot be activated.")
            case let .targetAccountQuarantined(_, _, reason):
                return calmQuarantineText(for: reason ?? .revoked)
            }
        }
        if let oauthError = error as? AntigravityOAuthError {
            switch oauthError {
            case .missingClientConfig:
                return String(localized: "Antigravity OAuth client is not configured. Open Antigravity settings to configure or import it.")
            case .invalidClientConfig:
                return String(localized: "Invalid Antigravity OAuth client configuration. Check the Client ID, Client Secret, or JSON file format.")
            case .loopbackTimedOut:
                return String(localized: "Browser sign-in timed out. Please try again.")
            case .loopbackCancelled:
                return String(localized: "Browser sign-in was cancelled.")
            default:
                return String(localized: "Google OAuth sign-in failed. Please try again.")
            }
        }
        if error is KeychainStoreError {
            return String(localized: "Unable to access macOS Keychain credentials.")
        }
        if error is CrossProcessLockError {
            return String(localized: "Another tool is currently updating login files. Please try again.")
        }
        if error is TurnaStateStoreError {
            return String(localized: "Unable to save local Turna state safely.")
        }
        return String(localized: "The operation could not be completed. Please try again.")
    }

    /// Localizes a rollback notice message emitted by `SwitchActor`.
    public static func localizedRollbackMessage(from rawMessage: String) -> String {
        let lower = rawMessage.lowercased()
        if lower.contains("rollback failed") || lower.contains("rollback incomplete") || lower.contains("rollback error") {
            return String(localized: "Switch failed and rollback was incomplete. Please inspect your local login.")
        }
        if lower.contains("disabled") {
            return String(localized: "Disabled accounts cannot be activated.")
        }
        if lower.contains("quarantined") {
            return String(localized: "Session expired, re-authorization needed")
        }
        if lower.contains("lock") {
            return String(localized: "Another tool is currently updating login files. Please try again.")
        }
        if lower.contains("keychain") {
            return String(localized: "Unable to access macOS Keychain credentials.")
        }
        return String(localized: "Switch failed; previous account restored.")
    }

    /// Formats a localized split-brain warning banner message.
    public static func localizedSplitBrainMessage(
        provider: ProviderID,
        detectedAccountLabel: String?,
        externalLabel: String?
    ) -> String {
        if let label = detectedAccountLabel?.trimmingCharacters(in: .whitespacesAndNewlines), !label.isEmpty {
            return String(
                localized: "An external tool switched \(provider.displayName) to \(label). Turna adopted the current login without overwriting."
            )
        }
        if provider == .antigravity,
           externalLabel?.trimmingCharacters(in: .whitespacesAndNewlines) == AntigravityAdapter.unifiedSessionExternalLabel
        {
            return String(
                localized: "Antigravity CLI is using an external unified login session. Switch in Turna to take over, or sync your CLI login. Auto-switch has been paused."
            )
        }
        if let ext = externalLabel?.trimmingCharacters(in: .whitespacesAndNewlines),
           !ext.isEmpty,
           ext != "<redacted-email>"
        {
            return String(
                localized: "An external tool switched \(provider.displayName) to an unmanaged account (\(ext)). Auto-switch has been paused for this provider."
            )
        }
        return String(
            localized: "An external tool switched \(provider.displayName) to an unmanaged account. Auto-switch has been paused for this provider."
        )
    }

    // MARK: - Antigravity Pool Resolution

    /// Resolves Antigravity 1P (Gemini) and 3P (Claude / GPT) quota pools for display.
    /// Uses `snapshot.poolQuotas` when populated by TurnaCore; otherwise derives fallback
    /// pools from `snapshot.modelBuckets` and `primaryWindow`/`secondaryWindow`.
    public static func resolvedAntigravityPools(for snapshot: QuotaSnapshot) -> [QuotaPoolSnapshot] {
        guard snapshot.provider == .antigravity else { return [] }
        if !snapshot.poolQuotas.isEmpty {
            return snapshot.poolQuotas
        }

        var geminiBuckets: [ModelQuotaBucket] = []
        var thirdPartyBuckets: [ModelQuotaBucket] = []

        for bucket in snapshot.modelBuckets {
            if isThirdPartyAntigravityBucket(bucket) {
                thirdPartyBuckets.append(bucket)
            } else {
                geminiBuckets.append(bucket)
            }
        }

        if !geminiBuckets.isEmpty, !thirdPartyBuckets.isEmpty,
           let geminiTightest = tightestModelWindow(in: geminiBuckets),
           let thirdPartyTightest = tightestModelWindow(in: thirdPartyBuckets)
        {
            let geminiMatchesPrimary = windowsApproximatelyMatch(geminiTightest, snapshot.primaryWindow)
            let thirdPartyMatchesPrimary = windowsApproximatelyMatch(thirdPartyTightest, snapshot.primaryWindow)
            if snapshot.source == .cloudcodeSummary, !geminiMatchesPrimary, !thirdPartyMatchesPrimary {
                return []
            }
            let resolvedThirdPartyPrimary: QuotaWindow
            if thirdPartyTightest.windowSeconds == nil, thirdPartyMatchesPrimary {
                resolvedThirdPartyPrimary = QuotaWindow(
                    utilization: thirdPartyTightest.utilization,
                    resetsAt: thirdPartyTightest.resetsAt ?? snapshot.primaryWindow.resetsAt,
                    windowSeconds: snapshot.primaryWindow.windowSeconds
                )
            } else {
                resolvedThirdPartyPrimary = thirdPartyTightest
            }
            let geminiPool = QuotaPoolSnapshot(
                kind: .gemini,
                displayName: "Gemini",
                primaryWindow: geminiMatchesPrimary ? snapshot.primaryWindow : geminiTightest,
                secondaryWindow: geminiMatchesPrimary ? snapshot.secondaryWindow : nil,
                memberModels: deduplicatedSortedNames(geminiBuckets.map { canonicalBucketName($0) })
            )
            let thirdPartyPool = QuotaPoolSnapshot(
                kind: .thirdParty,
                displayName: "Third-Party",
                primaryWindow: resolvedThirdPartyPrimary,
                secondaryWindow: (!geminiMatchesPrimary && thirdPartyMatchesPrimary) ? snapshot.secondaryWindow : nil,
                memberModels: deduplicatedSortedNames(thirdPartyBuckets.map { canonicalBucketName($0) })
            )
            return [geminiPool, thirdPartyPool]
        }

        if geminiBuckets.isEmpty, !thirdPartyBuckets.isEmpty {
            if snapshot.source == .cloudcodeSummary,
               let tightest = tightestModelWindow(in: thirdPartyBuckets),
               !windowsApproximatelyMatch(tightest, snapshot.primaryWindow)
            {
                return []
            }
            return [
                QuotaPoolSnapshot(
                    kind: .thirdParty,
                    displayName: "Third-Party",
                    primaryWindow: snapshot.primaryWindow,
                    secondaryWindow: snapshot.secondaryWindow,
                    memberModels: deduplicatedSortedNames(thirdPartyBuckets.map { canonicalBucketName($0) })
                ),
            ]
        }

        guard !geminiBuckets.isEmpty else {
            return []
        }

        if snapshot.source == .cloudcodeSummary,
           let tightest = tightestModelWindow(in: geminiBuckets),
           !windowsApproximatelyMatch(tightest, snapshot.primaryWindow)
        {
            return []
        }

        return [
            QuotaPoolSnapshot(
                kind: .gemini,
                displayName: "Gemini",
                primaryWindow: snapshot.primaryWindow,
                secondaryWindow: snapshot.secondaryWindow,
                memberModels: deduplicatedSortedNames(geminiBuckets.map { canonicalBucketName($0) })
            ),
        ]
    }

    /// Selects the primary Antigravity quota pool for compact summaries, anchoring on
    /// 1P (`Gemini`) first and falling back to `.thirdParty` only when no `.gemini` pool exists.
    public static func primaryAntigravityPool(for snapshot: QuotaSnapshot) -> QuotaPoolSnapshot? {
        let pools = resolvedAntigravityPools(for: snapshot)
        return pools.first(where: { $0.kind == .gemini }) ?? pools.first
    }

    /// Compact standby column label for an Antigravity pool (`Gemini` / `3P` / `第三方`).
    public static func antigravityCompactPoolLabel(for kind: QuotaPoolKind) -> String {
        switch kind {
        case .gemini:
            return "Gemini"
        case .thirdParty:
            return String(localized: "3P")
        }
    }

    /// Picks the tightest (lowest remaining fraction) window inside a pool snapshot.
    public static func tightestWindow(in pool: QuotaPoolSnapshot) -> QuotaWindow {
        if let secondary = pool.secondaryWindow,
           secondary.remainingFraction < pool.primaryWindow.remainingFraction
        {
            return secondary
        }
        return pool.primaryWindow
    }

    /// Formats the display header title for an Antigravity quota pool.
    public static func antigravityPoolTitle(for pool: QuotaPoolSnapshot) -> String {
        switch pool.kind {
        case .gemini:
            return "Gemini"
        case .thirdParty:
            var hasClaude = false
            var hasGPTOrOSS = false
            for model in pool.memberModels {
                let lower = model.lowercased()
                if lower.contains("claude") {
                    hasClaude = true
                }
                if lower.contains("gpt")
                    || lower.contains("openai")
                    || lower.contains("-oss")
                    || lower.contains("_oss")
                    || lower.contains(" oss")
                    || lower == "oss"
                {
                    hasGPTOrOSS = true
                }
            }
            if hasClaude && hasGPTOrOSS {
                return String(localized: "Third-Party · \("Claude / GPT")")
            }
            if hasClaude {
                return String(localized: "Third-Party · \("Claude")")
            }
            if hasGPTOrOSS {
                return String(localized: "Third-Party · \("GPT")")
            }
            return String(localized: "Third-Party")
        }
    }

    /// Formats a quiet scope caption when an Antigravity snapshot exposes only a single pool.
    public static func antigravitySinglePoolScopeNote(for pool: QuotaPoolSnapshot) -> String {
        switch pool.kind {
        case .gemini:
            return String(localized: "Gemini quota only")
        case .thirdParty:
            return String(localized: "Third-party quota only")
        }
    }

    private static func isThirdPartyAntigravityBucket(_ bucket: ModelQuotaBucket) -> Bool {
        let lowerName = canonicalBucketName(bucket).lowercased()
        let lowerID = bucket.bucketID.trimmingCharacters(in: .whitespacesAndNewlines).lowercased()
        let combined = "\(lowerName) \(lowerID)"
        return combined.contains("claude")
            || combined.contains("gpt")
            || combined.contains("openai")
            || combined.contains("anthropic")
            || combined.contains("3p")
            || combined.contains("third_party")
            || combined.contains("-oss")
            || combined.contains("_oss")
    }

    private static func tightestModelWindow(in buckets: [ModelQuotaBucket]) -> QuotaWindow? {
        buckets.min { lhs, rhs in
            let leftRemaining = clampedFraction(lhs.window.remainingFraction)
            let rightRemaining = clampedFraction(rhs.window.remainingFraction)
            if abs(leftRemaining - rightRemaining) > 0.0001 {
                return leftRemaining < rightRemaining
            }
            switch (lhs.window.resetsAt, rhs.window.resetsAt) {
            case let (leftDate?, rightDate?):
                if leftDate != rightDate {
                    return leftDate < rightDate
                }
            case (.some, nil):
                return true
            case (nil, .some):
                return false
            case (nil, nil):
                break
            }
            return canonicalBucketName(lhs).lowercased() < canonicalBucketName(rhs).lowercased()
        }?.window
    }

    private static func windowsApproximatelyMatch(_ lhs: QuotaWindow, _ rhs: QuotaWindow) -> Bool {
        guard roundedPercent(lhs.remainingFraction) == roundedPercent(rhs.remainingFraction) else {
            return false
        }
        switch (lhs.resetsAt, rhs.resetsAt) {
        case (nil, nil):
            return true
        case let (leftDate?, rightDate?):
            return abs(leftDate.timeIntervalSince(rightDate)) <= 120.0
        default:
            return false
        }
    }

    // MARK: - Model Bucket Folding

    /// Folds raw provider model quota buckets into concise UI groups.
    /// Shared-pool Antigravity Gemini/Orchestrator models collapse into a single `Gemini` group
    /// when they share an identical rounded percentage and reset window (within 120 seconds),
    /// while split pools and distinct model families remain separate.
    public static func foldedModelBuckets(
        for provider: ProviderID,
        buckets: [ModelQuotaBucket]
    ) -> [FoldedModelQuotaGroup] {
        guard !buckets.isEmpty else { return [] }

        switch provider {
        case .claude, .codex:
            return foldStandardProviderBuckets(buckets)
        case .antigravity:
            return foldAntigravityBuckets(buckets)
        }
    }

    private static func clampedFraction(_ value: Double) -> Double {
        if value.isNaN { return 0.0 }
        return min(max(value, 0.0), 1.0)
    }

    private static func roundedPercent(_ remainingFraction: Double) -> Int {
        Int((clampedFraction(remainingFraction) * 100.0).rounded())
    }

    private static func canonicalBucketName(_ bucket: ModelQuotaBucket) -> String {
        let trimmed = bucket.displayName.trimmingCharacters(in: .whitespacesAndNewlines)
        if !trimmed.isEmpty {
            return trimmed
        }
        let fallback = bucket.bucketID.trimmingCharacters(in: .whitespacesAndNewlines)
        return fallback.isEmpty ? bucket.bucketID : fallback
    }

    private static func deduplicatedSortedNames(_ names: [String]) -> [String] {
        var seen: [String: String] = [:]
        for raw in names {
            let trimmed = raw.trimmingCharacters(in: .whitespacesAndNewlines)
            guard !trimmed.isEmpty else { continue }
            let key = trimmed.lowercased()
            if seen[key] == nil {
                seen[key] = trimmed
            }
        }
        return seen.values.sorted {
            let order = $0.localizedCaseInsensitiveCompare($1)
            if order != .orderedSame {
                return order == .orderedAscending
            }
            return $0 < $1
        }
    }

    private static func shortDisplayNameForStandardProvider(_ displayName: String) -> String {
        let trimmed = displayName.trimmingCharacters(in: .whitespacesAndNewlines)
        let lower = trimmed.lowercased()
        if lower.hasPrefix("claude") {
            if lower.contains("opus") {
                return "Opus"
            }
            if lower.contains("sonnet") {
                return "Sonnet"
            }
            if lower.contains("haiku") {
                return "Haiku"
            }
            return "Claude"
        }
        if lower.hasPrefix("opus") {
            return "Opus"
        }
        if lower.hasPrefix("sonnet") {
            return "Sonnet"
        }
        if lower.hasPrefix("haiku") {
            return "Haiku"
        }
        return trimmed
    }

    private static func foldStandardProviderBuckets(_ buckets: [ModelQuotaBucket]) -> [FoldedModelQuotaGroup] {
        var orderedKeys: [String] = []
        var groupedByName: [String: (displayName: String, buckets: [ModelQuotaBucket])] = [:]

        for bucket in buckets {
            let name = canonicalBucketName(bucket)
            let key = name.lowercased()
            if var existing = groupedByName[key] {
                existing.buckets.append(bucket)
                groupedByName[key] = existing
            } else {
                orderedKeys.append(key)
                groupedByName[key] = (name, [bucket])
            }
        }

        var groups: [FoldedModelQuotaGroup] = []
        for key in orderedKeys {
            guard let entry = groupedByName[key] else { continue }
            groups.append(
                contentsOf: clusterBucketsBySharedQuotaPool(
                    key: key,
                    displayName: entry.displayName,
                    shortDisplayName: shortDisplayNameForStandardProvider(entry.displayName),
                    buckets: entry.buckets
                )
            )
        }
        return groups
    }

    private static func foldAntigravityBuckets(_ buckets: [ModelQuotaBucket]) -> [FoldedModelQuotaGroup] {
        struct FamilyInfo {
            let id: String
            let displayName: String
            let shortDisplayName: String
        }

        var geminiBuckets: [ModelQuotaBucket] = []
        var familyBuckets: [String: (info: FamilyInfo, buckets: [ModelQuotaBucket])] = [:]

        for bucket in buckets {
            let name = canonicalBucketName(bucket)
            let lowerName = name.lowercased()
            let lowerID = bucket.bucketID.trimmingCharacters(in: .whitespacesAndNewlines).lowercased()
            let combined = "\(lowerName) \(lowerID)"

            let info: FamilyInfo
            if combined.contains("claude") && combined.contains("opus") {
                info = FamilyInfo(id: "claude-opus", displayName: "Claude Opus", shortDisplayName: "Opus")
            } else if combined.contains("claude") && combined.contains("sonnet") {
                info = FamilyInfo(id: "claude-sonnet", displayName: "Claude Sonnet", shortDisplayName: "Sonnet")
            } else if combined.contains("claude") {
                info = FamilyInfo(id: "claude", displayName: "Claude", shortDisplayName: "Claude")
            } else if combined.contains("gpt") || combined.contains("openai") {
                info = FamilyInfo(id: "gpt", displayName: "GPT", shortDisplayName: "GPT")
            } else if combined.contains("gemini") || combined.contains("orchestrator") {
                geminiBuckets.append(bucket)
                continue
            } else {
                info = FamilyInfo(id: "other:\(lowerName)", displayName: name, shortDisplayName: name)
            }

            if var existing = familyBuckets[info.id] {
                existing.buckets.append(bucket)
                familyBuckets[info.id] = existing
            } else {
                familyBuckets[info.id] = (info, [bucket])
            }
        }

        var groups: [FoldedModelQuotaGroup] = []

        if !geminiBuckets.isEmpty {
            if shareSameQuotaPool(geminiBuckets) {
                let minRemaining = geminiBuckets
                    .map { clampedFraction($0.window.remainingFraction) }
                    .min() ?? 0.0
                let anyDepleted = geminiBuckets.contains { $0.isDepleted }
                let memberNames = deduplicatedSortedNames(geminiBuckets.map { canonicalBucketName($0) })
                groups.append(
                    FoldedModelQuotaGroup(
                        id: "gemini",
                        displayName: "Gemini",
                        shortDisplayName: "Gemini",
                        remainingFraction: minRemaining,
                        isDepleted: anyDepleted,
                        memberNames: memberNames
                    )
                )
            } else {
                groups.append(contentsOf: foldSplitGeminiBuckets(geminiBuckets))
            }
        }

        for pair in familyBuckets.values {
            groups.append(
                contentsOf: clusterBucketsBySharedQuotaPool(
                    key: pair.info.id,
                    displayName: pair.info.displayName,
                    shortDisplayName: pair.info.shortDisplayName,
                    buckets: pair.buckets
                )
            )
        }

        return groups.sorted { lhs, rhs in
            let leftKey = antigravitySortKey(for: lhs)
            let rightKey = antigravitySortKey(for: rhs)
            if leftKey.0 != rightKey.0 {
                return leftKey.0 < rightKey.0
            }
            if leftKey.1 != rightKey.1 {
                return leftKey.1 < rightKey.1
            }
            return lhs.id < rhs.id
        }
    }

    private static func shareSameQuotaPool(_ buckets: [ModelQuotaBucket]) -> Bool {
        guard let first = buckets.first else { return true }
        let expectedPercent = roundedPercent(first.window.remainingFraction)
        var minReset: Date?
        var maxReset: Date?
        var anyNilReset = false
        var anyNonNilReset = false

        for bucket in buckets {
            if roundedPercent(bucket.window.remainingFraction) != expectedPercent {
                return false
            }
            if let reset = bucket.window.resetsAt {
                anyNonNilReset = true
                if let currentMin = minReset {
                    if reset < currentMin { minReset = reset }
                } else {
                    minReset = reset
                }
                if let currentMax = maxReset {
                    if reset > currentMax { maxReset = reset }
                } else {
                    maxReset = reset
                }
            } else {
                anyNilReset = true
            }
        }

        if anyNilReset && anyNonNilReset {
            return false
        }
        if let minReset, let maxReset {
            return maxReset.timeIntervalSince(minReset) <= 120.0
        }
        return true
    }

    private static func foldSplitGeminiBuckets(_ buckets: [ModelQuotaBucket]) -> [FoldedModelQuotaGroup] {
        struct SubFamilyInfo {
            let key: String
            let displayName: String
            let shortDisplayName: String
        }

        var groupedBySubFamily: [String: (info: SubFamilyInfo, buckets: [ModelQuotaBucket])] = [:]

        for bucket in buckets {
            let name = canonicalBucketName(bucket)
            let lowerName = name.lowercased()
            let lowerID = bucket.bucketID.trimmingCharacters(in: .whitespacesAndNewlines).lowercased()
            let combined = "\(lowerName) \(lowerID)"

            let info: SubFamilyInfo
            if combined.contains("orchestrator") {
                info = SubFamilyInfo(key: "gemini-orchestrator", displayName: "Orchestrator", shortDisplayName: "Orchestrator")
            } else if combined.contains("pro") {
                info = SubFamilyInfo(key: "gemini-pro", displayName: "Gemini Pro", shortDisplayName: "Pro")
            } else if combined.contains("flash") {
                info = SubFamilyInfo(key: "gemini-flash", displayName: "Gemini Flash", shortDisplayName: "Flash")
            } else {
                info = SubFamilyInfo(key: "gemini-other:\(lowerName)", displayName: name, shortDisplayName: name)
            }

            if var existing = groupedBySubFamily[info.key] {
                existing.buckets.append(bucket)
                groupedBySubFamily[info.key] = existing
            } else {
                groupedBySubFamily[info.key] = (info, [bucket])
            }
        }

        var result: [FoldedModelQuotaGroup] = []
        for (_, pair) in groupedBySubFamily {
            result.append(
                contentsOf: clusterBucketsBySharedQuotaPool(
                    key: pair.info.key,
                    displayName: pair.info.displayName,
                    shortDisplayName: pair.info.shortDisplayName,
                    buckets: pair.buckets
                )
            )
        }
        return result
    }

    private static func clusterBucketsBySharedQuotaPool(
        key: String,
        displayName: String,
        shortDisplayName: String,
        buckets: [ModelQuotaBucket]
    ) -> [FoldedModelQuotaGroup] {
        struct Cluster {
            let roundedPercent: Int
            let minReset: Date?
            var remainingFraction: Double
            var isDepleted: Bool
            var memberNames: [String]
        }

        let sortedBuckets = buckets.sorted { lhs, rhs in
            let leftPct = roundedPercent(lhs.window.remainingFraction)
            let rightPct = roundedPercent(rhs.window.remainingFraction)
            if leftPct != rightPct {
                return leftPct < rightPct
            }
            switch (lhs.window.resetsAt, rhs.window.resetsAt) {
            case (nil, nil):
                break
            case (nil, .some):
                return false
            case (.some, nil):
                return true
            case let (leftDate?, rightDate?):
                if leftDate != rightDate {
                    return leftDate < rightDate
                }
            }
            return canonicalBucketName(lhs).lowercased() < canonicalBucketName(rhs).lowercased()
        }

        var clusters: [Cluster] = []
        for bucket in sortedBuckets {
            let pct = roundedPercent(bucket.window.remainingFraction)
            let remaining = clampedFraction(bucket.window.remainingFraction)
            let name = canonicalBucketName(bucket)

            if var last = clusters.last, last.roundedPercent == pct {
                let resetMatches: Bool
                switch (last.minReset, bucket.window.resetsAt) {
                case (nil, nil):
                    resetMatches = true
                case let (minReset?, bucketReset?):
                    resetMatches = bucketReset.timeIntervalSince(minReset) <= 120.0
                default:
                    resetMatches = false
                }

                if resetMatches {
                    last.remainingFraction = min(last.remainingFraction, remaining)
                    last.isDepleted = last.isDepleted || bucket.isDepleted
                    last.memberNames.append(name)
                    clusters[clusters.count - 1] = last
                    continue
                }
            }

            clusters.append(
                Cluster(
                    roundedPercent: pct,
                    minReset: bucket.window.resetsAt,
                    remainingFraction: remaining,
                    isDepleted: bucket.isDepleted,
                    memberNames: [name]
                )
            )
        }

        return clusters.enumerated().map { index, cluster in
            let members = deduplicatedSortedNames(cluster.memberNames)
            let groupID = clusters.count == 1 ? key : "\(key)#\(index)"
            let label: String
            let shortLabel: String
            if clusters.count > 1, members.count == 1, let singleName = members.first {
                label = singleName
                shortLabel = singleName
            } else {
                label = displayName
                shortLabel = shortDisplayName
            }

            return FoldedModelQuotaGroup(
                id: groupID,
                displayName: label,
                shortDisplayName: shortLabel,
                remainingFraction: cluster.remainingFraction,
                isDepleted: cluster.isDepleted,
                memberNames: members.isEmpty ? [label] : members
            )
        }
    }

    private static func antigravitySortKey(for group: FoldedModelQuotaGroup) -> (Int, String) {
        let id = group.id
        if id == "gemini" {
            return (0, "")
        }
        if id.hasPrefix("gemini-pro") {
            return (1, id)
        }
        if id.hasPrefix("gemini-flash") {
            return (2, id)
        }
        if id.hasPrefix("gemini-orchestrator") {
            return (3, id)
        }
        if id.hasPrefix("gemini-") {
            return (4, group.displayName.lowercased())
        }
        if id == "claude-opus" || id.hasPrefix("claude-opus#") {
            return (10, id)
        }
        if id == "claude-sonnet" || id.hasPrefix("claude-sonnet#") {
            return (11, id)
        }
        if id == "claude" || id.hasPrefix("claude#") {
            return (12, id)
        }
        if id == "gpt" || id.hasPrefix("gpt#") {
            return (13, id)
        }
        return (20, group.displayName.lowercased())
    }
}
