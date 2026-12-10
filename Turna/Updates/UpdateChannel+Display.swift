import AppUpdateKit
import Foundation

extension UpdateChannel {
    nonisolated var displayName: String {
        switch self {
        case .stable:
            String(localized: "Stable")
        case .preview:
            String(localized: "Preview")
        case .beta:
            String(localized: "Beta")
        }
    }

    nonisolated var shortDescription: String {
        switch self {
        case .stable:
            String(localized: "Official releases only. Recommended for everyday use.")
        case .preview:
            String(localized: "Early builds of upcoming releases, plus newer Stable releases when available.")
        case .beta:
            String(localized: "Fastest, least stable builds with experimental features that may not reach the next Stable release. Also receives newer Preview and Stable releases.")
        }
    }

    nonisolated func detail(runningVersion: AppVersion?) -> String {
        var text = shortDescription
        if let runningVersion,
           let runningChannel = runningVersion.channel,
           !includes(runningChannel) {
            let separator = text.hasSuffix("。") ? "" : " "
            text += separator + String(
                localized: "Currently running \(runningVersion.releaseVersionString). Turna won't downgrade and will switch once a newer \(displayName) release arrives."
            )
        }
        return text
    }

    nonisolated static var comparisonFootnote: String {
        String(
            localized: "Channels progress from Stable to Preview to Beta. Preview tests upcoming changes ahead of release. Beta moves faster and is least stable: its experimental features may stay out of the next Stable release, or graduate through Preview first. Every channel still updates whenever a newer Stable release is available."
        )
    }
}
