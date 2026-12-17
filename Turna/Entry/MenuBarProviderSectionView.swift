import AppKit
import Foundation
import QuartzCore
import TurnaCore

// MARK: - Scheme C Adaptive Light/Dark Palette

@MainActor
enum MenuBarPalette {
    private nonisolated static func dynamic(
        light: (CGFloat, CGFloat, CGFloat, CGFloat),
        dark: (CGFloat, CGFloat, CGFloat, CGFloat)
    ) -> NSColor {
        NSColor(name: nil) { appearance in
            let isDark = appearance.bestMatch(from: [.darkAqua, .aqua]) == .darkAqua
            let c = isDark ? dark : light
            return NSColor(srgbRed: c.0, green: c.1, blue: c.2, alpha: c.3)
        }
    }

    // Provider restrained accents (TokenTaken / Scheme C)
    static let accentClaude = dynamic(
        light: (212.0 / 255.0, 115.0 / 255.0, 83.0 / 255.0, 1.0),   // #D47353
        dark: (228.0 / 255.0, 137.0 / 255.0, 106.0 / 255.0, 1.0)    // #E4896A
    )
    static let accentClaudeSecondary = dynamic(
        light: (212.0 / 255.0, 115.0 / 255.0, 83.0 / 255.0, 0.68),
        dark: (228.0 / 255.0, 137.0 / 255.0, 106.0 / 255.0, 0.68)
    )
    static let accentCodex = dynamic(
        light: (81.0 / 255.0, 126.0 / 255.0, 209.0 / 255.0, 1.0),   // #517ED1
        dark: (109.0 / 255.0, 152.0 / 255.0, 232.0 / 255.0, 1.0)    // #6D98E8
    )
    static let accentCodexSecondary = dynamic(
        light: (81.0 / 255.0, 126.0 / 255.0, 209.0 / 255.0, 0.68),
        dark: (109.0 / 255.0, 152.0 / 255.0, 232.0 / 255.0, 0.68)
    )
    static let accentAntigravity = dynamic(
        light: (163.0 / 255.0, 92.0 / 255.0, 192.0 / 255.0, 1.0),   // #A35CC0
        dark: (189.0 / 255.0, 120.0 / 255.0, 217.0 / 255.0, 1.0)    // #BD78D9
    )
    static let accentAntigravitySecondary = dynamic(
        light: (163.0 / 255.0, 92.0 / 255.0, 192.0 / 255.0, 0.68),
        dark: (189.0 / 255.0, 120.0 / 255.0, 217.0 / 255.0, 0.68)
    )

    // Low-saturation semantics
    static let semanticOK = dynamic(
        light: (23.0 / 255.0, 135.0 / 255.0, 80.0 / 255.0, 1.0),    // #178750
        dark: (59.0 / 255.0, 209.0 / 255.0, 132.0 / 255.0, 1.0)     // #3BD184
    )
    static let semanticWarn = dynamic(
        light: (181.0 / 255.0, 97.0 / 255.0, 0.0 / 255.0, 1.0),     // #B56100
        dark: (255.0 / 255.0, 179.0 / 255.0, 64.0 / 255.0, 1.0)     // #FFB340
    )
    static let semanticWarnBackground = dynamic(
        light: (181.0 / 255.0, 97.0 / 255.0, 0.0 / 255.0, 0.085),
        dark: (255.0 / 255.0, 179.0 / 255.0, 64.0 / 255.0, 0.11)
    )
    static let semanticWarnBorder = dynamic(
        light: (181.0 / 255.0, 97.0 / 255.0, 0.0 / 255.0, 0.22),
        dark: (255.0 / 255.0, 179.0 / 255.0, 64.0 / 255.0, 0.25)
    )
    static let semanticDanger = dynamic(
        light: (196.0 / 255.0, 62.0 / 255.0, 62.0 / 255.0, 1.0),    // #C43E3E
        dark: (239.0 / 255.0, 107.0 / 255.0, 107.0 / 255.0, 1.0)    // #EF6B6B
    )
    static let semanticDangerBackground = dynamic(
        light: (196.0 / 255.0, 62.0 / 255.0, 62.0 / 255.0, 0.075),
        dark: (239.0 / 255.0, 107.0 / 255.0, 107.0 / 255.0, 0.11)
    )
    static let semanticDangerBorder = dynamic(
        light: (196.0 / 255.0, 62.0 / 255.0, 62.0 / 255.0, 0.22),
        dark: (239.0 / 255.0, 107.0 / 255.0, 107.0 / 255.0, 0.25)
    )

    // 4-tier neutral ink ladder
    static let inkPrimary = dynamic(
        light: (17.0 / 255.0, 22.0 / 255.0, 31.0 / 255.0, 1.0),     // #11161F
        dark: (241.0 / 255.0, 244.0 / 255.0, 248.0 / 255.0, 1.0)    // #F1F4F8
    )
    static let inkSecondary = dynamic(
        light: (65.0 / 255.0, 75.0 / 255.0, 91.0 / 255.0, 1.0),     // #414B5B
        dark: (186.0 / 255.0, 194.0 / 255.0, 208.0 / 255.0, 1.0)    // #BAC2D0
    )
    static let inkTertiary = dynamic(
        light: (99.0 / 255.0, 109.0 / 255.0, 125.0 / 255.0, 1.0),   // #636D7D
        dark: (137.0 / 255.0, 147.0 / 255.0, 164.0 / 255.0, 1.0)    // #8993A4
    )
    static let inkQuaternary = dynamic(
        light: (148.0 / 255.0, 158.0 / 255.0, 173.0 / 255.0, 1.0),  // #949EAD
        dark: (92.0 / 255.0, 101.0 / 255.0, 118.0 / 255.0, 1.0)     // #5C6576
    )

    // Subtle glass surfaces & 0.5pt hairlines
    static let hairline = dynamic(
        light: (15.0 / 255.0, 23.0 / 255.0, 36.0 / 255.0, 0.09),
        dark: (1.0, 1.0, 1.0, 0.09)
    )
    static let selectedRailFill = dynamic(
        light: (1.0, 1.0, 1.0, 0.86),
        dark: (1.0, 1.0, 1.0, 0.12)
    )
    static let selectedRailBorder = dynamic(
        light: (15.0 / 255.0, 23.0 / 255.0, 36.0 / 255.0, 0.075),
        dark: (1.0, 1.0, 1.0, 0.10)
    )
    static let footerPillFill = dynamic(
        light: (1.0, 1.0, 1.0, 0.56),
        dark: (1.0, 1.0, 1.0, 0.075)
    )
    static let footerPillHover = dynamic(
        light: (1.0, 1.0, 1.0, 0.86),
        dark: (1.0, 1.0, 1.0, 0.13)
    )
    static let footerPillBorder = dynamic(
        light: (15.0 / 255.0, 23.0 / 255.0, 36.0 / 255.0, 0.095),
        dark: (1.0, 1.0, 1.0, 0.115)
    )
    static let standbyDotHealthyMuted = dynamic(
        light: (15.0 / 255.0, 23.0 / 255.0, 36.0 / 255.0, 0.22),
        dark: (1.0, 1.0, 1.0, 0.24)
    )
    static let rowHover = dynamic(
        light: (15.0 / 255.0, 23.0 / 255.0, 36.0 / 255.0, 0.048),
        dark: (1.0, 1.0, 1.0, 0.065)
    )
    static let rowPressed = dynamic(
        light: (15.0 / 255.0, 23.0 / 255.0, 36.0 / 255.0, 0.085),
        dark: (1.0, 1.0, 1.0, 0.105)
    )
    static let barTrack = dynamic(
        light: (15.0 / 255.0, 23.0 / 255.0, 36.0 / 255.0, 0.085),
        dark: (1.0, 1.0, 1.0, 0.105)
    )
    static let quarantinedBar = dynamic(
        light: (132.0 / 255.0, 142.0 / 255.0, 158.0 / 255.0, 0.72),
        dark: (148.0 / 255.0, 158.0 / 255.0, 174.0 / 255.0, 0.56)
    )
    static let switchOff = dynamic(
        light: (15.0 / 255.0, 23.0 / 255.0, 36.0 / 255.0, 0.17),
        dark: (1.0, 1.0, 1.0, 0.18)
    )
    static let actionPillFill = dynamic(
        light: (1.0, 1.0, 1.0, 0.72),
        dark: (1.0, 1.0, 1.0, 0.10)
    )
    static let actionPillHover = dynamic(
        light: (1.0, 1.0, 1.0, 0.92),
        dark: (1.0, 1.0, 1.0, 0.15)
    )
    static let actionPillBorder = dynamic(
        light: (15.0 / 255.0, 23.0 / 255.0, 36.0 / 255.0, 0.11),
        dark: (1.0, 1.0, 1.0, 0.13)
    )

    // Refined A subscription tier capsule palette (Porcelain Clear-Sky family, calm neutral Pro/Plus)
    private static let tierUltraText = dynamic(
        light: (114.0 / 255.0, 62.0 / 255.0, 178.0 / 255.0, 1.0),
        dark: (205.0 / 255.0, 164.0 / 255.0, 252.0 / 255.0, 1.0)
    )
    private static let tierUltraFill = dynamic(
        light: (114.0 / 255.0, 62.0 / 255.0, 178.0 / 255.0, 0.095),
        dark: (190.0 / 255.0, 142.0 / 255.0, 248.0 / 255.0, 0.15)
    )
    private static let tierUltraBorder = dynamic(
        light: (114.0 / 255.0, 62.0 / 255.0, 178.0 / 255.0, 0.18),
        dark: (205.0 / 255.0, 164.0 / 255.0, 252.0 / 255.0, 0.24)
    )

    private static let tierTerracottaText = dynamic(
        light: (176.0 / 255.0, 80.0 / 255.0, 42.0 / 255.0, 1.0),
        dark: (240.0 / 255.0, 168.0 / 255.0, 134.0 / 255.0, 1.0)
    )
    private static let tierTerracottaFill = dynamic(
        light: (204.0 / 255.0, 104.0 / 255.0, 62.0 / 255.0, 0.10),
        dark: (228.0 / 255.0, 134.0 / 255.0, 88.0 / 255.0, 0.15)
    )
    private static let tierTerracottaBorder = dynamic(
        light: (204.0 / 255.0, 104.0 / 255.0, 62.0 / 255.0, 0.20),
        dark: (236.0 / 255.0, 150.0 / 255.0, 104.0 / 255.0, 0.24)
    )

    private static let tierSlateBlueText = dynamic(
        light: (56.0 / 255.0, 92.0 / 255.0, 164.0 / 255.0, 1.0),
        dark: (146.0 / 255.0, 180.0 / 255.0, 246.0 / 255.0, 1.0)
    )
    private static let tierSlateBlueFill = dynamic(
        light: (56.0 / 255.0, 92.0 / 255.0, 164.0 / 255.0, 0.085),
        dark: (132.0 / 255.0, 168.0 / 255.0, 242.0 / 255.0, 0.14)
    )
    private static let tierSlateBlueBorder = dynamic(
        light: (56.0 / 255.0, 92.0 / 255.0, 164.0 / 255.0, 0.165),
        dark: (146.0 / 255.0, 180.0 / 255.0, 246.0 / 255.0, 0.22)
    )

    private static let tierPorcelainFill = dynamic(
        light: (15.0 / 255.0, 23.0 / 255.0, 36.0 / 255.0, 0.055),
        dark: (1.0, 1.0, 1.0, 0.085)
    )
    private static let tierPorcelainBorder = dynamic(
        light: (15.0 / 255.0, 23.0 / 255.0, 36.0 / 255.0, 0.10),
        dark: (1.0, 1.0, 1.0, 0.125)
    )

    private static let tierGoText = dynamic(
        light: (40.0 / 255.0, 118.0 / 255.0, 116.0 / 255.0, 1.0),
        dark: (124.0 / 255.0, 204.0 / 255.0, 198.0 / 255.0, 1.0)
    )
    private static let tierGoFill = dynamic(
        light: (40.0 / 255.0, 118.0 / 255.0, 116.0 / 255.0, 0.085),
        dark: (124.0 / 255.0, 204.0 / 255.0, 198.0 / 255.0, 0.135)
    )
    private static let tierGoBorder = dynamic(
        light: (40.0 / 255.0, 118.0 / 255.0, 116.0 / 255.0, 0.155),
        dark: (124.0 / 255.0, 204.0 / 255.0, 198.0 / 255.0, 0.20)
    )

    private static let tierHairlineBorder = dynamic(
        light: (15.0 / 255.0, 23.0 / 255.0, 36.0 / 255.0, 0.11),
        dark: (1.0, 1.0, 1.0, 0.13)
    )

    static func isAccentedTier(_ tier: SubscriptionTier) -> Bool {
        switch tier {
        case .ultra, .ultra5x, .ultra20x, .max20x, .max5x, .team, .enterprise, .go:
            return true
        case .pro, .plus, .free, .unknown:
            return false
        }
    }

    static func tierCapsuleColors(for tier: SubscriptionTier) -> (text: NSColor, fill: NSColor, border: NSColor) {
        switch tier {
        case .ultra, .ultra5x, .ultra20x:
            return (tierUltraText, tierUltraFill, tierUltraBorder)
        case .max20x, .max5x:
            return (tierTerracottaText, tierTerracottaFill, tierTerracottaBorder)
        case .team, .enterprise:
            return (tierSlateBlueText, tierSlateBlueFill, tierSlateBlueBorder)
        case .pro, .plus:
            return (inkSecondary, tierPorcelainFill, tierPorcelainBorder)
        case .go:
            return (tierGoText, tierGoFill, tierGoBorder)
        case .free, .unknown:
            return (inkTertiary, NSColor.clear, tierHairlineBorder)
        }
    }

    static func accent(for provider: ProviderID) -> NSColor {
        switch provider {
        case .claude:
            return accentClaude
        case .codex:
            return accentCodex
        case .antigravity:
            return accentAntigravity
        }
    }

    static func accentSecondary(for provider: ProviderID) -> NSColor {
        switch provider {
        case .claude:
            return accentClaudeSecondary
        case .codex:
            return accentCodexSecondary
        case .antigravity:
            return accentAntigravitySecondary
        }
    }

    static func barColor(
        provider: ProviderID,
        remainingFraction: Double,
        isQuarantined: Bool,
        isSecondary: Bool = false
    ) -> NSColor {
        if isQuarantined {
            return quarantinedBar
        }
        if remainingFraction <= 0.05 {
            return semanticDanger
        }
        if remainingFraction <= 0.20 {
            return semanticWarn
        }
        return isSecondary ? accentSecondary(for: provider) : accent(for: provider)
    }

    static func percentTextColor(
        remainingFraction: Double,
        isQuarantined: Bool,
        defaultColor: NSColor
    ) -> NSColor {
        if isQuarantined {
            return inkTertiary
        }
        if remainingFraction <= 0.05 {
            return semanticDanger
        }
        if remainingFraction <= 0.20 {
            return semanticWarn
        }
        return defaultColor
    }

    static func standbyDotColor(
        remainingFraction: Double?,
        isQuarantined: Bool,
        isDisabled: Bool
    ) -> NSColor {
        if isDisabled {
            return inkQuaternary
        }
        if isQuarantined {
            return semanticDanger
        }
        guard let remainingFraction else {
            return inkTertiary
        }
        if remainingFraction <= 0.05 {
            return semanticDanger
        }
        if remainingFraction <= 0.20 {
            return semanticWarn
        }
        return standbyDotHealthyMuted
    }
}

// MARK: - 0.5pt Hairline & Status Dot Primitives

@MainActor
final class TurnaHairlineView: NSView {
    enum Orientation {
        case horizontal
        case vertical
    }

    private let orientation: Orientation

    init(orientation: Orientation) {
        self.orientation = orientation
        super.init(frame: .zero)
        wantsLayer = true
        translatesAutoresizingMaskIntoConstraints = false
        switch orientation {
        case .horizontal:
            heightAnchor.constraint(equalToConstant: 0.5).isActive = true
        case .vertical:
            widthAnchor.constraint(equalToConstant: 0.5).isActive = true
        }
        applyAppearance()
    }

    @available(*, unavailable)
    required init?(coder: NSCoder) {
        fatalError("init(coder:) has not been implemented")
    }

    override var intrinsicContentSize: NSSize {
        switch orientation {
        case .horizontal:
            return NSSize(width: NSView.noIntrinsicMetric, height: 0.5)
        case .vertical:
            return NSSize(width: 0.5, height: NSView.noIntrinsicMetric)
        }
    }

    override func viewDidChangeEffectiveAppearance() {
        super.viewDidChangeEffectiveAppearance()
        applyAppearance()
    }

    private func applyAppearance() {
        effectiveAppearance.performAsCurrentDrawingAppearance {
            layer?.backgroundColor = MenuBarPalette.hairline.cgColor
        }
    }
}

@MainActor
final class StatusDotView: NSView {
    var dotColor: NSColor = MenuBarPalette.semanticOK {
        didSet { applyAppearance() }
    }

    override init(frame frameRect: NSRect) {
        super.init(frame: frameRect)
        wantsLayer = true
        applyAppearance()
    }

    @available(*, unavailable)
    required init?(coder: NSCoder) {
        fatalError("init(coder:) has not been implemented")
    }

    override func layout() {
        super.layout()
        layer?.cornerRadius = min(bounds.width, bounds.height) / 2.0
    }

    override func viewDidChangeEffectiveAppearance() {
        super.viewDidChangeEffectiveAppearance()
        applyAppearance()
    }

    private func applyAppearance() {
        effectiveAppearance.performAsCurrentDrawingAppearance {
            layer?.backgroundColor = dotColor.cgColor
        }
    }
}

@MainActor
private final class FlexibleSpacerView: NSView {
    init(minWidth: CGFloat = 0) {
        super.init(frame: .zero)
        translatesAutoresizingMaskIntoConstraints = false
        setContentHuggingPriority(.init(1), for: .horizontal)
        setContentCompressionResistancePriority(.init(1), for: .horizontal)
        heightAnchor.constraint(equalToConstant: 1).isActive = true
        if minWidth > 0 {
            widthAnchor.constraint(greaterThanOrEqualToConstant: minWidth).isActive = true
        }
    }

    @available(*, unavailable)
    required init?(coder: NSCoder) {
        fatalError("init(coder:) has not been implemented")
    }
}

@MainActor
final class TurnaTierCapsuleView: NSView {
    enum Style {
        case header
        case compact

        var height: CGFloat {
            switch self {
            case .header: return 18
            case .compact: return 15.5
            }
        }

        var fontSize: CGFloat {
            switch self {
            case .header: return 10.5
            case .compact: return 10
            }
        }

        var horizontalPadding: CGFloat {
            switch self {
            case .header: return 6.5
            case .compact: return 5
            }
        }

        var cornerRadius: CGFloat {
            switch self {
            case .header: return 9
            case .compact: return 7.75
            }
        }
    }

    private let style: Style
    private let titleLabel = NSTextField(labelWithString: "")
    private var currentTier: SubscriptionTier = .unknown

    init(style: Style) {
        self.style = style
        super.init(frame: .zero)
        wantsLayer = true
        translatesAutoresizingMaskIntoConstraints = false

        titleLabel.font = NSFont.systemFont(ofSize: style.fontSize, weight: .semibold)
        titleLabel.usesSingleLineMode = true
        titleLabel.maximumNumberOfLines = 1
        titleLabel.lineBreakMode = .byClipping
        titleLabel.cell?.wraps = false
        titleLabel.cell?.isScrollable = false
        titleLabel.translatesAutoresizingMaskIntoConstraints = false
        titleLabel.setContentHuggingPriority(.required, for: .horizontal)
        titleLabel.setContentCompressionResistancePriority(.defaultHigh, for: .horizontal)
        addSubview(titleLabel)

        setContentHuggingPriority(.required, for: .horizontal)
        setContentCompressionResistancePriority(.defaultHigh, for: .horizontal)

        NSLayoutConstraint.activate([
            heightAnchor.constraint(equalToConstant: style.height),
            titleLabel.leadingAnchor.constraint(equalTo: leadingAnchor, constant: style.horizontalPadding),
            titleLabel.trailingAnchor.constraint(equalTo: trailingAnchor, constant: -style.horizontalPadding),
            titleLabel.centerYAnchor.constraint(equalTo: centerYAnchor),
        ])

        applyAppearance()
    }

    @available(*, unavailable)
    required init?(coder: NSCoder) {
        fatalError("init(coder:) has not been implemented")
    }

    func configure(tier: SubscriptionTier, text: String?) {
        guard let text, !text.isEmpty else {
            titleLabel.stringValue = ""
            isHidden = true
            return
        }
        currentTier = tier
        titleLabel.stringValue = text
        isHidden = false
        applyAppearance()
        invalidateIntrinsicContentSize()
    }

    override func viewDidChangeEffectiveAppearance() {
        super.viewDidChangeEffectiveAppearance()
        applyAppearance()
    }

    private func applyAppearance() {
        effectiveAppearance.performAsCurrentDrawingAppearance {
            guard let layer else { return }
            let colors = MenuBarPalette.tierCapsuleColors(for: currentTier)
            let fontWeight: NSFont.Weight = MenuBarPalette.isAccentedTier(currentTier) ? .semibold : .medium
            titleLabel.font = NSFont.systemFont(ofSize: style.fontSize, weight: fontWeight)
            layer.cornerRadius = style.cornerRadius
            layer.cornerCurve = .continuous
            layer.borderWidth = 0.5
            layer.backgroundColor = colors.fill.cgColor
            layer.borderColor = colors.border.cgColor
            titleLabel.textColor = colors.text
        }
    }
}

// MARK: - Pure CALayer Quota Bar (4pt main / 2.5pt micro)

@MainActor
final class TurnaQuotaBarView: NSView {
    let barHeight: CGFloat

    private let trackLayer = CALayer()
    private let fillLayer = CALayer()

    private var fraction: Double = 0.0
    private var fillColor: NSColor = MenuBarPalette.accentClaude

    init(barHeight: CGFloat = 4.0) {
        self.barHeight = barHeight
        super.init(frame: .zero)
        wantsLayer = true
        layer?.addSublayer(trackLayer)
        trackLayer.addSublayer(fillLayer)
        applyColors()
    }

    @available(*, unavailable)
    required init?(coder: NSCoder) {
        fatalError("init(coder:) has not been implemented")
    }

    override var intrinsicContentSize: NSSize {
        NSSize(width: NSView.noIntrinsicMetric, height: barHeight)
    }

    func update(fraction: Double, fillColor: NSColor) {
        self.fraction = fraction.isNaN ? 0.0 : min(max(fraction, 0.0), 1.0)
        self.fillColor = fillColor
        applyColors()
        updateLayerFrames()
    }

    override func layout() {
        super.layout()
        updateLayerFrames()
    }

    override func viewDidChangeEffectiveAppearance() {
        super.viewDidChangeEffectiveAppearance()
        applyColors()
    }

    private func updateLayerFrames() {
        CATransaction.begin()
        CATransaction.setDisableActions(true)

        let width = max(0, bounds.width)
        let trackY = ((bounds.height - barHeight) / 2.0).rounded(.toNearestOrAwayFromZero)
        let radius = barHeight / 2.0

        trackLayer.frame = CGRect(x: 0, y: max(0, trackY), width: width, height: barHeight)
        trackLayer.cornerRadius = radius
        trackLayer.cornerCurve = .continuous
        trackLayer.masksToBounds = true

        let fillWidth: CGFloat
        if fraction <= 0.001 || width <= 0 {
            fillWidth = 0
        } else {
            fillWidth = min(width, max(barHeight, width * CGFloat(fraction)))
        }
        fillLayer.frame = CGRect(x: 0, y: 0, width: fillWidth, height: barHeight)
        fillLayer.cornerRadius = radius
        fillLayer.cornerCurve = .continuous

        CATransaction.commit()
    }

    private func applyColors() {
        effectiveAppearance.performAsCurrentDrawingAppearance {
            CATransaction.begin()
            CATransaction.setDisableActions(true)
            trackLayer.backgroundColor = MenuBarPalette.barTrack.cgColor
            fillLayer.backgroundColor = fillColor.cgColor
            CATransaction.commit()
        }
    }
}

// MARK: - Pure AppKit 28x16pt Mini Toggle Switch

@MainActor
final class TurnaMiniSwitch: NSControl {
    private static let trackWidth: CGFloat = 28
    private static let trackHeight: CGFloat = 16
    private static let knobDiameter: CGFloat = 12
    private static let knobInset: CGFloat = 2

    private(set) var isOn: Bool = false
    var onToggle: ((Bool) -> Void)?

    private let trackLayer = CALayer()
    private let knobLayer = CALayer()
    private var isPressed = false

    override init(frame frameRect: NSRect) {
        super.init(frame: NSRect(x: 0, y: 0, width: Self.trackWidth, height: Self.trackHeight))
        wantsLayer = true
        translatesAutoresizingMaskIntoConstraints = false
        setAccessibilityRole(.checkBox)
        setAccessibilitySubrole(.switch)
        setAccessibilityValue(0)

        trackLayer.cornerRadius = Self.trackHeight / 2.0
        trackLayer.cornerCurve = .continuous
        layer?.addSublayer(trackLayer)

        knobLayer.bounds = CGRect(x: 0, y: 0, width: Self.knobDiameter, height: Self.knobDiameter)
        knobLayer.cornerRadius = Self.knobDiameter / 2.0
        knobLayer.backgroundColor = NSColor.white.cgColor
        knobLayer.shadowColor = NSColor.black.cgColor
        knobLayer.shadowOpacity = 0.16
        knobLayer.shadowRadius = 1.5
        knobLayer.shadowOffset = CGSize(width: 0, height: -0.5)
        trackLayer.addSublayer(knobLayer)

        NSLayoutConstraint.activate([
            widthAnchor.constraint(equalToConstant: Self.trackWidth),
            heightAnchor.constraint(equalToConstant: Self.trackHeight),
        ])

        applyState(animated: false)
    }

    @available(*, unavailable)
    required init?(coder: NSCoder) {
        fatalError("init(coder:) has not been implemented")
    }

    override var intrinsicContentSize: NSSize {
        NSSize(width: Self.trackWidth, height: Self.trackHeight)
    }

    func setOn(_ on: Bool, animated: Bool) {
        let changed = isOn != on
        isOn = on
        setAccessibilityValue(on ? 1 : 0)
        applyState(animated: animated && changed)
    }

    override func layout() {
        super.layout()
        applyState(animated: false)
    }

    override func viewDidChangeEffectiveAppearance() {
        super.viewDidChangeEffectiveAppearance()
        applyState(animated: false)
    }

    override func acceptsFirstMouse(for event: NSEvent?) -> Bool {
        true
    }

    override func mouseDown(with event: NSEvent) {
        guard isEnabled else { return }
        isPressed = true
    }

    override func mouseUp(with event: NSEvent) {
        guard isEnabled else {
            isPressed = false
            return
        }
        let localPoint = convert(event.locationInWindow, from: nil)
        let shouldToggle = isPressed && bounds.insetBy(dx: -4, dy: -4).contains(localPoint)
        isPressed = false
        if shouldToggle {
            let nextValue = !isOn
            setOn(nextValue, animated: true)
            onToggle?(nextValue)
        }
    }

    override func accessibilityPerformPress() -> Bool {
        guard isEnabled else { return false }
        let nextValue = !isOn
        setOn(nextValue, animated: true)
        onToggle?(nextValue)
        return true
    }

    private func applyState(animated: Bool) {
        effectiveAppearance.performAsCurrentDrawingAppearance {
            CATransaction.begin()
            if animated {
                CATransaction.setAnimationDuration(0.15)
                CATransaction.setAnimationTimingFunction(
                    CAMediaTimingFunction(controlPoints: 0.22, 1.0, 0.36, 1.0)
                )
            } else {
                CATransaction.setDisableActions(true)
            }

            let trackRect = CGRect(x: 0, y: 0, width: Self.trackWidth, height: Self.trackHeight)
            trackLayer.frame = trackRect
            trackLayer.backgroundColor = isOn
                ? MenuBarPalette.semanticOK.cgColor
                : MenuBarPalette.switchOff.cgColor

            let knobCenterX: CGFloat = isOn
                ? (Self.trackWidth - Self.knobInset - (Self.knobDiameter / 2.0))
                : (Self.knobInset + (Self.knobDiameter / 2.0))
            knobLayer.position = CGPoint(x: knobCenterX, y: Self.trackHeight / 2.0)

            CATransaction.commit()
        }
    }
}

// MARK: - Left Rail Provider Item View (136pt Rail)

@MainActor
final class TurnaProviderRailItemView: NSControl {
    struct RailState: Equatable {
        let isSelected: Bool
        let hasAccounts: Bool
        let isAutoSwitchEnabled: Bool
        let primaryWindowLabel: String?
        let primaryRemaining: Double?
        let secondaryWindowLabel: String?
        let secondaryRemaining: Double?
        let isActiveQuarantined: Bool
        let hasWarning: Bool
        let hasCriticalError: Bool
    }

    let provider: ProviderID
    private let itemWidth: CGFloat
    var onSelect: (() -> Void)?

    private var lastState: RailState?
    private var isSelectedState = false
    private var isHovered = false
    private var isPressed = false
    private var isTrackingEnabled = false
    private var trackingAreaRef: NSTrackingArea?

    private let iconView = NSImageView()
    private let nameLabel = NSTextField(labelWithString: "")
    private let statusDot = StatusDotView()

    private let emptyWrap = NSView()
    private let emptyLabel = NSTextField(labelWithString: String(localized: "Not added"))

    private let metricsWrap = NSView()
    private let metricsStack = NSStackView()
    private let primaryRow = NSStackView()
    private let primaryWindowTagLabel = NSTextField(labelWithString: "")
    private let primaryPercentLabel = NSTextField(labelWithString: "—")

    private let secondaryRow = NSStackView()
    private let secondaryWindowTagLabel = NSTextField(labelWithString: "")
    private let secondaryPercentLabel = NSTextField(labelWithString: "—")

    init(provider: ProviderID, itemWidth: CGFloat) {
        self.provider = provider
        self.itemWidth = itemWidth
        super.init(frame: .zero)
        wantsLayer = true
        translatesAutoresizingMaskIntoConstraints = false
        setAccessibilityRole(.radioButton)
        setAccessibilityLabel(provider.displayName)
        setupHierarchy()
        applySelectionAndHoverAppearance()
    }

    @available(*, unavailable)
    required init?(coder: NSCoder) {
        fatalError("init(coder:) has not been implemented")
    }

    func update(state: RailState) {
        if lastState == state {
            return
        }
        lastState = state
        isSelectedState = state.isSelected
        setAccessibilityValue(state.isSelected ? 1 : 0)

        nameLabel.font = NSFont.systemFont(ofSize: 12, weight: state.isSelected ? .semibold : .medium)
        nameLabel.textColor = state.isSelected ? MenuBarPalette.inkPrimary : MenuBarPalette.inkSecondary

        if !state.hasAccounts {
            statusDot.isHidden = true
            metricsWrap.isHidden = true
            emptyWrap.isHidden = false
            emptyLabel.stringValue = String(localized: "Not added")
            applySelectionAndHoverAppearance()
            return
        }

        emptyWrap.isHidden = true
        metricsWrap.isHidden = false

        // Primary labeled window/percentage pair
        if let primary = state.primaryRemaining {
            let tag = state.primaryWindowLabel ?? ""
            primaryWindowTagLabel.stringValue = tag
            primaryWindowTagLabel.isHidden = tag.isEmpty
            primaryPercentLabel.stringValue = TurnaFormatting.compactPercentText(remainingFraction: primary)
            primaryPercentLabel.textColor = MenuBarPalette.percentTextColor(
                remainingFraction: primary,
                isQuarantined: state.isActiveQuarantined,
                defaultColor: MenuBarPalette.inkSecondary
            )
        } else {
            let tag = state.primaryWindowLabel ?? ""
            primaryWindowTagLabel.stringValue = tag
            primaryWindowTagLabel.isHidden = tag.isEmpty
            primaryPercentLabel.stringValue = "—"
            primaryPercentLabel.textColor = MenuBarPalette.inkQuaternary
        }

        // Secondary labeled window/percentage pair (only when secondaryWindow is present)
        if let secondary = state.secondaryRemaining {
            secondaryRow.isHidden = false
            let tag = state.secondaryWindowLabel ?? ""
            secondaryWindowTagLabel.stringValue = tag
            secondaryWindowTagLabel.isHidden = tag.isEmpty
            secondaryPercentLabel.stringValue = TurnaFormatting.compactPercentText(remainingFraction: secondary)
            secondaryPercentLabel.textColor = MenuBarPalette.percentTextColor(
                remainingFraction: secondary,
                isQuarantined: state.isActiveQuarantined,
                defaultColor: MenuBarPalette.inkSecondary
            )
        } else {
            secondaryRow.isHidden = true
        }

        // Trailing 5pt status dot (only visible on warning / critical / quarantine states)
        let minRemaining: Double?
        switch (state.primaryRemaining, state.secondaryRemaining) {
        case let (p?, s?):
            minRemaining = min(p, s)
        case let (p?, nil):
            minRemaining = p
        case let (nil, s?):
            minRemaining = s
        case (nil, nil):
            minRemaining = nil
        }

        if state.isActiveQuarantined || state.hasCriticalError || (minRemaining.map { $0 <= 0.05 } ?? false) {
            statusDot.dotColor = MenuBarPalette.semanticDanger
            statusDot.isHidden = false
        } else if state.hasWarning || (minRemaining.map { $0 <= 0.20 } ?? false) {
            statusDot.dotColor = MenuBarPalette.semanticWarn
            statusDot.isHidden = false
        } else {
            statusDot.isHidden = true
        }

        applySelectionAndHoverAppearance()
    }

    func setPanelVisible(_ visible: Bool) {
        isTrackingEnabled = visible
        if visible {
            installTrackingAreaIfNeeded()
        } else {
            removeTrackingAreaIfNeeded()
            if isHovered || isPressed {
                isHovered = false
                isPressed = false
                applySelectionAndHoverAppearance()
            }
        }
    }

    override func acceptsFirstMouse(for event: NSEvent?) -> Bool {
        true
    }

    override func updateTrackingAreas() {
        super.updateTrackingAreas()
        removeTrackingAreaIfNeeded()
        if isTrackingEnabled {
            installTrackingAreaIfNeeded()
        }
    }

    override func viewDidChangeEffectiveAppearance() {
        super.viewDidChangeEffectiveAppearance()
        applySelectionAndHoverAppearance()
    }

    override func mouseEntered(with event: NSEvent) {
        super.mouseEntered(with: event)
        isHovered = true
        applySelectionAndHoverAppearance()
    }

    override func mouseExited(with event: NSEvent) {
        super.mouseExited(with: event)
        isHovered = false
        isPressed = false
        applySelectionAndHoverAppearance()
    }

    override func mouseDown(with event: NSEvent) {
        isPressed = true
        applySelectionAndHoverAppearance()
    }

    override func mouseUp(with event: NSEvent) {
        let localPoint = convert(event.locationInWindow, from: nil)
        let shouldFire = isPressed && bounds.contains(localPoint)
        isPressed = false
        applySelectionAndHoverAppearance()
        if shouldFire {
            onSelect?()
        }
    }

    override func accessibilityPerformPress() -> Bool {
        onSelect?()
        return true
    }

    private func setupHierarchy() {
        widthAnchor.constraint(equalToConstant: itemWidth).isActive = true
        let innerWidth = itemWidth - 18

        iconView.image = ProviderIconCatalog.nsImage(for: provider, size: 13)
        iconView.imageScaling = .scaleProportionallyDown
        iconView.translatesAutoresizingMaskIntoConstraints = false
        NSLayoutConstraint.activate([
            iconView.widthAnchor.constraint(equalToConstant: 13),
            iconView.heightAnchor.constraint(equalToConstant: 13),
        ])

        nameLabel.stringValue = provider.displayName
        nameLabel.font = NSFont.systemFont(ofSize: 12, weight: .medium)
        nameLabel.textColor = MenuBarPalette.inkSecondary
        nameLabel.lineBreakMode = .byTruncatingTail
        nameLabel.maximumNumberOfLines = 1
        nameLabel.setContentHuggingPriority(.defaultHigh, for: .horizontal)
        nameLabel.setContentCompressionResistancePriority(.defaultLow, for: .horizontal)

        let brandStack = NSStackView(views: [iconView, nameLabel])
        brandStack.orientation = .horizontal
        brandStack.alignment = .centerY
        brandStack.spacing = 5
        brandStack.translatesAutoresizingMaskIntoConstraints = false
        brandStack.setContentHuggingPriority(.defaultHigh, for: .horizontal)
        brandStack.setContentCompressionResistancePriority(.defaultLow, for: .horizontal)

        statusDot.translatesAutoresizingMaskIntoConstraints = false
        statusDot.isHidden = true
        NSLayoutConstraint.activate([
            statusDot.widthAnchor.constraint(equalToConstant: 5),
            statusDot.heightAnchor.constraint(equalToConstant: 5),
        ])

        let topRow = NSStackView(views: [brandStack, FlexibleSpacerView(minWidth: 4), statusDot])
        topRow.orientation = .horizontal
        topRow.alignment = .centerY
        topRow.distribution = .fill
        topRow.spacing = 0
        topRow.translatesAutoresizingMaskIntoConstraints = false
        topRow.widthAnchor.constraint(equalToConstant: innerWidth).isActive = true

        let titleIndent: CGFloat = 18.5
        let metricsWidth = innerWidth - titleIndent

        emptyLabel.font = NSFont.systemFont(ofSize: 10.5, weight: .regular)
        emptyLabel.textColor = MenuBarPalette.inkQuaternary
        emptyLabel.alignment = .left
        emptyLabel.lineBreakMode = .byTruncatingTail
        emptyLabel.maximumNumberOfLines = 1
        emptyLabel.translatesAutoresizingMaskIntoConstraints = false
        emptyLabel.setContentCompressionResistancePriority(.defaultLow, for: .horizontal)

        emptyWrap.translatesAutoresizingMaskIntoConstraints = false
        emptyWrap.addSubview(emptyLabel)
        NSLayoutConstraint.activate([
            emptyWrap.widthAnchor.constraint(equalToConstant: innerWidth),
            emptyLabel.leadingAnchor.constraint(equalTo: emptyWrap.leadingAnchor, constant: titleIndent),
            emptyLabel.trailingAnchor.constraint(equalTo: emptyWrap.trailingAnchor),
            emptyLabel.topAnchor.constraint(equalTo: emptyWrap.topAnchor),
            emptyLabel.bottomAnchor.constraint(equalTo: emptyWrap.bottomAnchor),
        ])
        emptyWrap.isHidden = true

        configureMetricRow(
            row: primaryRow,
            windowLabel: primaryWindowTagLabel,
            percentLabel: primaryPercentLabel,
            width: metricsWidth
        )
        configureMetricRow(
            row: secondaryRow,
            windowLabel: secondaryWindowTagLabel,
            percentLabel: secondaryPercentLabel,
            width: metricsWidth
        )

        metricsStack.orientation = .vertical
        metricsStack.alignment = .leading
        metricsStack.spacing = 2.5
        metricsStack.translatesAutoresizingMaskIntoConstraints = false
        metricsStack.addArrangedSubview(primaryRow)
        metricsStack.addArrangedSubview(secondaryRow)

        metricsWrap.translatesAutoresizingMaskIntoConstraints = false
        metricsWrap.addSubview(metricsStack)
        NSLayoutConstraint.activate([
            metricsWrap.widthAnchor.constraint(equalToConstant: innerWidth),
            metricsStack.leadingAnchor.constraint(equalTo: metricsWrap.leadingAnchor, constant: titleIndent),
            metricsStack.trailingAnchor.constraint(equalTo: metricsWrap.trailingAnchor),
            metricsStack.topAnchor.constraint(equalTo: metricsWrap.topAnchor),
            metricsStack.bottomAnchor.constraint(equalTo: metricsWrap.bottomAnchor),
        ])

        let rootStack = NSStackView(views: [topRow, metricsWrap, emptyWrap])
        rootStack.orientation = .vertical
        rootStack.alignment = .leading
        rootStack.spacing = 5
        rootStack.translatesAutoresizingMaskIntoConstraints = false
        addSubview(rootStack)

        NSLayoutConstraint.activate([
            rootStack.leadingAnchor.constraint(equalTo: leadingAnchor, constant: 9),
            rootStack.trailingAnchor.constraint(equalTo: trailingAnchor, constant: -9),
            rootStack.topAnchor.constraint(equalTo: topAnchor, constant: 8),
            rootStack.bottomAnchor.constraint(equalTo: bottomAnchor, constant: -8),
        ])
    }

    private func configureMetricRow(
        row: NSStackView,
        windowLabel: NSTextField,
        percentLabel: NSTextField,
        width: CGFloat
    ) {
        windowLabel.font = NSFont.systemFont(ofSize: 10.5, weight: .medium)
        windowLabel.textColor = MenuBarPalette.inkQuaternary
        windowLabel.alignment = .left
        windowLabel.usesSingleLineMode = true
        windowLabel.lineBreakMode = .byClipping
        windowLabel.maximumNumberOfLines = 1
        windowLabel.cell?.wraps = false
        windowLabel.cell?.isScrollable = false
        windowLabel.translatesAutoresizingMaskIntoConstraints = false
        windowLabel.setContentHuggingPriority(.required, for: .horizontal)
        windowLabel.setContentCompressionResistancePriority(.required, for: .horizontal)

        percentLabel.font = NSFont.monospacedDigitSystemFont(ofSize: 10.5, weight: .semibold)
        percentLabel.textColor = MenuBarPalette.inkSecondary
        percentLabel.alignment = .right
        percentLabel.usesSingleLineMode = true
        percentLabel.lineBreakMode = .byClipping
        percentLabel.maximumNumberOfLines = 1
        percentLabel.cell?.wraps = false
        percentLabel.cell?.isScrollable = false
        percentLabel.translatesAutoresizingMaskIntoConstraints = false
        percentLabel.setContentHuggingPriority(.required, for: .horizontal)
        percentLabel.setContentCompressionResistancePriority(.required, for: .horizontal)

        row.orientation = .horizontal
        row.alignment = .firstBaseline
        row.distribution = .fill
        row.spacing = 0
        row.translatesAutoresizingMaskIntoConstraints = false
        row.widthAnchor.constraint(equalToConstant: width).isActive = true
        row.addArrangedSubview(windowLabel)
        row.addArrangedSubview(FlexibleSpacerView(minWidth: 4))
        row.addArrangedSubview(percentLabel)
    }

    private func installTrackingAreaIfNeeded() {
        guard trackingAreaRef == nil else { return }
        let area = NSTrackingArea(
            rect: .zero,
            options: [.mouseEnteredAndExited, .activeAlways, .inVisibleRect],
            owner: self,
            userInfo: nil
        )
        addTrackingArea(area)
        trackingAreaRef = area
    }

    private func removeTrackingAreaIfNeeded() {
        if let trackingAreaRef {
            removeTrackingArea(trackingAreaRef)
            self.trackingAreaRef = nil
        }
    }

    private func applySelectionAndHoverAppearance() {
        effectiveAppearance.performAsCurrentDrawingAppearance {
            guard let layer else { return }
            layer.cornerRadius = 9
            layer.cornerCurve = .continuous
            layer.borderWidth = 0.5

            if isSelectedState {
                layer.backgroundColor = MenuBarPalette.selectedRailFill.cgColor
                layer.borderColor = MenuBarPalette.selectedRailBorder.cgColor
            } else if isPressed {
                layer.backgroundColor = MenuBarPalette.rowPressed.cgColor
                layer.borderColor = NSColor.clear.cgColor
            } else if isHovered {
                layer.backgroundColor = MenuBarPalette.rowHover.cgColor
                layer.borderColor = NSColor.clear.cgColor
            } else {
                layer.backgroundColor = NSColor.clear.cgColor
                layer.borderColor = NSColor.clear.cgColor
            }
        }
    }
}

// MARK: - Standby Account Row (28pt Compact / 38pt With Subline, Zero Layout Shift on Hover)

enum StandbyMetricSubline: Equatable {
    case countdown(String)
    case periodAndCountdown(period: String, duration: String)
    case plainText(String)
}

@MainActor
final class TurnaStandbyAccountRowView: NSControl {
    nonisolated static let compactRowHeight: CGFloat = 28
    nonisolated static let expandedRowHeight: CGFloat = 38
    nonisolated static let rowHeight: CGFloat = compactRowHeight
    private static let metricColumnWidth: CGFloat = 72
    private static let metricColumnGap: CGFloat = 6

    struct RowModel: Equatable {
        let id: AccountID
        let label: String
        let tier: SubscriptionTier
        let tierText: String?
        let identitySubline: String?
        let primaryWindowLabel: String?
        let primaryRemaining: Double?
        let primarySubline: StandbyMetricSubline?
        let secondaryWindowLabel: String?
        let secondaryRemaining: Double?
        let secondarySubline: StandbyMetricSubline?
        let isQuarantined: Bool
        let isDisabled: Bool
        let isSwitching: Bool
        let tooltipText: String

        var isReauthorizableQuarantined: Bool {
            isQuarantined && !isDisabled
        }

        var isInteractive: Bool {
            !isDisabled
        }

        var showsQuotaColumns: Bool {
            !isDisabled && !isQuarantined && primaryRemaining != nil
        }

        var showsIdentitySubline: Bool {
            guard showsQuotaColumns, let identitySubline else { return false }
            return !identitySubline.isEmpty
        }

        var hasVisibleSecondLine: Bool {
            guard showsQuotaColumns else { return false }
            if showsIdentitySubline {
                return true
            }
            if primarySubline != nil {
                return true
            }
            if secondaryRemaining != nil, secondarySubline != nil {
                return true
            }
            return false
        }

        var preferredHeight: CGFloat {
            hasVisibleSecondLine
                ? TurnaStandbyAccountRowView.expandedRowHeight
                : TurnaStandbyAccountRowView.compactRowHeight
        }

        var tightestRemaining: Double? {
            switch (primaryRemaining, secondaryRemaining) {
            case let (p?, s?):
                return min(p, s)
            case let (p?, nil):
                return p
            case let (nil, s?):
                return s
            case (nil, nil):
                return nil
            }
        }
    }

    var onSelect: (() -> Void)?
    var onReauthorizeStandbyAccount: ((AccountID) -> Void)?

    private var model: RowModel
    private let rowWidth: CGFloat
    private var isHovered = false
    private var isPressed = false
    private var isTrackingEnabled = false
    private var trackingAreaRef: NSTrackingArea?

    private let dotView = StatusDotView()
    private let nameLabel = NSTextField(labelWithString: "")
    private let tierInlineLabel = NSTextField(labelWithString: "")
    private let identitySublineWrap = NSView()
    private let identitySublineLabel = NSTextField(labelWithString: "")
    private let statusLabel = NSTextField(labelWithString: "")
    private let leadingMetricColumn = StandbyMetricColumnView(columnWidth: TurnaStandbyAccountRowView.metricColumnWidth)
    private let trailingMetricColumn = StandbyMetricColumnView(columnWidth: TurnaStandbyAccountRowView.metricColumnWidth)
    private let metricsColumnsStack = NSStackView()
    private let rightContainer = NSStackView()
    private var heightConstraint: NSLayoutConstraint?

    init(model: RowModel, rowWidth: CGFloat) {
        self.model = model
        self.rowWidth = rowWidth
        super.init(frame: .zero)
        wantsLayer = true
        translatesAutoresizingMaskIntoConstraints = false
        setAccessibilityRole(.button)
        setupHierarchy()
        applyModel(model)
    }

    @available(*, unavailable)
    required init?(coder: NSCoder) {
        fatalError("init(coder:) has not been implemented")
    }

    override var intrinsicContentSize: NSSize {
        NSSize(width: NSView.noIntrinsicMetric, height: model.preferredHeight)
    }

    func update(model: RowModel) {
        guard self.model != model else { return }
        self.model = model
        applyModel(model)
    }

    func setPanelVisible(_ visible: Bool) {
        isTrackingEnabled = visible
        if visible {
            installTrackingAreaIfNeeded()
        } else {
            removeTrackingAreaIfNeeded()
            if isHovered || isPressed {
                isHovered = false
                isPressed = false
                applyRowBackground()
            }
        }
    }

    override func acceptsFirstMouse(for event: NSEvent?) -> Bool {
        model.isInteractive
    }

    override func updateTrackingAreas() {
        super.updateTrackingAreas()
        removeTrackingAreaIfNeeded()
        if isTrackingEnabled {
            installTrackingAreaIfNeeded()
        }
    }

    override func viewDidChangeEffectiveAppearance() {
        super.viewDidChangeEffectiveAppearance()
        applyRowBackground()
        applyStatusOrMetrics()
    }

    override func mouseEntered(with event: NSEvent) {
        super.mouseEntered(with: event)
        guard model.isInteractive else { return }
        isHovered = true
        applyRowBackground()
    }

    override func mouseExited(with event: NSEvent) {
        super.mouseExited(with: event)
        isHovered = false
        isPressed = false
        applyRowBackground()
    }

    override func mouseDown(with event: NSEvent) {
        guard model.isInteractive else { return }
        isPressed = true
        applyRowBackground()
    }

    override func mouseUp(with event: NSEvent) {
        guard model.isInteractive else {
            isPressed = false
            return
        }
        let localPoint = convert(event.locationInWindow, from: nil)
        let shouldFire = isPressed && bounds.contains(localPoint)
        isPressed = false
        applyRowBackground()
        if shouldFire {
            if model.isReauthorizableQuarantined {
                onReauthorizeStandbyAccount?(model.id)
            } else {
                onSelect?()
            }
        }
    }

    override func accessibilityPerformPress() -> Bool {
        guard model.isInteractive else { return false }
        if model.isReauthorizableQuarantined {
            onReauthorizeStandbyAccount?(model.id)
        } else {
            onSelect?()
        }
        return true
    }

    private func setupHierarchy() {
        dotView.translatesAutoresizingMaskIntoConstraints = false
        NSLayoutConstraint.activate([
            dotView.widthAnchor.constraint(equalToConstant: 5.5),
            dotView.heightAnchor.constraint(equalToConstant: 5.5),
        ])

        nameLabel.font = NSFont.systemFont(ofSize: 12, weight: .medium)
        nameLabel.textColor = MenuBarPalette.inkPrimary
        nameLabel.usesSingleLineMode = true
        nameLabel.lineBreakMode = .byTruncatingMiddle
        nameLabel.maximumNumberOfLines = 1
        nameLabel.cell?.wraps = false
        nameLabel.cell?.isScrollable = false
        nameLabel.setContentHuggingPriority(.defaultHigh, for: .horizontal)
        nameLabel.setContentCompressionResistancePriority(.defaultLow, for: .horizontal)
        let minNameWidth = nameLabel.widthAnchor.constraint(greaterThanOrEqualToConstant: 44)
        minNameWidth.priority = .defaultHigh
        minNameWidth.isActive = true

        tierInlineLabel.font = NSFont.systemFont(ofSize: 11, weight: .regular)
        tierInlineLabel.textColor = MenuBarPalette.inkTertiary
        tierInlineLabel.usesSingleLineMode = true
        tierInlineLabel.lineBreakMode = .byClipping
        tierInlineLabel.maximumNumberOfLines = 1
        tierInlineLabel.cell?.wraps = false
        tierInlineLabel.cell?.isScrollable = false
        tierInlineLabel.translatesAutoresizingMaskIntoConstraints = false
        tierInlineLabel.setContentHuggingPriority(.required, for: .horizontal)
        tierInlineLabel.setContentCompressionResistancePriority(.defaultHigh, for: .horizontal)
        tierInlineLabel.isHidden = true

        let leftTopRow = NSStackView(views: [dotView, nameLabel, tierInlineLabel])
        leftTopRow.orientation = .horizontal
        leftTopRow.alignment = .centerY
        leftTopRow.spacing = 6
        leftTopRow.setCustomSpacing(4, after: nameLabel)
        leftTopRow.translatesAutoresizingMaskIntoConstraints = false
        leftTopRow.setContentHuggingPriority(.defaultHigh, for: .horizontal)
        leftTopRow.setContentCompressionResistancePriority(.defaultLow, for: .horizontal)

        identitySublineLabel.font = NSFont.systemFont(ofSize: 10, weight: .regular)
        identitySublineLabel.textColor = MenuBarPalette.inkTertiary
        identitySublineLabel.usesSingleLineMode = true
        identitySublineLabel.lineBreakMode = .byTruncatingTail
        identitySublineLabel.maximumNumberOfLines = 1
        identitySublineLabel.cell?.wraps = false
        identitySublineLabel.cell?.isScrollable = false
        identitySublineLabel.translatesAutoresizingMaskIntoConstraints = false
        identitySublineLabel.setContentCompressionResistancePriority(.defaultLow, for: .horizontal)

        identitySublineWrap.translatesAutoresizingMaskIntoConstraints = false
        identitySublineWrap.addSubview(identitySublineLabel)
        NSLayoutConstraint.activate([
            identitySublineWrap.heightAnchor.constraint(equalToConstant: 13),
            identitySublineLabel.leadingAnchor.constraint(equalTo: identitySublineWrap.leadingAnchor, constant: 11.5),
            identitySublineLabel.trailingAnchor.constraint(lessThanOrEqualTo: identitySublineWrap.trailingAnchor),
            identitySublineLabel.centerYAnchor.constraint(equalTo: identitySublineWrap.centerYAnchor),
        ])
        identitySublineWrap.isHidden = true

        let leftStack = NSStackView(views: [leftTopRow, identitySublineWrap])
        leftStack.orientation = .vertical
        leftStack.alignment = .leading
        leftStack.spacing = 2
        leftStack.translatesAutoresizingMaskIntoConstraints = false
        leftStack.setContentHuggingPriority(.defaultHigh, for: .horizontal)
        leftStack.setContentCompressionResistancePriority(.defaultLow, for: .horizontal)

        statusLabel.font = NSFont.monospacedDigitSystemFont(ofSize: 11, weight: .regular)
        statusLabel.alignment = .right
        statusLabel.usesSingleLineMode = true
        statusLabel.lineBreakMode = .byClipping
        statusLabel.maximumNumberOfLines = 1
        statusLabel.cell?.wraps = false
        statusLabel.cell?.isScrollable = false
        statusLabel.translatesAutoresizingMaskIntoConstraints = false
        statusLabel.setContentHuggingPriority(.required, for: .horizontal)
        statusLabel.setContentCompressionResistancePriority(.required, for: .horizontal)
        statusLabel.isHidden = true

        metricsColumnsStack.orientation = .horizontal
        metricsColumnsStack.alignment = .top
        metricsColumnsStack.spacing = Self.metricColumnGap
        metricsColumnsStack.translatesAutoresizingMaskIntoConstraints = false
        metricsColumnsStack.setContentHuggingPriority(.required, for: .horizontal)
        metricsColumnsStack.setContentCompressionResistancePriority(.required, for: .horizontal)
        metricsColumnsStack.addArrangedSubview(leadingMetricColumn)
        metricsColumnsStack.addArrangedSubview(trailingMetricColumn)

        rightContainer.orientation = .horizontal
        rightContainer.alignment = .centerY
        rightContainer.spacing = 0
        rightContainer.translatesAutoresizingMaskIntoConstraints = false
        rightContainer.setContentHuggingPriority(.required, for: .horizontal)
        rightContainer.setContentCompressionResistancePriority(.required, for: .horizontal)
        rightContainer.addArrangedSubview(statusLabel)
        rightContainer.addArrangedSubview(metricsColumnsStack)

        let innerWidth = rowWidth - 14

        let rowStack = NSStackView(views: [leftStack, FlexibleSpacerView(minWidth: 6), rightContainer])
        rowStack.orientation = .horizontal
        rowStack.alignment = .centerY
        rowStack.distribution = .fill
        rowStack.spacing = 0
        rowStack.translatesAutoresizingMaskIntoConstraints = false
        rowStack.widthAnchor.constraint(equalToConstant: innerWidth).isActive = true
        addSubview(rowStack)

        let rowHeightConstraint = heightAnchor.constraint(equalToConstant: model.preferredHeight)
        heightConstraint = rowHeightConstraint

        NSLayoutConstraint.activate([
            widthAnchor.constraint(equalToConstant: rowWidth),
            rowHeightConstraint,
            rowStack.leadingAnchor.constraint(equalTo: leadingAnchor, constant: 7),
            rowStack.trailingAnchor.constraint(equalTo: trailingAnchor, constant: -7),
            rowStack.centerYAnchor.constraint(equalTo: centerYAnchor),
        ])
    }

    private func applyModel(_ model: RowModel) {
        nameLabel.stringValue = model.label
        nameLabel.textColor = (model.isDisabled || model.isQuarantined)
            ? MenuBarPalette.inkSecondary
            : MenuBarPalette.inkPrimary

        if let tierText = model.tierText, !tierText.isEmpty {
            tierInlineLabel.stringValue = "· \(tierText)"
            tierInlineLabel.isHidden = false
        } else {
            tierInlineLabel.stringValue = ""
            tierInlineLabel.isHidden = true
        }

        if model.showsIdentitySubline, let subline = model.identitySubline {
            identitySublineLabel.stringValue = subline
            identitySublineWrap.isHidden = false
        } else {
            identitySublineLabel.stringValue = ""
            identitySublineWrap.isHidden = true
        }

        let targetHeight = model.preferredHeight
        if heightConstraint?.constant != targetHeight {
            heightConstraint?.constant = targetHeight
            invalidateIntrinsicContentSize()
        }

        dotView.dotColor = MenuBarPalette.standbyDotColor(
            remainingFraction: model.tightestRemaining,
            isQuarantined: model.isQuarantined,
            isDisabled: model.isDisabled
        )

        if model.isDisabled {
            alphaValue = 0.65
        } else if model.isQuarantined {
            alphaValue = 0.88
        } else if model.isSwitching {
            alphaValue = 0.72
        } else {
            alphaValue = 1.0
        }

        toolTip = model.tooltipText
        setAccessibilityLabel(model.tooltipText)
        isEnabled = model.isInteractive

        if !model.isInteractive {
            isHovered = false
            isPressed = false
        }

        applyStatusOrMetrics()
        applyRowBackground()
    }

    private func applyStatusOrMetrics() {
        if !model.showsQuotaColumns {
            statusLabel.isHidden = false
            metricsColumnsStack.isHidden = true

            effectiveAppearance.performAsCurrentDrawingAppearance {
                let baseFont = NSFont.monospacedDigitSystemFont(ofSize: 11, weight: .regular)
                let emphasizedFont = NSFont.monospacedDigitSystemFont(ofSize: 11, weight: .medium)

                if model.isDisabled {
                    statusLabel.attributedStringValue = NSAttributedString(
                        string: String(localized: "Disabled"),
                        attributes: [
                            .font: baseFont,
                            .foregroundColor: MenuBarPalette.inkTertiary,
                        ]
                    )
                } else if model.isQuarantined {
                    statusLabel.attributedStringValue = NSAttributedString(
                        string: String(localized: "Re-auth needed"),
                        attributes: [
                            .font: emphasizedFont,
                            .foregroundColor: MenuBarPalette.semanticDanger,
                        ]
                    )
                } else if model.isSwitching {
                    statusLabel.attributedStringValue = NSAttributedString(
                        string: String(localized: "Switching…"),
                        attributes: [
                            .font: baseFont,
                            .foregroundColor: MenuBarPalette.inkTertiary,
                        ]
                    )
                } else {
                    statusLabel.attributedStringValue = NSAttributedString(
                        string: "—",
                        attributes: [
                            .font: baseFont,
                            .foregroundColor: MenuBarPalette.inkTertiary,
                        ]
                    )
                }
            }
            return
        }

        guard let primary = model.primaryRemaining else { return }

        statusLabel.isHidden = true
        metricsColumnsStack.isHidden = false

        if let secondary = model.secondaryRemaining {
            leadingMetricColumn.isHidden = false
            leadingMetricColumn.update(
                windowLabel: model.primaryWindowLabel,
                remainingFraction: primary,
                subline: model.primarySubline
            )

            trailingMetricColumn.isHidden = false
            trailingMetricColumn.update(
                windowLabel: model.secondaryWindowLabel,
                remainingFraction: secondary,
                subline: model.secondarySubline
            )
        } else {
            // Single-window accounts hide Col 1 so Col 2 pins to the trailing edge
            // and aligns vertically with every dual-window account's weekly column.
            leadingMetricColumn.isHidden = true

            trailingMetricColumn.isHidden = false
            trailingMetricColumn.update(
                windowLabel: model.primaryWindowLabel,
                remainingFraction: primary,
                subline: model.primarySubline
            )
        }
    }

    private func installTrackingAreaIfNeeded() {
        guard trackingAreaRef == nil else { return }
        let area = NSTrackingArea(
            rect: .zero,
            options: [.mouseEnteredAndExited, .activeAlways, .inVisibleRect],
            owner: self,
            userInfo: nil
        )
        addTrackingArea(area)
        trackingAreaRef = area
    }

    private func removeTrackingAreaIfNeeded() {
        if let trackingAreaRef {
            removeTrackingArea(trackingAreaRef)
            self.trackingAreaRef = nil
        }
    }

    private func applyRowBackground() {
        effectiveAppearance.performAsCurrentDrawingAppearance {
            guard let layer else { return }
            layer.cornerRadius = 7
            layer.cornerCurve = .continuous
            if !model.isInteractive {
                layer.backgroundColor = NSColor.clear.cgColor
            } else if isPressed {
                layer.backgroundColor = MenuBarPalette.rowPressed.cgColor
            } else if isHovered {
                layer.backgroundColor = MenuBarPalette.rowHover.cgColor
            } else {
                layer.backgroundColor = NSColor.clear.cgColor
            }
        }
    }
}

@MainActor
private final class StandbyMetricColumnView: NSView {
    private let columnWidth: CGFloat

    private var windowLabelText: String?
    private var remainingFraction: Double = 0.0
    private var sublineContent: StandbyMetricSubline?

    private let topLabel = NSTextField(labelWithString: "")
    private let sublineLabel = NSTextField(labelWithString: "")

    init(columnWidth: CGFloat) {
        self.columnWidth = columnWidth
        super.init(frame: .zero)
        translatesAutoresizingMaskIntoConstraints = false
        setupHierarchy()
    }

    @available(*, unavailable)
    required init?(coder: NSCoder) {
        fatalError("init(coder:) has not been implemented")
    }

    func update(windowLabel: String?, remainingFraction: Double, subline: StandbyMetricSubline?) {
        self.windowLabelText = windowLabel
        self.remainingFraction = remainingFraction
        self.sublineContent = subline

        applyTopAttributedString()

        switch subline {
        case nil:
            sublineLabel.stringValue = ""
            sublineLabel.isHidden = true

        case let .countdown(duration):
            sublineLabel.stringValue = duration
            sublineLabel.isHidden = duration.isEmpty

        case let .periodAndCountdown(period, duration):
            sublineLabel.stringValue = "\(period) · \(duration)"
            sublineLabel.isHidden = false

        case let .plainText(text):
            sublineLabel.stringValue = text
            sublineLabel.isHidden = text.isEmpty
        }
    }

    override func viewDidChangeEffectiveAppearance() {
        super.viewDidChangeEffectiveAppearance()
        applyTopAttributedString()
    }

    private func setupHierarchy() {
        widthAnchor.constraint(equalToConstant: columnWidth).isActive = true

        topLabel.alignment = .right
        topLabel.usesSingleLineMode = true
        topLabel.lineBreakMode = .byClipping
        topLabel.maximumNumberOfLines = 1
        topLabel.cell?.wraps = false
        topLabel.cell?.isScrollable = false
        topLabel.translatesAutoresizingMaskIntoConstraints = false
        topLabel.widthAnchor.constraint(equalToConstant: columnWidth).isActive = true

        sublineLabel.font = NSFont.monospacedDigitSystemFont(ofSize: 10, weight: .regular)
        sublineLabel.textColor = MenuBarPalette.inkQuaternary
        sublineLabel.alignment = .right
        sublineLabel.usesSingleLineMode = true
        sublineLabel.lineBreakMode = .byClipping
        sublineLabel.maximumNumberOfLines = 1
        sublineLabel.cell?.wraps = false
        sublineLabel.cell?.isScrollable = false
        sublineLabel.translatesAutoresizingMaskIntoConstraints = false
        sublineLabel.widthAnchor.constraint(equalToConstant: columnWidth).isActive = true
        sublineLabel.heightAnchor.constraint(equalToConstant: 12.5).isActive = true
        sublineLabel.isHidden = true

        let columnStack = NSStackView(views: [topLabel, sublineLabel])
        columnStack.orientation = .vertical
        columnStack.alignment = .trailing
        columnStack.spacing = 1.5
        columnStack.translatesAutoresizingMaskIntoConstraints = false
        addSubview(columnStack)

        NSLayoutConstraint.activate([
            columnStack.leadingAnchor.constraint(equalTo: leadingAnchor),
            columnStack.trailingAnchor.constraint(equalTo: trailingAnchor),
            columnStack.topAnchor.constraint(equalTo: topAnchor),
            columnStack.bottomAnchor.constraint(equalTo: bottomAnchor),
        ])
    }

    private func applyTopAttributedString() {
        effectiveAppearance.performAsCurrentDrawingAppearance {
            let tagFont = NSFont.systemFont(ofSize: 10, weight: .regular)
            let percentFont = NSFont.monospacedDigitSystemFont(ofSize: 11.5, weight: .semibold)
            let percentColor = MenuBarPalette.percentTextColor(
                remainingFraction: remainingFraction,
                isQuarantined: false,
                defaultColor: MenuBarPalette.inkPrimary
            )
            let percentText = TurnaFormatting.compactPercentText(remainingFraction: remainingFraction)

            let paragraphStyle = NSMutableParagraphStyle()
            paragraphStyle.alignment = .right
            paragraphStyle.lineBreakMode = .byClipping

            let attributed = NSMutableAttributedString()
            if let tag = windowLabelText, !tag.isEmpty {
                attributed.append(NSAttributedString(
                    string: "\(tag) ",
                    attributes: [
                        .font: tagFont,
                        .foregroundColor: MenuBarPalette.inkTertiary,
                        .paragraphStyle: paragraphStyle,
                    ]
                ))
            }
            attributed.append(NSAttributedString(
                string: percentText,
                attributes: [
                    .font: percentFont,
                    .foregroundColor: percentColor,
                    .paragraphStyle: paragraphStyle,
                ]
            ))
            topLabel.attributedStringValue = attributed
        }
    }
}

// MARK: - Right Detail Canvas (336pt Split-Rail Detail Inspector)

@MainActor
final class MenuBarProviderDetailView: NSView {
    static let detailWidth: CGFloat = MenuBarPanel.panelWidth - MenuBarController.leftRailWidth
    private static let horizontalInset: CGFloat = 13
    static let contentWidth: CGFloat = detailWidth - (horizontalInset * 2)
    private static let standbyRowBleed: CGFloat = 7
    private static let standbyRowWidth: CGFloat = contentWidth + (standbyRowBleed * 2)
    private static let outerStackInset: CGFloat = horizontalInset - standbyRowBleed
    private static let topInset: CGFloat = 12
    private static let bottomInset: CGFloat = 10
    private static let maxVisibleStandbyRows = 4
    private static let standbyRowSpacing: CGFloat = 2

    struct DetailState: Equatable {
        let provider: ProviderID
        let accounts: [AccountProfile]
        let activeAccountID: AccountID?
        let providerSnapshots: [AccountID: QuotaSnapshot]
        let activeAccountError: String?
        let policy: AutoSwitchPolicy
        let isSwitching: Bool
        let isRefreshing: Bool
        let rollbackNotice: SwitchRollbackNotice?
        let providerError: String?
        let splitBrainWarning: String?
        let hasDesktopRestartAdvisory: Bool
        let referenceMinuteBucket: Int
    }

    private enum StatusActionKind: Equatable {
        case dismissRollback
        case reauthorizeAccount(AccountID)
        case openMainWindow
        case restartCodexDesktop
        case dismissDesktopRestartAdvisory
        case retryRefresh
    }

    private enum StatusTone: Equatable {
        case amber
        case coral
    }

    private struct StatusNotice: Equatable {
        let message: String
        let actionTitle: String
        let actionKind: StatusActionKind
        let tone: StatusTone
        let coversMissingQuota: Bool
    }

    var onSelectAccount: ((ProviderID, AccountID) -> Void)?
    var onToggleAutoSwitch: ((ProviderID, Bool) -> Void)?
    var onOpenMainWindow: ((ProviderID) -> Void)?
    var onAddAccount: ((ProviderID) -> Void)?
    var onReauthorizeAccount: ((ProviderID, AccountID) -> Void)?
    var onDismissRollback: ((ProviderID) -> Void)?
    var onRestartCodexDesktop: (() -> Void)?
    var onDismissDesktopRestartAdvisory: ((ProviderID) -> Void)?
    var onRetryRefresh: ((ProviderID) -> Void)?

    private var currentProvider: ProviderID = .claude
    private var lastState: DetailState?
    private var lastStandbyProvider: ProviderID?
    private var lastStandbyModels: [TurnaStandbyAccountRowView.RowModel] = []
    private var standbyRowViews: [TurnaStandbyAccountRowView] = []
    private var currentStatusAction: StatusActionKind?
    private var isPanelVisible = false

    // Empty state container
    private let emptyContainer = NSView()
    private let emptyTitleLabel = NSTextField(labelWithString: "")
    private let emptyBodyLabel = NSTextField(wrappingLabelWithString: "")
    private let addAccountButton = TurnaActionPillButton(title: String(localized: "Add Account…"))

    // Populated state stack
    private let populatedStack = NSStackView()

    // 1) Header row
    private let headerRow = NSStackView()
    private let activeAccountLabel = NSTextField(labelWithString: "")
    private let activeTierBadge = TurnaTierCapsuleView(style: .header)
    private let autoSwitchLabel = NSTextField(labelWithString: String(localized: "Auto-Switch"))
    private let autoSwitchControl = TurnaMiniSwitch()

    // 2) Optional calm status banner
    private let statusBanner = StatusBannerView()

    // 3) Always-visible quota block (5h + 7d + optional Antigravity 1P/3P dual-pool rows + 1-line subline, or degraded fallback)
    private let quotaBlockStack = NSStackView()
    private let primaryPoolHeader = NSTextField(labelWithString: "")
    private let primaryQuotaRow = QuotaMetricRowView()
    private let secondaryQuotaRow = QuotaMetricRowView()
    private let secondaryPoolHeader = NSTextField(labelWithString: "")
    private let secondaryPoolPrimaryRow = QuotaMetricRowView()
    private let secondaryPoolSecondaryRow = QuotaMetricRowView()
    private let unavailableContainer = NSStackView()
    private let unavailableTitleLabel = NSTextField(labelWithString: String(localized: "Quota unavailable"))
    private let unavailableDetailLabel = NSTextField(wrappingLabelWithString: "")
    private let sublineLabel = NSTextField(labelWithString: "")

    // 4) Standby accounts section (hairline + header + capped static/scrollable list)
    private let standbySection = NSStackView()
    private let standbyDivider = TurnaHairlineView(orientation: .horizontal)
    private let standbyHeaderLabel = NSTextField(labelWithString: "")
    private let standbyScrollView = NSScrollView()
    private let standbyDocumentView = FlippedDocumentView()
    private let standbyRowsStack = NSStackView()
    private var standbyScrollHeightConstraint: NSLayoutConstraint?

    override init(frame frameRect: NSRect) {
        super.init(frame: frameRect)
        translatesAutoresizingMaskIntoConstraints = false
        setupHierarchy()
        wireCallbacks()
    }

    @available(*, unavailable)
    required init?(coder: NSCoder) {
        fatalError("init(coder:) has not been implemented")
    }

    override var isFlipped: Bool {
        true
    }

    /// Deterministic height required by the active detail content (empty or populated).
    var preferredHeight: CGFloat {
        layoutSubtreeIfNeeded()
        if !emptyContainer.isHidden {
            return emptyContainer.fittingSize.height + Self.topInset + Self.bottomInset
        }
        return populatedStack.fittingSize.height + Self.topInset + Self.bottomInset
    }

    func update(state: DetailState, now: Date) {
        if lastState == state {
            return
        }
        let providerChanged = currentProvider != state.provider
        lastState = state
        currentProvider = state.provider

        if state.accounts.isEmpty {
            applyEmptyState(for: state.provider)
        } else {
            applyPopulatedState(state, now: now, providerChanged: providerChanged)
        }
    }

    func setPanelVisible(_ visible: Bool) {
        isPanelVisible = visible
        addAccountButton.setTrackingEnabled(visible)
        statusBanner.setTrackingEnabled(visible)
        for row in standbyRowViews {
            row.setPanelVisible(visible)
        }
    }

    func teardown() {
        setPanelVisible(false)
        clearStandbyRows()
        onSelectAccount = nil
        onToggleAutoSwitch = nil
        onOpenMainWindow = nil
        onAddAccount = nil
        onReauthorizeAccount = nil
        onDismissRollback = nil
        onRestartCodexDesktop = nil
        onDismissDesktopRestartAdvisory = nil
        onRetryRefresh = nil
    }

    // MARK: - Setup

    private func setupHierarchy() {
        // Empty state
        emptyContainer.translatesAutoresizingMaskIntoConstraints = false
        emptyContainer.isHidden = true
        addSubview(emptyContainer)

        emptyTitleLabel.font = NSFont.systemFont(ofSize: 13.5, weight: .semibold)
        emptyTitleLabel.textColor = MenuBarPalette.inkPrimary
        emptyTitleLabel.lineBreakMode = .byTruncatingTail
        emptyTitleLabel.maximumNumberOfLines = 1
        emptyTitleLabel.setContentCompressionResistancePriority(.defaultLow, for: .horizontal)

        emptyBodyLabel.font = NSFont.systemFont(ofSize: 11.5, weight: .regular)
        emptyBodyLabel.textColor = MenuBarPalette.inkSecondary
        emptyBodyLabel.maximumNumberOfLines = 3
        emptyBodyLabel.lineBreakMode = .byWordWrapping
        emptyBodyLabel.cell?.truncatesLastVisibleLine = true
        emptyBodyLabel.preferredMaxLayoutWidth = Self.contentWidth - 8

        let emptyStack = NSStackView(views: [emptyTitleLabel, emptyBodyLabel, addAccountButton])
        emptyStack.orientation = .vertical
        emptyStack.alignment = .leading
        emptyStack.spacing = 6
        emptyStack.setCustomSpacing(12, after: emptyBodyLabel)
        emptyStack.setHuggingPriority(.required, for: .vertical)
        emptyStack.translatesAutoresizingMaskIntoConstraints = false
        emptyContainer.addSubview(emptyStack)

        let emptyBottomConstraint = emptyContainer.bottomAnchor.constraint(
            lessThanOrEqualTo: bottomAnchor,
            constant: -Self.bottomInset
        )
        emptyBottomConstraint.priority = .defaultHigh

        NSLayoutConstraint.activate([
            emptyContainer.leadingAnchor.constraint(equalTo: leadingAnchor, constant: Self.horizontalInset),
            emptyContainer.trailingAnchor.constraint(equalTo: trailingAnchor, constant: -Self.horizontalInset),
            emptyContainer.topAnchor.constraint(equalTo: topAnchor, constant: Self.topInset),
            emptyBottomConstraint,
            emptyStack.leadingAnchor.constraint(equalTo: emptyContainer.leadingAnchor, constant: 4),
            emptyStack.trailingAnchor.constraint(equalTo: emptyContainer.trailingAnchor, constant: -4),
            emptyStack.topAnchor.constraint(equalTo: emptyContainer.topAnchor, constant: 18),
            emptyStack.bottomAnchor.constraint(equalTo: emptyContainer.bottomAnchor, constant: -12),
        ])

        // Populated vertical stack (324pt centered inside 336pt detail canvas: 310pt children at x=13...323, 324pt children at x=6...330)
        populatedStack.orientation = .vertical
        populatedStack.alignment = .centerX
        populatedStack.spacing = 10
        populatedStack.setHuggingPriority(.required, for: .vertical)
        populatedStack.translatesAutoresizingMaskIntoConstraints = false
        addSubview(populatedStack)

        let populatedBottomConstraint = populatedStack.bottomAnchor.constraint(
            lessThanOrEqualTo: bottomAnchor,
            constant: -Self.bottomInset
        )
        populatedBottomConstraint.priority = .defaultHigh

        NSLayoutConstraint.activate([
            populatedStack.leadingAnchor.constraint(equalTo: leadingAnchor, constant: Self.outerStackInset),
            populatedStack.trailingAnchor.constraint(equalTo: trailingAnchor, constant: -Self.outerStackInset),
            populatedStack.topAnchor.constraint(equalTo: topAnchor, constant: Self.topInset),
            populatedBottomConstraint,
        ])

        // 1) Header row
        activeAccountLabel.font = NSFont.systemFont(ofSize: 13, weight: .semibold)
        activeAccountLabel.textColor = MenuBarPalette.inkPrimary
        activeAccountLabel.usesSingleLineMode = true
        activeAccountLabel.lineBreakMode = .byTruncatingMiddle
        activeAccountLabel.maximumNumberOfLines = 1
        activeAccountLabel.cell?.wraps = false
        activeAccountLabel.cell?.isScrollable = false
        activeAccountLabel.setContentHuggingPriority(.defaultHigh, for: .horizontal)
        activeAccountLabel.setContentCompressionResistancePriority(.defaultLow, for: .horizontal)

        let identityStack = NSStackView(views: [activeAccountLabel, activeTierBadge])
        identityStack.orientation = .horizontal
        identityStack.alignment = .centerY
        identityStack.spacing = 6
        identityStack.translatesAutoresizingMaskIntoConstraints = false
        identityStack.setContentHuggingPriority(.defaultHigh, for: .horizontal)
        identityStack.setContentCompressionResistancePriority(.defaultLow, for: .horizontal)

        autoSwitchLabel.font = NSFont.systemFont(ofSize: 11, weight: .medium)
        autoSwitchLabel.textColor = MenuBarPalette.inkTertiary
        autoSwitchLabel.lineBreakMode = .byClipping
        autoSwitchLabel.maximumNumberOfLines = 1
        autoSwitchLabel.setContentHuggingPriority(.required, for: .horizontal)
        autoSwitchLabel.setContentCompressionResistancePriority(.required, for: .horizontal)

        let autoStack = NSStackView(views: [autoSwitchLabel, autoSwitchControl])
        autoStack.orientation = .horizontal
        autoStack.alignment = .centerY
        autoStack.spacing = 6
        autoStack.translatesAutoresizingMaskIntoConstraints = false
        autoStack.setContentHuggingPriority(.required, for: .horizontal)
        autoStack.setContentCompressionResistancePriority(.required, for: .horizontal)

        headerRow.orientation = .horizontal
        headerRow.alignment = .centerY
        headerRow.distribution = .fill
        headerRow.spacing = 0
        headerRow.translatesAutoresizingMaskIntoConstraints = false
        headerRow.widthAnchor.constraint(equalToConstant: Self.contentWidth).isActive = true
        headerRow.addArrangedSubview(identityStack)
        headerRow.addArrangedSubview(FlexibleSpacerView(minWidth: 8))
        headerRow.addArrangedSubview(autoStack)

        populatedStack.addArrangedSubview(headerRow)

        // 2) Status banner
        statusBanner.translatesAutoresizingMaskIntoConstraints = false
        statusBanner.widthAnchor.constraint(equalToConstant: Self.contentWidth).isActive = true
        statusBanner.isHidden = true
        populatedStack.addArrangedSubview(statusBanner)

        // 3) Quota block
        quotaBlockStack.orientation = .vertical
        quotaBlockStack.alignment = .leading
        quotaBlockStack.spacing = 7
        quotaBlockStack.translatesAutoresizingMaskIntoConstraints = false
        quotaBlockStack.widthAnchor.constraint(equalToConstant: Self.contentWidth).isActive = true

        Self.configurePoolHeaderLabel(primaryPoolHeader, width: Self.contentWidth)
        Self.configurePoolHeaderLabel(secondaryPoolHeader, width: Self.contentWidth)

        primaryQuotaRow.translatesAutoresizingMaskIntoConstraints = false
        primaryQuotaRow.widthAnchor.constraint(equalToConstant: Self.contentWidth).isActive = true
        secondaryQuotaRow.translatesAutoresizingMaskIntoConstraints = false
        secondaryQuotaRow.widthAnchor.constraint(equalToConstant: Self.contentWidth).isActive = true
        secondaryPoolPrimaryRow.translatesAutoresizingMaskIntoConstraints = false
        secondaryPoolPrimaryRow.widthAnchor.constraint(equalToConstant: Self.contentWidth).isActive = true
        secondaryPoolPrimaryRow.isHidden = true
        secondaryPoolSecondaryRow.translatesAutoresizingMaskIntoConstraints = false
        secondaryPoolSecondaryRow.widthAnchor.constraint(equalToConstant: Self.contentWidth).isActive = true
        secondaryPoolSecondaryRow.isHidden = true

        unavailableTitleLabel.font = NSFont.systemFont(ofSize: 12, weight: .medium)
        unavailableTitleLabel.textColor = MenuBarPalette.inkSecondary
        unavailableTitleLabel.lineBreakMode = .byTruncatingTail
        unavailableTitleLabel.maximumNumberOfLines = 1
        unavailableTitleLabel.setContentCompressionResistancePriority(.defaultLow, for: .horizontal)

        unavailableDetailLabel.font = NSFont.systemFont(ofSize: 11, weight: .regular)
        unavailableDetailLabel.textColor = MenuBarPalette.inkTertiary
        unavailableDetailLabel.maximumNumberOfLines = 2
        unavailableDetailLabel.lineBreakMode = .byWordWrapping
        unavailableDetailLabel.cell?.truncatesLastVisibleLine = true
        unavailableDetailLabel.preferredMaxLayoutWidth = Self.contentWidth
        unavailableDetailLabel.setContentCompressionResistancePriority(.defaultLow, for: .horizontal)

        unavailableContainer.orientation = .vertical
        unavailableContainer.alignment = .leading
        unavailableContainer.spacing = 2
        unavailableContainer.translatesAutoresizingMaskIntoConstraints = false
        unavailableContainer.widthAnchor.constraint(equalToConstant: Self.contentWidth).isActive = true
        unavailableContainer.addArrangedSubview(unavailableTitleLabel)
        unavailableContainer.addArrangedSubview(unavailableDetailLabel)
        unavailableContainer.isHidden = true

        sublineLabel.font = NSFont.monospacedDigitSystemFont(ofSize: 11, weight: .regular)
        sublineLabel.textColor = MenuBarPalette.inkTertiary
        sublineLabel.alignment = .left
        sublineLabel.lineBreakMode = .byTruncatingTail
        sublineLabel.maximumNumberOfLines = 1
        sublineLabel.translatesAutoresizingMaskIntoConstraints = false
        sublineLabel.setContentHuggingPriority(.defaultLow, for: .horizontal)
        sublineLabel.setContentCompressionResistancePriority(.defaultLow, for: .horizontal)
        sublineLabel.widthAnchor.constraint(equalToConstant: Self.contentWidth).isActive = true
        sublineLabel.isHidden = true

        quotaBlockStack.addArrangedSubview(primaryPoolHeader)
        quotaBlockStack.addArrangedSubview(primaryQuotaRow)
        quotaBlockStack.addArrangedSubview(secondaryQuotaRow)
        quotaBlockStack.addArrangedSubview(secondaryPoolHeader)
        quotaBlockStack.addArrangedSubview(secondaryPoolPrimaryRow)
        quotaBlockStack.addArrangedSubview(secondaryPoolSecondaryRow)
        quotaBlockStack.addArrangedSubview(unavailableContainer)
        quotaBlockStack.addArrangedSubview(sublineLabel)

        quotaBlockStack.setCustomSpacing(4, after: primaryPoolHeader)
        quotaBlockStack.setCustomSpacing(4, after: secondaryPoolHeader)

        populatedStack.addArrangedSubview(quotaBlockStack)

        // 4) Standby section
        standbyDivider.widthAnchor.constraint(equalToConstant: Self.contentWidth).isActive = true

        standbyHeaderLabel.font = NSFont.systemFont(ofSize: 10.5, weight: .medium)
        standbyHeaderLabel.textColor = MenuBarPalette.inkTertiary
        standbyHeaderLabel.alignment = .left
        standbyHeaderLabel.lineBreakMode = .byClipping
        standbyHeaderLabel.maximumNumberOfLines = 1

        let standbyHeaderWrap = NSView()
        standbyHeaderWrap.translatesAutoresizingMaskIntoConstraints = false
        standbyHeaderLabel.translatesAutoresizingMaskIntoConstraints = false
        standbyHeaderWrap.addSubview(standbyHeaderLabel)
        NSLayoutConstraint.activate([
            standbyHeaderWrap.widthAnchor.constraint(equalToConstant: Self.contentWidth),
            standbyHeaderLabel.leadingAnchor.constraint(equalTo: standbyHeaderWrap.leadingAnchor),
            standbyHeaderLabel.trailingAnchor.constraint(equalTo: standbyHeaderWrap.trailingAnchor),
            standbyHeaderLabel.topAnchor.constraint(equalTo: standbyHeaderWrap.topAnchor),
            standbyHeaderLabel.bottomAnchor.constraint(equalTo: standbyHeaderWrap.bottomAnchor, constant: -2),
        ])

        standbyRowsStack.orientation = .vertical
        standbyRowsStack.alignment = .leading
        standbyRowsStack.spacing = Self.standbyRowSpacing
        standbyRowsStack.translatesAutoresizingMaskIntoConstraints = false

        standbyDocumentView.translatesAutoresizingMaskIntoConstraints = true
        standbyDocumentView.autoresizingMask = [.width]
        standbyDocumentView.frame = NSRect(x: 0, y: 0, width: Self.standbyRowWidth, height: 0)
        standbyDocumentView.addSubview(standbyRowsStack)

        standbyScrollView.translatesAutoresizingMaskIntoConstraints = false
        standbyScrollView.drawsBackground = false
        standbyScrollView.borderType = .noBorder
        standbyScrollView.hasHorizontalScroller = false
        standbyScrollView.hasVerticalScroller = false
        standbyScrollView.autohidesScrollers = true
        standbyScrollView.scrollerStyle = .overlay
        standbyScrollView.documentView = standbyDocumentView
        standbyScrollView.widthAnchor.constraint(equalToConstant: Self.standbyRowWidth).isActive = true

        let heightConstraint = standbyScrollView.heightAnchor.constraint(equalToConstant: 0)
        heightConstraint.isActive = true
        standbyScrollHeightConstraint = heightConstraint

        NSLayoutConstraint.activate([
            standbyRowsStack.leadingAnchor.constraint(equalTo: standbyDocumentView.leadingAnchor),
            standbyRowsStack.trailingAnchor.constraint(equalTo: standbyDocumentView.trailingAnchor),
            standbyRowsStack.topAnchor.constraint(equalTo: standbyDocumentView.topAnchor),
        ])

        standbySection.orientation = .vertical
        standbySection.alignment = .centerX
        standbySection.spacing = 2
        standbySection.translatesAutoresizingMaskIntoConstraints = false
        standbySection.widthAnchor.constraint(equalToConstant: Self.standbyRowWidth).isActive = true
        standbySection.addArrangedSubview(standbyDivider)
        standbySection.setCustomSpacing(7, after: standbyDivider)
        standbySection.addArrangedSubview(standbyHeaderWrap)
        standbySection.addArrangedSubview(standbyScrollView)
        standbySection.isHidden = true

        populatedStack.addArrangedSubview(standbySection)
    }

    private func wireCallbacks() {
        addAccountButton.onClick = { [weak self] in
            guard let self else { return }
            if let onAddAccount = self.onAddAccount {
                onAddAccount(self.currentProvider)
            } else {
                self.onOpenMainWindow?(self.currentProvider)
            }
        }

        autoSwitchControl.onToggle = { [weak self] isOn in
            guard let self else { return }
            self.onToggleAutoSwitch?(self.currentProvider, isOn)
        }

        statusBanner.onAction = { [weak self] in
            guard let self, let action = self.currentStatusAction else { return }
            switch action {
            case .dismissRollback:
                self.onDismissRollback?(self.currentProvider)
            case let .reauthorizeAccount(accountID):
                if let onReauthorizeAccount = self.onReauthorizeAccount {
                    onReauthorizeAccount(self.currentProvider, accountID)
                } else {
                    self.onOpenMainWindow?(self.currentProvider)
                }
            case .openMainWindow:
                self.onOpenMainWindow?(self.currentProvider)
            case .restartCodexDesktop:
                self.onRestartCodexDesktop?()
            case .dismissDesktopRestartAdvisory:
                self.onDismissDesktopRestartAdvisory?(self.currentProvider)
            case .retryRefresh:
                self.onRetryRefresh?(self.currentProvider)
            }
        }
    }

    // MARK: - State Application

    private func applyEmptyState(for provider: ProviderID) {
        emptyContainer.isHidden = false
        populatedStack.isHidden = true
        emptyTitleLabel.stringValue = String(localized: "No \(provider.displayName) accounts yet")
        emptyBodyLabel.stringValue = String(
            localized: "Add accounts to monitor quota and switch without interrupting active work."
        )
        addAccountButton.setTrackingEnabled(isPanelVisible)
        clearStandbyRows()
        currentStatusAction = nil
    }

    private func applyPopulatedState(_ state: DetailState, now: Date, providerChanged: Bool) {
        emptyContainer.isHidden = true
        populatedStack.isHidden = false

        let activeAccount = state.activeAccountID.flatMap { activeID in
            state.accounts.first { $0.id == activeID }
        }

        let activeSnapshot = activeAccount.flatMap { state.providerSnapshots[$0.id] }
        let isActiveQuarantined = activeAccount?.isQuarantined(at: now) ?? false

        // 1) Header identity + per-provider auto-switch
        let accountLabel = activeAccount.map(Self.conciseAccountLabel(for:))
            ?? String(localized: "No active account")
        activeAccountLabel.stringValue = accountLabel
        activeAccountLabel.toolTip = accountLabel

        let resolvedTier: SubscriptionTier
        if let activeAccount {
            resolvedTier = TurnaFormatting.resolvedTier(snapshot: activeSnapshot, account: activeAccount).tier
        } else {
            resolvedTier = .unknown
        }
        activeTierBadge.configure(
            tier: resolvedTier,
            text: TurnaFormatting.tierBadgeText(for: resolvedTier)
        )

        autoSwitchLabel.stringValue = String(localized: "Auto-Switch")
        autoSwitchLabel.textColor = MenuBarPalette.inkTertiary
        autoSwitchControl.setAccessibilityLabel("\(state.provider.displayName) \(String(localized: "Auto-Switch"))")
        autoSwitchControl.setOn(state.policy.isEnabled, animated: !providerChanged && autoSwitchControl.isOn != state.policy.isEnabled)

        // 2) Single highest-priority status banner
        let notice = resolveStatusNotice(
            state: state,
            activeAccount: activeAccount,
            activeSnapshot: activeSnapshot,
            now: now
        )
        applyStatusNotice(notice)

        // 3) Always-visible quota rows (ZERO hover-expand)
        if let snapshot = activeSnapshot {
            quotaBlockStack.isHidden = false
            unavailableContainer.isHidden = true
            let subline: String?

            if state.provider == .antigravity {
                let pools = TurnaFormatting.resolvedAntigravityPools(for: snapshot)
                if pools.count >= 2 {
                    let firstPool = pools[0]
                    let secondPool = pools[1]

                    let firstTitle = TurnaFormatting.antigravityPoolTitle(for: firstPool)
                    primaryPoolHeader.stringValue = firstTitle
                    primaryPoolHeader.toolTip = firstPool.memberModels.isEmpty
                        ? firstTitle
                        : firstPool.memberModels.joined(separator: " · ")
                    primaryPoolHeader.isHidden = false

                    populateQuotaRows(
                        primaryRow: primaryQuotaRow,
                        secondaryRow: secondaryQuotaRow,
                        provider: state.provider,
                        primaryWindow: firstPool.primaryWindow,
                        secondaryWindow: firstPool.secondaryWindow,
                        isRefreshing: state.isRefreshing,
                        isQuarantined: isActiveQuarantined,
                        now: now
                    )

                    if firstPool.secondaryWindow != nil {
                        quotaBlockStack.setCustomSpacing(NSStackView.useDefaultSpacing, after: primaryQuotaRow)
                        quotaBlockStack.setCustomSpacing(10, after: secondaryQuotaRow)
                    } else {
                        quotaBlockStack.setCustomSpacing(10, after: primaryQuotaRow)
                        quotaBlockStack.setCustomSpacing(NSStackView.useDefaultSpacing, after: secondaryQuotaRow)
                    }

                    let secondTitle = TurnaFormatting.antigravityPoolTitle(for: secondPool)
                    secondaryPoolHeader.stringValue = secondTitle
                    secondaryPoolHeader.toolTip = secondPool.memberModels.isEmpty
                        ? secondTitle
                        : secondPool.memberModels.joined(separator: " · ")
                    secondaryPoolHeader.isHidden = false

                    populateQuotaRows(
                        primaryRow: secondaryPoolPrimaryRow,
                        secondaryRow: secondaryPoolSecondaryRow,
                        provider: state.provider,
                        primaryWindow: secondPool.primaryWindow,
                        secondaryWindow: secondPool.secondaryWindow,
                        isRefreshing: state.isRefreshing,
                        isQuarantined: isActiveQuarantined,
                        now: now
                    )

                    if let credits = snapshot.resetCredits, credits.availableCount > 0 {
                        subline = Self.formatResetCredits(credits.availableCount)
                    } else {
                        subline = nil
                    }
                } else if pools.count == 1, let onlyPool = pools.first {
                    let onlyTitle = TurnaFormatting.antigravityPoolTitle(for: onlyPool)
                    primaryPoolHeader.stringValue = onlyTitle
                    primaryPoolHeader.toolTip = onlyPool.memberModels.isEmpty
                        ? onlyTitle
                        : onlyPool.memberModels.joined(separator: " · ")
                    primaryPoolHeader.isHidden = false

                    secondaryPoolHeader.isHidden = true
                    secondaryPoolPrimaryRow.isHidden = true
                    secondaryPoolSecondaryRow.isHidden = true
                    quotaBlockStack.setCustomSpacing(NSStackView.useDefaultSpacing, after: primaryQuotaRow)
                    quotaBlockStack.setCustomSpacing(NSStackView.useDefaultSpacing, after: secondaryQuotaRow)

                    populateQuotaRows(
                        primaryRow: primaryQuotaRow,
                        secondaryRow: secondaryQuotaRow,
                        provider: state.provider,
                        primaryWindow: onlyPool.primaryWindow,
                        secondaryWindow: onlyPool.secondaryWindow,
                        isRefreshing: state.isRefreshing,
                        isQuarantined: isActiveQuarantined,
                        now: now
                    )

                    if let credits = snapshot.resetCredits, credits.availableCount > 0 {
                        subline = Self.formatResetCredits(credits.availableCount)
                    } else {
                        subline = nil
                    }
                } else {
                    hideDualPoolChrome()
                    populateQuotaRows(
                        primaryRow: primaryQuotaRow,
                        secondaryRow: secondaryQuotaRow,
                        provider: state.provider,
                        primaryWindow: snapshot.primaryWindow,
                        secondaryWindow: snapshot.secondaryWindow,
                        isRefreshing: state.isRefreshing,
                        isQuarantined: isActiveQuarantined,
                        now: now
                    )

                    if let credits = snapshot.resetCredits, credits.availableCount > 0 {
                        subline = Self.formatResetCredits(credits.availableCount)
                    } else {
                        subline = nil
                    }
                }
            } else {
                hideDualPoolChrome()
                populateQuotaRows(
                    primaryRow: primaryQuotaRow,
                    secondaryRow: secondaryQuotaRow,
                    provider: state.provider,
                    primaryWindow: snapshot.primaryWindow,
                    secondaryWindow: snapshot.secondaryWindow,
                    isRefreshing: state.isRefreshing,
                    isQuarantined: isActiveQuarantined,
                    now: now
                )
                subline = Self.formatProviderSubline(
                    provider: state.provider,
                    activeAccount: activeAccount,
                    activeAccountLabel: accountLabel,
                    snapshot: snapshot
                )
            }

            if let subline, !subline.isEmpty {
                sublineLabel.stringValue = subline
                sublineLabel.toolTip = subline
                sublineLabel.isHidden = false
            } else {
                sublineLabel.stringValue = ""
                sublineLabel.isHidden = true
            }
        } else if activeAccount == nil {
            quotaBlockStack.isHidden = false
            hideDualPoolChrome()
            primaryQuotaRow.isHidden = true
            secondaryQuotaRow.isHidden = true
            sublineLabel.isHidden = true
            unavailableContainer.isHidden = false
            unavailableTitleLabel.stringValue = String(localized: "No active account")
            unavailableDetailLabel.stringValue = String(localized: "Select an account below to activate.")
            unavailableDetailLabel.isHidden = false
        } else if notice?.coversMissingQuota == true {
            // Top banner already explains why quota is unavailable; suppress duplicate error block below.
            hideDualPoolChrome()
            primaryQuotaRow.isHidden = true
            secondaryQuotaRow.isHidden = true
            sublineLabel.isHidden = true
            unavailableContainer.isHidden = true
            quotaBlockStack.isHidden = true
        } else {
            quotaBlockStack.isHidden = false
            hideDualPoolChrome()
            primaryQuotaRow.isHidden = true
            secondaryQuotaRow.isHidden = true
            sublineLabel.isHidden = true
            unavailableContainer.isHidden = false

            if state.isRefreshing {
                unavailableTitleLabel.stringValue = String(localized: "Syncing…")
                unavailableDetailLabel.stringValue = ""
                unavailableDetailLabel.isHidden = true
            } else if let rawErr = (state.activeAccountError ?? state.providerError)?
                .trimmingCharacters(in: .whitespacesAndNewlines),
                !rawErr.isEmpty
            {
                unavailableTitleLabel.stringValue = String(localized: "Quota unavailable")
                unavailableDetailLabel.stringValue = TurnaFormatting.localizedDegradedNoQuotaText(
                    accountError: rawErr
                )
                unavailableDetailLabel.isHidden = false
            } else {
                unavailableTitleLabel.stringValue = String(localized: "Not updated yet")
                unavailableDetailLabel.stringValue = ""
                unavailableDetailLabel.isHidden = true
            }
        }

        // 4) Selectable accounts (standby list when an active account exists, or all accounts when none is active)
        let activeID = activeAccount?.id
        let standbyAccounts = state.accounts.filter { $0.id != activeID }
        if standbyAccounts.isEmpty {
            standbySection.isHidden = true
            clearStandbyRows()
        } else {
            standbySection.isHidden = false
            standbyDivider.isHidden = quotaBlockStack.isHidden
            let baseHeader = activeAccount == nil
                ? String(localized: "Accounts · \(standbyAccounts.count)")
                : String(localized: "Standby · \(standbyAccounts.count)")
            standbyHeaderLabel.stringValue = state.isSwitching
                ? "\(baseHeader) · \(String(localized: "Switching…"))"
                : baseHeader

            let rowModels = standbyAccounts.map { account -> TurnaStandbyAccountRowView.RowModel in
                let quota = state.providerSnapshots[account.id]
                let tier = TurnaFormatting.resolvedTier(snapshot: quota, account: account).tier
                let tierText = TurnaFormatting.tierBadgeText(for: tier)
                let label = Self.conciseAccountLabel(for: account)
                let isQuarantined = account.isQuarantined(at: now)
                let isDisabled = !account.isEnabled || account.health == .disabled
                let tooltipText = Self.standbyTooltipText(
                    account: account,
                    provider: state.provider,
                    label: label,
                    tierText: tierText,
                    quota: quota,
                    isDisabled: isDisabled,
                    isQuarantined: isQuarantined,
                    now: now
                )

                if state.provider == .antigravity,
                   let quota,
                   let anchorPool = TurnaFormatting.primaryAntigravityPool(for: quota)
                {
                    let poolTag = TurnaFormatting.antigravityCompactPoolLabel(for: anchorPool.kind)
                    let primaryLabel = TurnaFormatting.unifiedShortWindowLabel(
                        for: anchorPool.primaryWindow,
                        isPrimary: true,
                        now: now
                    )
                    let secondaryLabel = anchorPool.secondaryWindow.map {
                        TurnaFormatting.unifiedShortWindowLabel(
                            for: $0,
                            isPrimary: false,
                            now: now
                        )
                    }
                    let primarySubline: StandbyMetricSubline? = (!isDisabled && !isQuarantined)
                        ? Self.singlePoolStandbySubline(
                            for: anchorPool.primaryWindow,
                            alwaysShowIdleWhenUnused: true,
                            now: now
                        )
                        : nil
                    let secondarySubline: StandbyMetricSubline? = (!isDisabled && !isQuarantined)
                        ? anchorPool.secondaryWindow.flatMap {
                            Self.singlePoolStandbySubline(
                                for: $0,
                                alwaysShowIdleWhenUnused: true,
                                now: now
                            )
                        }
                        : nil

                    return TurnaStandbyAccountRowView.RowModel(
                        id: account.id,
                        label: label,
                        tier: tier,
                        tierText: tierText,
                        identitySubline: poolTag,
                        primaryWindowLabel: primaryLabel,
                        primaryRemaining: anchorPool.primaryWindow.remainingFraction,
                        primarySubline: primarySubline,
                        secondaryWindowLabel: secondaryLabel,
                        secondaryRemaining: anchorPool.secondaryWindow?.remainingFraction,
                        secondarySubline: secondarySubline,
                        isQuarantined: isQuarantined,
                        isDisabled: isDisabled,
                        isSwitching: state.isSwitching,
                        tooltipText: tooltipText
                    )
                }

                let primaryLabel = quota.map {
                    TurnaFormatting.unifiedShortWindowLabel(for: $0.primaryWindow, isPrimary: true, now: now)
                }
                let secondaryLabel = quota?.secondaryWindow.map {
                    TurnaFormatting.unifiedShortWindowLabel(for: $0, isPrimary: false, now: now)
                }
                let primaryDuration = (!isDisabled && !isQuarantined)
                    ? quota.flatMap { TurnaFormatting.compactResetDuration(until: $0.primaryWindow.resetsAt, now: now) }
                    : nil
                let secondaryDuration = (!isDisabled && !isQuarantined)
                    ? quota?.secondaryWindow.flatMap { TurnaFormatting.compactResetDuration(until: $0.resetsAt, now: now) }
                    : nil
                let hasAnyCountdown = (primaryDuration != nil || secondaryDuration != nil)

                let primarySubline: StandbyMetricSubline?
                if let primaryDuration {
                    primarySubline = .countdown(primaryDuration)
                } else if hasAnyCountdown,
                          let pWin = quota?.primaryWindow,
                          pWin.remainingFraction >= 0.995
                {
                    primarySubline = .plainText(String(localized: "Idle"))
                } else {
                    primarySubline = nil
                }

                let secondarySubline: StandbyMetricSubline?
                if let secondaryDuration {
                    secondarySubline = .countdown(secondaryDuration)
                } else if hasAnyCountdown,
                          let sWin = quota?.secondaryWindow,
                          sWin.remainingFraction >= 0.995
                {
                    secondarySubline = .plainText(String(localized: "Idle"))
                } else {
                    secondarySubline = nil
                }

                return TurnaStandbyAccountRowView.RowModel(
                    id: account.id,
                    label: label,
                    tier: tier,
                    tierText: tierText,
                    identitySubline: nil,
                    primaryWindowLabel: primaryLabel,
                    primaryRemaining: quota?.primaryWindow.remainingFraction,
                    primarySubline: primarySubline,
                    secondaryWindowLabel: secondaryLabel,
                    secondaryRemaining: quota?.secondaryWindow?.remainingFraction,
                    secondarySubline: secondarySubline,
                    isQuarantined: isQuarantined,
                    isDisabled: isDisabled,
                    isSwitching: state.isSwitching,
                    tooltipText: tooltipText
                )
            }

            updateStandbyRows(rowModels, provider: state.provider)
        }
    }

    private func updateStandbyRows(_ models: [TurnaStandbyAccountRowView.RowModel], provider: ProviderID) {
        if lastStandbyProvider == provider, models == lastStandbyModels, standbyRowViews.count == models.count {
            return
        }

        let providerChanged = lastStandbyProvider != provider
        let previousScrollY = standbyScrollView.contentView.bounds.origin.y
        let needsRebuild = providerChanged
            || standbyRowViews.count != models.count
            || zip(lastStandbyModels, models).contains { $0.id != $1.id }

        if needsRebuild {
            clearStandbyRows()
            for model in models {
                let row = TurnaStandbyAccountRowView(model: model, rowWidth: Self.standbyRowWidth)
                row.setPanelVisible(isPanelVisible)
                let accountID = model.id
                row.onSelect = { [weak self] in
                    guard let self else { return }
                    self.onSelectAccount?(self.currentProvider, accountID)
                }
                row.onReauthorizeStandbyAccount = { [weak self] targetAccountID in
                    guard let self else { return }
                    if let onReauthorizeAccount = self.onReauthorizeAccount {
                        onReauthorizeAccount(self.currentProvider, targetAccountID)
                    } else {
                        self.onOpenMainWindow?(self.currentProvider)
                    }
                }
                standbyRowViews.append(row)
                standbyRowsStack.addArrangedSubview(row)
            }
        } else {
            for (row, model) in zip(standbyRowViews, models) {
                row.update(model: model)
            }
        }

        lastStandbyProvider = provider
        lastStandbyModels = models

        let count = models.count
        let visibleCount = min(count, Self.maxVisibleStandbyRows)
        let visibleHeight = models.prefix(visibleCount).reduce(CGFloat(0)) { $0 + $1.preferredHeight }
            + CGFloat(max(0, visibleCount - 1)) * Self.standbyRowSpacing
        let documentHeight = models.reduce(CGFloat(0)) { $0 + $1.preferredHeight }
            + CGFloat(max(0, count - 1)) * Self.standbyRowSpacing
        standbyScrollHeightConstraint?.constant = visibleHeight
        standbyDocumentView.frame = NSRect(x: 0, y: 0, width: Self.standbyRowWidth, height: documentHeight)
        standbyScrollView.hasVerticalScroller = false
        standbyScrollView.hasHorizontalScroller = false
        let maxScrollY = max(0, documentHeight - visibleHeight)
        let targetScrollY = providerChanged ? 0 : min(max(0, previousScrollY), maxScrollY)
        standbyScrollView.contentView.scroll(to: NSPoint(x: 0, y: targetScrollY))
        standbyScrollView.reflectScrolledClipView(standbyScrollView.contentView)
    }

    private func clearStandbyRows() {
        for row in standbyRowViews {
            row.setPanelVisible(false)
            row.onSelect = nil
            row.onReauthorizeStandbyAccount = nil
            standbyRowsStack.removeArrangedSubview(row)
            row.removeFromSuperview()
        }
        standbyRowViews.removeAll()
        lastStandbyProvider = nil
        lastStandbyModels.removeAll()
        standbyScrollHeightConstraint?.constant = 0
        standbyDocumentView.frame = NSRect(x: 0, y: 0, width: Self.standbyRowWidth, height: 0)
        standbyScrollView.hasVerticalScroller = false
    }

    private func resolveStatusNotice(
        state: DetailState,
        activeAccount: AccountProfile?,
        activeSnapshot: QuotaSnapshot?,
        now: Date
    ) -> StatusNotice? {
        if let rollback = state.rollbackNotice {
            return StatusNotice(
                message: TurnaFormatting.localizedRollbackMessage(from: rollback.message),
                actionTitle: String(localized: "Dismiss"),
                actionKind: .dismissRollback,
                tone: .coral,
                coversMissingQuota: false
            )
        }

        if let activeAccount, activeAccount.isQuarantined(at: now) {
            let formatted = activeAccount.quarantine.map { TurnaFormatting.calmQuarantineText(for: $0) }
            let message = (formatted?.isEmpty == false)
                ? formatted!
                : String(localized: "Sign-in expired; re-authorize")
            return StatusNotice(
                message: message,
                actionTitle: String(localized: "Re-authorize"),
                actionKind: .reauthorizeAccount(activeAccount.id),
                tone: .coral,
                coversMissingQuota: true
            )
        }

        if state.provider == .codex && state.hasDesktopRestartAdvisory {
            return StatusNotice(
                message: String(localized: "Restart Codex.app to apply switched account"),
                actionTitle: String(localized: "Restart Codex.app"),
                actionKind: .restartCodexDesktop,
                tone: .amber,
                coversMissingQuota: false
            )
        }

        if state.provider == .antigravity && state.hasDesktopRestartAdvisory {
            return StatusNotice(
                message: String(localized: "Running agy sessions keep the previous account until restarted"),
                actionTitle: String(localized: "Dismiss"),
                actionKind: .dismissDesktopRestartAdvisory,
                tone: .amber,
                coversMissingQuota: false
            )
        }

        if let splitBrain = state.splitBrainWarning?.trimmingCharacters(in: .whitespacesAndNewlines),
           !splitBrain.isEmpty
        {
            return StatusNotice(
                message: splitBrain,
                actionTitle: String(localized: "Inspect"),
                actionKind: .openMainWindow,
                tone: .amber,
                coversMissingQuota: false
            )
        }

        if let activeAccount, activeAccount.health == .rateLimited {
            return StatusNotice(
                message: String(localized: "Temporarily rate-limited — Turna will check again automatically."),
                actionTitle: String(localized: "Retry"),
                actionKind: .retryRefresh,
                tone: .amber,
                coversMissingQuota: true
            )
        }

        if let activeAccount, activeAccount.health == .degraded {
            if activeSnapshot != nil {
                return StatusNotice(
                    message: String(localized: "Last quota check did not succeed — displaying latest known values."),
                    actionTitle: String(localized: "Retry"),
                    actionKind: .retryRefresh,
                    tone: .amber,
                    coversMissingQuota: true
                )
            }
            return StatusNotice(
                message: TurnaFormatting.localizedDegradedNoQuotaText(
                    accountError: state.activeAccountError ?? state.providerError
                ),
                actionTitle: String(localized: "Retry"),
                actionKind: .retryRefresh,
                tone: .amber,
                coversMissingQuota: true
            )
        }

        if let providerError = state.providerError?.trimmingCharacters(in: .whitespacesAndNewlines),
           !providerError.isEmpty
        {
            return StatusNotice(
                message: providerError,
                actionTitle: String(localized: "Retry"),
                actionKind: .retryRefresh,
                tone: .amber,
                coversMissingQuota: true
            )
        }

        if let localizedPartial = TurnaFormatting.localizedPartialError(activeSnapshot?.partialError) {
            return StatusNotice(
                message: localizedPartial,
                actionTitle: String(localized: "Retry"),
                actionKind: .retryRefresh,
                tone: .amber,
                coversMissingQuota: false
            )
        }

        return nil
    }

    private func applyStatusNotice(_ notice: StatusNotice?) {
        guard let notice else {
            currentStatusAction = nil
            statusBanner.isHidden = true
            return
        }

        currentStatusAction = notice.actionKind
        statusBanner.configure(
            message: notice.message,
            actionTitle: notice.actionTitle,
            isCoral: notice.tone == .coral
        )
        statusBanner.setTrackingEnabled(isPanelVisible)
        statusBanner.isHidden = false
    }

    // MARK: - Quota Block Helpers

    private static func configurePoolHeaderLabel(_ label: NSTextField, width: CGFloat) {
        label.font = NSFont.systemFont(ofSize: 11, weight: .semibold)
        label.textColor = MenuBarPalette.inkSecondary
        label.alignment = .left
        label.lineBreakMode = .byTruncatingTail
        label.maximumNumberOfLines = 1
        label.translatesAutoresizingMaskIntoConstraints = false
        label.setContentHuggingPriority(.defaultLow, for: .horizontal)
        label.setContentCompressionResistancePriority(.defaultLow, for: .horizontal)
        label.widthAnchor.constraint(equalToConstant: width).isActive = true
        label.isHidden = true
    }

    private func hideDualPoolChrome() {
        primaryPoolHeader.isHidden = true
        secondaryPoolHeader.isHidden = true
        secondaryPoolPrimaryRow.isHidden = true
        secondaryPoolSecondaryRow.isHidden = true
        quotaBlockStack.setCustomSpacing(NSStackView.useDefaultSpacing, after: primaryQuotaRow)
        quotaBlockStack.setCustomSpacing(NSStackView.useDefaultSpacing, after: secondaryQuotaRow)
    }

    private func populateQuotaRows(
        primaryRow: QuotaMetricRowView,
        secondaryRow: QuotaMetricRowView,
        provider: ProviderID,
        primaryWindow: QuotaWindow,
        secondaryWindow: QuotaWindow?,
        isRefreshing: Bool,
        isQuarantined: Bool,
        now: Date
    ) {
        primaryRow.isHidden = false
        let primaryLabel = TurnaFormatting.unifiedShortWindowLabel(for: primaryWindow, isPrimary: true, now: now)
        let primaryReset = TurnaFormatting.relativeResetText(until: primaryWindow.resetsAt, now: now)
            ?? (isRefreshing ? String(localized: "Syncing…") : (primaryWindow.remainingFraction >= 0.995 ? String(localized: "Idle") : nil))
        primaryRow.update(
            provider: provider,
            windowLabel: primaryLabel,
            resetText: primaryReset,
            remainingFraction: primaryWindow.remainingFraction,
            isQuarantined: isQuarantined,
            isSecondary: false
        )

        if let secondaryWindow {
            secondaryRow.isHidden = false
            let secondaryLabel = TurnaFormatting.unifiedShortWindowLabel(for: secondaryWindow, isPrimary: false, now: now)
            let secondaryReset = TurnaFormatting.relativeResetText(until: secondaryWindow.resetsAt, now: now)
                ?? (isRefreshing ? String(localized: "Syncing…") : (secondaryWindow.remainingFraction >= 0.995 ? String(localized: "Idle") : nil))
            secondaryRow.update(
                provider: provider,
                windowLabel: secondaryLabel,
                resetText: secondaryReset,
                remainingFraction: secondaryWindow.remainingFraction,
                isQuarantined: isQuarantined,
                isSecondary: true
            )
        } else {
            secondaryRow.isHidden = true
        }
    }

    private static func singlePoolStandbySubline(
        for window: QuotaWindow,
        alwaysShowIdleWhenUnused: Bool,
        now: Date
    ) -> StandbyMetricSubline? {
        if let duration = TurnaFormatting.compactResetDuration(until: window.resetsAt, now: now), !duration.isEmpty {
            return .countdown(duration)
        }
        if alwaysShowIdleWhenUnused, window.remainingFraction >= 0.995 {
            return .plainText(String(localized: "Idle"))
        }
        return nil
    }

    // MARK: - Concise Formatters

    static func conciseAccountLabel(for account: AccountProfile) -> String {
        let trimmedLabel = account.label.trimmingCharacters(in: .whitespacesAndNewlines)
        if !trimmedLabel.isEmpty {
            return trimmedLabel
        }
        if let email = account.email?.trimmingCharacters(in: .whitespacesAndNewlines), !email.isEmpty {
            return email
        }
        return account.id.rawValue
    }

    private static func standbyTooltipText(
        account: AccountProfile,
        provider: ProviderID,
        label: String,
        tierText: String?,
        quota: QuotaSnapshot?,
        isDisabled: Bool,
        isQuarantined: Bool,
        now: Date
    ) -> String {
        var headerParts = [label]
        if let tierText, !tierText.isEmpty {
            headerParts.append(tierText)
        }
        let header = headerParts.joined(separator: " · ")

        if isDisabled {
            return "\(header)\n\(String(localized: "Disabled"))"
        }
        if isQuarantined {
            let reason = account.quarantine.map { TurnaFormatting.calmQuarantineText(for: $0) }
                ?? String(localized: "Re-auth needed")
            return "\(header)\n\(reason)"
        }
        guard let quota else {
            return header
        }

        var lines = [header]
        if provider == .antigravity {
            let pools = TurnaFormatting.resolvedAntigravityPools(for: quota)
            if !pools.isEmpty {
                for pool in pools {
                    let poolTitle = TurnaFormatting.antigravityPoolTitle(for: pool)
                    let windowsSummary = formatTooltipWindows(
                        primaryWindow: pool.primaryWindow,
                        secondaryWindow: pool.secondaryWindow,
                        now: now
                    )
                    lines.append("\(poolTitle): \(windowsSummary)")
                }
            } else {
                lines.append(formatTooltipWindows(
                    primaryWindow: quota.primaryWindow,
                    secondaryWindow: quota.secondaryWindow,
                    now: now
                ))
            }
        } else {
            lines.append(formatTooltipWindows(
                primaryWindow: quota.primaryWindow,
                secondaryWindow: quota.secondaryWindow,
                now: now
            ))
        }

        return lines.joined(separator: "\n")
    }

    private static func formatTooltipWindows(
        primaryWindow: QuotaWindow,
        secondaryWindow: QuotaWindow?,
        now: Date
    ) -> String {
        let primaryLabel = TurnaFormatting.unifiedShortWindowLabel(for: primaryWindow, isPrimary: true, now: now)
        let primaryDetail = TurnaFormatting.windowDetailText(window: primaryWindow, now: now)
        var parts = ["\(primaryLabel) \(primaryDetail)"]
        if let secondaryWindow {
            let secondaryLabel = TurnaFormatting.unifiedShortWindowLabel(for: secondaryWindow, isPrimary: false, now: now)
            let secondaryDetail = TurnaFormatting.windowDetailText(window: secondaryWindow, now: now)
            parts.append("\(secondaryLabel) \(secondaryDetail)")
        }
        return parts.joined(separator: " · ")
    }

    private static func formatResetCredits(_ count: Int) -> String {
        String(localized: "Reset ×\(count)")
    }

    private static func formatProviderSubline(
        provider: ProviderID,
        activeAccount: AccountProfile?,
        activeAccountLabel: String,
        snapshot: QuotaSnapshot
    ) -> String? {
        switch provider {
        case .claude:
            var parts: [String] = []
            if let extra = snapshot.extraUsage, extra.isEnabled {
                parts.append(formatExtraUsage(extra))
            }
            if parts.isEmpty,
               let bucketsLine = formatModelBucketsLine(for: .claude, buckets: snapshot.modelBuckets, maxCount: 4)
            {
                parts.append(bucketsLine)
            }
            return parts.isEmpty ? nil : parts.joined(separator: " · ")

        case .codex:
            var parts: [String] = []
            if let email = activeAccount?.email?.trimmingCharacters(in: .whitespacesAndNewlines),
               !email.isEmpty,
               email.caseInsensitiveCompare(activeAccountLabel) != .orderedSame
            {
                parts.append(email)
            }
            if let credits = snapshot.resetCredits, credits.availableCount > 0 {
                parts.append(formatResetCredits(credits.availableCount))
            }
            if parts.isEmpty,
               let bucketsLine = formatModelBucketsLine(for: .codex, buckets: snapshot.modelBuckets, maxCount: 4)
            {
                parts.append(bucketsLine)
            }
            return parts.isEmpty ? nil : parts.joined(separator: " · ")

        case .antigravity:
            if let credits = snapshot.resetCredits, credits.availableCount > 0 {
                return formatResetCredits(credits.availableCount)
            }
            return nil
        }
    }

    private static func formatExtraUsage(_ extra: ExtraUsageInfo) -> String {
        let symbol: String
        switch extra.currency?.uppercased() {
        case nil, "USD":
            symbol = "$"
        case "EUR":
            symbol = "€"
        case "GBP":
            symbol = "£"
        case let other?:
            symbol = "\(other) "
        }

        let usedAmount = "\(symbol)\(String(format: "%.2f", extra.usedCredits))"
        if extra.monthlyLimit > 0 {
            let isWholeLimit = abs(extra.monthlyLimit.rounded() - extra.monthlyLimit) < 0.005
            let limitStr = isWholeLimit
                ? String(format: "%.0f", extra.monthlyLimit)
                : String(format: "%.2f", extra.monthlyLimit)
            let limitAmount = "\(symbol)\(limitStr)"
            return String(localized: "Extra \(usedAmount) / \(limitAmount)")
        }
        return String(localized: "Extra \(usedAmount)")
    }

    private static func formatModelBucketsLine(
        for provider: ProviderID,
        buckets: [ModelQuotaBucket],
        maxCount: Int
    ) -> String? {
        let folded = TurnaFormatting.foldedModelBuckets(for: provider, buckets: buckets)
        guard !folded.isEmpty else { return nil }

        let selected = Array(folded.prefix(maxCount))

        // Avoid duplicate shortened names by falling back to full displayName on collision.
        var counts: [String: Int] = [:]
        for group in selected {
            counts[group.shortDisplayName, default: 0] += 1
        }

        let items: [String] = selected.map { group in
            let finalName = (counts[group.shortDisplayName] ?? 0) > 1 ? group.displayName : group.shortDisplayName
            let pct = TurnaFormatting.compactPercentText(remainingFraction: group.remainingFraction)
            return "\(finalName) \(pct)"
        }
        return items.joined(separator: " · ")
    }
}

// MARK: - Internal Detail Subviews (Zero-Leak Pure AppKit)

@MainActor
private final class QuotaMetricRowView: NSView {
    private let metaRow = NSStackView()
    private let windowLabel = NSTextField(labelWithString: "")
    private let resetLabel = NSTextField(labelWithString: "")
    private let percentLabel = NSTextField(labelWithString: "—")
    private let quotaBar = TurnaQuotaBarView(barHeight: 4.0)

    override init(frame frameRect: NSRect) {
        super.init(frame: frameRect)
        translatesAutoresizingMaskIntoConstraints = false
        setupHierarchy()
    }

    @available(*, unavailable)
    required init?(coder: NSCoder) {
        fatalError("init(coder:) has not been implemented")
    }

    func update(
        provider: ProviderID,
        windowLabel: String,
        resetText: String?,
        remainingFraction: Double,
        isQuarantined: Bool,
        isSecondary: Bool = false
    ) {
        self.windowLabel.stringValue = windowLabel

        if let resetText, !resetText.isEmpty {
            resetLabel.stringValue = resetText
            resetLabel.isHidden = false
            metaRow.setCustomSpacing(8, after: resetLabel)
        } else {
            resetLabel.stringValue = ""
            resetLabel.isHidden = true
            metaRow.setCustomSpacing(0, after: resetLabel)
        }

        percentLabel.stringValue = TurnaFormatting.compactPercentText(remainingFraction: remainingFraction)
        percentLabel.textColor = MenuBarPalette.percentTextColor(
            remainingFraction: remainingFraction,
            isQuarantined: isQuarantined,
            defaultColor: MenuBarPalette.inkPrimary
        )

        let fillColor = MenuBarPalette.barColor(
            provider: provider,
            remainingFraction: remainingFraction,
            isQuarantined: isQuarantined,
            isSecondary: isSecondary
        )
        quotaBar.update(
            fraction: remainingFraction,
            fillColor: fillColor
        )
    }

    private func setupHierarchy() {
        windowLabel.font = NSFont.systemFont(ofSize: 11.5, weight: .medium)
        windowLabel.textColor = MenuBarPalette.inkSecondary
        windowLabel.lineBreakMode = .byClipping
        windowLabel.maximumNumberOfLines = 1
        windowLabel.setContentHuggingPriority(.required, for: .horizontal)
        windowLabel.setContentCompressionResistancePriority(.required, for: .horizontal)

        resetLabel.font = NSFont.monospacedDigitSystemFont(ofSize: 11, weight: .regular)
        resetLabel.textColor = MenuBarPalette.inkTertiary
        resetLabel.alignment = .right
        resetLabel.lineBreakMode = .byTruncatingTail
        resetLabel.maximumNumberOfLines = 1
        resetLabel.setContentHuggingPriority(.defaultHigh, for: .horizontal)
        resetLabel.setContentCompressionResistancePriority(.defaultLow, for: .horizontal)

        percentLabel.font = NSFont.monospacedDigitSystemFont(ofSize: 12, weight: .semibold)
        percentLabel.textColor = MenuBarPalette.inkPrimary
        percentLabel.alignment = .right
        percentLabel.lineBreakMode = .byClipping
        percentLabel.maximumNumberOfLines = 1
        percentLabel.setContentHuggingPriority(.required, for: .horizontal)
        percentLabel.setContentCompressionResistancePriority(.required, for: .horizontal)
        percentLabel.widthAnchor.constraint(greaterThanOrEqualToConstant: 34).isActive = true

        metaRow.orientation = .horizontal
        metaRow.alignment = .firstBaseline
        metaRow.distribution = .fill
        metaRow.spacing = 0
        metaRow.translatesAutoresizingMaskIntoConstraints = false
        metaRow.addArrangedSubview(windowLabel)
        metaRow.addArrangedSubview(FlexibleSpacerView(minWidth: 8))
        metaRow.addArrangedSubview(resetLabel)
        metaRow.addArrangedSubview(percentLabel)
        metaRow.setCustomSpacing(8, after: resetLabel)

        quotaBar.translatesAutoresizingMaskIntoConstraints = false

        let stack = NSStackView(views: [metaRow, quotaBar])
        stack.orientation = .vertical
        stack.alignment = .leading
        stack.spacing = 4
        stack.translatesAutoresizingMaskIntoConstraints = false
        addSubview(stack)

        NSLayoutConstraint.activate([
            stack.leadingAnchor.constraint(equalTo: leadingAnchor),
            stack.trailingAnchor.constraint(equalTo: trailingAnchor),
            stack.topAnchor.constraint(equalTo: topAnchor),
            stack.bottomAnchor.constraint(equalTo: bottomAnchor),
            metaRow.leadingAnchor.constraint(equalTo: stack.leadingAnchor),
            metaRow.trailingAnchor.constraint(equalTo: stack.trailingAnchor),
            quotaBar.leadingAnchor.constraint(equalTo: stack.leadingAnchor),
            quotaBar.trailingAnchor.constraint(equalTo: stack.trailingAnchor),
        ])
    }
}

@MainActor
private final class StatusBannerView: NSView {
    var onAction: (() -> Void)?

    private var isCoralTone = false
    private let iconView = NSImageView()
    private let messageLabel = NSTextField(wrappingLabelWithString: "")
    private let actionButton = BannerInlineActionButton()

    override init(frame frameRect: NSRect) {
        super.init(frame: frameRect)
        wantsLayer = true
        translatesAutoresizingMaskIntoConstraints = false
        setupHierarchy()
        applyAppearance()
    }

    @available(*, unavailable)
    required init?(coder: NSCoder) {
        fatalError("init(coder:) has not been implemented")
    }

    func configure(message: String, actionTitle: String, isCoral: Bool) {
        isCoralTone = isCoral
        messageLabel.stringValue = message
        messageLabel.toolTip = message
        actionButton.configure(title: actionTitle, isCoral: isCoral)
        applyAppearance()
        updateMessagePreferredMaxLayoutWidth()
    }

    func setTrackingEnabled(_ enabled: Bool) {
        actionButton.setTrackingEnabled(enabled)
    }

    override func layout() {
        super.layout()
        updateMessagePreferredMaxLayoutWidth()
    }

    override func viewDidChangeEffectiveAppearance() {
        super.viewDidChangeEffectiveAppearance()
        applyAppearance()
    }

    private func updateMessagePreferredMaxLayoutWidth() {
        let bannerWidth = bounds.width > 1 ? bounds.width : MenuBarProviderDetailView.contentWidth
        let actionWidth = actionButton.fittingSize.width
        let available = max(80, bannerWidth - 8 - 6 - 12 - 6 - 8 - actionWidth)
        if abs(messageLabel.preferredMaxLayoutWidth - available) > 0.5 {
            messageLabel.preferredMaxLayoutWidth = available
        }
    }

    private func setupHierarchy() {
        iconView.imageScaling = .scaleProportionallyDown
        iconView.translatesAutoresizingMaskIntoConstraints = false
        NSLayoutConstraint.activate([
            iconView.widthAnchor.constraint(equalToConstant: 12),
            iconView.heightAnchor.constraint(equalToConstant: 12),
        ])

        messageLabel.font = NSFont.systemFont(ofSize: 11, weight: .regular)
        messageLabel.maximumNumberOfLines = 2
        messageLabel.lineBreakMode = .byWordWrapping
        messageLabel.cell?.truncatesLastVisibleLine = true
        messageLabel.setContentHuggingPriority(.defaultHigh, for: .horizontal)
        messageLabel.setContentCompressionResistancePriority(.defaultLow, for: .horizontal)

        actionButton.translatesAutoresizingMaskIntoConstraints = false
        actionButton.setContentHuggingPriority(.required, for: .horizontal)
        actionButton.setContentCompressionResistancePriority(.required, for: .horizontal)
        actionButton.onClick = { [weak self] in
            self?.onAction?()
        }

        let row = NSStackView(views: [iconView, messageLabel, FlexibleSpacerView(minWidth: 8), actionButton])
        row.orientation = .horizontal
        row.alignment = .centerY
        row.distribution = .fill
        row.spacing = 0
        row.setCustomSpacing(6, after: iconView)
        row.translatesAutoresizingMaskIntoConstraints = false
        addSubview(row)

        NSLayoutConstraint.activate([
            row.leadingAnchor.constraint(equalTo: leadingAnchor, constant: 8),
            row.trailingAnchor.constraint(equalTo: trailingAnchor, constant: -6),
            row.topAnchor.constraint(equalTo: topAnchor, constant: 5),
            row.bottomAnchor.constraint(equalTo: bottomAnchor, constant: -5),
        ])
    }

    private func applyAppearance() {
        effectiveAppearance.performAsCurrentDrawingAppearance {
            guard let layer else { return }
            layer.cornerRadius = 7
            layer.cornerCurve = .continuous
            layer.borderWidth = 0.5

            let fgColor = isCoralTone ? MenuBarPalette.semanticDanger : MenuBarPalette.semanticWarn
            let bgColor = isCoralTone ? MenuBarPalette.semanticDangerBackground : MenuBarPalette.semanticWarnBackground
            let borderColor = isCoralTone ? MenuBarPalette.semanticDangerBorder : MenuBarPalette.semanticWarnBorder

            layer.backgroundColor = bgColor.cgColor
            layer.borderColor = borderColor.cgColor
            messageLabel.textColor = fgColor

            let config = NSImage.SymbolConfiguration(pointSize: 11, weight: .medium)
                .applying(NSImage.SymbolConfiguration(paletteColors: [fgColor]))
            iconView.image = NSImage(systemSymbolName: "exclamationmark.circle", accessibilityDescription: nil)?
                .withSymbolConfiguration(config)
        }
    }
}

@MainActor
private final class BannerInlineActionButton: NSControl {
    var onClick: (() -> Void)?

    private let titleLabel = NSTextField(labelWithString: "")
    private var isCoralTone = false
    private var isHovered = false
    private var isPressed = false
    private var isTrackingEnabled = false
    private var trackingAreaRef: NSTrackingArea?

    override init(frame frameRect: NSRect) {
        super.init(frame: frameRect)
        wantsLayer = true
        translatesAutoresizingMaskIntoConstraints = false
        setAccessibilityRole(.button)

        titleLabel.font = NSFont.systemFont(ofSize: 11, weight: .semibold)
        titleLabel.lineBreakMode = .byClipping
        titleLabel.maximumNumberOfLines = 1
        titleLabel.translatesAutoresizingMaskIntoConstraints = false
        addSubview(titleLabel)

        NSLayoutConstraint.activate([
            titleLabel.leadingAnchor.constraint(equalTo: leadingAnchor, constant: 5),
            titleLabel.trailingAnchor.constraint(equalTo: trailingAnchor, constant: -5),
            titleLabel.topAnchor.constraint(equalTo: topAnchor, constant: 2),
            titleLabel.bottomAnchor.constraint(equalTo: bottomAnchor, constant: -2),
        ])

        applyAppearance()
    }

    @available(*, unavailable)
    required init?(coder: NSCoder) {
        fatalError("init(coder:) has not been implemented")
    }

    func configure(title: String, isCoral: Bool) {
        titleLabel.stringValue = title
        isCoralTone = isCoral
        setAccessibilityLabel(title)
        applyAppearance()
        invalidateIntrinsicContentSize()
    }

    func setTrackingEnabled(_ enabled: Bool) {
        isTrackingEnabled = enabled
        if enabled {
            installTrackingAreaIfNeeded()
        } else {
            removeTrackingAreaIfNeeded()
            if isHovered || isPressed {
                isHovered = false
                isPressed = false
                applyAppearance()
            }
        }
    }

    override func acceptsFirstMouse(for event: NSEvent?) -> Bool {
        true
    }

    override func updateTrackingAreas() {
        super.updateTrackingAreas()
        removeTrackingAreaIfNeeded()
        if isTrackingEnabled {
            installTrackingAreaIfNeeded()
        }
    }

    override func viewDidChangeEffectiveAppearance() {
        super.viewDidChangeEffectiveAppearance()
        applyAppearance()
    }

    override func mouseEntered(with event: NSEvent) {
        super.mouseEntered(with: event)
        isHovered = true
        applyAppearance()
    }

    override func mouseExited(with event: NSEvent) {
        super.mouseExited(with: event)
        isHovered = false
        isPressed = false
        applyAppearance()
    }

    override func mouseDown(with event: NSEvent) {
        isPressed = true
        applyAppearance()
    }

    override func mouseUp(with event: NSEvent) {
        let localPoint = convert(event.locationInWindow, from: nil)
        let shouldFire = isPressed && bounds.contains(localPoint)
        isPressed = false
        applyAppearance()
        if shouldFire {
            onClick?()
        }
    }

    override func accessibilityPerformPress() -> Bool {
        onClick?()
        return true
    }

    private func installTrackingAreaIfNeeded() {
        guard trackingAreaRef == nil else { return }
        let area = NSTrackingArea(
            rect: .zero,
            options: [.mouseEnteredAndExited, .activeAlways, .inVisibleRect],
            owner: self,
            userInfo: nil
        )
        addTrackingArea(area)
        trackingAreaRef = area
    }

    private func removeTrackingAreaIfNeeded() {
        if let trackingAreaRef {
            removeTrackingArea(trackingAreaRef)
            self.trackingAreaRef = nil
        }
    }

    private func applyAppearance() {
        effectiveAppearance.performAsCurrentDrawingAppearance {
            guard let layer else { return }
            layer.cornerRadius = 5
            layer.cornerCurve = .continuous

            let fgColor = isCoralTone ? MenuBarPalette.semanticDanger : MenuBarPalette.semanticWarn
            titleLabel.textColor = fgColor

            if isPressed {
                layer.backgroundColor = fgColor.withAlphaComponent(0.18).cgColor
            } else if isHovered {
                layer.backgroundColor = fgColor.withAlphaComponent(0.11).cgColor
            } else {
                layer.backgroundColor = NSColor.clear.cgColor
            }
        }
    }
}

/// Clean 28pt pill action button used exclusively for the empty-state "Add Account…" CTA.
@MainActor
private final class TurnaActionPillButton: NSControl {
    var onClick: (() -> Void)?

    private let titleLabel = NSTextField(labelWithString: "")
    private var isHovered = false
    private var isPressed = false
    private var isTrackingEnabled = false
    private var trackingAreaRef: NSTrackingArea?

    init(title: String) {
        super.init(frame: .zero)
        wantsLayer = true
        translatesAutoresizingMaskIntoConstraints = false
        setAccessibilityRole(.button)
        setAccessibilityLabel(title)

        titleLabel.stringValue = title
        titleLabel.font = NSFont.systemFont(ofSize: 12, weight: .medium)
        titleLabel.textColor = MenuBarPalette.inkPrimary
        titleLabel.lineBreakMode = .byClipping
        titleLabel.maximumNumberOfLines = 1
        titleLabel.translatesAutoresizingMaskIntoConstraints = false
        addSubview(titleLabel)

        NSLayoutConstraint.activate([
            heightAnchor.constraint(equalToConstant: 28),
            titleLabel.leadingAnchor.constraint(equalTo: leadingAnchor, constant: 12),
            titleLabel.trailingAnchor.constraint(equalTo: trailingAnchor, constant: -12),
            titleLabel.centerYAnchor.constraint(equalTo: centerYAnchor),
        ])

        applyAppearance()
    }

    @available(*, unavailable)
    required init?(coder: NSCoder) {
        fatalError("init(coder:) has not been implemented")
    }

    func setTrackingEnabled(_ enabled: Bool) {
        isTrackingEnabled = enabled
        if enabled {
            installTrackingAreaIfNeeded()
        } else {
            removeTrackingAreaIfNeeded()
            if isHovered || isPressed {
                isHovered = false
                isPressed = false
                applyAppearance()
            }
        }
    }

    override func acceptsFirstMouse(for event: NSEvent?) -> Bool {
        true
    }

    override func updateTrackingAreas() {
        super.updateTrackingAreas()
        removeTrackingAreaIfNeeded()
        if isTrackingEnabled {
            installTrackingAreaIfNeeded()
        }
    }

    override func viewDidChangeEffectiveAppearance() {
        super.viewDidChangeEffectiveAppearance()
        applyAppearance()
    }

    override func mouseEntered(with event: NSEvent) {
        super.mouseEntered(with: event)
        isHovered = true
        applyAppearance()
    }

    override func mouseExited(with event: NSEvent) {
        super.mouseExited(with: event)
        isHovered = false
        isPressed = false
        applyAppearance()
    }

    override func mouseDown(with event: NSEvent) {
        isPressed = true
        applyAppearance()
    }

    override func mouseUp(with event: NSEvent) {
        let localPoint = convert(event.locationInWindow, from: nil)
        let shouldFire = isPressed && bounds.contains(localPoint)
        isPressed = false
        applyAppearance()
        if shouldFire {
            onClick?()
        }
    }

    override func accessibilityPerformPress() -> Bool {
        onClick?()
        return true
    }

    private func installTrackingAreaIfNeeded() {
        guard trackingAreaRef == nil else { return }
        let area = NSTrackingArea(
            rect: .zero,
            options: [.mouseEnteredAndExited, .activeAlways, .inVisibleRect],
            owner: self,
            userInfo: nil
        )
        addTrackingArea(area)
        trackingAreaRef = area
    }

    private func removeTrackingAreaIfNeeded() {
        if let trackingAreaRef {
            removeTrackingArea(trackingAreaRef)
            self.trackingAreaRef = nil
        }
    }

    private func applyAppearance() {
        effectiveAppearance.performAsCurrentDrawingAppearance {
            guard let layer else { return }
            layer.cornerRadius = 14
            layer.cornerCurve = .continuous
            layer.borderWidth = 0.5
            layer.borderColor = MenuBarPalette.actionPillBorder.cgColor

            if isPressed {
                layer.backgroundColor = MenuBarPalette.rowPressed.cgColor
            } else if isHovered {
                layer.backgroundColor = MenuBarPalette.actionPillHover.cgColor
            } else {
                layer.backgroundColor = MenuBarPalette.actionPillFill.cgColor
            }
            titleLabel.textColor = MenuBarPalette.inkPrimary
        }
    }
}

@MainActor
private final class FlippedDocumentView: NSView {
    override var isFlipped: Bool {
        true
    }
}
