import Foundation

public enum TurnaStateStoreError: Error, LocalizedError, Equatable, Sendable {
    case plaintextSecretDetected
    case invalidUTF8Encoding

    public var errorDescription: String? {
        switch self {
        case .plaintextSecretDetected:
            return "Refusing to persist JSON state containing a plaintext token or secret."
        case .invalidUTF8Encoding:
            return "Encoded JSON document could not be represented as UTF-8."
        }
    }
}

public struct AccountsDocument: Codable, Equatable, Sendable {
    public static let currentSchemaVersion = 1

    public var schemaVersion: Int
    public var accounts: [AccountProfile]
    public var updatedAt: Date

    public init(
        schemaVersion: Int = Self.currentSchemaVersion,
        accounts: [AccountProfile] = [],
        updatedAt: Date = Date(timeIntervalSince1970: 0)
    ) {
        self.schemaVersion = schemaVersion
        self.accounts = accounts
        self.updatedAt = updatedAt
    }

    private enum CodingKeys: String, CodingKey {
        case schemaVersion
        case accounts
        case updatedAt
    }

    public init(from decoder: Decoder) throws {
        let container = try decoder.container(keyedBy: CodingKeys.self)
        self.schemaVersion = try container.decodeIfPresent(Int.self, forKey: .schemaVersion) ?? Self.currentSchemaVersion
        self.accounts = try container.decodeIfPresent([AccountProfile].self, forKey: .accounts) ?? []
        self.updatedAt = try container.decodeIfPresent(Date.self, forKey: .updatedAt) ?? Date(timeIntervalSince1970: 0)
    }
}

public struct StateDocument: Codable, Equatable, Sendable {
    public static let currentSchemaVersion = 1
    public static let currentLegacyRepairVersion = 1
    public static let currentKeychainPartitionRepairVersion = 1

    public var schemaVersion: Int
    public var activeAccountIDs: [ProviderID: AccountID]
    public var snapshots: [AccountID: QuotaSnapshot]
    public var policies: [ProviderID: AutoSwitchPolicy]
    public var showMenuBarPercentage: Bool
    public var menuBarWindowMode: MenuBarWindowMode
    public var menuBarProvider: ProviderID?
    public var menuBarProviders: [ProviderID]?
    public var codexAppRestartStrategy: CodexAppRestartStrategy
    public var enableClaudeHaikuProbe: Bool
    public var autoConsumeCodexResetCredits: Bool
    public var consumedResetCreditKeys: [String]
    public var lastSwitchTimestamps: [ProviderID: Date]
    public var noReturnRecords: [AccountID: NoReturnRecord]
    public var liveFileFingerprints: [ProviderID: [String: FileFingerprint]]
    public var hasDismissedImportWizard: Bool
    public var enableSwitchNotifications: Bool
    public var splitBrainAutoPausedProviders: Set<ProviderID>
    public var updatedAt: Date
    public var legacyRepairVersion: Int
    public var keychainPartitionRepairVersion: Int

    public init(
        schemaVersion: Int = Self.currentSchemaVersion,
        activeAccountIDs: [ProviderID: AccountID] = [:],
        snapshots: [AccountID: QuotaSnapshot] = [:],
        policies: [ProviderID: AutoSwitchPolicy] = [:],
        showMenuBarPercentage: Bool = true,
        codexAppRestartStrategy: CodexAppRestartStrategy = .notifyOnly,
        enableClaudeHaikuProbe: Bool = false,
        autoConsumeCodexResetCredits: Bool = false,
        consumedResetCreditKeys: [String] = [],
        lastSwitchTimestamps: [ProviderID: Date] = [:],
        noReturnRecords: [AccountID: NoReturnRecord] = [:],
        liveFileFingerprints: [ProviderID: [String: FileFingerprint]] = [:],
        hasDismissedImportWizard: Bool = false,
        updatedAt: Date = Date(timeIntervalSince1970: 0),
        legacyRepairVersion: Int = 0,
        keychainPartitionRepairVersion: Int = 0,
        menuBarWindowMode: MenuBarWindowMode? = nil,
        menuBarProvider: ProviderID? = nil,
        enableSwitchNotifications: Bool = false,
        splitBrainAutoPausedProviders: Set<ProviderID> = [],
        menuBarProviders: [ProviderID]? = nil
    ) {
        let resolvedMode = menuBarWindowMode ?? (showMenuBarPercentage ? .fiveHour : .off)
        let orderedMenuBarProviders = Self.orderedUniqueProviders(menuBarProviders)
        self.schemaVersion = schemaVersion
        self.activeAccountIDs = activeAccountIDs
        self.snapshots = snapshots
        self.policies = policies
        self.showMenuBarPercentage = resolvedMode != .off
        self.menuBarWindowMode = resolvedMode
        if orderedMenuBarProviders.count >= 2 {
            self.menuBarProvider = menuBarProvider
            self.menuBarProviders = orderedMenuBarProviders
        } else if orderedMenuBarProviders.count == 1 {
            self.menuBarProvider = menuBarProvider ?? orderedMenuBarProviders[0]
            self.menuBarProviders = nil
        } else {
            self.menuBarProvider = menuBarProvider
            self.menuBarProviders = nil
        }
        self.codexAppRestartStrategy = codexAppRestartStrategy
        self.enableClaudeHaikuProbe = enableClaudeHaikuProbe
        self.autoConsumeCodexResetCredits = autoConsumeCodexResetCredits
        self.consumedResetCreditKeys = consumedResetCreditKeys
        self.lastSwitchTimestamps = lastSwitchTimestamps
        self.noReturnRecords = noReturnRecords
        self.liveFileFingerprints = liveFileFingerprints
        self.hasDismissedImportWizard = hasDismissedImportWizard
        self.enableSwitchNotifications = enableSwitchNotifications
        self.splitBrainAutoPausedProviders = splitBrainAutoPausedProviders
        self.updatedAt = updatedAt
        self.legacyRepairVersion = legacyRepairVersion
        self.keychainPartitionRepairVersion = keychainPartitionRepairVersion
    }

    public static func normalizedMenuBarProviders(_ providers: [ProviderID]?) -> [ProviderID]? {
        let ordered = orderedUniqueProviders(providers)
        return ordered.count >= 2 ? ordered : nil
    }

    private static func orderedUniqueProviders(_ providers: [ProviderID]?) -> [ProviderID] {
        guard let providers, !providers.isEmpty else { return [] }
        let selected = Set(providers)
        return ProviderID.allCases.filter { selected.contains($0) }
    }

    private enum CodingKeys: String, CodingKey {
        case schemaVersion
        case activeAccountIDs
        case snapshots
        case policies
        case showMenuBarPercentage
        case menuBarWindowMode
        case menuBarProvider
        case menuBarProviders
        case codexAppRestartStrategy
        case enableClaudeHaikuProbe
        case autoConsumeCodexResetCredits
        case consumedResetCreditKeys
        case lastSwitchTimestamps
        case noReturnRecords
        case liveFileFingerprints
        case hasDismissedImportWizard
        case enableSwitchNotifications
        case splitBrainAutoPausedProviders
        case updatedAt
        case legacyRepairVersion
        case keychainPartitionRepairVersion
    }

    public init(from decoder: Decoder) throws {
        let container = try decoder.container(keyedBy: CodingKeys.self)
        self.schemaVersion = try container.decodeIfPresent(Int.self, forKey: .schemaVersion) ?? Self.currentSchemaVersion
        self.activeAccountIDs = try container.decodeIfPresent([ProviderID: AccountID].self, forKey: .activeAccountIDs) ?? [:]
        self.snapshots = try container.decodeIfPresent([AccountID: QuotaSnapshot].self, forKey: .snapshots) ?? [:]
        self.policies = try container.decodeIfPresent([ProviderID: AutoSwitchPolicy].self, forKey: .policies) ?? [:]
        let decodedShowMenuBarPercentage = try container.decodeIfPresent(Bool.self, forKey: .showMenuBarPercentage) ?? true
        self.showMenuBarPercentage = decodedShowMenuBarPercentage
        self.menuBarWindowMode = try container.decodeIfPresent(MenuBarWindowMode.self, forKey: .menuBarWindowMode)
            ?? (decodedShowMenuBarPercentage ? .fiveHour : .off)
        let decodedMenuBarProvider = try container.decodeIfPresent(ProviderID.self, forKey: .menuBarProvider)
        let decodedMenuBarProviders = try container.decodeIfPresent([ProviderID].self, forKey: .menuBarProviders)
        let orderedMenuBarProviders = Self.orderedUniqueProviders(decodedMenuBarProviders)
        if orderedMenuBarProviders.count >= 2 {
            self.menuBarProvider = decodedMenuBarProvider
            self.menuBarProviders = orderedMenuBarProviders
        } else if orderedMenuBarProviders.count == 1 {
            self.menuBarProvider = decodedMenuBarProvider ?? orderedMenuBarProviders[0]
            self.menuBarProviders = nil
        } else {
            self.menuBarProvider = decodedMenuBarProvider
            self.menuBarProviders = nil
        }
        self.codexAppRestartStrategy = try container.decodeIfPresent(CodexAppRestartStrategy.self, forKey: .codexAppRestartStrategy) ?? .notifyOnly
        self.enableClaudeHaikuProbe = try container.decodeIfPresent(Bool.self, forKey: .enableClaudeHaikuProbe) ?? false
        self.autoConsumeCodexResetCredits = try container.decodeIfPresent(Bool.self, forKey: .autoConsumeCodexResetCredits) ?? false
        self.consumedResetCreditKeys = try container.decodeIfPresent([String].self, forKey: .consumedResetCreditKeys) ?? []
        self.lastSwitchTimestamps = try container.decodeIfPresent([ProviderID: Date].self, forKey: .lastSwitchTimestamps) ?? [:]
        self.noReturnRecords = try container.decodeIfPresent([AccountID: NoReturnRecord].self, forKey: .noReturnRecords) ?? [:]
        self.liveFileFingerprints = try container.decodeIfPresent([ProviderID: [String: FileFingerprint]].self, forKey: .liveFileFingerprints) ?? [:]
        self.hasDismissedImportWizard = try container.decodeIfPresent(Bool.self, forKey: .hasDismissedImportWizard) ?? false
        self.enableSwitchNotifications = try container.decodeIfPresent(Bool.self, forKey: .enableSwitchNotifications) ?? false
        self.splitBrainAutoPausedProviders = try container.decodeIfPresent(Set<ProviderID>.self, forKey: .splitBrainAutoPausedProviders) ?? []
        self.updatedAt = try container.decodeIfPresent(Date.self, forKey: .updatedAt) ?? Date(timeIntervalSince1970: 0)
        self.legacyRepairVersion = try container.decodeIfPresent(Int.self, forKey: .legacyRepairVersion) ?? 0
        self.keychainPartitionRepairVersion = try container.decodeIfPresent(Int.self, forKey: .keychainPartitionRepairVersion) ?? 0
    }
}

public actor TurnaStateStore {
    public let paths: TurnaPaths

    private let fileStore: AtomicFileStore
    private let encoder: JSONEncoder
    private let decoder: JSONDecoder

    public init(
        paths: TurnaPaths = .live(),
        fileStore: AtomicFileStore = AtomicFileStore()
    ) {
        self.paths = paths
        self.fileStore = fileStore
        self.encoder = Self.makeEncoder()
        self.decoder = Self.makeDecoder()
    }

    public func loadAccounts() throws -> AccountsDocument {
        guard let data = try fileStore.readDataIfExists(at: paths.accountsFileURL) else {
            return AccountsDocument()
        }
        return try decoder.decode(AccountsDocument.self, from: data)
    }

    public func saveAccounts(_ document: AccountsDocument) throws {
        let data = try encodeGuardedJSON(document)
        try fileStore.writeData(
            data,
            to: paths.accountsFileURL,
            permissions: 0o600,
            directoryPermissions: 0o700
        )
    }

    @discardableResult
    public func updateAccounts(
        now: Date = Date(),
        _ mutate: @Sendable (inout AccountsDocument) throws -> Void
    ) throws -> AccountsDocument {
        var document = try loadAccounts()
        try mutate(&document)
        document.updatedAt = now
        try saveAccounts(document)
        return document
    }

    public func loadState() throws -> StateDocument {
        guard let data = try fileStore.readDataIfExists(at: paths.stateFileURL) else {
            return StateDocument()
        }
        return try decoder.decode(StateDocument.self, from: data)
    }

    public func saveState(_ document: StateDocument) throws {
        let data = try encodeGuardedJSON(document)
        try fileStore.writeData(
            data,
            to: paths.stateFileURL,
            permissions: 0o600,
            directoryPermissions: 0o700
        )
    }

    @discardableResult
    public func updateState(
        now: Date = Date(),
        _ mutate: @Sendable (inout StateDocument) throws -> Void
    ) throws -> StateDocument {
        var document = try loadState()
        try mutate(&document)
        document.updatedAt = now
        try saveState(document)
        return document
    }

    public static func assertNoPlaintextSecrets(in jsonString: String) throws {
        let forbiddenLiterals = [
            "sk-ant-oat",
            "sk-ant-ort",
            "ya29.",
            "GOCSPX-",
        ]
        for literal in forbiddenLiterals {
            if jsonString.contains(literal) {
                throw TurnaStateStoreError.plaintextSecretDetected
            }
        }
        if containsGoogleRefreshToken(in: jsonString) || containsThreeSegmentJWT(in: jsonString) {
            throw TurnaStateStoreError.plaintextSecretDetected
        }
    }

    private static func containsGoogleRefreshToken(in text: String) -> Bool {
        let bytes = Array(text.utf8)
        let count = bytes.count
        guard count >= 13 else { return false }

        let byteOne: UInt8 = 0x31 // '1'
        let byteSlash: UInt8 = 0x2F // '/'
        let byteBackslash: UInt8 = 0x5C // '\\'

        var index = 0
        while index <= count - 13 {
            if bytes[index] == byteOne {
                var bodyStart: Int?
                if bytes[index + 1] == byteSlash && bytes[index + 2] == byteSlash {
                    bodyStart = index + 3
                } else if index + 5 <= count,
                          bytes[index + 1] == byteBackslash,
                          bytes[index + 2] == byteSlash,
                          bytes[index + 3] == byteBackslash,
                          bytes[index + 4] == byteSlash
                {
                    bodyStart = index + 5
                }

                if let start = bodyStart {
                    var cursor = start
                    while cursor < count && isGoogleRefreshTokenByte(bytes[cursor]) {
                        cursor += 1
                    }
                    if cursor - start >= 10 {
                        return true
                    }
                }
            }
            index += 1
        }
        return false
    }

    private static func isGoogleRefreshTokenByte(_ byte: UInt8) -> Bool {
        (byte >= 0x41 && byte <= 0x5A)     // A-Z
            || (byte >= 0x61 && byte <= 0x7A) // a-z
            || (byte >= 0x30 && byte <= 0x39) // 0-9
            || byte == 0x2E                   // '.'
            || byte == 0x5F                   // '_'
            || byte == 0x2D                   // '-'
    }

    private func encodeGuardedJSON<T: Encodable>(_ value: T) throws -> Data {
        let data = try encoder.encode(value)
        guard let utf8String = String(data: data, encoding: .utf8) else {
            throw TurnaStateStoreError.invalidUTF8Encoding
        }
        try Self.assertNoPlaintextSecrets(in: utf8String)
        return data
    }

    private static func containsThreeSegmentJWT(in text: String) -> Bool {
        let bytes = Array(text.utf8)
        let count = bytes.count
        // Minimum possible 3-segment JWT starting with "eyJ": "eyJa.b.c" (8 bytes).
        guard count >= 8 else { return false }

        let dot: UInt8 = 0x2E // '.'
        let byteE: UInt8 = 0x65 // 'e'
        let byteY: UInt8 = 0x79 // 'y'
        let byteJ: UInt8 = 0x4A // 'J'

        var index = 0
        while index <= count - 8 {
            if bytes[index] == byteE && bytes[index + 1] == byteY && bytes[index + 2] == byteJ {
                var cursor = index + 3
                let seg1Start = cursor
                while cursor < count && isBase64URLByte(bytes[cursor]) {
                    cursor += 1
                }
                if cursor > seg1Start && cursor < count && bytes[cursor] == dot {
                    cursor += 1
                    let seg2Start = cursor
                    while cursor < count && isBase64URLByte(bytes[cursor]) {
                        cursor += 1
                    }
                    if cursor > seg2Start && cursor < count && bytes[cursor] == dot {
                        cursor += 1
                        let seg3Start = cursor
                        while cursor < count && isBase64URLByte(bytes[cursor]) {
                            cursor += 1
                        }
                        if cursor > seg3Start {
                            return true
                        }
                    }
                }
            }
            index += 1
        }
        return false
    }

    private static func isBase64URLByte(_ byte: UInt8) -> Bool {
        (byte >= 0x41 && byte <= 0x5A)     // A-Z
            || (byte >= 0x61 && byte <= 0x7A) // a-z
            || (byte >= 0x30 && byte <= 0x39) // 0-9
            || byte == 0x2D                   // '-'
            || byte == 0x5F                   // '_'
    }

    private static func makeEncoder() -> JSONEncoder {
        let encoder = JSONEncoder()
        encoder.outputFormatting = [.prettyPrinted, .sortedKeys, .withoutEscapingSlashes]
        encoder.dateEncodingStrategy = .custom { date, encoder in
            var container = encoder.singleValueContainer()
            let formatted = date.formatted(Date.ISO8601FormatStyle(includingFractionalSeconds: true))
            try container.encode(formatted)
        }
        return encoder
    }

    private static func makeDecoder() -> JSONDecoder {
        let decoder = JSONDecoder()
        decoder.dateDecodingStrategy = .custom { decoder in
            let container = try decoder.singleValueContainer()
            if let string = try? container.decode(String.self) {
                if let date = try? Date.ISO8601FormatStyle(includingFractionalSeconds: true).parse(string) {
                    return date
                }
                if let date = try? Date.ISO8601FormatStyle(includingFractionalSeconds: false).parse(string) {
                    return date
                }
                throw DecodingError.dataCorruptedError(
                    in: container,
                    debugDescription: "Invalid ISO8601 date string"
                )
            }
            let timestamp = try container.decode(Double.self)
            return Date(timeIntervalSinceReferenceDate: timestamp)
        }
        return decoder
    }
}
