import Foundation
import Testing
import TurnaCore

@Suite("QuotaWindow and Models")
struct QuotaWindowTests {
    @Test("Clamps utilization and computes remaining fraction")
    func clampsUtilizationAndComputesRemaining() {
        let resetDate = Date(timeIntervalSince1970: 1_800_000_000)
        let normal = QuotaWindow(utilization: 0.35, resetsAt: resetDate)
        #expect(abs(normal.utilization - 0.35) < 1e-9)
        #expect(abs(normal.remainingFraction - 0.65) < 1e-9)
        #expect(!normal.isExhausted)
        #expect(normal.resetsAt == resetDate)

        let negative = QuotaWindow(utilization: -0.5)
        #expect(negative.utilization == 0.0)
        #expect(negative.remainingFraction == 1.0)
        #expect(!negative.isExhausted)

        let overLimit = QuotaWindow(utilization: 1.4)
        #expect(overLimit.utilization == 1.0)
        #expect(overLimit.remainingFraction == 0.0)
        #expect(overLimit.isExhausted)

        let nanWindow = QuotaWindow(utilization: .nan)
        #expect(nanWindow.utilization == 1.0)
        #expect(nanWindow.remainingFraction == 0.0)
        #expect(nanWindow.isExhausted)
    }

    @Test("Effective remaining fraction uses tighter of primary and secondary windows")
    func effectiveRemainingUsesTighterWindow() {
        let now = Date(timeIntervalSince1970: 1_800_000_000)
        let snapshot = QuotaSnapshot(
            accountID: AccountID("acct-1"),
            provider: .claude,
            fetchedAt: now,
            primaryWindow: QuotaWindow(utilization: 0.40),
            secondaryWindow: QuotaWindow(utilization: 0.90)
        )
        #expect(abs(snapshot.effectiveRemainingFraction - 0.10) < 1e-9)
    }

    @Test("Provider display names and Codable round-trip preserve values")
    func providerDisplayNamesAndCodableRoundTrip() throws {
        #expect(ProviderID.claude.displayName == "Claude")
        #expect(ProviderID.codex.displayName == "Codex")
        #expect(ProviderID.antigravity.displayName == "Antigravity")

        let outcome = SwitchOutcome.switchAccount(
            from: AccountID("a"),
            to: AccountID("b"),
            reason: .quotaThreshold
        )
        let encoded = try JSONEncoder().encode(outcome)
        let decoded = try JSONDecoder().decode(SwitchOutcome.self, from: encoded)
        #expect(decoded == outcome)
    }

    @Test("MenuBarWindowMode raw values and TurnaPaths updatesDirURL")
    func menuBarWindowModeAndUpdatesDirURL() throws {
        #expect(MenuBarWindowMode.off.rawValue == "off")
        #expect(MenuBarWindowMode.fiveHour.rawValue == "5h")
        #expect(MenuBarWindowMode.weekly.rawValue == "7d")
        #expect(MenuBarWindowMode.both.rawValue == "both")

        let encoded = try JSONEncoder().encode(MenuBarWindowMode.allCases)
        let decoded = try JSONDecoder().decode([MenuBarWindowMode].self, from: encoded)
        #expect(decoded == [.off, .fiveHour, .weekly, .both])

        let root = URL(fileURLWithPath: "/tmp/turna-paths-test", isDirectory: true)
        let paths = TurnaPaths.sandbox(rootDirectory: root)
        #expect(
            paths.updatesDirURL
                == paths.applicationSupportDir.appendingPathComponent("Updates", isDirectory: true)
        )
    }

    @Test("StateDocument migrates legacy showMenuBarPercentage JSON to menuBarWindowMode")
    func stateDocumentMigratesLegacyMenuBarSettings() throws {
        let decoder = JSONDecoder()

        let legacyEnabledData = Data(#"{"showMenuBarPercentage": true}"#.utf8)
        let legacyEnabled = try decoder.decode(StateDocument.self, from: legacyEnabledData)
        #expect(legacyEnabled.showMenuBarPercentage == true)
        #expect(legacyEnabled.menuBarWindowMode == .fiveHour)
        #expect(legacyEnabled.menuBarProvider == nil)

        let legacyDisabledData = Data(#"{"showMenuBarPercentage": false}"#.utf8)
        let legacyDisabled = try decoder.decode(StateDocument.self, from: legacyDisabledData)
        #expect(legacyDisabled.showMenuBarPercentage == false)
        #expect(legacyDisabled.menuBarWindowMode == .off)
        #expect(legacyDisabled.menuBarProvider == nil)

        let emptyLegacyData = Data("{}".utf8)
        let emptyLegacy = try decoder.decode(StateDocument.self, from: emptyLegacyData)
        #expect(emptyLegacy.showMenuBarPercentage == true)
        #expect(emptyLegacy.menuBarWindowMode == .fiveHour)
        #expect(emptyLegacy.menuBarProvider == nil)

        let modernData = Data(#"{"showMenuBarPercentage": true, "menuBarWindowMode": "7d", "menuBarProvider": "codex"}"#.utf8)
        let modern = try decoder.decode(StateDocument.self, from: modernData)
        #expect(modern.showMenuBarPercentage == true)
        #expect(modern.menuBarWindowMode == .weekly)
        #expect(modern.menuBarProvider == .codex)

        let modernBothData = Data(#"{"showMenuBarPercentage": true, "menuBarWindowMode": "both", "menuBarProvider": "claude"}"#.utf8)
        let modernBoth = try decoder.decode(StateDocument.self, from: modernBothData)
        #expect(modernBoth.showMenuBarPercentage == true)
        #expect(modernBoth.menuBarWindowMode == .both)
        #expect(modernBoth.menuBarProvider == .claude)

        let derivedFromFalse = StateDocument(showMenuBarPercentage: false)
        #expect(derivedFromFalse.showMenuBarPercentage == false)
        #expect(derivedFromFalse.menuBarWindowMode == .off)
        #expect(derivedFromFalse.menuBarProvider == nil)

        let explicitWeekly = StateDocument(
            showMenuBarPercentage: false,
            menuBarWindowMode: .weekly,
            menuBarProvider: .claude
        )
        #expect(explicitWeekly.showMenuBarPercentage == true)
        #expect(explicitWeekly.menuBarWindowMode == .weekly)
        #expect(explicitWeekly.menuBarProvider == .claude)

        let explicitBoth = StateDocument(
            showMenuBarPercentage: false,
            menuBarWindowMode: .both,
            menuBarProvider: .claude
        )
        #expect(explicitBoth.showMenuBarPercentage == true)
        #expect(explicitBoth.menuBarWindowMode == .both)
        #expect(explicitBoth.menuBarProvider == .claude)

        let explicitOff = StateDocument(showMenuBarPercentage: true, menuBarWindowMode: .off)
        #expect(explicitOff.showMenuBarPercentage == false)
        #expect(explicitOff.menuBarWindowMode == .off)

        let roundTripped = try decoder.decode(StateDocument.self, from: try JSONEncoder().encode(explicitWeekly))
        #expect(roundTripped == explicitWeekly)

        let roundTrippedBoth = try decoder.decode(StateDocument.self, from: try JSONEncoder().encode(explicitBoth))
        #expect(roundTrippedBoth == explicitBoth)
    }

    @Test("StateDocument defaults codexAppRestartStrategy to notifyOnly and enableClaudeHaikuProbe to true")
    func stateDocumentDefaultsCodexNotifyOnlyAndClaudeHaikuProbeEnabled() throws {
        let fresh = StateDocument()
        #expect(fresh.codexAppRestartStrategy == .notifyOnly)
        #expect(fresh.enableClaudeHaikuProbe == true)

        let decoder = JSONDecoder()
        let emptyLegacy = try decoder.decode(StateDocument.self, from: Data("{}".utf8))
        #expect(emptyLegacy.codexAppRestartStrategy == .notifyOnly)
        #expect(emptyLegacy.enableClaudeHaikuProbe == true)

        let partialLegacy = try decoder.decode(
            StateDocument.self,
            from: Data(#"{"schemaVersion":1,"hasDismissedImportWizard":true}"#.utf8)
        )
        #expect(partialLegacy.codexAppRestartStrategy == .notifyOnly)
        #expect(partialLegacy.enableClaudeHaikuProbe == true)
        #expect(partialLegacy.hasDismissedImportWizard == true)
    }
}

@Suite("SubscriptionTier and QuarantineInfo Codable")
struct SubscriptionTierAndQuarantineInfoTests {
    @Test("SubscriptionTier.go round-trips through Codable with raw value \"go\" and persists inside AccountProfile")
    func subscriptionTierGoCodableRoundTrip() throws {
        #expect(SubscriptionTier(rawValue: "go") == .go)
        #expect(SubscriptionTier.go.rawValue == "go")
        #expect(SubscriptionTier.allCases.contains(.go))

        let encoder = JSONEncoder()
        encoder.dateEncodingStrategy = .iso8601
        let decoder = JSONDecoder()
        decoder.dateDecodingStrategy = .iso8601

        let encodedGo = try encoder.encode(SubscriptionTier.go)
        #expect(String(decoding: encodedGo, as: UTF8.self) == "\"go\"")
        let decodedGo = try decoder.decode(SubscriptionTier.self, from: encodedGo)
        #expect(decodedGo == .go)

        // Every case (including the new Go tier) survives a collection round-trip with raw values intact.
        let decodedAll = try decoder.decode([SubscriptionTier].self, from: encoder.encode(SubscriptionTier.allCases))
        #expect(decodedAll == SubscriptionTier.allCases)

        // Existing wire formats of the other tiers are unchanged.
        let decodedMax5x = try decoder.decode(SubscriptionTier.self, from: Data(#""max_5x""#.utf8))
        let decodedMax20x = try decoder.decode(SubscriptionTier.self, from: Data(#""max_20x""#.utf8))
        #expect(decodedMax5x == .max5x)
        #expect(decodedMax20x == .max20x)

        // A persisted account on the Go tier round-trips through accounts.json / state.json Codable unchanged
        // (dates as ISO-8601 strings, exactly like TurnaStateStore's encoder/decoder).
        let now = Date(timeIntervalSince1970: 1_800_000_000)
        let goAccount = AccountProfile(
            id: AccountID("codex-go"),
            provider: .codex,
            label: "go@example.test",
            email: "go@example.test",
            subscriptionTier: .go,
            rawTier: "go",
            createdAt: now,
            updatedAt: now
        )
        let decodedAccount = try decoder.decode(AccountProfile.self, from: encoder.encode(goAccount))
        #expect(decodedAccount == goAccount)
        #expect(decodedAccount.subscriptionTier == .go)

        // A raw "go" plan string embedded in a persisted account decodes to the Go tier (not .unknown).
        let legacyGoAccountJSON = Data(
            #"{"id":"codex-go-raw","provider":"codex","label":"go-raw@example.test","subscriptionTier":"go","rawTier":"go"}"#.utf8
        )
        let decodedRawGoAccount = try decoder.decode(AccountProfile.self, from: legacyGoAccountJSON)
        #expect(decodedRawGoAccount.subscriptionTier == .go)
        #expect(decodedRawGoAccount.rawTier == "go")
    }

    @Test("SubscriptionTier Ultra 5x/20x/generic round-trip through Codable and refined(withRawTier:) refines legacy .ultra")
    func subscriptionTierUltraVariantsCodableAndRefinement() throws {
        #expect(SubscriptionTier(rawValue: "ultra") == .ultra)
        #expect(SubscriptionTier(rawValue: "ultra_5x") == .ultra5x)
        #expect(SubscriptionTier(rawValue: "ultra_20x") == .ultra20x)
        #expect(SubscriptionTier.ultra.rawValue == "ultra")
        #expect(SubscriptionTier.ultra5x.rawValue == "ultra_5x")
        #expect(SubscriptionTier.ultra20x.rawValue == "ultra_20x")
        #expect(SubscriptionTier.allCases.contains(.ultra))
        #expect(SubscriptionTier.allCases.contains(.ultra5x))
        #expect(SubscriptionTier.allCases.contains(.ultra20x))

        let encoder = JSONEncoder()
        encoder.dateEncodingStrategy = .iso8601
        let decoder = JSONDecoder()
        decoder.dateDecodingStrategy = .iso8601

        let encodedUltra5x = try encoder.encode(SubscriptionTier.ultra5x)
        let encodedUltra20x = try encoder.encode(SubscriptionTier.ultra20x)
        let encodedUltra = try encoder.encode(SubscriptionTier.ultra)
        #expect(String(decoding: encodedUltra5x, as: UTF8.self) == "\"ultra_5x\"")
        #expect(String(decoding: encodedUltra20x, as: UTF8.self) == "\"ultra_20x\"")
        #expect(String(decoding: encodedUltra, as: UTF8.self) == "\"ultra\"")
        #expect(try decoder.decode(SubscriptionTier.self, from: encodedUltra5x) == .ultra5x)
        #expect(try decoder.decode(SubscriptionTier.self, from: encodedUltra20x) == .ultra20x)
        #expect(try decoder.decode(SubscriptionTier.self, from: encodedUltra) == .ultra)

        let now = Date(timeIntervalSince1970: 1_800_000_000)
        for (tier, rawTier) in [
            (SubscriptionTier.ultra5x, "g1-ultra-lite-tier"),
            (SubscriptionTier.ultra20x, "g1-ultra-tier"),
            (SubscriptionTier.ultra, "ultra-tier"),
        ] {
            let profile = AccountProfile(
                id: AccountID("agy-\(tier.rawValue)"),
                provider: .antigravity,
                label: "\(tier.rawValue)@example.test",
                email: "\(tier.rawValue)@example.test",
                subscriptionTier: tier,
                rawTier: rawTier,
                createdAt: now,
                updatedAt: now
            )
            let roundTripped = try decoder.decode(AccountProfile.self, from: encoder.encode(profile))
            #expect(roundTripped == profile)
            #expect(roundTripped.subscriptionTier == tier)
            #expect(roundTripped.rawTier == rawTier)
        }

        // Legacy `.ultra` refines into `.ultra5x` / `.ultra20x` based on rawTier tokens.
        #expect(SubscriptionTier.ultra.refined(withRawTier: "g1-ultra-lite-tier") == .ultra5x)
        #expect(SubscriptionTier.ultra.refined(withRawTier: "g1_ultra_lite") == .ultra5x)
        #expect(SubscriptionTier.ultra.refined(withRawTier: "  Google AI Ultra Lite  ") == .ultra5x)
        #expect(SubscriptionTier.ultra.refined(withRawTier: "Ultra 5x") == .ultra5x)
        #expect(SubscriptionTier.ultra.refined(withRawTier: "ULTRA 5×") == .ultra5x)

        #expect(SubscriptionTier.ultra.refined(withRawTier: "g1-ultra-tier") == .ultra20x)
        #expect(SubscriptionTier.ultra.refined(withRawTier: "g1_ultra_tier") == .ultra20x)
        #expect(SubscriptionTier.ultra.refined(withRawTier: "Ultra 20x") == .ultra20x)
        #expect(SubscriptionTier.ultra.refined(withRawTier: "Google AI Ultra 20×") == .ultra20x)

        #expect(SubscriptionTier.ultra.refined(withRawTier: "ultra-tier") == .ultra)
        #expect(SubscriptionTier.ultra.refined(withRawTier: "helium-2026") == .ultra)
        #expect(SubscriptionTier.ultra.refined(withRawTier: "Google AI Ultra") == .ultra)
        #expect(SubscriptionTier.ultra.refined(withRawTier: nil) == .ultra)
        #expect(SubscriptionTier.ultra.refined(withRawTier: "   ") == .ultra)

        // Non-`.ultra` tiers are never altered by refined(withRawTier:).
        #expect(SubscriptionTier.pro.refined(withRawTier: "g1-ultra-tier") == .pro)
        #expect(SubscriptionTier.free.refined(withRawTier: "g1-ultra-lite-tier") == .free)
        #expect(SubscriptionTier.ultra5x.refined(withRawTier: "g1-ultra-tier") == .ultra5x)
        #expect(SubscriptionTier.ultra20x.refined(withRawTier: "g1-ultra-lite-tier") == .ultra20x)
    }

    @Test("QuarantineInfo.actionURL initializes, round-trips, and legacy JSON without actionURL decodes with nil")
    func quarantineInfoActionURLInitAndBackwardCompatibleDecoding() throws {
        let now = Date(timeIntervalSince1970: 1_800_000_000)
        let verifyURL = "https://console.example.test/settings/organization/verify"

        // Init with the new optional actionURL.
        let withAction = QuarantineInfo(
            reasonCode: .validationBlocked,
            message: "SYNTHETIC: organization verification required",
            quarantinedAt: now,
            actionURL: verifyURL
        )
        #expect(withAction.reasonCode == .validationBlocked)
        #expect(withAction.message == "SYNTHETIC: organization verification required")
        #expect(withAction.quarantinedAt == now)
        #expect(withAction.actionURL == verifyURL)

        // Existing call sites that omit actionURL keep working and default to nil.
        let withoutAction = QuarantineInfo(reasonCode: .invalidGrant, quarantinedAt: now)
        #expect(withoutAction.actionURL == nil)
        #expect(withoutAction.message == nil)
        let messageOnly = QuarantineInfo(reasonCode: .revoked, message: "SYNTHETIC revoked", quarantinedAt: now)
        #expect(messageOnly.actionURL == nil && messageOnly.message == "SYNTHETIC revoked")
        #expect(withAction != withoutAction)

        let encoder = JSONEncoder()
        encoder.dateEncodingStrategy = .iso8601
        let decoder = JSONDecoder()
        decoder.dateDecodingStrategy = .iso8601
        let decodedWithAction = try decoder.decode(QuarantineInfo.self, from: encoder.encode(withAction))
        #expect(decodedWithAction == withAction)
        #expect(decodedWithAction.actionURL == verifyURL)
        let decodedWithoutAction = try decoder.decode(QuarantineInfo.self, from: encoder.encode(withoutAction))
        #expect(decodedWithoutAction == withoutAction)
        #expect(decodedWithoutAction.actionURL == nil)

        // Backward compatibility: a pre-actionURL payload (no actionURL key at all) still decodes.
        // Dates are ISO-8601 strings, matching TurnaStateStore's on-disk encoder (1_800_000_000 == 2027-01-15T08:00:00Z).
        let referenceISO = ISO8601DateFormatter()
        referenceISO.timeZone = TimeZone(secondsFromGMT: 0)
        referenceISO.formatOptions = [.withInternetDateTime]
        #expect(referenceISO.string(from: now) == "2027-01-15T08:00:00Z")
        let legacyJSON = Data(
            #"{"reasonCode":"validation_blocked","message":"SYNTHETIC legacy","quarantinedAt":"2027-01-15T08:00:00Z"}"#.utf8
        )
        let legacy = try decoder.decode(QuarantineInfo.self, from: legacyJSON)
        #expect(legacy.reasonCode == .validationBlocked)
        #expect(legacy.message == "SYNTHETIC legacy")
        #expect(legacy.quarantinedAt == now)
        #expect(legacy.actionURL == nil)

        // Legacy quarantine nested inside a persisted account (accounts.json written by an older build).
        let legacyAccountJSON = Data(
            #"{"id":"claude-legacy","provider":"claude","label":"legacy@example.test","health":"quarantined","quarantine":{"reasonCode":"validation_blocked","message":"SYNTHETIC legacy account","quarantinedAt":"2027-01-15T08:00:00Z"}}"#.utf8
        )
        let legacyAccount = try decoder.decode(AccountProfile.self, from: legacyAccountJSON)
        #expect(legacyAccount.quarantine?.reasonCode == .validationBlocked)
        #expect(legacyAccount.quarantine?.actionURL == nil)
        #expect(legacyAccount.isQuarantined(at: now))

        // A quarantined account carrying an actionURL round-trips through AccountProfile Codable.
        let actionAccount = AccountProfile(
            id: AccountID("claude-action"),
            provider: .claude,
            label: "action@example.test",
            health: .quarantined,
            quarantine: withAction
        )
        let decodedActionAccount = try decoder.decode(AccountProfile.self, from: encoder.encode(actionAccount))
        #expect(decodedActionAccount == actionAccount)
        #expect(decodedActionAccount.quarantine?.actionURL == verifyURL)
        #expect(decodedActionAccount.isQuarantined(at: now))
    }

    @Test("resolvedVerificationActionURL fills valueless Google authuser with percent-encoded email while preserving query items")
    func resolvedVerificationActionURLFillsValuelessGoogleAuthUser() throws {
        let rawURL = "https://accounts.google.com/v3/signin/continue?plt=synthetic-token-123&continue=https://developers.google.com/gemini-code-assist/auth/auth_success_gemini&sarp=1&scc=1&flowName=GlifWebSignIn&authuser"
        let resolved = try #require(
            resolvedVerificationActionURL(rawURL: rawURL, accountEmail: "  dev.user+1@example.com \n")
        )
        let components = try #require(URLComponents(url: resolved, resolvingAgainstBaseURL: false))
        let queryItems = try #require(components.queryItems)
        #expect(queryItems == [
            URLQueryItem(name: "plt", value: "synthetic-token-123"),
            URLQueryItem(name: "continue", value: "https://developers.google.com/gemini-code-assist/auth/auth_success_gemini"),
            URLQueryItem(name: "sarp", value: "1"),
            URLQueryItem(name: "scc", value: "1"),
            URLQueryItem(name: "flowName", value: "GlifWebSignIn"),
            URLQueryItem(name: "authuser", value: "dev.user+1@example.com"),
        ])
        let encodedQuery = try #require(components.percentEncodedQuery)
        #expect(encodedQuery.contains("authuser=dev.user%2B1%40example.com"))

        let quarantine = QuarantineInfo(
            reasonCode: .validationBlocked,
            quarantinedAt: Date(timeIntervalSince1970: 1_800_000_000),
            actionURL: rawURL
        )
        #expect(quarantine.resolvedActionURL(accountEmail: "dev.user+1@example.com") == resolved)
        #expect(quarantine.actionURL == rawURL)
    }

    @Test("resolvedVerificationActionURL fills empty Google authuser= in place")
    func resolvedVerificationActionURLFillsEmptyGoogleAuthUser() throws {
        let trailingEmpty = "https://accounts.google.com/v3/signin/continue?flowName=GlifWebSignIn&authuser="
        let resolvedTrailing = try #require(
            resolvedVerificationActionURL(rawURL: trailingEmpty, accountEmail: "member@example.com")
        )
        let trailingItems = try #require(
            URLComponents(url: resolvedTrailing, resolvingAgainstBaseURL: false)?.queryItems
        )
        #expect(trailingItems == [
            URLQueryItem(name: "flowName", value: "GlifWebSignIn"),
            URLQueryItem(name: "authuser", value: "member@example.com"),
        ])

        let middleCaseInsensitive = "https://accounts.google.com/v3/signin/continue?AuthUser=&flowName=GlifWebSignIn"
        let resolvedMiddle = try #require(
            resolvedVerificationActionURL(rawURL: middleCaseInsensitive, accountEmail: "member@example.com")
        )
        let middleItems = try #require(
            URLComponents(url: resolvedMiddle, resolvingAgainstBaseURL: false)?.queryItems
        )
        #expect(middleItems == [
            URLQueryItem(name: "authuser", value: "member@example.com"),
            URLQueryItem(name: "flowName", value: "GlifWebSignIn"),
        ])
    }

    @Test("resolvedVerificationActionURL appends authuser when Google URL omits it")
    func resolvedVerificationActionURLAppendsMissingGoogleAuthUser() throws {
        let withQuery = "https://accounts.google.com/v3/signin/continue?sarp=1&flowName=GlifWebSignIn"
        let resolvedWithQuery = try #require(
            resolvedVerificationActionURL(rawURL: withQuery, accountEmail: "member@example.com")
        )
        let withQueryItems = try #require(
            URLComponents(url: resolvedWithQuery, resolvingAgainstBaseURL: false)?.queryItems
        )
        #expect(withQueryItems == [
            URLQueryItem(name: "sarp", value: "1"),
            URLQueryItem(name: "flowName", value: "GlifWebSignIn"),
            URLQueryItem(name: "authuser", value: "member@example.com"),
        ])

        let withoutQuery = "https://accounts.google.com/v3/signin/continue"
        let resolvedWithoutQuery = try #require(
            resolvedVerificationActionURL(rawURL: withoutQuery, accountEmail: "member@example.com")
        )
        let withoutQueryItems = try #require(
            URLComponents(url: resolvedWithoutQuery, resolvingAgainstBaseURL: false)?.queryItems
        )
        #expect(withoutQueryItems == [
            URLQueryItem(name: "authuser", value: "member@example.com"),
        ])
    }

    @Test("resolvedVerificationActionURL preserves existing non-empty Google authuser value")
    func resolvedVerificationActionURLPreservesExistingAuthUser() throws {
        let numericAuthUser = "https://accounts.google.com/v3/signin/continue?flowName=GlifWebSignIn&authuser=2"
        let resolvedNumeric = try #require(
            resolvedVerificationActionURL(rawURL: numericAuthUser, accountEmail: "member@example.com")
        )
        #expect(resolvedNumeric.absoluteString == numericAuthUser)

        let emailAuthUser = "https://accounts.google.com/v3/signin/continue?flowName=GlifWebSignIn&authuser=other@example.com"
        let resolvedEmail = try #require(
            resolvedVerificationActionURL(rawURL: emailAuthUser, accountEmail: "member@example.com")
        )
        #expect(resolvedEmail.absoluteString == emailAuthUser)
    }

    @Test("resolvedVerificationActionURL leaves Google URL untouched when accountEmail is missing or blank")
    func resolvedVerificationActionURLIgnoresBlankEmail() throws {
        let rawURL = "https://accounts.google.com/v3/signin/continue?flowName=GlifWebSignIn&authuser"
        let withNilEmail = try #require(resolvedVerificationActionURL(rawURL: rawURL, accountEmail: nil))
        let withEmptyEmail = try #require(resolvedVerificationActionURL(rawURL: rawURL, accountEmail: ""))
        let withBlankEmail = try #require(resolvedVerificationActionURL(rawURL: rawURL, accountEmail: "   \t\n "))
        #expect(withNilEmail.absoluteString == rawURL)
        #expect(withEmptyEmail.absoluteString == rawURL)
        #expect(withBlankEmail.absoluteString == rawURL)
    }

    @Test("resolvedVerificationActionURL leaves non-Google or http URLs unchanged and rejects invalid schemes")
    func resolvedVerificationActionURLHostAndSchemeBoundaries() throws {
        let anthropicURL = "https://console.anthropic.com/settings/organization/verify?authuser="
        let resolvedAnthropic = try #require(
            resolvedVerificationActionURL(rawURL: anthropicURL, accountEmail: "member@example.com")
        )
        #expect(resolvedAnthropic.absoluteString == anthropicURL)

        let chatgptURL = "https://chatgpt.com/auth/verify"
        let resolvedChatGPT = try #require(
            resolvedVerificationActionURL(rawURL: chatgptURL, accountEmail: "member@example.com")
        )
        #expect(resolvedChatGPT.absoluteString == chatgptURL)

        let subdomainURL = "https://sub.accounts.google.com/v3/signin/continue?authuser="
        let resolvedSubdomain = try #require(
            resolvedVerificationActionURL(rawURL: subdomainURL, accountEmail: "member@example.com")
        )
        #expect(resolvedSubdomain.absoluteString == subdomainURL)

        let insecureGoogleURL = "http://accounts.google.com/v3/signin/continue?authuser="
        let resolvedInsecure = try #require(
            resolvedVerificationActionURL(rawURL: insecureGoogleURL, accountEmail: "member@example.com")
        )
        #expect(resolvedInsecure.absoluteString == insecureGoogleURL)

        #expect(resolvedVerificationActionURL(rawURL: "javascript:alert(1)", accountEmail: "member@example.com") == nil)
        #expect(resolvedVerificationActionURL(rawURL: "file:///tmp/verify.html", accountEmail: "member@example.com") == nil)
        #expect(resolvedVerificationActionURL(rawURL: "mailto:member@example.com", accountEmail: "member@example.com") == nil)
        #expect(resolvedVerificationActionURL(rawURL: "https://", accountEmail: "member@example.com") == nil)
        #expect(resolvedVerificationActionURL(rawURL: "   ", accountEmail: "member@example.com") == nil)
        #expect(resolvedVerificationActionURL(rawURL: nil, accountEmail: "member@example.com") == nil)
    }
}

@Suite("AutoSwitchEvaluator")
struct AutoSwitchEvaluatorTests {
    private let evaluator = AutoSwitchEvaluator()
    private let now = Date(timeIntervalSince1970: 1_800_000_000)

    private func makeAccount(
        _ id: String,
        provider: ProviderID = .claude,
        isEnabled: Bool = true,
        quarantinedUntil: Date? = nil
    ) -> AccountProfile {
        AccountProfile(
            id: AccountID(id),
            provider: provider,
            label: id,
            isEnabled: isEnabled,
            quarantinedUntil: quarantinedUntil
        )
    }

    private func makeSnapshot(
        _ id: String,
        provider: ProviderID = .claude,
        utilization: Double,
        resetsAt: Date? = nil
    ) -> QuotaSnapshot {
        QuotaSnapshot(
            accountID: AccountID(id),
            provider: provider,
            fetchedAt: now,
            primaryWindow: QuotaWindow(utilization: utilization, resetsAt: resetsAt)
        )
    }

    @Test("Stays when active account remaining quota is above trigger threshold")
    func staysAboveThreshold() {
        let active = makeAccount("primary")
        let backup = makeAccount("backup")
        let snapshots = [
            active.id: makeSnapshot("primary", utilization: 0.70), // 30% remaining
            backup.id: makeSnapshot("backup", utilization: 0.10),  // 90% remaining
        ]
        let policy = AutoSwitchPolicy(
            triggerRemainingFraction: 0.15,
            hysteresisFraction: 0.10,
            cooldownSeconds: 300
        )

        let outcome = evaluator.evaluate(
            provider: .claude,
            activeAccountID: active.id,
            accounts: [active, backup],
            snapshots: snapshots,
            policy: policy,
            now: now
        )

        #expect(outcome == .stay(reason: .aboveThreshold))
    }

    @Test("Stays during cooldown window and switches once cooldown expires")
    func respectsCooldownPeriod() {
        let active = makeAccount("primary")
        let backup = makeAccount("backup")
        let snapshots = [
            active.id: makeSnapshot("primary", utilization: 0.90), // 10% remaining
            backup.id: makeSnapshot("backup", utilization: 0.10),  // 90% remaining
        ]
        let policy = AutoSwitchPolicy(
            triggerRemainingFraction: 0.15,
            hysteresisFraction: 0.10,
            cooldownSeconds: 300
        )

        let withinCooldown = evaluator.evaluate(
            provider: .claude,
            activeAccountID: active.id,
            accounts: [active, backup],
            snapshots: snapshots,
            policy: policy,
            lastSwitchAt: now.addingTimeInterval(-120),
            now: now
        )
        #expect(withinCooldown == .stay(reason: .inCooldown))

        let afterCooldown = evaluator.evaluate(
            provider: .claude,
            activeAccountID: active.id,
            accounts: [active, backup],
            snapshots: snapshots,
            policy: policy,
            lastSwitchAt: now.addingTimeInterval(-300),
            now: now
        )
        #expect(afterCooldown == .switchAccount(from: active.id, to: backup.id, reason: .quotaThreshold))
    }

    @Test("Enforces hysteresis margin and picks highest headroom candidate when satisfied")
    func enforcesHysteresisAndPicksHighestHeadroom() {
        let active = makeAccount("active")
        let slightBetter = makeAccount("slight")
        let midHeadroom = makeAccount("mid")
        let maxHeadroom = makeAccount("max")
        let policy = AutoSwitchPolicy(
            triggerRemainingFraction: 0.15,
            hysteresisFraction: 0.10,
            cooldownSeconds: 300
        )

        let insufficientSnapshots = [
            active.id: makeSnapshot("active", utilization: 0.85),       // 15% remaining (at threshold)
            slightBetter.id: makeSnapshot("slight", utilization: 0.78), // 22% remaining (+7% < 10%)
        ]
        let insufficientOutcome = evaluator.evaluate(
            provider: .claude,
            activeAccountID: active.id,
            accounts: [active, slightBetter],
            snapshots: insufficientSnapshots,
            policy: policy,
            now: now
        )
        #expect(insufficientOutcome == .stay(reason: .insufficientHysteresis))

        let richSnapshots = [
            active.id: makeSnapshot("active", utilization: 0.85),       // 15% remaining
            slightBetter.id: makeSnapshot("slight", utilization: 0.78), // 22% remaining
            midHeadroom.id: makeSnapshot("mid", utilization: 0.45),     // 55% remaining
            maxHeadroom.id: makeSnapshot("max", utilization: 0.15),     // 85% remaining
        ]
        let switchOutcome = evaluator.evaluate(
            provider: .claude,
            activeAccountID: active.id,
            accounts: [active, slightBetter, midHeadroom, maxHeadroom],
            snapshots: richSnapshots,
            policy: policy,
            now: now
        )
        #expect(switchOutcome == .switchAccount(from: active.id, to: maxHeadroom.id, reason: .quotaThreshold))
    }

    @Test("Skips disabled and actively quarantined candidates")
    func skipsDisabledAndQuarantinedCandidates() {
        let active = makeAccount("active")
        let disabled = makeAccount("disabled", isEnabled: false)
        let quarantined = makeAccount("quarantined", quarantinedUntil: now.addingTimeInterval(600))
        let recovered = makeAccount("recovered", quarantinedUntil: now.addingTimeInterval(-10))
        let otherProvider = makeAccount("other-provider", provider: .codex)

        let snapshots = [
            active.id: makeSnapshot("active", utilization: 0.95),                         // 5% remaining
            disabled.id: makeSnapshot("disabled", utilization: 0.0),                      // 100% remaining (disabled)
            quarantined.id: makeSnapshot("quarantined", utilization: 0.05),               // 95% remaining (quarantined)
            recovered.id: makeSnapshot("recovered", utilization: 0.40),                   // 60% remaining (eligible)
            otherProvider.id: makeSnapshot("other-provider", provider: .codex, utilization: 0.0),
        ]
        let policy = AutoSwitchPolicy(
            triggerRemainingFraction: 0.15,
            hysteresisFraction: 0.10,
            cooldownSeconds: 300
        )

        let outcome = evaluator.evaluate(
            provider: .claude,
            activeAccountID: active.id,
            accounts: [active, disabled, quarantined, recovered, otherProvider],
            snapshots: snapshots,
            policy: policy,
            now: now
        )
        #expect(outcome == .switchAccount(from: active.id, to: recovered.id, reason: .quotaThreshold))

        let noneEligibleOutcome = evaluator.evaluate(
            provider: .claude,
            activeAccountID: active.id,
            accounts: [active, disabled, quarantined, otherProvider],
            snapshots: snapshots,
            policy: policy,
            now: now
        )
        #expect(noneEligibleOutcome == .stay(reason: .noEligibleCandidate))
    }

    @Test("Stays when auto-switch policy is disabled")
    func staysWhenPolicyDisabled() {
        let active = makeAccount("active")
        let backup = makeAccount("backup")
        let snapshots = [
            active.id: makeSnapshot("active", utilization: 1.0),
            backup.id: makeSnapshot("backup", utilization: 0.0),
        ]
        let policy = AutoSwitchPolicy(isEnabled: false)

        let outcome = evaluator.evaluate(
            provider: .claude,
            activeAccountID: active.id,
            accounts: [active, backup],
            snapshots: snapshots,
            policy: policy,
            now: now
        )
        #expect(outcome == .stay(reason: .policyDisabled))
    }
}

@Suite("StateDocument switch notifications and split-brain auto-pause")
struct StateDocumentSwitchNotificationAndSplitBrainPauseTests {
    private let now = Date(timeIntervalSince1970: 1_800_000_000)

    private func makeSandboxRoot() throws -> URL {
        let root = FileManager.default.temporaryDirectory
            .appendingPathComponent("turna-state-document-tests-\(UUID().uuidString.lowercased())", isDirectory: true)
        try FileManager.default.createDirectory(at: root, withIntermediateDirectories: true)
        return root
    }

    @Test("StateDocument round-trips enableSwitchNotifications and splitBrainAutoPausedProviders through Codable and TurnaStateStore")
    func roundTripsSwitchNotificationsAndSplitBrainPause() async throws {
        let encoder = JSONEncoder()
        encoder.dateEncodingStrategy = .iso8601
        let decoder = JSONDecoder()
        decoder.dateDecodingStrategy = .iso8601

        // Defaults for a freshly created document.
        let defaults = StateDocument(updatedAt: now)
        #expect(defaults.enableSwitchNotifications == false)
        #expect(defaults.splitBrainAutoPausedProviders.isEmpty)

        // Both fields populated alongside existing state.
        let enabled = StateDocument(
            activeAccountIDs: [.claude: AccountID("claude-a"), .codex: AccountID("codex-b")],
            hasDismissedImportWizard: true,
            updatedAt: now,
            enableSwitchNotifications: true,
            splitBrainAutoPausedProviders: [.claude, .codex, .antigravity]
        )
        let decoded = try decoder.decode(StateDocument.self, from: encoder.encode(enabled))
        #expect(decoded == enabled)
        #expect(decoded.enableSwitchNotifications)
        #expect(decoded.splitBrainAutoPausedProviders == [.claude, .codex, .antigravity])
        #expect(decoded.activeAccountIDs == [.claude: AccountID("claude-a"), .codex: AccountID("codex-b")])
        #expect(decoded.hasDismissedImportWizard)

        // Wire format: plain JSON keys carrying raw provider identifiers.
        let wireObject = try #require(JSONSerialization.jsonObject(with: encoder.encode(enabled)) as? [String: Any])
        #expect(wireObject["enableSwitchNotifications"] as? Bool == true)
        let wireProviders = try #require(wireObject["splitBrainAutoPausedProviders"] as? [String])
        #expect(Set(wireProviders) == ["claude", "codex", "antigravity"])

        // Each flag is independent of the other.
        let notificationsOnly = StateDocument(updatedAt: now, enableSwitchNotifications: true)
        #expect(notificationsOnly.enableSwitchNotifications && notificationsOnly.splitBrainAutoPausedProviders.isEmpty)
        let pausedOnly = StateDocument(updatedAt: now, splitBrainAutoPausedProviders: [.antigravity])
        #expect(pausedOnly.enableSwitchNotifications == false && pausedOnly.splitBrainAutoPausedProviders == [.antigravity])
        let decodedPausedOnly = try decoder.decode(StateDocument.self, from: encoder.encode(pausedOnly))
        #expect(decodedPausedOnly == pausedOnly)

        // Production persistence path (TurnaStateStore encoder/decoder + atomic state.json).
        let root = try makeSandboxRoot()
        defer { try? FileManager.default.removeItem(at: root) }
        let store = TurnaStateStore(paths: TurnaPaths.sandbox(rootDirectory: root))
        try await store.saveState(enabled)
        let reloaded = try await store.loadState()
        #expect(reloaded == enabled)
        #expect(reloaded.enableSwitchNotifications)
        #expect(reloaded.splitBrainAutoPausedProviders == [.claude, .codex, .antigravity])

        let cleared = try await store.updateState(now: now.addingTimeInterval(60)) { document in
            document.enableSwitchNotifications = false
            document.splitBrainAutoPausedProviders = []
        }
        #expect(cleared.enableSwitchNotifications == false && cleared.splitBrainAutoPausedProviders.isEmpty)
        let reloadedAfterClear = try await store.loadState()
        #expect(reloadedAfterClear.enableSwitchNotifications == false && reloadedAfterClear.splitBrainAutoPausedProviders.isEmpty)

        let repopulated = try await store.updateState(now: now.addingTimeInterval(120)) { document in
            document.enableSwitchNotifications = true
            document.splitBrainAutoPausedProviders = [.codex]
        }
        #expect(repopulated.enableSwitchNotifications && repopulated.splitBrainAutoPausedProviders == [.codex])
        #expect(try await store.loadState() == repopulated)
    }

    @Test("Legacy StateDocument JSON lacking the new keys decodes with notifications disabled and no auto-paused providers")
    func legacyStateDocumentDefaultsToDisabledAndEmpty() async throws {
        let decoder = JSONDecoder()
        decoder.dateDecodingStrategy = .iso8601

        // Payload written by a pre-Wave-1 build: no enableSwitchNotifications / splitBrainAutoPausedProviders keys at all.
        let legacyJSON = #"{"schemaVersion":1,"activeAccountIDs":{"claude":"claude-legacy"},"globalAutoSwitchEnabled":true,"showMenuBarPercentage":false,"hasDismissedImportWizard":true,"updatedAt":"2027-01-15T08:00:00Z"}"#
        let legacy = try decoder.decode(StateDocument.self, from: Data(legacyJSON.utf8))
        #expect(legacy.enableSwitchNotifications == false)
        #expect(legacy.splitBrainAutoPausedProviders.isEmpty)
        // Untouched legacy fields still decode as before, and obsolete globalAutoSwitchEnabled is ignored.
        #expect(legacy.schemaVersion == StateDocument.currentSchemaVersion)
        #expect(legacy.activeAccountIDs == [.claude: AccountID("claude-legacy")])
        #expect(legacy.menuBarWindowMode == .off)
        #expect(legacy.hasDismissedImportWizard)
        #expect(legacy.updatedAt == now)

        let legacyDisabledJSON = #"{"schemaVersion":1,"activeAccountIDs":{"claude":"claude-legacy"},"globalAutoSwitchEnabled":false,"showMenuBarPercentage":false,"hasDismissedImportWizard":true,"updatedAt":"2027-01-15T08:00:00Z"}"#
        let legacyDisabled = try decoder.decode(StateDocument.self, from: Data(legacyDisabledJSON.utf8))
        #expect(legacyDisabled == legacy)

        // Empty object.
        let empty = try decoder.decode(StateDocument.self, from: Data("{}".utf8))
        #expect(empty.enableSwitchNotifications == false && empty.splitBrainAutoPausedProviders.isEmpty)

        // One-sided payloads: the missing key keeps its default while the present key is honoured.
        let notificationsOnly = try decoder.decode(StateDocument.self, from: Data(#"{"enableSwitchNotifications":true}"#.utf8))
        #expect(notificationsOnly.enableSwitchNotifications && notificationsOnly.splitBrainAutoPausedProviders.isEmpty)
        let pausedOnly = try decoder.decode(StateDocument.self, from: Data(#"{"splitBrainAutoPausedProviders":["codex","antigravity"]}"#.utf8))
        #expect(pausedOnly.enableSwitchNotifications == false && pausedOnly.splitBrainAutoPausedProviders == [.codex, .antigravity])

        // Also decodable with the default (numeric reference-date) JSONDecoder strategy.
        let numeric = try JSONDecoder().decode(
            StateDocument.self,
            from: Data(#"{"enableSwitchNotifications":true,"splitBrainAutoPausedProviders":["claude"],"updatedAt":601800000.0}"#.utf8)
        )
        #expect(numeric.enableSwitchNotifications && numeric.splitBrainAutoPausedProviders == [.claude])

        // Production load path: TurnaStateStore.loadState() over a legacy state.json written by an older build.
        let root = try makeSandboxRoot()
        defer { try? FileManager.default.removeItem(at: root) }
        let paths = TurnaPaths.sandbox(rootDirectory: root)
        let store = TurnaStateStore(paths: paths)
        let missingState = try await store.loadState()
        #expect(missingState.enableSwitchNotifications == false && missingState.splitBrainAutoPausedProviders.isEmpty)

        try FileManager.default.createDirectory(at: paths.stateFileURL.deletingLastPathComponent(), withIntermediateDirectories: true)
        try Data(legacyJSON.utf8).write(to: paths.stateFileURL)
        let loadedLegacy = try await store.loadState()
        #expect(loadedLegacy.enableSwitchNotifications == false)
        #expect(loadedLegacy.splitBrainAutoPausedProviders.isEmpty)
        #expect(loadedLegacy.activeAccountIDs == [.claude: AccountID("claude-legacy")])

        // Saving after a legacy load writes both keys explicitly and drops obsolete globalAutoSwitchEnabled.
        let migrated = try await store.updateState(now: now) { document in
            document.enableSwitchNotifications = true
        }
        let savedObject = try #require(JSONSerialization.jsonObject(with: Data(contentsOf: paths.stateFileURL)) as? [String: Any])
        #expect(savedObject["enableSwitchNotifications"] as? Bool == true)
        #expect((savedObject["splitBrainAutoPausedProviders"] as? [String])?.isEmpty == true)
        #expect(savedObject["globalAutoSwitchEnabled"] == nil)
        #expect(migrated.enableSwitchNotifications && migrated.splitBrainAutoPausedProviders.isEmpty)
    }
}

@Suite("StateDocument menu bar providers")
struct StateDocumentMenuBarProvidersTests {
    @Test("Legacy JSON without menuBarProviders decodes as nil while preserving menuBarProvider")
    func legacyJSONWithoutMenuBarProvidersDecodesNil() throws {
        let decoder = JSONDecoder()

        let legacy = try decoder.decode(
            StateDocument.self,
            from: Data(#"{"showMenuBarPercentage":true,"menuBarWindowMode":"7d","menuBarProvider":"codex"}"#.utf8)
        )
        #expect(legacy.menuBarProviders == nil)
        #expect(legacy.menuBarProvider == .codex)
        #expect(legacy.menuBarWindowMode == .weekly)

        let minimalLegacy = try decoder.decode(
            StateDocument.self,
            from: Data(#"{"menuBarProvider":"antigravity"}"#.utf8)
        )
        #expect(minimalLegacy.menuBarProviders == nil)
        #expect(minimalLegacy.menuBarProvider == .antigravity)

        let emptyLegacy = try decoder.decode(StateDocument.self, from: Data("{}".utf8))
        #expect(emptyLegacy.menuBarProviders == nil)
        #expect(emptyLegacy.menuBarProvider == nil)
    }

    @Test("Multi-provider StateDocument round-trips preserving canonical ProviderID.allCases order")
    func multiProviderRoundTripPreservesCanonicalOrder() throws {
        let encoder = JSONEncoder()
        let decoder = JSONDecoder()
        #expect(ProviderID.allCases == [.claude, .codex, .antigravity])

        for providers in [[ProviderID.claude, .codex], [ProviderID.claude, .codex, .antigravity]] {
            let document = StateDocument(menuBarProviders: providers)
            let encoded = try encoder.encode(document)

            let wireObject = try #require(JSONSerialization.jsonObject(with: encoded) as? [String: Any])
            let wireProviders = try #require(wireObject["menuBarProviders"] as? [String])
            #expect(wireProviders == providers.map(\.rawValue))

            let decoded = try decoder.decode(StateDocument.self, from: encoded)
            #expect(decoded.menuBarProviders == providers)
            #expect(decoded.menuBarProviders == ProviderID.allCases.filter { providers.contains($0) })
        }
    }

    @Test("Duplicates and non-canonical order normalize to canonical order on decode and init")
    func duplicatesAndNonCanonicalOrderNormalize() throws {
        let encoder = JSONEncoder()
        let decoder = JSONDecoder()

        let decoded = try decoder.decode(
            StateDocument.self,
            from: Data(#"{"menuBarProviders":["antigravity","claude","claude"]}"#.utf8)
        )
        #expect(decoded.menuBarProviders == [.claude, .antigravity])

        let initialized = StateDocument(menuBarProviders: [.antigravity, .claude, .claude])
        #expect(initialized.menuBarProviders == [.claude, .antigravity])

        let decodedThree = try decoder.decode(
            StateDocument.self,
            from: Data(#"{"menuBarProviders":["antigravity","codex","claude","codex"]}"#.utf8)
        )
        #expect(decodedThree.menuBarProviders == [.claude, .codex, .antigravity])

        let initializedThree = StateDocument(menuBarProviders: [.antigravity, .codex, .claude, .codex])
        #expect(initializedThree.menuBarProviders == [.claude, .codex, .antigravity])

        let reencodedObject = try #require(JSONSerialization.jsonObject(with: encoder.encode(initialized)) as? [String: Any])
        #expect(reencodedObject["menuBarProviders"] as? [String] == ["claude", "antigravity"])
        let redecoded = try decoder.decode(StateDocument.self, from: encoder.encode(initialized))
        #expect(redecoded.menuBarProviders == [.claude, .antigravity])
    }

    @Test("Empty arrays normalize to nil while explicit single-provider selections are preserved")
    func emptyAndSingleProviderNormalization() throws {
        let decoder = JSONDecoder()

        let emptyDecoded = try decoder.decode(
            StateDocument.self,
            from: Data(#"{"menuBarProviders":[]}"#.utf8)
        )
        #expect(emptyDecoded.menuBarProviders == nil)
        #expect(emptyDecoded.menuBarProvider == nil)

        let emptyInitialized = StateDocument(menuBarProviders: [])
        #expect(emptyInitialized.menuBarProviders == nil)
        #expect(emptyInitialized.menuBarProvider == nil)

        let singleDecoded = try decoder.decode(
            StateDocument.self,
            from: Data(#"{"menuBarProviders":["codex"]}"#.utf8)
        )
        #expect(singleDecoded.menuBarProviders == [.codex])
        #expect(singleDecoded.menuBarProvider == nil)

        let singleInitialized = StateDocument(menuBarProviders: [.codex])
        #expect(singleInitialized.menuBarProviders == [.codex])
        #expect(singleInitialized.menuBarProvider == nil)

        let duplicateSingleDecoded = try decoder.decode(
            StateDocument.self,
            from: Data(#"{"menuBarProviders":["codex","codex"]}"#.utf8)
        )
        #expect(duplicateSingleDecoded.menuBarProviders == [.codex])

        let explicitDecoded = try decoder.decode(
            StateDocument.self,
            from: Data(#"{"menuBarProvider":"claude","menuBarProviders":["codex"]}"#.utf8)
        )
        #expect(explicitDecoded.menuBarProviders == [.codex])
        #expect(explicitDecoded.menuBarProvider == .claude)

        let explicitMultiDecoded = try decoder.decode(
            StateDocument.self,
            from: Data(#"{"menuBarProvider":"claude","menuBarProviders":["antigravity","codex"]}"#.utf8)
        )
        #expect(explicitMultiDecoded.menuBarProviders == [.codex, .antigravity])
        #expect(explicitMultiDecoded.menuBarProvider == .claude)
    }

    @Test("normalizedMenuBarProviders handles nil, empty, single, duplicates, and multi-provider input")
    func normalizedMenuBarProvidersDirectChecks() {
        #expect(StateDocument.normalizedMenuBarProviders(nil) == nil)
        #expect(StateDocument.normalizedMenuBarProviders([]) == nil)
        #expect(StateDocument.normalizedMenuBarProviders([.claude]) == [.claude])
        #expect(StateDocument.normalizedMenuBarProviders([.codex]) == [.codex])
        #expect(StateDocument.normalizedMenuBarProviders([.antigravity]) == [.antigravity])
        #expect(StateDocument.normalizedMenuBarProviders([.codex, .codex]) == [.codex])

        #expect(
            StateDocument.normalizedMenuBarProviders([.antigravity, .claude, .claude])
                == [.claude, .antigravity]
        )
        #expect(
            StateDocument.normalizedMenuBarProviders([.codex, .antigravity, .codex])
                == [.codex, .antigravity]
        )
        #expect(
            StateDocument.normalizedMenuBarProviders([.antigravity, .claude])
                == [.claude, .antigravity]
        )
        #expect(
            StateDocument.normalizedMenuBarProviders([.codex, .claude])
                == [.claude, .codex]
        )
        #expect(
            StateDocument.normalizedMenuBarProviders([.antigravity, .codex, .claude])
                == [.claude, .codex, .antigravity]
        )
        #expect(
            StateDocument.normalizedMenuBarProviders([.claude, .codex, .antigravity, .codex])
                == [.claude, .codex, .antigravity]
        )
        #expect(
            StateDocument.normalizedMenuBarProviders([.claude, .codex])
                == [.claude, .codex]
        )
    }

    @Test("TurnaStateStore persists explicit single-provider and multi-provider menu bar selections")
    func stateStorePersistsMultiProviderSelection() async throws {
        let root = FileManager.default.temporaryDirectory
            .appendingPathComponent("turna-menubar-providers-tests-\(UUID().uuidString.lowercased())", isDirectory: true)
        try FileManager.default.createDirectory(at: root, withIntermediateDirectories: true)
        defer { try? FileManager.default.removeItem(at: root) }

        let store = TurnaStateStore(paths: TurnaPaths.sandbox(rootDirectory: root))
        let multiDoc = StateDocument(menuBarProviders: [.claude, .codex, .antigravity])
        try await store.saveState(multiDoc)
        let reloadedMulti = try await store.loadState()
        #expect(reloadedMulti.menuBarProviders == [.claude, .codex, .antigravity])

        let singleDoc = StateDocument(menuBarProviders: [.codex])
        try await store.saveState(singleDoc)
        let reloadedSingle = try await store.loadState()
        #expect(reloadedSingle.menuBarProviders == [.codex])
    }
}
