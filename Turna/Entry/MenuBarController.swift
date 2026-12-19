import AppKit
import AppUpdateKit
import CoreText
import Foundation
import QuartzCore
import TurnaCore

/// Pure AppKit `<16ms` Scheme C split-rail menu bar controller owning the `NSStatusItem`
/// and prewarmed `472pt` `MenuBarPanel` (`136pt` rail + `336pt` detail).
///
/// Strictly avoids SwiftUI and `NSHostingView`, keeping idle residency at `0.0%` CPU and
/// performing zero disk, Keychain, or network I/O on click.
@MainActor
public final class MenuBarController: NSObject {
    internal static let leftRailWidth: CGFloat = 136
    private static let railHorizontalPadding: CGFloat = 8
    private static let railVerticalPadding: CGFloat = 8
    private static let footerHeight: CGFloat = 36
    private static let hairlineThickness: CGFloat = 0.5
    private static let screenEdgeMargin: CGFloat = 8

    private struct ActiveUrgentWindows: Equatable {
        let activeAccount: AccountProfile?
        let activeSnapshot: QuotaSnapshot?
        let primaryWindow: QuotaWindow?
        let secondaryWindow: QuotaWindow?
    }

    private enum StatusSeverityBucket: Equatable {
        case normal
        case warning
        case critical
    }

    private struct StatusSegmentAppearanceKey: Equatable {
        let iconKey: String
        let primaryLabel: String
        let primaryText: String
        let secondaryLabel: String
        let secondaryText: String
        let primarySeverity: StatusSeverityBucket
        let secondarySeverity: StatusSeverityBucket
    }

    private struct StatusItemAppearanceKey: Equatable {
        let mode: MenuBarWindowMode
        let isMultiProvider: Bool
        let segments: [StatusSegmentAppearanceKey]
    }

    private struct ProviderHitSegment: Equatable {
        let provider: ProviderID
        let minX: CGFloat
        let maxX: CGFloat
    }

    private enum MultiProviderSegmentLayout {
        case iconOnly
        case singlePercent(text: String, severity: StatusSeverityBucket)
        case singleDisambiguated(
            label: String,
            text: String,
            severity: StatusSeverityBucket,
            valueStartOffset: CGFloat
        )
        case dual(
            topLabel: String,
            bottomLabel: String,
            topText: String,
            bottomText: String,
            topSeverity: StatusSeverityBucket,
            bottomSeverity: StatusSeverityBucket,
            valueColRightOffset: CGFloat
        )

        var isAllNormalSeverity: Bool {
            switch self {
            case .iconOnly:
                return true
            case let .singlePercent(_, severity),
                 let .singleDisambiguated(_, _, severity, _):
                return severity == .normal
            case let .dual(_, _, _, _, topSeverity, bottomSeverity, _):
                return topSeverity == .normal && bottomSeverity == .normal
            }
        }
    }

    private struct LaidOutMultiProviderSegment {
        let originX: CGFloat
        let iconImage: NSImage
        let layout: MultiProviderSegmentLayout
    }

    public private(set) var lastOpenLatencyMilliseconds: Double = 0

    public var isPanelVisible: Bool {
        panel?.isVisible ?? false
    }

    private let runtime: TurnaRuntime
    private var statusItem: NSStatusItem?
    private var panel: MenuBarPanel?
    private var observerToken: UUID?
    private var visibleRefreshTask: Task<Void, Never>?

    private var selectedProvider: ProviderID = .claude
    private var lastObservedMenuBarProvider: ProviderID?
    private var latestSnapshot: TurnaUISnapshot?
    private var lastAppliedStatusAppearance: StatusItemAppearanceKey?
    private var renderedProviderHitSegments: [ProviderHitSegment] = []
    private var lastRenderedMinuteBucket: Int = -1
    private var needsPanelSync = true

    // Split-rail layout hierarchy
    private let splitContainer = FlippedContainerView()
    private let railStack = NSStackView()
    private let verticalHairline = TurnaHairlineView(orientation: .vertical)
    private let detailView = MenuBarProviderDetailView()
    private var railItems: [ProviderID: TurnaProviderRailItemView] = [:]

    // Shared 36pt footer hierarchy
    private let horizontalHairline = TurnaHairlineView(orientation: .horizontal)
    private let footerContainer = NSView()
    private let refreshButton = CompactRefreshButton(size: 24)
    private let footerStatusLabel = NSTextField(labelWithString: "")
    private let manageAccountsButton = FooterLinkButton(title: String(localized: "Main Window"))

    public init(runtime: TurnaRuntime) {
        self.runtime = runtime
        super.init()
    }

    /// Installs the menu bar status item, prewarms the borderless frosted panel, and subscribes
    /// to in-memory `TurnaRuntime` snapshots.
    public func install() {
        guard statusItem == nil else { return }

        let initialSnapshot = runtime.snapshot
        latestSnapshot = initialSnapshot
        lastObservedMenuBarProvider = initialSnapshot.menuBarProvider
        selectedProvider = initialSnapshot.resolvedMenuBarProvider()

        configureStatusItem(with: initialSnapshot)
        buildPrewarmedPanel(with: initialSnapshot)

        observerToken = runtime.addObserver { [weak self] snapshot in
            self?.applySnapshot(snapshot)
        }
    }

    /// Tears down observers, transient monitors, the prewarmed panel, and the `NSStatusItem`.
    public func teardown() {
        if let observerToken {
            runtime.removeObserver(observerToken)
            self.observerToken = nil
        }

        setPanelInteractiveState(visible: false)

        for item in railItems.values {
            item.onSelect = nil
            railStack.removeArrangedSubview(item)
            item.removeFromSuperview()
        }
        railItems.removeAll()

        detailView.teardown()
        refreshButton.onClick = nil
        manageAccountsButton.onClick = nil

        panel?.teardown()
        panel = nil

        if let statusItem {
            NSStatusBar.system.removeStatusItem(statusItem)
            self.statusItem = nil
        }

        splitContainer.removeFromSuperview()
        horizontalHairline.removeFromSuperview()
        footerContainer.removeFromSuperview()

        latestSnapshot = nil
        lastObservedMenuBarProvider = nil
        lastAppliedStatusAppearance = nil
        renderedProviderHitSegments.removeAll()
        lastRenderedMinuteBucket = -1
        needsPanelSync = true
    }

    // MARK: - Status Item Configuration

    private func configureStatusItem(with snapshot: TurnaUISnapshot) {
        let item = NSStatusBar.system.statusItem(withLength: NSStatusItem.variableLength)
        if let button = item.button {
            button.image = ProviderIconCatalog.menuBarGlyph()
            button.imagePosition = .imageLeading
            button.toolTip = String(localized: "Quota monitor and auto-switcher")
            button.setAccessibilityLabel(String(localized: "Turna Menu Bar"))
            button.target = self
            button.action = #selector(handleStatusItemClick(_:))
            button.sendAction(on: [.leftMouseUp, .rightMouseUp])
        }
        statusItem = item
        updateStatusItemAppearance(using: snapshot)
    }

    private static func buildSegmentAppearanceKey(
        for provider: ProviderID?,
        in snapshot: TurnaUISnapshot,
        mode: MenuBarWindowMode,
        now: Date
    ) -> StatusSegmentAppearanceKey {
        let iconKey = provider?.rawValue ?? "glyph"
        let urgent = provider.map {
            Self.resolvedUrgentActiveWindows(for: $0, in: snapshot, now: now)
        }
        let usableUrgent: ActiveUrgentWindows?
        if let urgent,
           let active = urgent.activeAccount,
           active.isEnabled,
           active.health != .disabled,
           !active.isQuarantined(at: now),
           urgent.activeSnapshot != nil
        {
            usableUrgent = urgent
        } else {
            usableUrgent = nil
        }

        let primaryLabel: String
        let primaryText: String
        let secondaryLabel: String
        let secondaryText: String
        let primarySeverity: StatusSeverityBucket
        let secondarySeverity: StatusSeverityBucket

        if mode == .both {
            if let primaryWindow = usableUrgent?.primaryWindow {
                primaryLabel = TurnaFormatting.unifiedShortWindowLabel(
                    for: primaryWindow,
                    isPrimary: true,
                    now: now
                )
                primaryText = TurnaFormatting.compactPercentText(
                    remainingFraction: primaryWindow.remainingFraction
                )
                primarySeverity = Self.severityBucket(for: primaryWindow.remainingFraction)
            } else {
                primaryLabel = ""
                primaryText = ""
                primarySeverity = .normal
            }
            if let secondaryWindow = usableUrgent?.secondaryWindow {
                secondaryLabel = TurnaFormatting.unifiedShortWindowLabel(
                    for: secondaryWindow,
                    isPrimary: false,
                    now: now
                )
                secondaryText = TurnaFormatting.compactPercentText(
                    remainingFraction: secondaryWindow.remainingFraction
                )
                secondarySeverity = Self.severityBucket(for: secondaryWindow.remainingFraction)
            } else {
                secondaryLabel = ""
                secondaryText = ""
                secondarySeverity = .normal
            }
        } else {
            let remainingFraction: Double?
            switch mode {
            case .off:
                remainingFraction = nil
            case .fiveHour:
                remainingFraction = usableUrgent?.primaryWindow?.remainingFraction
            case .weekly:
                remainingFraction = usableUrgent?.secondaryWindow?.remainingFraction
            case .both:
                remainingFraction = nil
            }
            primaryLabel = ""
            if let remainingFraction {
                primaryText = TurnaFormatting.compactPercentText(remainingFraction: remainingFraction)
                primarySeverity = Self.severityBucket(for: remainingFraction)
            } else {
                primaryText = ""
                primarySeverity = .normal
            }
            secondaryLabel = ""
            secondaryText = ""
            secondarySeverity = .normal
        }

        return StatusSegmentAppearanceKey(
            iconKey: iconKey,
            primaryLabel: primaryLabel,
            primaryText: primaryText,
            secondaryLabel: secondaryLabel,
            secondaryText: secondaryText,
            primarySeverity: primarySeverity,
            secondarySeverity: secondarySeverity
        )
    }

    private func updateStatusItemAppearance(using snapshot: TurnaUISnapshot, now: Date = Date()) {
        guard let button = statusItem?.button else { return }

        let mode = snapshot.menuBarWindowMode
        if snapshot.isMultiProviderMenuBar {
            let providers = snapshot.resolvedMenuBarProviders()
            let segmentEntries: [(provider: ProviderID, key: StatusSegmentAppearanceKey)] = providers.map { provider in
                (
                    provider: provider,
                    key: Self.buildSegmentAppearanceKey(
                        for: provider,
                        in: snapshot,
                        mode: mode,
                        now: now
                    )
                )
            }
            let appearanceKey = StatusItemAppearanceKey(
                mode: mode,
                isMultiProvider: true,
                segments: segmentEntries.map(\.key)
            )
            guard appearanceKey != lastAppliedStatusAppearance else { return }
            lastAppliedStatusAppearance = appearanceKey

            let rendered = Self.renderMultiProviderStatusImage(
                segments: segmentEntries,
                mode: mode
            )
            renderedProviderHitSegments = rendered.hitSegments
            button.image = rendered.image
            button.title = ""
            button.attributedTitle = NSAttributedString(string: "")
            button.imagePosition = .imageOnly
            return
        }

        let resolvedProvider: ProviderID?
        if let explicitSingle = snapshot.menuBarProviders.first {
            resolvedProvider = explicitSingle
        } else {
            resolvedProvider = snapshot.accounts.isEmpty
                ? nil
                : snapshot.resolvedMenuBarProvider()
        }
        let segmentKey = Self.buildSegmentAppearanceKey(
            for: resolvedProvider,
            in: snapshot,
            mode: mode,
            now: now
        )

        let appearanceKey = StatusItemAppearanceKey(
            mode: mode,
            isMultiProvider: false,
            segments: [segmentKey]
        )
        let previousAppearance = lastAppliedStatusAppearance
        guard appearanceKey != previousAppearance else { return }
        lastAppliedStatusAppearance = appearanceKey
        if !renderedProviderHitSegments.isEmpty {
            renderedProviderHitSegments.removeAll()
        }

        let primaryLabel = segmentKey.primaryLabel
        let primaryText = segmentKey.primaryText
        let secondaryLabel = segmentKey.secondaryLabel
        let secondaryText = segmentKey.secondaryText
        let primarySeverity = segmentKey.primarySeverity
        let secondarySeverity = segmentKey.secondarySeverity

        if mode == .both {
            let fallbackPrimaryLabel = String(localized: "WindowShort")
            let fallbackSecondaryLabel = String(localized: "WeeklyPeriodShort")
            if let resolvedProvider, !primaryText.isEmpty, !secondaryText.isEmpty {
                let resolvedTopLabel = primaryLabel.isEmpty ? fallbackPrimaryLabel : primaryLabel
                let resolvedBottomLabel = secondaryLabel.isEmpty ? fallbackSecondaryLabel : secondaryLabel
                button.image = Self.renderDualQuotaStatusImage(
                    provider: resolvedProvider,
                    topWindowLabel: resolvedTopLabel,
                    bottomWindowLabel: resolvedBottomLabel,
                    topPercentText: primaryText,
                    bottomPercentText: secondaryText,
                    topSeverity: primarySeverity,
                    bottomSeverity: secondarySeverity
                )
                button.title = ""
                button.attributedTitle = NSAttributedString(string: "")
                button.imagePosition = .imageOnly
            } else if let resolvedProvider, !primaryText.isEmpty, !primaryLabel.isEmpty {
                button.image = Self.renderSingleWindowDisambiguatedStatusImage(
                    provider: resolvedProvider,
                    windowLabel: primaryLabel,
                    percentText: primaryText,
                    severity: primarySeverity
                )
                button.title = ""
                button.attributedTitle = NSAttributedString(string: "")
                button.imagePosition = .imageOnly
            } else if let resolvedProvider, !primaryText.isEmpty {
                button.image = ProviderIconCatalog.menuBarProviderTemplateImage(for: resolvedProvider, size: 16)
                Self.applySinglePercentageAttributedTitle(
                    primaryText,
                    severity: primarySeverity,
                    to: button
                )
            } else if let resolvedProvider, !secondaryText.isEmpty {
                button.image = Self.renderSingleWindowDisambiguatedStatusImage(
                    provider: resolvedProvider,
                    windowLabel: secondaryLabel.isEmpty ? fallbackSecondaryLabel : secondaryLabel,
                    percentText: secondaryText,
                    severity: secondarySeverity
                )
                button.title = ""
                button.attributedTitle = NSAttributedString(string: "")
                button.imagePosition = .imageOnly
            } else {
                if let resolvedProvider {
                    button.image = ProviderIconCatalog.menuBarProviderTemplateImage(for: resolvedProvider, size: 16)
                } else {
                    button.image = ProviderIconCatalog.menuBarGlyph()
                }
                button.title = ""
                button.attributedTitle = NSAttributedString(string: "")
                button.imagePosition = .imageOnly
            }
            return
        }

        let needsStandaloneImage = previousAppearance == nil
            || previousAppearance?.isMultiProvider == true
            || previousAppearance?.segments.first?.iconKey != segmentKey.iconKey
            || previousAppearance?.mode == .both
        if needsStandaloneImage {
            if let resolvedProvider {
                button.image = ProviderIconCatalog.menuBarProviderTemplateImage(for: resolvedProvider, size: 16)
            } else {
                button.image = ProviderIconCatalog.menuBarGlyph()
            }
        }

        if primaryText.isEmpty {
            button.title = ""
            button.attributedTitle = NSAttributedString(string: "")
            button.imagePosition = .imageOnly
        } else {
            Self.applySinglePercentageAttributedTitle(
                primaryText,
                severity: primarySeverity,
                to: button
            )
        }
    }

    private static func applySinglePercentageAttributedTitle(
        _ percentText: String,
        severity: StatusSeverityBucket,
        to button: NSStatusBarButton
    ) {
        var attributes: [NSAttributedString.Key: Any] = [
            .font: NSFont.monospacedDigitSystemFont(ofSize: 12, weight: .medium),
            .baselineOffset: 0.5,
        ]
        switch severity {
        case .critical:
            attributes[.foregroundColor] = MenuBarPalette.semanticDanger
        case .warning:
            attributes[.foregroundColor] = MenuBarPalette.semanticWarn
        case .normal:
            break
        }
        button.attributedTitle = NSAttributedString(string: " \(percentText)", attributes: attributes)
        button.imagePosition = .imageLeading
    }

    private nonisolated static func severityBucket(for fraction: Double?) -> StatusSeverityBucket {
        guard let fraction else { return .normal }
        let clamped: Double
        if fraction.isNaN {
            clamped = 0.0
        } else {
            clamped = min(max(fraction, 0.0), 1.0)
        }
        if clamped <= 0.05 {
            return .critical
        } else if clamped <= 0.20 {
            return .warning
        } else {
            return .normal
        }
    }

    private nonisolated static func measureAdvanceWidth(text: String, font: NSFont) -> CGFloat {
        let attributed = NSAttributedString(string: text, attributes: [.font: font])
        let line = CTLineCreateWithAttributedString(attributed)
        return CGFloat(CTLineGetTypographicBounds(line, nil, nil, nil))
    }

    private nonisolated static func drawTintedIcon(
        _ iconImage: NSImage,
        in iconRect: NSRect,
        tintColor: NSColor,
        context: CGContext
    ) {
        context.saveGState()
        context.beginTransparencyLayer(in: iconRect, auxiliaryInfo: nil)
        iconImage.draw(
            in: iconRect,
            from: .zero,
            operation: .sourceOver,
            fraction: 1.0,
            respectFlipped: true,
            hints: nil
        )
        context.setBlendMode(.sourceIn)
        tintColor.setFill()
        context.fill(iconRect)
        context.endTransparencyLayer()
        context.restoreGState()
    }

    private nonisolated static func drawCTLine(
        text: String,
        font: NSFont,
        color: NSColor,
        at origin: CGPoint,
        in context: CGContext
    ) {
        let attributes: [NSAttributedString.Key: Any] = [
            .font: font,
            NSAttributedString.Key(rawValue: kCTForegroundColorFromContextAttributeName as String): true,
        ]
        let line = CTLineCreateWithAttributedString(NSAttributedString(string: text, attributes: attributes))
        context.saveGState()
        color.setFill()
        context.textMatrix = .identity
        context.textPosition = origin
        CTLineDraw(line, context)
        context.restoreGState()
    }

    private nonisolated static func drawRightAlignedCTLine(
        text: String,
        font: NSFont,
        color: NSColor,
        rightX: CGFloat,
        baselineY: CGFloat,
        in context: CGContext
    ) {
        let attributes: [NSAttributedString.Key: Any] = [
            .font: font,
            NSAttributedString.Key(rawValue: kCTForegroundColorFromContextAttributeName as String): true,
        ]
        let line = CTLineCreateWithAttributedString(NSAttributedString(string: text, attributes: attributes))
        let width = CGFloat(CTLineGetTypographicBounds(line, nil, nil, nil))
        context.saveGState()
        color.setFill()
        context.textMatrix = .identity
        context.textPosition = CGPoint(x: rightX - width, y: baselineY)
        CTLineDraw(line, context)
        context.restoreGState()
    }

    private static func renderDualQuotaStatusImage(
        provider: ProviderID,
        topWindowLabel: String,
        bottomWindowLabel: String,
        topPercentText: String,
        bottomPercentText: String,
        topSeverity: StatusSeverityBucket,
        bottomSeverity: StatusSeverityBucket
    ) -> NSImage {
        let height: CGFloat = 22.0
        let iconSize: CGFloat = 16.0
        let iconY: CGFloat = 3.0
        let textStartX: CGFloat = iconSize + 4.5
        let colGap: CGFloat = 2.5

        let labelFont = NSFont.monospacedDigitSystemFont(ofSize: 9.0, weight: .medium)
        let valueFont = NSFont.monospacedDigitSystemFont(ofSize: 9.5, weight: .semibold)

        let capH = valueFont.capHeight
        let rowGap: CGFloat = 2.5
        let visualH = capH * 2.0 + rowGap
        let bottomBaseline = (((height - visualH) / 2.0) * 2.0).rounded() / 2.0
        let topBaseline = ((bottomBaseline + capH + rowGap) * 2.0).rounded() / 2.0

        let labelColWidth = ceil(max(
            measureAdvanceWidth(text: topWindowLabel, font: labelFont),
            measureAdvanceWidth(text: bottomWindowLabel, font: labelFont)
        ))
        let minValWidth = ceil(measureAdvanceWidth(text: "88%", font: valueFont))
        let valueColWidth = max(
            minValWidth,
            ceil(max(
                measureAdvanceWidth(text: topPercentText, font: valueFont),
                measureAdvanceWidth(text: bottomPercentText, font: valueFont)
            ))
        )
        let valueColRight = textStartX + labelColWidth + colGap + valueColWidth
        let totalWidth = ceil(valueColRight)

        let iconImage = ProviderIconCatalog.menuBarProviderTemplateImage(for: provider, size: iconSize)
        let useTemplate = (topSeverity == .normal && bottomSeverity == .normal)
        let warnColor = MenuBarPalette.semanticWarn
        let dangerColor = MenuBarPalette.semanticDanger

        let compositeImage = NSImage(size: NSSize(width: totalWidth, height: height), flipped: false) { rect in
            guard let context = NSGraphicsContext.current?.cgContext else {
                return false
            }

            context.saveGState()
            context.translateBy(x: rect.minX, y: rect.minY)

            let iconTintColor: NSColor
            let labelColor: NSColor
            let topValueColor: NSColor
            let bottomValueColor: NSColor

            if useTemplate {
                iconTintColor = NSColor.black
                labelColor = NSColor.black.withAlphaComponent(0.56)
                topValueColor = NSColor.black
                bottomValueColor = NSColor.black
            } else {
                iconTintColor = NSColor.labelColor
                labelColor = NSColor.labelColor.withAlphaComponent(0.58)
                switch topSeverity {
                case .normal:
                    topValueColor = NSColor.labelColor
                case .warning:
                    topValueColor = warnColor
                case .critical:
                    topValueColor = dangerColor
                }
                switch bottomSeverity {
                case .normal:
                    bottomValueColor = NSColor.labelColor
                case .warning:
                    bottomValueColor = warnColor
                case .critical:
                    bottomValueColor = dangerColor
                }
            }

            let iconRect = NSRect(x: 0, y: iconY, width: iconSize, height: iconSize)
            drawTintedIcon(iconImage, in: iconRect, tintColor: iconTintColor, context: context)

            drawCTLine(
                text: topWindowLabel,
                font: labelFont,
                color: labelColor,
                at: CGPoint(x: textStartX, y: topBaseline),
                in: context
            )
            drawCTLine(
                text: bottomWindowLabel,
                font: labelFont,
                color: labelColor,
                at: CGPoint(x: textStartX, y: bottomBaseline),
                in: context
            )

            drawRightAlignedCTLine(
                text: topPercentText,
                font: valueFont,
                color: topValueColor,
                rightX: valueColRight,
                baselineY: topBaseline,
                in: context
            )
            drawRightAlignedCTLine(
                text: bottomPercentText,
                font: valueFont,
                color: bottomValueColor,
                rightX: valueColRight,
                baselineY: bottomBaseline,
                in: context
            )

            context.restoreGState()
            return true
        }
        compositeImage.isTemplate = useTemplate
        return compositeImage
    }

    private static func renderSingleWindowDisambiguatedStatusImage(
        provider: ProviderID,
        windowLabel: String,
        percentText: String,
        severity: StatusSeverityBucket
    ) -> NSImage {
        let height: CGFloat = 22.0
        let iconSize: CGFloat = 16.0
        let iconY: CGFloat = 3.0
        let textStartX: CGFloat = iconSize + 4.5
        let prefixGap: CGFloat = 3.0

        let prefixFont = NSFont.monospacedDigitSystemFont(ofSize: 10.0, weight: .medium)
        let valueFont = NSFont.monospacedDigitSystemFont(ofSize: 12.0, weight: .medium)

        let baselineY = (((height - valueFont.capHeight) / 2.0) * 2.0).rounded() / 2.0
        let prefixWidth = measureAdvanceWidth(text: windowLabel, font: prefixFont)
        let valueWidth = measureAdvanceWidth(text: percentText, font: valueFont)
        let valueStartX = textStartX + prefixWidth + prefixGap
        let totalWidth = ceil(valueStartX + valueWidth)

        let iconImage = ProviderIconCatalog.menuBarProviderTemplateImage(for: provider, size: iconSize)
        let useTemplate = (severity == .normal)
        let warnColor = MenuBarPalette.semanticWarn
        let dangerColor = MenuBarPalette.semanticDanger

        let compositeImage = NSImage(size: NSSize(width: totalWidth, height: height), flipped: false) { rect in
            guard let context = NSGraphicsContext.current?.cgContext else {
                return false
            }

            context.saveGState()
            context.translateBy(x: rect.minX, y: rect.minY)

            let iconTintColor: NSColor
            let prefixColor: NSColor
            let valueColor: NSColor

            if useTemplate {
                iconTintColor = NSColor.black
                prefixColor = NSColor.black.withAlphaComponent(0.58)
                valueColor = NSColor.black
            } else {
                iconTintColor = NSColor.labelColor
                prefixColor = NSColor.labelColor.withAlphaComponent(0.58)
                switch severity {
                case .normal:
                    valueColor = NSColor.labelColor
                case .warning:
                    valueColor = warnColor
                case .critical:
                    valueColor = dangerColor
                }
            }

            let iconRect = NSRect(x: 0, y: iconY, width: iconSize, height: iconSize)
            drawTintedIcon(iconImage, in: iconRect, tintColor: iconTintColor, context: context)

            drawCTLine(
                text: windowLabel,
                font: prefixFont,
                color: prefixColor,
                at: CGPoint(x: textStartX, y: baselineY),
                in: context
            )
            drawCTLine(
                text: percentText,
                font: valueFont,
                color: valueColor,
                at: CGPoint(x: valueStartX, y: baselineY),
                in: context
            )

            context.restoreGState()
            return true
        }
        compositeImage.isTemplate = useTemplate
        return compositeImage
    }

    private nonisolated static func resolvedValueColor(
        for severity: StatusSeverityBucket,
        useTemplate: Bool,
        warnColor: NSColor,
        dangerColor: NSColor
    ) -> NSColor {
        if useTemplate {
            return NSColor.black
        }
        switch severity {
        case .normal:
            return NSColor.labelColor
        case .warning:
            return warnColor
        case .critical:
            return dangerColor
        }
    }

    private static func renderMultiProviderStatusImage(
        segments: [(provider: ProviderID, key: StatusSegmentAppearanceKey)],
        mode: MenuBarWindowMode
    ) -> (image: NSImage, hitSegments: [ProviderHitSegment]) {
        let height: CGFloat = 22.0
        let iconSize: CGFloat = 16.0
        let iconY: CGFloat = 3.0
        let singlePercentGap: CGFloat = 4.0
        let dualTextOffset: CGFloat = iconSize + 4.5
        let dualColGap: CGFloat = 2.5
        let dualRowGap: CGFloat = 2.5
        let disambiguatedPrefixGap: CGFloat = 3.0
        let interSegmentGap: CGFloat = (mode == .off) ? 8.0 : 10.0

        let singleValueFont = NSFont.monospacedDigitSystemFont(ofSize: 12.0, weight: .medium)
        let dualLabelFont = NSFont.monospacedDigitSystemFont(ofSize: 9.0, weight: .medium)
        let dualValueFont = NSFont.monospacedDigitSystemFont(ofSize: 9.5, weight: .semibold)
        let disambiguatedPrefixFont = NSFont.monospacedDigitSystemFont(ofSize: 10.0, weight: .medium)

        let singleBaselineY = (((height - singleValueFont.capHeight) / 2.0) * 2.0).rounded() / 2.0
        let dualCapH = dualValueFont.capHeight
        let dualVisualH = dualCapH * 2.0 + dualRowGap
        let dualBottomBaseline = (((height - dualVisualH) / 2.0) * 2.0).rounded() / 2.0
        let dualTopBaseline = ((dualBottomBaseline + dualCapH + dualRowGap) * 2.0).rounded() / 2.0
        let minDualValWidth = ceil(measureAdvanceWidth(text: "88%", font: dualValueFont))

        let fallbackPrimaryLabel = String(localized: "WindowShort")
        let fallbackSecondaryLabel = String(localized: "WeeklyPeriodShort")

        var cursorX: CGFloat = 0
        var laidOutSegments: [LaidOutMultiProviderSegment] = []
        var hitSegments: [ProviderHitSegment] = []
        laidOutSegments.reserveCapacity(segments.count)
        hitSegments.reserveCapacity(segments.count)

        for (index, entry) in segments.enumerated() {
            if index > 0 {
                cursorX += interSegmentGap
            }
            let originX = cursorX
            let key = entry.key
            let iconImage = ProviderIconCatalog.menuBarProviderTemplateImage(for: entry.provider, size: iconSize)

            let segmentWidth: CGFloat
            let layout: MultiProviderSegmentLayout

            if mode == .both {
                if !key.primaryText.isEmpty, !key.secondaryText.isEmpty {
                    let topLabel = key.primaryLabel.isEmpty ? fallbackPrimaryLabel : key.primaryLabel
                    let bottomLabel = key.secondaryLabel.isEmpty ? fallbackSecondaryLabel : key.secondaryLabel
                    let labelColWidth = ceil(max(
                        measureAdvanceWidth(text: topLabel, font: dualLabelFont),
                        measureAdvanceWidth(text: bottomLabel, font: dualLabelFont)
                    ))
                    let valueColWidth = max(
                        minDualValWidth,
                        ceil(max(
                            measureAdvanceWidth(text: key.primaryText, font: dualValueFont),
                            measureAdvanceWidth(text: key.secondaryText, font: dualValueFont)
                        ))
                    )
                    let valueColRightOffset = dualTextOffset + labelColWidth + dualColGap + valueColWidth
                    segmentWidth = ceil(valueColRightOffset)
                    layout = .dual(
                        topLabel: topLabel,
                        bottomLabel: bottomLabel,
                        topText: key.primaryText,
                        bottomText: key.secondaryText,
                        topSeverity: key.primarySeverity,
                        bottomSeverity: key.secondarySeverity,
                        valueColRightOffset: valueColRightOffset
                    )
                } else if !key.primaryText.isEmpty, !key.primaryLabel.isEmpty {
                    let prefixWidth = measureAdvanceWidth(text: key.primaryLabel, font: disambiguatedPrefixFont)
                    let valueWidth = measureAdvanceWidth(text: key.primaryText, font: singleValueFont)
                    let valueStartOffset = dualTextOffset + prefixWidth + disambiguatedPrefixGap
                    segmentWidth = ceil(valueStartOffset + valueWidth)
                    layout = .singleDisambiguated(
                        label: key.primaryLabel,
                        text: key.primaryText,
                        severity: key.primarySeverity,
                        valueStartOffset: valueStartOffset
                    )
                } else if !key.primaryText.isEmpty {
                    let valueWidth = measureAdvanceWidth(text: key.primaryText, font: singleValueFont)
                    segmentWidth = ceil(iconSize + singlePercentGap + valueWidth)
                    layout = .singlePercent(text: key.primaryText, severity: key.primarySeverity)
                } else if !key.secondaryText.isEmpty {
                    let windowLabel = key.secondaryLabel.isEmpty ? fallbackSecondaryLabel : key.secondaryLabel
                    let prefixWidth = measureAdvanceWidth(text: windowLabel, font: disambiguatedPrefixFont)
                    let valueWidth = measureAdvanceWidth(text: key.secondaryText, font: singleValueFont)
                    let valueStartOffset = dualTextOffset + prefixWidth + disambiguatedPrefixGap
                    segmentWidth = ceil(valueStartOffset + valueWidth)
                    layout = .singleDisambiguated(
                        label: windowLabel,
                        text: key.secondaryText,
                        severity: key.secondarySeverity,
                        valueStartOffset: valueStartOffset
                    )
                } else {
                    segmentWidth = iconSize
                    layout = .iconOnly
                }
            } else if mode == .off || key.primaryText.isEmpty {
                segmentWidth = iconSize
                layout = .iconOnly
            } else {
                let valueWidth = measureAdvanceWidth(text: key.primaryText, font: singleValueFont)
                segmentWidth = ceil(iconSize + singlePercentGap + valueWidth)
                layout = .singlePercent(text: key.primaryText, severity: key.primarySeverity)
            }

            laidOutSegments.append(
                LaidOutMultiProviderSegment(
                    originX: originX,
                    iconImage: iconImage,
                    layout: layout
                )
            )
            hitSegments.append(
                ProviderHitSegment(
                    provider: entry.provider,
                    minX: originX,
                    maxX: originX + segmentWidth
                )
            )
            cursorX = originX + segmentWidth
        }

        let totalWidth = max(iconSize, ceil(cursorX))
        let useTemplate = laidOutSegments.allSatisfy { $0.layout.isAllNormalSeverity }
        let warnColor = MenuBarPalette.semanticWarn
        let dangerColor = MenuBarPalette.semanticDanger
        let frozenSegments = laidOutSegments

        let compositeImage = NSImage(size: NSSize(width: totalWidth, height: height), flipped: false) { rect in
            guard let context = NSGraphicsContext.current?.cgContext else {
                return false
            }

            context.saveGState()
            context.translateBy(x: rect.minX, y: rect.minY)

            let iconTintColor: NSColor = useTemplate ? NSColor.black : NSColor.labelColor
            let dualLabelColor: NSColor = useTemplate
                ? NSColor.black.withAlphaComponent(0.56)
                : NSColor.labelColor.withAlphaComponent(0.58)
            let disambiguatedLabelColor: NSColor = useTemplate
                ? NSColor.black.withAlphaComponent(0.58)
                : NSColor.labelColor.withAlphaComponent(0.58)

            for segment in frozenSegments {
                let originX = segment.originX
                let iconRect = NSRect(x: originX, y: iconY, width: iconSize, height: iconSize)
                drawTintedIcon(segment.iconImage, in: iconRect, tintColor: iconTintColor, context: context)

                switch segment.layout {
                case .iconOnly:
                    break

                case let .singlePercent(text, severity):
                    let valueColor = resolvedValueColor(
                        for: severity,
                        useTemplate: useTemplate,
                        warnColor: warnColor,
                        dangerColor: dangerColor
                    )
                    drawCTLine(
                        text: text,
                        font: singleValueFont,
                        color: valueColor,
                        at: CGPoint(x: originX + iconSize + singlePercentGap, y: singleBaselineY),
                        in: context
                    )

                case let .singleDisambiguated(label, text, severity, valueStartOffset):
                    let valueColor = resolvedValueColor(
                        for: severity,
                        useTemplate: useTemplate,
                        warnColor: warnColor,
                        dangerColor: dangerColor
                    )
                    drawCTLine(
                        text: label,
                        font: disambiguatedPrefixFont,
                        color: disambiguatedLabelColor,
                        at: CGPoint(x: originX + dualTextOffset, y: singleBaselineY),
                        in: context
                    )
                    drawCTLine(
                        text: text,
                        font: singleValueFont,
                        color: valueColor,
                        at: CGPoint(x: originX + valueStartOffset, y: singleBaselineY),
                        in: context
                    )

                case let .dual(topLabel, bottomLabel, topText, bottomText, topSeverity, bottomSeverity, valueColRightOffset):
                    let topValueColor = resolvedValueColor(
                        for: topSeverity,
                        useTemplate: useTemplate,
                        warnColor: warnColor,
                        dangerColor: dangerColor
                    )
                    let bottomValueColor = resolvedValueColor(
                        for: bottomSeverity,
                        useTemplate: useTemplate,
                        warnColor: warnColor,
                        dangerColor: dangerColor
                    )
                    drawCTLine(
                        text: topLabel,
                        font: dualLabelFont,
                        color: dualLabelColor,
                        at: CGPoint(x: originX + dualTextOffset, y: dualTopBaseline),
                        in: context
                    )
                    drawCTLine(
                        text: bottomLabel,
                        font: dualLabelFont,
                        color: dualLabelColor,
                        at: CGPoint(x: originX + dualTextOffset, y: dualBottomBaseline),
                        in: context
                    )
                    drawRightAlignedCTLine(
                        text: topText,
                        font: dualValueFont,
                        color: topValueColor,
                        rightX: originX + valueColRightOffset,
                        baselineY: dualTopBaseline,
                        in: context
                    )
                    drawRightAlignedCTLine(
                        text: bottomText,
                        font: dualValueFont,
                        color: bottomValueColor,
                        rightX: originX + valueColRightOffset,
                        baselineY: dualBottomBaseline,
                        in: context
                    )
                }
            }

            context.restoreGState()
            return true
        }
        compositeImage.isTemplate = useTemplate
        return (compositeImage, hitSegments)
    }

    // MARK: - Prewarmed Split-Rail Panel Construction (472pt total = 136pt rail + 336pt detail)

    private func buildPrewarmedPanel(with initialSnapshot: TurnaUISnapshot) {
        let prewarmed = MenuBarPanel(initialHeight: MenuBarPanel.initialHeight)
        prewarmed.onDidDismiss = { [weak self] in
            self?.setPanelInteractiveState(visible: false)
        }

        let container = prewarmed.glassContainerView

        splitContainer.translatesAutoresizingMaskIntoConstraints = false
        splitContainer.clipsToBounds = true
        footerContainer.translatesAutoresizingMaskIntoConstraints = false

        container.addSubview(splitContainer)
        container.addSubview(horizontalHairline)
        container.addSubview(footerContainer)

        NSLayoutConstraint.activate([
            splitContainer.leadingAnchor.constraint(equalTo: container.leadingAnchor),
            splitContainer.trailingAnchor.constraint(equalTo: container.trailingAnchor),
            splitContainer.topAnchor.constraint(equalTo: container.topAnchor),

            horizontalHairline.leadingAnchor.constraint(equalTo: container.leadingAnchor),
            horizontalHairline.trailingAnchor.constraint(equalTo: container.trailingAnchor),
            horizontalHairline.topAnchor.constraint(equalTo: splitContainer.bottomAnchor),

            footerContainer.leadingAnchor.constraint(equalTo: container.leadingAnchor),
            footerContainer.trailingAnchor.constraint(equalTo: container.trailingAnchor),
            footerContainer.topAnchor.constraint(equalTo: horizontalHairline.bottomAnchor),
            footerContainer.bottomAnchor.constraint(equalTo: container.bottomAnchor),
            footerContainer.heightAnchor.constraint(equalToConstant: Self.footerHeight),
        ])

        // Left 136pt provider rail
        let railContentWidth = Self.leftRailWidth - (Self.railHorizontalPadding * 2) - Self.hairlineThickness
        railStack.orientation = .vertical
        railStack.alignment = .leading
        railStack.spacing = 4
        railStack.translatesAutoresizingMaskIntoConstraints = false

        for provider in ProviderID.allCases {
            let railItem = TurnaProviderRailItemView(provider: provider, itemWidth: railContentWidth)
            railItem.onSelect = { [weak self] in
                self?.selectProvider(provider)
            }
            railItems[provider] = railItem
            railStack.addArrangedSubview(railItem)
        }

        // Right 336pt detail canvas
        wireDetailCallbacks()

        splitContainer.addSubview(railStack)
        splitContainer.addSubview(verticalHairline)
        splitContainer.addSubview(detailView)

        let railBottomConstraint = railStack.bottomAnchor.constraint(
            lessThanOrEqualTo: splitContainer.bottomAnchor,
            constant: -Self.railVerticalPadding
        )
        railBottomConstraint.priority = .defaultHigh

        NSLayoutConstraint.activate([
            railStack.leadingAnchor.constraint(equalTo: splitContainer.leadingAnchor, constant: Self.railHorizontalPadding),
            railStack.topAnchor.constraint(equalTo: splitContainer.topAnchor, constant: Self.railVerticalPadding),
            railStack.widthAnchor.constraint(equalToConstant: railContentWidth),
            railBottomConstraint,

            verticalHairline.leadingAnchor.constraint(equalTo: splitContainer.leadingAnchor, constant: Self.leftRailWidth - Self.hairlineThickness),
            verticalHairline.topAnchor.constraint(equalTo: splitContainer.topAnchor),
            verticalHairline.bottomAnchor.constraint(equalTo: splitContainer.bottomAnchor),

            detailView.leadingAnchor.constraint(equalTo: splitContainer.leadingAnchor, constant: Self.leftRailWidth),
            detailView.trailingAnchor.constraint(equalTo: splitContainer.trailingAnchor),
            detailView.topAnchor.constraint(equalTo: splitContainer.topAnchor),
            detailView.bottomAnchor.constraint(equalTo: splitContainer.bottomAnchor),
        ])

        configureFooter()

        panel = prewarmed

        // Pre-render the initial in-memory snapshot once so the layer tree is warm before first click.
        let now = Date()
        applyPanelContent(initialSnapshot, now: now)
        needsPanelSync = false
        container.layoutSubtreeIfNeeded()
        setPanelInteractiveState(visible: false)
    }

    private func wireDetailCallbacks() {
        detailView.onSelectAccount = { [weak self] provider, accountID in
            self?.runtime.switchAccount(provider: provider, to: accountID)
        }
        detailView.onToggleAutoSwitch = { [weak self] provider, isOn in
            self?.runtime.setProviderAutoSwitchEnabled(isOn, for: provider)
        }
        detailView.onOpenMainWindow = { [weak self] provider in
            self?.openMainWindow(section: Self.mainWindowSection(for: provider))
        }
        detailView.onAddAccount = { [weak self] provider in
            self?.openMainWindow(
                section: Self.mainWindowSection(for: provider),
                pendingAction: .addAccount(provider)
            )
        }
        detailView.onReauthorizeAccount = { [weak self] provider, accountID in
            self?.openMainWindow(
                section: Self.mainWindowSection(for: provider),
                pendingAction: .reauthorizeAccount(provider, accountID)
            )
        }
        detailView.onDismissRollback = { [weak self] provider in
            self?.runtime.dismissRollbackNotice(for: provider)
        }
        detailView.onRestartCodexDesktop = { [weak self] in
            self?.runtime.restartCodexDesktopGracefully()
        }
        detailView.onDismissDesktopRestartAdvisory = { [weak self] provider in
            self?.runtime.dismissDesktopRestartAdvisory(for: provider)
        }
        detailView.onRetryRefresh = { [weak self] provider in
            self?.runtime.triggerManualRefresh(providers: [provider])
        }
    }

    private func configureFooter() {
        refreshButton.translatesAutoresizingMaskIntoConstraints = false
        refreshButton.toolTip = String(localized: "Refresh Now")
        refreshButton.setAccessibilityLabel(String(localized: "Refresh Now"))
        refreshButton.onClick = { [weak self] in
            self?.runtime.refreshAll()
        }

        footerStatusLabel.font = NSFont.monospacedDigitSystemFont(ofSize: 11.5, weight: .regular)
        footerStatusLabel.textColor = MenuBarPalette.inkTertiary
        footerStatusLabel.lineBreakMode = .byTruncatingTail
        footerStatusLabel.maximumNumberOfLines = 1
        footerStatusLabel.translatesAutoresizingMaskIntoConstraints = false
        footerStatusLabel.setContentHuggingPriority(.defaultLow, for: .horizontal)
        footerStatusLabel.setContentCompressionResistancePriority(.defaultLow, for: .horizontal)

        manageAccountsButton.translatesAutoresizingMaskIntoConstraints = false
        manageAccountsButton.toolTip = String(localized: "Open Main Window")
        manageAccountsButton.setContentHuggingPriority(.required, for: .horizontal)
        manageAccountsButton.setContentCompressionResistancePriority(.required, for: .horizontal)
        manageAccountsButton.onClick = { [weak self] in
            guard let self else { return }
            self.openMainWindow(section: Self.mainWindowSection(for: self.selectedProvider))
        }

        footerContainer.addSubview(refreshButton)
        footerContainer.addSubview(footerStatusLabel)
        footerContainer.addSubview(manageAccountsButton)

        NSLayoutConstraint.activate([
            refreshButton.leadingAnchor.constraint(equalTo: footerContainer.leadingAnchor, constant: 11),
            refreshButton.centerYAnchor.constraint(equalTo: footerContainer.centerYAnchor),

            footerStatusLabel.leadingAnchor.constraint(equalTo: refreshButton.trailingAnchor, constant: 7),
            footerStatusLabel.centerYAnchor.constraint(equalTo: footerContainer.centerYAnchor),
            footerStatusLabel.trailingAnchor.constraint(lessThanOrEqualTo: manageAccountsButton.leadingAnchor, constant: -8),

            manageAccountsButton.trailingAnchor.constraint(equalTo: footerContainer.trailingAnchor, constant: -11),
            manageAccountsButton.centerYAnchor.constraint(equalTo: footerContainer.centerYAnchor),
        ])
    }

    // MARK: - Provider Selection & Snapshot Diffing

    private func selectProvider(_ provider: ProviderID) {
        guard selectedProvider != provider else { return }
        selectedProvider = provider
        lastObservedMenuBarProvider = provider

        if runtime.snapshot.menuBarProvider != provider {
            runtime.setMenuBarProvider(provider)
            return
        }

        let snapshot = latestSnapshot ?? runtime.snapshot
        updateStatusItemAppearance(using: snapshot)
        applyPanelContent(snapshot, now: Date())
        needsPanelSync = false
        resizePanelToFitContent()
    }

    private func resolveSelectedProviderIfEmpty(in snapshot: TurnaUISnapshot) {
        if snapshot.menuBarProviders.count == 1,
           let explicitSingle = snapshot.menuBarProviders.first
        {
            if selectedProvider == explicitSingle {
                return
            }
        }
        if snapshot.accounts(for: selectedProvider).isEmpty,
           !snapshot.accounts.isEmpty
        {
            selectedProvider = snapshot.resolvedMenuBarProvider()
        }
    }

    private func applySnapshot(_ snapshot: TurnaUISnapshot) {
        latestSnapshot = snapshot

        let menuBarProviderChanged = lastObservedMenuBarProvider != snapshot.menuBarProvider
        lastObservedMenuBarProvider = snapshot.menuBarProvider

        if menuBarProviderChanged {
            if snapshot.menuBarProviders.count == 1,
               let explicitSingle = snapshot.menuBarProviders.first
            {
                selectedProvider = explicitSingle
            } else {
                selectedProvider = snapshot.resolvedMenuBarProvider()
            }
        } else if !(panel?.isVisible ?? false),
                  !(snapshot.menuBarProviders.count == 1 && snapshot.menuBarProviders.first == selectedProvider),
                  snapshot.accounts(for: selectedProvider).isEmpty,
                  !snapshot.accounts.isEmpty
        {
            selectedProvider = snapshot.resolvedMenuBarProvider()
        }

        updateStatusItemAppearance(using: snapshot)

        guard let panel, panel.isVisible else {
            needsPanelSync = true
            return
        }

        applyPanelContent(snapshot, now: Date())
        needsPanelSync = false
        resizePanelToFitContent()
    }

    private func applyPanelContent(_ snapshot: TurnaUISnapshot, now: Date) {
        let minuteBucket = Int(now.timeIntervalSince1970 / 60.0)
        lastRenderedMinuteBucket = minuteBucket

        // 1) Update all 3 left-rail items
        for provider in ProviderID.allCases {
            guard let railItem = railItems[provider] else { continue }
            let state = buildRailState(for: provider, in: snapshot, now: now)
            railItem.update(state: state)
        }

        // 2) Update right detail inspector for selectedProvider
        let detailState = buildDetailState(for: selectedProvider, in: snapshot, minuteBucket: minuteBucket)
        detailView.update(state: detailState, now: now)

        // 3) Update shared footer bar
        let selectedPolicy = snapshot.policy(for: selectedProvider)
        let syncText = Self.footerSyncText(for: selectedProvider, in: snapshot, now: now)
        let autoHint: String
        if selectedPolicy.isEnabled {
            let thresholdPercent = Int((selectedPolicy.triggerRemainingFraction * 100.0).rounded())
            autoHint = String(localized: "≤\(thresholdPercent)% switch")
        } else {
            autoHint = String(localized: "Manual switch")
        }
        footerStatusLabel.stringValue = "\(syncText) · \(autoHint)"

        let isVisible = panel?.isVisible ?? false
        refreshButton.setSpinning(!snapshot.refreshingProviders.isEmpty && isVisible)
    }

    private func buildRailState(
        for provider: ProviderID,
        in snapshot: TurnaUISnapshot,
        now: Date
    ) -> TurnaProviderRailItemView.RailState {
        let accounts = snapshot.accounts(for: provider)
        let urgent = Self.resolvedUrgentActiveWindows(for: provider, in: snapshot, now: now)
        let activeAccount = urgent.activeAccount
        let activeSnapshot = urgent.activeSnapshot
        let isActiveDisabled = activeAccount.map { !$0.isEnabled || $0.health == .disabled } ?? false
        let isActiveQuarantined = activeAccount?.isQuarantined(at: now) ?? false

        let primaryWindowLabel: String?
        let primaryRemaining: Double?
        let secondaryWindowLabel: String?
        let secondaryRemaining: Double?
        if isActiveDisabled || activeSnapshot == nil {
            primaryWindowLabel = nil
            primaryRemaining = nil
            secondaryWindowLabel = nil
            secondaryRemaining = nil
        } else if let primaryWindow = urgent.primaryWindow {
            primaryWindowLabel = TurnaFormatting.unifiedShortWindowLabel(
                for: primaryWindow,
                isPrimary: true,
                now: now
            )
            primaryRemaining = primaryWindow.remainingFraction
            if let secondaryWindow = urgent.secondaryWindow {
                secondaryWindowLabel = TurnaFormatting.unifiedShortWindowLabel(
                    for: secondaryWindow,
                    isPrimary: false,
                    now: now
                )
                secondaryRemaining = secondaryWindow.remainingFraction
            } else {
                secondaryWindowLabel = nil
                secondaryRemaining = nil
            }
        } else if let secondaryWindow = urgent.secondaryWindow {
            primaryWindowLabel = TurnaFormatting.unifiedShortWindowLabel(
                for: secondaryWindow,
                isPrimary: false,
                now: now
            )
            primaryRemaining = secondaryWindow.remainingFraction
            secondaryWindowLabel = nil
            secondaryRemaining = nil
        } else {
            primaryWindowLabel = nil
            primaryRemaining = nil
            secondaryWindowLabel = nil
            secondaryRemaining = nil
        }

        let hasCriticalError = snapshot.rollbackNotices[provider] != nil || isActiveQuarantined
        let hasWarning = snapshot.splitBrainWarnings[provider] != nil
            || (snapshot.providerErrors[provider]?.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty == false)
            || ((provider == .codex || provider == .antigravity) && snapshot.desktopRestartAdvisories.contains(provider))
            || activeAccount?.health == .degraded
            || activeAccount?.health == .rateLimited
            || (activeSnapshot?.partialError?.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty == false)
            || accounts.contains { $0.isQuarantined(at: now) }

        return TurnaProviderRailItemView.RailState(
            isSelected: provider == selectedProvider,
            hasAccounts: !accounts.isEmpty,
            isAutoSwitchEnabled: snapshot.policy(for: provider).isEnabled,
            primaryWindowLabel: primaryWindowLabel,
            primaryRemaining: primaryRemaining,
            secondaryWindowLabel: secondaryWindowLabel,
            secondaryRemaining: secondaryRemaining,
            isActiveQuarantined: isActiveQuarantined,
            hasWarning: hasWarning,
            hasCriticalError: hasCriticalError
        )
    }

    private func buildDetailState(
        for provider: ProviderID,
        in snapshot: TurnaUISnapshot,
        minuteBucket: Int
    ) -> MenuBarProviderDetailView.DetailState {
        let providerAccounts = snapshot.accounts(for: provider)
        let activeAccountID = snapshot.displayedActiveAccountIDs[provider]
        let activeAccountError = activeAccountID.flatMap { snapshot.accountErrors[$0] }

        var providerSnapshots: [AccountID: QuotaSnapshot] = [:]
        providerSnapshots.reserveCapacity(providerAccounts.count)
        for account in providerAccounts {
            if let quota = snapshot.snapshots[account.id] {
                providerSnapshots[account.id] = quota
            }
        }

        return MenuBarProviderDetailView.DetailState(
            provider: provider,
            accounts: providerAccounts,
            activeAccountID: activeAccountID,
            providerSnapshots: providerSnapshots,
            activeAccountError: activeAccountError,
            policy: snapshot.policy(for: provider),
            isSwitching: snapshot.switchingStates[provider] != nil,
            isRefreshing: snapshot.refreshingProviders.contains(provider),
            rollbackNotice: snapshot.rollbackNotices[provider],
            providerError: snapshot.providerErrors[provider],
            splitBrainWarning: snapshot.splitBrainWarnings[provider],
            hasDesktopRestartAdvisory: snapshot.desktopRestartAdvisories.contains(provider),
            referenceMinuteBucket: minuteBucket
        )
    }

    private func setPanelInteractiveState(visible: Bool) {
        for railItem in railItems.values {
            railItem.setPanelVisible(visible)
        }
        detailView.setPanelVisible(visible)
        refreshButton.setTrackingEnabled(visible)
        manageAccountsButton.setTrackingEnabled(visible)

        let isRefreshing = !(latestSnapshot?.refreshingProviders.isEmpty ?? true)
        refreshButton.setSpinning(visible && isRefreshing)

        if visible {
            startVisibleMinuteRefreshTask()
        } else {
            stopVisibleMinuteRefreshTask()
        }
    }

    private func startVisibleMinuteRefreshTask() {
        stopVisibleMinuteRefreshTask()
        visibleRefreshTask = Task { @MainActor [weak self] in
            while !Task.isCancelled {
                let nowSeconds = Date().timeIntervalSince1970
                let secondsIntoMinute = nowSeconds.truncatingRemainder(dividingBy: 60.0)
                let delaySeconds = max(1.0, (60.0 - secondsIntoMinute) + 0.05)
                try? await Task.sleep(for: .seconds(delaySeconds))
                guard !Task.isCancelled,
                      let self,
                      let panel = self.panel,
                      panel.isVisible
                else {
                    break
                }
                let tickNow = Date()
                let snapshot = self.latestSnapshot ?? self.runtime.snapshot
                self.applyPanelContent(snapshot, now: tickNow)
                self.needsPanelSync = false
                self.resizePanelToFitContent()
            }
        }
    }

    private func stopVisibleMinuteRefreshTask() {
        visibleRefreshTask?.cancel()
        visibleRefreshTask = nil
    }

    // MARK: - Status Item Actions (<16ms Open Hot Path)

    @objc private func handleStatusItemClick(_ sender: AnyObject?) {
        let currentEvent = NSApplication.shared.currentEvent
        let isContextMenuClick = currentEvent?.type == .rightMouseUp
            || (currentEvent?.type == .leftMouseUp && currentEvent?.modifierFlags.contains(.control) == true)
        if isContextMenuClick {
            showContextMenu()
        } else {
            let hitProvider = hitTestedProvider(for: currentEvent)
            togglePanel(hitProvider: hitProvider)
        }
    }

    private func hitTestedProvider(for event: NSEvent?) -> ProviderID? {
        guard !renderedProviderHitSegments.isEmpty,
              let event,
              let button = statusItem?.button
        else {
            return nil
        }

        let buttonPoint: NSPoint
        if event.window === button.window {
            buttonPoint = button.convert(event.locationInWindow, from: nil)
        } else if let buttonWindow = button.window {
            let windowPoint = buttonWindow.convertPoint(fromScreen: NSEvent.mouseLocation)
            buttonPoint = button.convert(windowPoint, from: nil)
        } else {
            return nil
        }
        let imageWidth = button.image?.size.width ?? renderedProviderHitSegments.last?.maxX ?? 0
        let imageOriginX = (button.bounds.width - imageWidth) / 2.0
        let localX = buttonPoint.x - imageOriginX

        for index in renderedProviderHitSegments.indices {
            let segment = renderedProviderHitSegments[index]
            let lowerBound: CGFloat
            if index == 0 {
                lowerBound = -.greatestFiniteMagnitude
            } else {
                let previous = renderedProviderHitSegments[index - 1]
                lowerBound = (previous.maxX + segment.minX) / 2.0
            }

            let upperBound: CGFloat
            if index == renderedProviderHitSegments.count - 1 {
                upperBound = .greatestFiniteMagnitude
            } else {
                let next = renderedProviderHitSegments[index + 1]
                upperBound = (segment.maxX + next.minX) / 2.0
            }

            if localX >= lowerBound && localX < upperBound {
                return segment.provider
            }
        }
        return renderedProviderHitSegments.last?.provider
    }

    private func togglePanel(hitProvider: ProviderID? = nil) {
        guard let panel else { return }
        if panel.isVisible {
            if let hitProvider, hitProvider != selectedProvider {
                selectProvider(hitProvider)
                return
            }
            panel.dismissPanel()
            return
        }
        if let hitProvider {
            if selectedProvider != hitProvider {
                selectedProvider = hitProvider
                needsPanelSync = true
            }
            if let snapshot = latestSnapshot {
                lastObservedMenuBarProvider = snapshot.menuBarProvider
            }
        }
        openPanel(panel, preserveSelectedProvider: hitProvider != nil)
    }

    private func openPanel(_ panel: MenuBarPanel, preserveSelectedProvider: Bool = false) {
        let startTime = CACurrentMediaTime()
        runtime.noteUserInteractiveActivity()

        // Hot path reads in-memory snapshot ONLY (zero disk, Keychain, or network I/O).
        let snapshot = latestSnapshot ?? runtime.snapshot
        let previousProvider = selectedProvider
        if !preserveSelectedProvider {
            resolveSelectedProviderIfEmpty(in: snapshot)
        }

        let now = Date()
        let currentMinuteBucket = Int(now.timeIntervalSince1970 / 60.0)
        if needsPanelSync || currentMinuteBucket != lastRenderedMinuteBucket || previousProvider != selectedProvider {
            applyPanelContent(snapshot, now: now)
            needsPanelSync = false
        }

        let desiredHeight = computeFittedPanelHeight(in: panel)
        let (origin, clampedHeight) = computeAnchorOriginAndHeight(desiredHeight: desiredHeight)

        panel.presentPanel(anchoredTo: statusItem?.button, at: origin, height: clampedHeight)
        setPanelInteractiveState(visible: true)

        lastOpenLatencyMilliseconds = (CACurrentMediaTime() - startTime) * 1000.0
    }

    private func resizePanelToFitContent() {
        guard let panel, panel.isVisible else { return }
        let desiredHeight = computeFittedPanelHeight(in: panel)
        panel.updateHeightKeepingTopEdge(desiredHeight)
    }

    private func computeFittedPanelHeight(in panel: MenuBarPanel) -> CGFloat {
        panel.glassContainerView.layoutSubtreeIfNeeded()
        let railHeight = railStack.fittingSize.height + (Self.railVerticalPadding * 2.0)
        let detailHeight = detailView.preferredHeight
        let bodyHeight = max(railHeight, detailHeight)
        let totalHeight = bodyHeight + Self.hairlineThickness + Self.footerHeight
        return max(MenuBarPanel.minHeight, totalHeight.rounded(.up))
    }

    private func computeAnchorOriginAndHeight(desiredHeight: CGFloat) -> (NSPoint, CGFloat) {
        let panelWidth = MenuBarPanel.panelWidth

        guard let button = statusItem?.button, let buttonWindow = button.window else {
            let fallbackScreen = NSScreen.main ?? NSScreen.screens.first
            let visible = fallbackScreen?.visibleFrame ?? NSRect(x: 0, y: 0, width: 1280, height: 800)
            let topEdgeY = visible.maxY - 6.0
            let maxAvailableHeight = max(
                MenuBarPanel.minHeight,
                (topEdgeY - (visible.minY + Self.screenEdgeMargin)).rounded(.down)
            )
            let clampedHeight = min(desiredHeight.rounded(.up), maxAvailableHeight)
            let originX = max(visible.minX + Self.screenEdgeMargin, visible.maxX - panelWidth - Self.screenEdgeMargin)
            let originY = max(visible.minY + Self.screenEdgeMargin, topEdgeY - clampedHeight)
            return (NSPoint(x: originX, y: originY), clampedHeight)
        }

        let buttonRectInWindow = button.convert(button.bounds, to: nil)
        let buttonScreenRect = buttonWindow.convertToScreen(buttonRectInWindow)

        let targetScreen = NSScreen.screens.first(where: { $0.frame.contains(NSPoint(x: buttonScreenRect.midX, y: buttonScreenRect.midY)) })
            ?? buttonWindow.screen
            ?? NSScreen.main
            ?? NSScreen.screens.first

        let visibleFrame = targetScreen?.visibleFrame ?? NSRect(x: 0, y: 0, width: 1280, height: 800)

        // Horizontal clamp inside visibleFrame prevents clipping on multi-display and notch edges.
        let idealX = buttonScreenRect.midX - (panelWidth / 2.0)
        let minX = visibleFrame.minX + Self.screenEdgeMargin
        let maxX = max(minX, visibleFrame.maxX - panelWidth - Self.screenEdgeMargin)
        let clampedX = min(max(idealX, minX), maxX)

        let topEdgeY = min(buttonScreenRect.minY - 6.0, visibleFrame.maxY - 4.0)
        let maxAvailableHeight = max(
            MenuBarPanel.minHeight,
            (topEdgeY - (visibleFrame.minY + Self.screenEdgeMargin)).rounded(.down)
        )
        let clampedHeight = min(desiredHeight.rounded(.up), maxAvailableHeight)
        let clampedY = max(visibleFrame.minY + Self.screenEdgeMargin, topEdgeY - clampedHeight)

        return (NSPoint(x: clampedX, y: clampedY), clampedHeight)
    }

    // MARK: - Right-Click Context Menu

    private func showContextMenu() {
        panel?.dismissPanel()
        guard let button = statusItem?.button else { return }

        let menu = NSMenu()

        let refreshItem = NSMenuItem(
            title: String(localized: "Refresh Now"),
            action: #selector(handleContextRefresh(_:)),
            keyEquivalent: "r"
        )
        refreshItem.target = self
        menu.addItem(refreshItem)

        menu.addItem(.separator())

        let snapshot = latestSnapshot ?? runtime.snapshot
        let selectedProviders = Set(snapshot.resolvedMenuBarProviders())
        let providersMenuTitle = String(localized: "Menu Bar Providers")
        let providersMenuItem = NSMenuItem(
            title: providersMenuTitle,
            action: nil,
            keyEquivalent: ""
        )
        let providersSubmenu = NSMenu(title: providersMenuTitle)
        providersSubmenu.autoenablesItems = false
        for provider in ProviderID.allCases {
            let isSelected = selectedProviders.contains(provider)
            let providerItem = NSMenuItem(
                title: provider.displayName,
                action: #selector(handleContextToggleMenuBarProvider(_:)),
                keyEquivalent: ""
            )
            providerItem.target = self
            providerItem.state = isSelected ? .on : .off
            providerItem.isEnabled = !(isSelected && selectedProviders.count == 1)
            providerItem.representedObject = provider.rawValue
            providersSubmenu.addItem(providerItem)
        }
        providersMenuItem.submenu = providersSubmenu
        menu.addItem(providersMenuItem)

        let mainWindowItem = NSMenuItem(
            title: String(localized: "Main Window"),
            action: #selector(handleContextMainWindow(_:)),
            keyEquivalent: ""
        )
        mainWindowItem.target = self
        menu.addItem(mainWindowItem)

        let settingsItem = NSMenuItem(
            title: String(localized: "Settings…"),
            action: #selector(handleContextSettings(_:)),
            keyEquivalent: ","
        )
        settingsItem.target = self
        menu.addItem(settingsItem)

        menu.addItem(.separator())

        let updateItem: NSMenuItem
        if case .ready = TurnaUpdates.updater.phase {
            updateItem = NSMenuItem(
                title: String(localized: "Restart to Update"),
                action: #selector(handleContextRestartToUpdate(_:)),
                keyEquivalent: ""
            )
        } else if case .available = TurnaUpdates.checker.state {
            updateItem = NSMenuItem(
                title: String(localized: "Update Available…"),
                action: #selector(handleContextUpdateAvailable(_:)),
                keyEquivalent: ""
            )
        } else {
            updateItem = NSMenuItem(
                title: String(localized: "Check for Updates…"),
                action: #selector(handleContextCheckForUpdates(_:)),
                keyEquivalent: ""
            )
        }
        updateItem.target = self
        menu.addItem(updateItem)

        menu.addItem(.separator())

        let quitItem = NSMenuItem(
            title: String(localized: "Quit Turna"),
            action: #selector(handleContextQuit(_:)),
            keyEquivalent: "q"
        )
        quitItem.target = self
        menu.addItem(quitItem)

        menu.popUp(positioning: nil, at: NSPoint(x: 0, y: button.bounds.height + 4), in: button)
    }

    @objc private func handleContextRefresh(_ sender: AnyObject?) {
        runtime.refreshAll()
    }

    @objc private func handleContextToggleMenuBarProvider(_ sender: NSMenuItem) {
        guard let rawValue = sender.representedObject as? String,
              let provider = ProviderID(rawValue: rawValue)
        else {
            return
        }
        runtime.toggleMenuBarProvider(provider)
    }

    @objc private func handleContextMainWindow(_ sender: AnyObject?) {
        openMainWindow(section: Self.mainWindowSection(for: selectedProvider))
    }

    @objc private func handleContextSettings(_ sender: AnyObject?) {
        panel?.dismissPanel()
        runtime.requestOpenSettings(.general)
    }

    @objc private func handleContextRestartToUpdate(_ sender: AnyObject?) {
        TurnaUpdates.installUpdateNow()
    }

    @objc private func handleContextUpdateAvailable(_ sender: AnyObject?) {
        panel?.dismissPanel()
        runtime.requestOpenSettings(.about)
    }

    @objc private func handleContextCheckForUpdates(_ sender: AnyObject?) {
        panel?.dismissPanel()
        runtime.requestOpenSettings(.about)
        Task {
            await TurnaUpdates.checkForUpdatesNow()
        }
    }

    @objc private func handleContextQuit(_ sender: AnyObject?) {
        NSApplication.shared.terminate(nil)
    }

    private func openMainWindow(
        section: MainWindowSection,
        pendingAction: MainWindowPendingAction? = nil
    ) {
        panel?.dismissPanel()
        runtime.requestOpenMainWindow(section, pendingAction: pendingAction)
    }

    // MARK: - Pure Snapshot Projections

    private static func resolvedUrgentActiveWindows(
        for provider: ProviderID,
        in snapshot: TurnaUISnapshot,
        now: Date
    ) -> ActiveUrgentWindows {
        let accounts = snapshot.accounts(for: provider)
        let activeID = snapshot.displayedActiveAccountIDs[provider]
        let activeAccount = activeID.flatMap { id in accounts.first { $0.id == id } }
        let activeSnapshot: QuotaSnapshot?
        if let activeAccount,
           let quota = snapshot.snapshots[activeAccount.id],
           quota.provider == provider
        {
            activeSnapshot = quota
        } else {
            activeSnapshot = nil
        }

        guard let quota = activeSnapshot else {
            return ActiveUrgentWindows(
                activeAccount: activeAccount,
                activeSnapshot: nil,
                primaryWindow: nil,
                secondaryWindow: nil
            )
        }

        let pairs: [(primary: QuotaWindow, secondary: QuotaWindow?)]
        if provider == .antigravity {
            if let anchorPool = TurnaFormatting.primaryAntigravityPool(for: quota) {
                pairs = [(anchorPool.primaryWindow, anchorPool.secondaryWindow)]
            } else {
                pairs = [(quota.primaryWindow, quota.secondaryWindow)]
            }
        } else {
            pairs = [(quota.primaryWindow, quota.secondaryWindow)]
        }

        var primaryCandidates: [QuotaWindow] = []
        var secondaryCandidates: [QuotaWindow] = []
        primaryCandidates.reserveCapacity(pairs.count)
        secondaryCandidates.reserveCapacity(pairs.count)

        for (pWin, sWin) in pairs {
            if let sWin {
                if isWeeklyCadence(pWin, now: now) && !isWeeklyCadence(sWin, now: now) {
                    primaryCandidates.append(sWin)
                    secondaryCandidates.append(pWin)
                } else {
                    primaryCandidates.append(pWin)
                    secondaryCandidates.append(sWin)
                }
            } else if isWeeklyCadence(pWin, now: now) {
                secondaryCandidates.append(pWin)
            } else {
                primaryCandidates.append(pWin)
            }
        }

        return ActiveUrgentWindows(
            activeAccount: activeAccount,
            activeSnapshot: quota,
            primaryWindow: selectTightestWindow(in: primaryCandidates),
            secondaryWindow: selectTightestWindow(in: secondaryCandidates)
        )
    }

    private nonisolated static func isWeeklyCadence(_ window: QuotaWindow, now: Date) -> Bool {
        if let seconds = window.windowSeconds, seconds > 0 {
            return seconds >= 6 * 86_400 && seconds <= 8 * 86_400
        }
        if let resetsAt = window.resetsAt {
            return resetsAt.timeIntervalSince(now) > 86_400
        }
        return false
    }

    private nonisolated static func selectTightestWindow(in windows: [QuotaWindow]) -> QuotaWindow? {
        windows.min { lhs, rhs in
            let leftRemaining = lhs.remainingFraction.isNaN ? 0.0 : min(max(lhs.remainingFraction, 0.0), 1.0)
            let rightRemaining = rhs.remainingFraction.isNaN ? 0.0 : min(max(rhs.remainingFraction, 0.0), 1.0)
            if abs(leftRemaining - rightRemaining) > 0.0001 {
                return leftRemaining < rightRemaining
            }
            switch (lhs.resetsAt, rhs.resetsAt) {
            case let (leftDate?, rightDate?):
                return leftDate < rightDate
            case (.some, nil):
                return true
            case (nil, .some):
                return false
            case (nil, nil):
                return false
            }
        }
    }

    private static func footerSyncText(
        for provider: ProviderID,
        in snapshot: TurnaUISnapshot,
        now: Date
    ) -> String {
        if !snapshot.isNetworkOnline {
            return String(localized: "Offline")
        }
        if snapshot.refreshingProviders.contains(provider) {
            return String(localized: "Syncing…")
        }

        let providerAccounts = snapshot.accounts(for: provider)
        let latestFetch = providerAccounts
            .compactMap { account -> Date? in
                guard let quota = snapshot.snapshots[account.id],
                      quota.provider == provider
                else {
                    return nil
                }
                return quota.fetchedAt
            }
            .max()

        guard let latestFetch else {
            return String(localized: "Not updated yet")
        }

        let elapsed = max(0.0, now.timeIntervalSince(latestFetch))
        if elapsed < 60.0 {
            return String(localized: "Updated just now")
        }
        if elapsed < 3_600.0 {
            let minutes = max(1, Int((elapsed / 60.0).rounded(.down)))
            return String(localized: "Updated \(minutes)m ago")
        }
        if elapsed < 86_400.0 {
            let hours = max(1, Int((elapsed / 3_600.0).rounded(.down)))
            return String(localized: "Updated \(hours)h ago")
        }
        let days = max(1, Int((elapsed / 86_400.0).rounded(.down)))
        return String(localized: "Updated \(days)d ago")
    }

    private static func mainWindowSection(for provider: ProviderID) -> MainWindowSection {
        switch provider {
        case .claude:
            return .claude
        case .codex:
            return .codex
        case .antigravity:
            return .antigravity
        }
    }
}

// MARK: - Compact 24x24 Circular Footer Refresh Icon Button

@MainActor
private final class CompactRefreshButton: NSControl {
    private static let spinAnimationKey = "turna.refresh.spin"

    private struct CachedIconKey: Hashable {
        let isDark: Bool
        let isHovered: Bool
        let scaleTenths: Int
    }

    private static var cachedIcons: [CachedIconKey: CGImage] = [:]

    let buttonSize: CGFloat
    var onClick: (() -> Void)?

    private let iconLayer = CALayer()
    private var lastAppliedIconKey: CachedIconKey?
    private var isHovered = false
    private var isPressed = false
    private var isSpinning = false
    private var isTrackingEnabled = false
    private var trackingAreaRef: NSTrackingArea?

    init(size: CGFloat = 24) {
        self.buttonSize = size
        super.init(frame: NSRect(x: 0, y: 0, width: size, height: size))
        wantsLayer = true
        setAccessibilityRole(.button)

        iconLayer.anchorPoint = CGPoint(x: 0.5, y: 0.5)
        iconLayer.contentsGravity = .resizeAspect
        layer?.addSublayer(iconLayer)

        NSLayoutConstraint.activate([
            widthAnchor.constraint(equalToConstant: size),
            heightAnchor.constraint(equalToConstant: size),
        ])

        applyAppearance()
    }

    @available(*, unavailable)
    required init?(coder: NSCoder) {
        fatalError("init(coder:) has not been implemented")
    }

    override var intrinsicContentSize: NSSize {
        NSSize(width: buttonSize, height: buttonSize)
    }

    override func layout() {
        super.layout()
        CATransaction.begin()
        CATransaction.setDisableActions(true)
        let iconSize: CGFloat = 12.5
        iconLayer.bounds = CGRect(x: 0, y: 0, width: iconSize, height: iconSize)
        iconLayer.position = CGPoint(x: bounds.midX, y: bounds.midY)
        CATransaction.commit()
    }

    func setSpinning(_ spinning: Bool) {
        guard isSpinning != spinning else { return }
        isSpinning = spinning
        if spinning {
            let animation = CABasicAnimation(keyPath: "transform.rotation.z")
            animation.fromValue = 0.0
            animation.toValue = -Double.pi * 2.0
            animation.duration = 0.9
            animation.repeatCount = .infinity
            animation.timingFunction = CAMediaTimingFunction(name: .linear)
            iconLayer.add(animation, forKey: Self.spinAnimationKey)
        } else {
            iconLayer.removeAnimation(forKey: Self.spinAnimationKey)
        }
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

    override func updateTrackingAreas() {
        super.updateTrackingAreas()
        removeTrackingAreaIfNeeded()
        if isTrackingEnabled {
            installTrackingAreaIfNeeded()
        }
    }

    override func viewDidMoveToWindow() {
        super.viewDidMoveToWindow()
        applyAppearance()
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

    override func acceptsFirstMouse(for event: NSEvent?) -> Bool {
        true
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
        let isDark = effectiveAppearance.bestMatch(from: [.darkAqua, .aqua]) == .darkAqua
        let scale = max(1.0, window?.backingScaleFactor ?? NSScreen.main?.backingScaleFactor ?? 2.0)
        let iconKey = CachedIconKey(
            isDark: isDark,
            isHovered: isHovered,
            scaleTenths: Int((scale * 10.0).rounded())
        )
        effectiveAppearance.performAsCurrentDrawingAppearance {
            guard let layer else { return }
            layer.cornerRadius = buttonSize / 2.0
            layer.cornerCurve = .continuous
            layer.borderWidth = 0.5
            layer.borderColor = MenuBarPalette.footerPillBorder.cgColor

            if isPressed {
                layer.backgroundColor = MenuBarPalette.rowPressed.cgColor
            } else if isHovered {
                layer.backgroundColor = MenuBarPalette.footerPillHover.cgColor
            } else {
                layer.backgroundColor = MenuBarPalette.footerPillFill.cgColor
            }

            if lastAppliedIconKey != iconKey || iconLayer.contents == nil {
                iconLayer.contentsScale = scale
                iconLayer.contents = Self.cachedRefreshSymbolCGImage(for: iconKey, scale: scale)
                lastAppliedIconKey = iconKey
            }
        }
    }

    private static func cachedRefreshSymbolCGImage(for key: CachedIconKey, scale: CGFloat) -> CGImage? {
        if let cached = cachedIcons[key] {
            return cached
        }
        let tintColor: NSColor = key.isHovered ? MenuBarPalette.inkPrimary : MenuBarPalette.inkSecondary
        let resolvedColor = tintColor.usingColorSpace(.sRGB) ?? tintColor
        let config = NSImage.SymbolConfiguration(pointSize: 11.5, weight: .medium)
            .applying(NSImage.SymbolConfiguration(paletteColors: [resolvedColor]))
        guard let symbol = NSImage(systemSymbolName: "arrow.clockwise", accessibilityDescription: nil)?
            .withSymbolConfiguration(config)
        else {
            return nil
        }
        var rect = NSRect(origin: .zero, size: NSSize(width: 14.0 * scale, height: 14.0 * scale))
        guard let cgImage = symbol.cgImage(forProposedRect: &rect, context: nil, hints: nil) else {
            return nil
        }
        cachedIcons[key] = cgImage
        return cgImage
    }
}

// MARK: - 24pt Porcelain Capsule Footer Link Button ("Main Window")

@MainActor
private final class FooterLinkButton: NSControl {
    var onClick: (() -> Void)?

    private let titleLabel = NSTextField(labelWithString: "")
    private let chevronHostView = NSView()
    private let chevronLayer = CAShapeLayer()
    private var isHovered = false
    private var isPressed = false
    private var isTrackingEnabled = false
    private var trackingAreaRef: NSTrackingArea?

    init(title: String) {
        super.init(frame: .zero)
        wantsLayer = true
        setAccessibilityRole(.button)
        setAccessibilityLabel(title)

        titleLabel.stringValue = title
        titleLabel.font = NSFont.systemFont(ofSize: 11.5, weight: .medium)
        titleLabel.textColor = MenuBarPalette.inkSecondary
        titleLabel.lineBreakMode = .byClipping
        titleLabel.maximumNumberOfLines = 1
        titleLabel.translatesAutoresizingMaskIntoConstraints = false
        addSubview(titleLabel)

        chevronHostView.wantsLayer = true
        chevronHostView.layer?.masksToBounds = false
        chevronHostView.translatesAutoresizingMaskIntoConstraints = false
        addSubview(chevronHostView)

        let chevronPath = CGMutablePath()
        chevronPath.move(to: CGPoint(x: 2.5, y: 1.5))
        chevronPath.addLine(to: CGPoint(x: 5.5, y: 4.0))
        chevronPath.addLine(to: CGPoint(x: 2.5, y: 6.5))

        chevronLayer.frame = CGRect(x: 0, y: 0, width: 8, height: 8)
        chevronLayer.path = chevronPath
        chevronLayer.fillColor = nil
        chevronLayer.lineWidth = 1.45
        chevronLayer.lineCap = .round
        chevronLayer.lineJoin = .round
        chevronLayer.contentsScale = NSScreen.main?.backingScaleFactor ?? 2.0
        chevronHostView.layer?.addSublayer(chevronLayer)

        NSLayoutConstraint.activate([
            heightAnchor.constraint(equalToConstant: 24),
            titleLabel.leadingAnchor.constraint(equalTo: leadingAnchor, constant: 10),
            titleLabel.centerYAnchor.constraint(equalTo: centerYAnchor),

            chevronHostView.leadingAnchor.constraint(equalTo: titleLabel.trailingAnchor, constant: 4),
            chevronHostView.trailingAnchor.constraint(equalTo: trailingAnchor, constant: -9),
            chevronHostView.centerYAnchor.constraint(equalTo: centerYAnchor),
            chevronHostView.widthAnchor.constraint(equalToConstant: 8),
            chevronHostView.heightAnchor.constraint(equalToConstant: 8),
        ])

        applyAppearance(animateChevron: false)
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
                applyAppearance(animateChevron: false)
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

    override func viewDidMoveToWindow() {
        super.viewDidMoveToWindow()
        applyAppearance(animateChevron: false)
    }

    override func viewDidChangeEffectiveAppearance() {
        super.viewDidChangeEffectiveAppearance()
        applyAppearance(animateChevron: false)
    }

    override func mouseEntered(with event: NSEvent) {
        super.mouseEntered(with: event)
        isHovered = true
        applyAppearance(animateChevron: true)
    }

    override func mouseExited(with event: NSEvent) {
        super.mouseExited(with: event)
        isHovered = false
        isPressed = false
        applyAppearance(animateChevron: true)
    }

    override func mouseDown(with event: NSEvent) {
        isPressed = true
        applyAppearance(animateChevron: false)
    }

    override func mouseUp(with event: NSEvent) {
        let localPoint = convert(event.locationInWindow, from: nil)
        let shouldFire = isPressed && bounds.contains(localPoint)
        isPressed = false
        applyAppearance(animateChevron: true)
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

    private func applyAppearance(animateChevron: Bool) {
        let scale = max(1.0, window?.backingScaleFactor ?? NSScreen.main?.backingScaleFactor ?? 2.0)
        let shouldAnimate = animateChevron && !NSWorkspace.shared.accessibilityDisplayShouldReduceMotion

        effectiveAppearance.performAsCurrentDrawingAppearance {
            guard let layer else { return }
            layer.cornerRadius = 12
            layer.cornerCurve = .continuous
            layer.borderWidth = 0.5
            layer.borderColor = MenuBarPalette.footerPillBorder.cgColor

            let chevronColor: NSColor
            if isPressed {
                layer.backgroundColor = MenuBarPalette.rowPressed.cgColor
                titleLabel.textColor = MenuBarPalette.inkPrimary
                chevronColor = MenuBarPalette.inkPrimary
            } else if isHovered {
                layer.backgroundColor = MenuBarPalette.footerPillHover.cgColor
                titleLabel.textColor = MenuBarPalette.inkPrimary
                chevronColor = MenuBarPalette.inkPrimary
            } else {
                layer.backgroundColor = MenuBarPalette.footerPillFill.cgColor
                titleLabel.textColor = MenuBarPalette.inkSecondary
                chevronColor = MenuBarPalette.inkTertiary
            }

            CATransaction.begin()
            if shouldAnimate {
                CATransaction.setAnimationDuration(0.14)
                CATransaction.setAnimationTimingFunction(
                    CAMediaTimingFunction(controlPoints: 0.22, 1.0, 0.36, 1.0)
                )
            } else {
                CATransaction.setDisableActions(true)
            }
            chevronLayer.contentsScale = scale
            chevronLayer.strokeColor = chevronColor.cgColor
            chevronLayer.transform = isHovered
                ? CATransform3DMakeTranslation(1.5, 0, 0)
                : CATransform3DIdentity
            CATransaction.commit()
        }
    }
}

/// Top-down (`isFlipped == true`) container so resizing the panel never leaves
/// detail subviews shifted upward in bottom-up AppKit coordinates.
@MainActor
private final class FlippedContainerView: NSView {
    override var isFlipped: Bool {
        true
    }
}
