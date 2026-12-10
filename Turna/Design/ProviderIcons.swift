import AppKit
import SwiftUI
import TurnaCore

@MainActor
public enum ProviderIconCatalog {
    public nonisolated static let menuBarGlyphAssetName = "MenuBarGlyph"

    public nonisolated static func assetName(for provider: ProviderID) -> String {
        switch provider {
        case .claude:
            return "provider-claude"
        case .codex:
            return "provider-codex"
        case .antigravity:
            return "provider-antigravity"
        }
    }

    public nonisolated static func usesTemplateRendering(for provider: ProviderID) -> Bool {
        switch provider {
        case .claude, .antigravity:
            return false
        case .codex:
            return true
        }
    }

    /// Returns the 18x18pt monochrome template glyph for `NSStatusItem`.
    public static func menuBarGlyph() -> NSImage {
        if let bundled = NSImage(named: NSImage.Name(menuBarGlyphAssetName)) {
            let copy = (bundled.copy() as? NSImage) ?? bundled
            copy.size = NSSize(width: 18, height: 18)
            copy.isTemplate = true
            return copy
        }
        return fallbackMenuBarGlyph()
    }

    /// Returns a monochrome template `NSImage` for the specified provider suitable for `NSStatusItem`.
    public static func menuBarProviderTemplateImage(for provider: ProviderID, size: CGFloat = 16) -> NSImage {
        let name = assetName(for: provider)

        if let bundled = NSImage(named: NSImage.Name(name)) {
            let copy = (bundled.copy() as? NSImage) ?? bundled
            copy.size = NSSize(width: size, height: size)
            copy.isTemplate = true
            return copy
        }

        let symbolName: String
        switch provider {
        case .claude:
            symbolName = "sparkles"
        case .codex:
            symbolName = "terminal"
        case .antigravity:
            symbolName = "triangle"
        }

        let fallback = NSImage(systemSymbolName: symbolName, accessibilityDescription: provider.displayName)
            ?? NSImage(size: NSSize(width: size, height: size))
        let copy = (fallback.copy() as? NSImage) ?? fallback
        copy.size = NSSize(width: size, height: size)
        copy.isTemplate = true
        return copy
    }

    /// Returns a vector-backed `NSImage` sized for the zero-SwiftUI AppKit menu bar panel.
    public static func nsImage(for provider: ProviderID, size: CGFloat = 16) -> NSImage {
        let name = assetName(for: provider)
        let isTemplate = usesTemplateRendering(for: provider)

        if let bundled = NSImage(named: NSImage.Name(name)) {
            let copy = (bundled.copy() as? NSImage) ?? bundled
            copy.size = NSSize(width: size, height: size)
            copy.isTemplate = isTemplate
            return copy
        }

        let symbolName: String
        switch provider {
        case .claude:
            symbolName = "sparkles"
        case .codex:
            symbolName = "terminal"
        case .antigravity:
            symbolName = "triangle"
        }

        let fallback = NSImage(systemSymbolName: symbolName, accessibilityDescription: provider.displayName)
            ?? NSImage(size: NSSize(width: size, height: size))
        let copy = (fallback.copy() as? NSImage) ?? fallback
        copy.size = NSSize(width: size, height: size)
        copy.isTemplate = true
        return copy
    }

    private static func fallbackMenuBarGlyph() -> NSImage {
        let image = NSImage(size: NSSize(width: 18, height: 18), flipped: true) { _ in
            NSColor.black.setStroke()
            let center = NSPoint(x: 9, y: 9)
            let radius: CGFloat = 6.0

            let upperArc = NSBezierPath()
            upperArc.lineWidth = 2.4
            upperArc.lineCapStyle = .round
            upperArc.appendArc(
                withCenter: center,
                radius: radius,
                startAngle: -165,
                endAngle: -45,
                clockwise: false
            )
            upperArc.stroke()

            let lowerArc = NSBezierPath()
            lowerArc.lineWidth = 2.4
            lowerArc.lineCapStyle = .round
            lowerArc.appendArc(
                withCenter: center,
                radius: radius,
                startAngle: 15,
                endAngle: 135,
                clockwise: false
            )
            lowerArc.stroke()
            return true
        }
        image.isTemplate = true
        return image
    }
}

/// Vector provider icon for the on-demand SwiftUI main window.
public struct ProviderIconView: View {
    public let provider: ProviderID
    public let size: CGFloat

    public init(provider: ProviderID, size: CGFloat = 16) {
        self.provider = provider
        self.size = size
    }

    public var body: some View {
        let usesTemplate = ProviderIconCatalog.usesTemplateRendering(for: provider)
        Image(ProviderIconCatalog.assetName(for: provider))
            .renderingMode(usesTemplate ? .template : .original)
            .resizable()
            .interpolation(.high)
            .aspectRatio(contentMode: .fit)
            .frame(width: size, height: size)
            .accessibilityHidden(true)
    }
}

/// 38×38pt rounded porcelain crest tile displaying a provider icon for modal headers.
public struct ProviderCrestTileView: View {
    public let provider: ProviderID
    public let boxSize: CGFloat
    public let iconSize: CGFloat

    @Environment(\.colorScheme) private var colorScheme

    public init(provider: ProviderID, boxSize: CGFloat = 38, iconSize: CGFloat = 20) {
        self.provider = provider
        self.boxSize = boxSize
        self.iconSize = iconSize
    }

    public var body: some View {
        let accent = Self.crestAccent(for: provider, isDark: colorScheme == .dark)
        ZStack {
            RoundedRectangle(cornerRadius: 11, style: .continuous)
                .fill(accent.opacity(colorScheme == .dark ? 0.18 : 0.13))
            RoundedRectangle(cornerRadius: 11, style: .continuous)
                .strokeBorder(accent.opacity(colorScheme == .dark ? 0.42 : 0.32), lineWidth: 1)
            ProviderIconView(provider: provider, size: iconSize)
                .foregroundStyle(accent)
        }
        .frame(width: boxSize, height: boxSize)
        .accessibilityHidden(true)
    }

    private static func crestAccent(for provider: ProviderID, isDark: Bool) -> Color {
        switch provider {
        case .claude:
            return isDark
                ? Color(red: 224.0 / 255.0, green: 124.0 / 255.0, blue: 79.0 / 255.0)
                : Color(red: 207.0 / 255.0, green: 106.0 / 255.0, blue: 60.0 / 255.0)
        case .codex:
            return isDark
                ? Color(red: 91.0 / 255.0, green: 149.0 / 255.0, blue: 240.0 / 255.0)
                : Color(red: 59.0 / 255.0, green: 118.0 / 255.0, blue: 212.0 / 255.0)
        case .antigravity:
            return isDark
                ? Color(red: 170.0 / 255.0, green: 114.0 / 255.0, blue: 240.0 / 255.0)
                : Color(red: 140.0 / 255.0, green: 79.0 / 255.0, blue: 214.0 / 255.0)
        }
    }
}
