import AppKit
import AppUpdateKit
import SwiftUI

// MARK: - Shared Colophon Surface Palette

private enum ColophonPalette {
    static func overlay(_ alpha: Double) -> Color {
        Color(
            nsColor: NSColor(name: nil) { appearance in
                let isDark = appearance.bestMatch(from: [.darkAqua, .aqua]) == .darkAqua
                if isDark {
                    return NSColor(srgbRed: 1.0, green: 1.0, blue: 1.0, alpha: alpha)
                }
                return NSColor(
                    srgbRed: 15.0 / 255.0,
                    green: 23.0 / 255.0,
                    blue: 42.0 / 255.0,
                    alpha: alpha
                )
            }
        )
    }

    static let newFeaturesDot = Color(
        red: 0x17 / 255.0,
        green: 0x70 / 255.0,
        blue: 0xD9 / 255.0
    )
    static let bugFixesDot = Color(
        red: 0xE6 / 255.0,
        green: 0x4D / 255.0,
        blue: 0x3D / 255.0
    )
    static let refinementsDot = Color(
        red: 0x6E / 255.0,
        green: 0x3A / 255.0,
        blue: 0xB8 / 255.0
    )
}

// MARK: - AppKit Anchored NSPopover Helper (Zero SwiftUI .popover)

private extension View {
    func colophonAnchoredPopover<PopoverContent: View>(
        isPresented: Binding<Bool>,
        arrowEdge: Edge = .bottom,
        @ViewBuilder content: @escaping () -> PopoverContent
    ) -> some View {
        modifier(
            ColophonAnchoredPopoverModifier(
                isPresented: isPresented,
                arrowEdge: arrowEdge,
                popoverContent: content
            )
        )
    }
}

private struct ColophonAnchoredPopoverModifier<PopoverContent: View>: ViewModifier {
    @Binding var isPresented: Bool
    let arrowEdge: Edge
    @ViewBuilder let popoverContent: () -> PopoverContent

    @State private var coordinator = ColophonPopoverCoordinator()
    @State private var isAnchorMounted = false

    func body(content: Content) -> some View {
        content
            .background {
                if isAnchorMounted {
                    ColophonPopoverAnchorRepresentable(
                        coordinator: coordinator,
                        makeRoot: { AnyView(popoverContent()) }
                    )
                    .allowsHitTesting(false)
                    .focusable(false)
                    .accessibilityHidden(true)
                }
            }
            .onChange(of: isPresented, initial: true) { _, shown in
                coordinator.onDismiss = { isPresented = false }
                coordinator.onDidClose = {
                    if !isPresented {
                        isAnchorMounted = false
                    }
                }
                if shown {
                    if coordinator.isReopenFromClosingClick() {
                        isPresented = false
                        return
                    }
                    isAnchorMounted = true
                    present()
                } else {
                    coordinator.close()
                }
            }
            .onDisappear {
                coordinator.teardown()
            }
    }

    private func present() {
        coordinator.scheduleShow {
            guard isPresented else {
                coordinator.onDidClose?()
                return
            }
            coordinator.show(
                root: AnyView(popoverContent()),
                arrowEdge: arrowEdge
            )
        }
    }
}

private final class ColophonFlippedAnchorView: NSView {
    override var isFlipped: Bool { true }
    override var acceptsFirstResponder: Bool { false }
    override var canBecomeKeyView: Bool { false }

    override init(frame frameRect: NSRect) {
        super.init(frame: frameRect)
        focusRingType = .none
    }

    @available(*, unavailable)
    required init?(coder: NSCoder) {
        fatalError("init(coder:) is not supported")
    }

    override func hitTest(_ point: NSPoint) -> NSView? {
        nil
    }
}

private struct ColophonPopoverAnchorRepresentable: NSViewRepresentable {
    let coordinator: ColophonPopoverCoordinator
    let makeRoot: @MainActor () -> AnyView

    func makeNSView(context: Context) -> ColophonFlippedAnchorView {
        let view = ColophonFlippedAnchorView(frame: .zero)
        coordinator.anchorView = view
        return view
    }

    func updateNSView(_ nsView: ColophonFlippedAnchorView, context: Context) {
        coordinator.anchorView = nsView
        if coordinator.isShown {
            coordinator.update(makeRoot())
        }
    }

    static func dismantleNSView(_ nsView: ColophonFlippedAnchorView, coordinator: ()) {}
}

@MainActor
private final class ColophonPopoverCoordinator: NSObject, NSPopoverDelegate {
    private var popover: NSPopover?
    private var host: NSHostingController<AnyView>?
    private var appearanceObservation: NSKeyValueObservation?
    private var closingPress: (windowID: ObjectIdentifier, timestamp: TimeInterval)?
    private var needsDismiss = false
    private var pendingShow: (@MainActor () -> Void)?
    private var fixedSize: NSSize?
    private var lastAnchorRect: NSRect?
    private weak var lastWindow: NSWindow?

    weak var anchorView: NSView?
    var onDismiss: (@MainActor () -> Void)?
    var onDidClose: (@MainActor () -> Void)?

    var isShown: Bool { popover?.isShown == true }
    private var hasWindow: Bool { anchorView?.window != nil }

    func isReopenFromClosingClick() -> Bool {
        guard let press = closingPress else { return false }
        closingPress = nil
        guard let event = NSApp.currentEvent,
              event.type == .leftMouseDown || event.type == .leftMouseUp,
              event.window.map(ObjectIdentifier.init) == press.windowID,
              event.timestamp >= press.timestamp,
              event.timestamp - press.timestamp < 1,
              let lastAnchorRect
        else {
            return false
        }
        return lastAnchorRect.contains(event.locationInWindow)
    }

    func scheduleShow(_ action: @escaping @MainActor () -> Void, attempts: Int = 6) {
        pendingShow = action
        if hasWindow {
            pendingShow = nil
            action()
            return
        }
        guard attempts > 0 else {
            pendingShow = nil
            onDismiss?()
            onDidClose?()
            return
        }
        DispatchQueue.main.async { [weak self] in
            guard let self, self.pendingShow != nil else { return }
            self.scheduleShow(action, attempts: attempts - 1)
        }
    }

    func show(root: AnyView, arrowEdge: Edge) {
        guard !isShown else { return }
        guard let view = anchorView, let window = view.window else {
            onDismiss?()
            onDidClose?()
            return
        }

        let createdHost = NSHostingController(rootView: AnyView(EmptyView()))
        createdHost.sizingOptions = []
        let createdPopover = NSPopover()
        createdPopover.contentViewController = createdHost
        createdPopover.behavior = .transient
        createdPopover.animates = true
        createdPopover.delegate = self
        createdPopover.appearance = window.effectiveAppearance

        appearanceObservation = window.observe(\.effectiveAppearance, options: [.new]) { [weak self] _, _ in
            Task { @MainActor [weak self] in
                guard let self, let activeWindow = self.anchorView?.window else { return }
                self.popover?.appearance = activeWindow.effectiveAppearance
            }
        }

        var measured = NSHostingView(rootView: root).fittingSize
        if measured.width <= 0 || measured.height <= 0 {
            measured = NSSize(width: 248, height: 120)
        }
        let size = clampedSize(for: measured, in: window)

        closingPress = nil
        fixedSize = size
        createdHost.rootView = AnyView(
            root
                .frame(width: size.width, height: size.height, alignment: .topLeading)
                .clipped()
        )
        createdPopover.contentSize = size

        self.host = createdHost
        self.popover = createdPopover
        self.lastAnchorRect = view.convert(view.bounds, to: nil)
        self.lastWindow = window

        createdPopover.show(
            relativeTo: view.bounds,
            of: view,
            preferredEdge: Self.rectEdge(for: arrowEdge)
        )
        needsDismiss = true
    }

    func update(_ root: AnyView) {
        guard let popover, popover.isShown, let host else { return }
        let size = fixedSize ?? popover.contentSize
        host.rootView = AnyView(
            root
                .frame(width: size.width, height: size.height, alignment: .topLeading)
                .clipped()
        )
    }

    func close() {
        pendingShow = nil
        if let popover, popover.isShown {
            popover.performClose(nil)
        } else {
            cleanup()
            onDidClose?()
        }
    }

    func teardown() {
        pendingShow = nil
        needsDismiss = false
        if let popover {
            popover.delegate = nil
            if popover.isShown {
                popover.close()
            }
        }
        cleanup()
    }

    func popoverWillClose(_ notification: Notification) {
        if let event = NSApp.currentEvent,
           event.type == .leftMouseDown,
           let lastWindow,
           event.window === lastWindow,
           let lastAnchorRect,
           lastAnchorRect.contains(event.locationInWindow)
        {
            closingPress = (ObjectIdentifier(lastWindow), event.timestamp)
        } else {
            closingPress = nil
        }
    }

    func popoverDidClose(_ notification: Notification) {
        cleanup()
        if needsDismiss {
            needsDismiss = false
            onDismiss?()
        }
        onDidClose?()
    }

    private func cleanup() {
        appearanceObservation?.invalidate()
        appearanceObservation = nil
        host?.rootView = AnyView(EmptyView())
        popover?.delegate = nil
        popover?.contentViewController = nil
        popover = nil
        host = nil
        fixedSize = nil
    }

    private func clampedSize(for raw: CGSize, in window: NSWindow?) -> NSSize {
        let width = raw.width.rounded(.up)
        var height = raw.height.rounded(.up)
        if let visibleHeight = (window?.screen ?? NSScreen.main)?.visibleFrame.height,
           visibleHeight > 0
        {
            height = min(height, (visibleHeight * 0.8).rounded(.down))
        }
        return NSSize(width: width, height: height)
    }

    private static func rectEdge(for edge: Edge) -> NSRectEdge {
        switch edge {
        case .top: .minY
        case .bottom: .maxY
        case .leading: .minX
        case .trailing: .maxX
        }
    }
}

// MARK: - Frameless Dual-State Totem & Sidebar Footer Entry

/// Frameless monochrome totem that crossfades smoothly to its color variant on hover.
struct ColophonTotem: View {
    let monochromeAsset: String
    let colorAsset: String
    let size: CGFloat
    let isHovering: Bool

    @Environment(\.accessibilityReduceMotion) private var reduceMotion

    var body: some View {
        ZStack {
            Image(monochromeAsset)
                .renderingMode(.template)
                .resizable()
                .interpolation(.high)
                .scaledToFit()
                .foregroundStyle(TurnaDesignPalette.inkPrimary.opacity(0.84))
                .opacity(isHovering ? 0 : 1)

            Image(colorAsset)
                .renderingMode(.original)
                .resizable()
                .interpolation(.high)
                .scaledToFit()
                .opacity(isHovering ? 1 : 0)
        }
        .frame(width: size, height: size)
        .animation(reduceMotion ? nil : .easeInOut(duration: 0.22), value: isHovering)
        .accessibilityHidden(true)
    }
}

/// Standalone bottom-left Settings sidebar footer button aligned to `SettingsCategoryNavButton`'s 22pt text axis.
struct SettingsHushwoodFooterButton: View {
    let isSelected: Bool
    let action: () -> Void

    @Environment(\.accessibilityReduceMotion) private var reduceMotion
    @Environment(\.colorSchemeContrast) private var colorSchemeContrast
    @State private var isHovering = false

    private var hoverAnimation: Animation? {
        reduceMotion ? nil : .easeOut(duration: 0.10)
    }

    var body: some View {
        let shape = RoundedRectangle(cornerRadius: 7, style: .continuous)
        let fillOpacity: Double = isSelected ? 0.10 : (isHovering ? 0.045 : 0)
        let foregroundOpacity: Double = isSelected ? 0.96 : (isHovering ? 0.88 : 0.56)

        Button(action: action) {
            HStack(spacing: 7) {
                Image("HushwoodBrandSeal")
                    .renderingMode(.template)
                    .resizable()
                    .interpolation(.high)
                    .scaledToFit()
                    .frame(width: 17, height: 17)
                Image("HushwoodWordmark")
                    .renderingMode(.template)
                    .resizable()
                    .interpolation(.high)
                    .scaledToFit()
                    .frame(height: 12.5)
            }
            .foregroundStyle(TurnaDesignPalette.inkPrimary.opacity(foregroundOpacity))
            .padding(.horizontal, 8)
            .frame(height: 30)
            .background {
                shape.fill(ColophonPalette.overlay(fillOpacity))
            }
            .overlay {
                if isSelected && colorSchemeContrast == .increased {
                    shape.strokeBorder(TurnaDesignPalette.trayHairline, lineWidth: 0.5)
                }
            }
            .contentShape(shape)
        }
        .buttonStyle(.plain)
        .animation(hoverAnimation, value: isHovering)
        .animation(hoverAnimation, value: isSelected)
        .onHover { hovering in
            guard isHovering != hovering else { return }
            isHovering = hovering
        }
        // Align seal leading edge (14 + 8 = 22pt) with SettingsCategoryNavButton's 22pt text axis.
        .padding(.leading, 14)
        .accessibilityLabel(Text(verbatim: "hushwood"))
        .accessibilityAddTraits(isSelected ? .isSelected : [])
    }
}

// MARK: - Host-Agnostic Hushwood Studio Brand Page

/// Standalone, host-agnostic Hushwood studio page shared across all Hushwood apps.
struct HushwoodStudioPage: View {
    @Environment(\.openURL) private var openURL
    @Environment(\.accessibilityReduceMotion) private var reduceMotion
    @State private var isBrandHovering = false
    @State private var isContactPopoverPresented = false

    private static let websiteURL = URL(string: "https://hushwood.io/")!
    private static let emailAddress = "desk@hushwood.io"
    private static let mailtoURL = URL(string: "mailto:desk@hushwood.io")!

    fileprivate struct PeerTool: Identifiable {
        let id: String
        let name: String
        let detail: LocalizedStringResource
        let url: URL
        let monochromeAsset: String
        let colorAsset: String
    }

    private static let peerTools: [PeerTool] = [
        PeerTool(
            id: "tivano",
            name: "Tivano",
            detail: "Native macOS multi-agent workbench: let agents work, keep judgement yours",
            url: URL(string: "https://hushwood.io/tivano/")!,
            monochromeAsset: "FamilyTotemTivano",
            colorAsset: "FamilyTotemTivanoColor"
        ),
        PeerTool(
            id: "token-taken",
            name: "Token Taken",
            detail: "A styled token dashboard to see where it went, reflect, and share",
            url: URL(string: "https://hushwood.io/token-taken/")!,
            monochromeAsset: "FamilyTotemTokenTaken",
            colorAsset: "FamilyTotemTokenTakenColor"
        ),
        PeerTool(
            id: "turna",
            name: "Turna",
            detail: "Menu bar account switcher focused purely on core AI providers",
            url: URL(string: "https://hushwood.io/turna/")!,
            monochromeAsset: "FamilyTotemTurna",
            colorAsset: "FamilyTotemTurnaColor"
        ),
        PeerTool(
            id: "markode",
            name: "Markode",
            detail: "Stage edit ideas on the fly and pass them cleanly to any agent",
            url: URL(string: "https://hushwood.io/markode/")!,
            monochromeAsset: "FamilyTotemMarkode",
            colorAsset: "FamilyTotemMarkodeColor"
        ),
        PeerTool(
            id: "beread",
            name: "BeRead",
            detail: "Calm reader for the AI era, built to focus and revise with AI",
            url: URL(string: "https://hushwood.io/beread/")!,
            monochromeAsset: "FamilyTotemBeRead",
            colorAsset: "FamilyTotemBeReadColor"
        ),
        PeerTool(
            id: "haustyle",
            name: "Haustyle",
            detail: "Curate your taste as a lasting asset, and co-create with AI in it",
            url: URL(string: "https://hushwood.io/haustyle/")!,
            monochromeAsset: "FamilyTotemHaustyle",
            colorAsset: "FamilyTotemHaustyleColor"
        ),
        PeerTool(
            id: "jing",
            name: "Jing",
            detail: "An unhurried, zen-minded macOS cleaner and uninstaller",
            url: URL(string: "https://hushwood.io/jing/")!,
            monochromeAsset: "FamilyTotemJing",
            colorAsset: "FamilyTotemJingColor"
        ),
    ]

    private var hoverAnimation: Animation? {
        reduceMotion ? nil : .easeOut(duration: 0.10)
    }

    var body: some View {
        VStack(alignment: .leading, spacing: 0) {
            HushwoodForestBackdrop()
                .frame(maxWidth: .infinity)
                .frame(height: 104)
                .padding(.horizontal, -12)

            headerRow
                .padding(.top, -10)

            Text(
                String(
                    localized: "An open-source studio crafting small, thoughtful tools to make everyday creation simpler and calmer."
                )
            )
            .font(.system(size: 15))
            .foregroundStyle(TurnaDesignPalette.inkPrimary.opacity(0.78))
            .lineSpacing(5)
            .fixedSize(horizontal: false, vertical: true)
            .padding(.top, 16)

            Text(String(localized: "Open-source tools"))
                .font(.system(size: 12, weight: .medium))
                .foregroundStyle(TurnaDesignPalette.inkSecondary.opacity(0.72))
                .padding(.top, 28)
                .padding(.bottom, 8)
                .accessibilityAddTraits(.isHeader)

            VStack(alignment: .leading, spacing: 2) {
                ForEach(Self.peerTools) { tool in
                    HushwoodPeerToolRow(tool: tool) {
                        openURL(tool.url)
                    }
                }
            }
            .padding(.horizontal, -10)
        }
        .frame(maxWidth: .infinity, alignment: .leading)
    }

    private var headerRow: some View {
        HStack(alignment: .center, spacing: 12) {
            Button {
                openURL(Self.websiteURL)
            } label: {
                HStack(spacing: 11) {
                    Image("HushwoodBrandSeal")
                        .renderingMode(.template)
                        .resizable()
                        .interpolation(.high)
                        .scaledToFit()
                        .frame(width: 28, height: 28)
                    Image("HushwoodWordmark")
                        .renderingMode(.template)
                        .resizable()
                        .interpolation(.high)
                        .scaledToFit()
                        .frame(height: 21)
                }
                .foregroundStyle(TurnaDesignPalette.inkPrimary.opacity(isBrandHovering ? 1.0 : 0.90))
                .contentShape(.rect)
                .animation(hoverAnimation, value: isBrandHovering)
            }
            .buttonStyle(.plain)
            .pointerStyle(.link)
            .onHover { hovering in
                guard isBrandHovering != hovering else { return }
                isBrandHovering = hovering
            }
            .help(Text(verbatim: "hushwood.io"))
            .accessibilityLabel(Text(verbatim: "hushwood"))

            Spacer(minLength: 12)

            HStack(spacing: 10) {
                ColophonSketchPillButton(
                    title: String(localized: "Visit website"),
                    iconAsset: "HushwoodCircleGo",
                    isActive: false,
                    sketchVariant: 0
                ) {
                    openURL(Self.websiteURL)
                }
                .help(Text(verbatim: "hushwood.io"))

                ColophonSketchPillButton(
                    title: String(localized: "Contact"),
                    iconAsset: "HushwoodCircleMail",
                    isActive: isContactPopoverPresented,
                    sketchVariant: 1
                ) {
                    isContactPopoverPresented.toggle()
                }
                .help(Text(verbatim: Self.emailAddress))
                .colophonAnchoredPopover(isPresented: $isContactPopoverPresented, arrowEdge: .bottom) {
                    HushwoodContactPopover(
                        emailAddress: Self.emailAddress,
                        mailtoURL: Self.mailtoURL,
                        onDismiss: { isContactPopoverPresented = false }
                    )
                }
            }
        }
    }
}

/// Transparent-ground studio action framed by a delicate hand-sketched graphite/ink double loop
/// matching the pine horizon's brushwork.
private struct ColophonSketchPillButton: View {
    let title: String
    let iconAsset: String
    let isActive: Bool
    let sketchVariant: Int
    let action: () -> Void

    @Environment(\.accessibilityReduceMotion) private var reduceMotion
    @State private var isHovering = false

    private var isHighlighted: Bool { isHovering || isActive }

    var body: some View {
        let shape = Capsule(style: .continuous)
        Button(action: action) {
            HStack(spacing: 6) {
                Text(verbatim: title)
                    .font(.system(size: 13, weight: .medium))
                    .foregroundStyle(TurnaDesignPalette.inkPrimary.opacity(isHighlighted ? 0.96 : 0.82))
                    .lineLimit(1)
                Image(iconAsset)
                    .renderingMode(.template)
                    .resizable()
                    .interpolation(.high)
                    .scaledToFit()
                    .frame(width: 14.5, height: 14.5)
                    .foregroundStyle(TurnaDesignPalette.inkPrimary.opacity(isHighlighted ? 0.78 : 0.46))
                    .accessibilityHidden(true)
            }
            .padding(.leading, 13)
            .padding(.trailing, 9)
            .frame(height: 29)
            .background {
                if isHighlighted {
                    shape.fill(ColophonPalette.overlay(0.042))
                }
            }
            .overlay {
                SketchPillOutline(variant: sketchVariant, isHighlighted: isHighlighted)
                    .allowsHitTesting(false)
            }
            .contentShape(shape)
            .animation(reduceMotion ? nil : .easeOut(duration: 0.10), value: isHighlighted)
        }
        .buttonStyle(.plain)
        .pointerStyle(.default)
        .onHover { hovering in
            guard isHovering != hovering else { return }
            isHovering = hovering
        }
    }
}

/// Delicate double-pass hand-sketched ink loop with subtle organic wobble and tapered overlap.
private struct SketchPillOutline: View {
    let variant: Int
    let isHighlighted: Bool

    @Environment(\.colorSchemeContrast) private var colorSchemeContrast

    var body: some View {
        let isIncreased = colorSchemeContrast == .increased
        let primaryInk = TurnaDesignPalette.inkPrimary.opacity(
            isIncreased
                ? (isHighlighted ? 0.60 : 0.36)
                : (isHighlighted ? 0.44 : 0.23)
        )
        let secondaryInk = TurnaDesignPalette.inkPrimary.opacity(
            isIncreased
                ? (isHighlighted ? 0.28 : 0.15)
                : (isHighlighted ? 0.20 : 0.09)
        )

        Canvas { context, size in
            guard size.width > 12, size.height > 12 else { return }

            let primaryPath = sketchedLoop(
                in: CGRect(origin: .zero, size: size).insetBy(dx: 1.2, dy: 1.2),
                seed: variant == 0 ? 17 : 53,
                amplitude: 0.55,
                overshoot: 0.055
            )
            let echoPath = sketchedLoop(
                in: CGRect(origin: .zero, size: size).insetBy(dx: 1.9, dy: 1.7),
                seed: variant == 0 ? 89 : 131,
                amplitude: 0.75,
                overshoot: 0.025
            )

            context.stroke(
                primaryPath,
                with: .color(primaryInk),
                style: StrokeStyle(lineWidth: 0.9, lineCap: .round, lineJoin: .round)
            )
            context.stroke(
                echoPath,
                with: .color(secondaryInk),
                style: StrokeStyle(lineWidth: 0.55, lineCap: .round, lineJoin: .round)
            )
        }
    }

    private func sketchedLoop(
        in rect: CGRect,
        seed: Int,
        amplitude: CGFloat,
        overshoot: CGFloat
    ) -> Path {
        let r = min(rect.height * 0.5, rect.width * 0.5)
        let straight = max(0, rect.width - 2 * r)
        let arcLen = CGFloat.pi * r
        let perimeter = 2 * straight + 2 * arcLen
        guard perimeter > 1 else { return Path() }

        let steps = 56
        let total = 1.0 + overshoot
        let startOffset: CGFloat = variant == 0 ? 0.08 : 0.56
        let s = CGFloat(seed)

        func pointOnCapsule(u rawU: CGFloat) -> (CGPoint, CGPoint) {
            let u = rawU.truncatingRemainder(dividingBy: 1.0)
            var d = (u < 0 ? u + 1.0 : u) * perimeter
            let cxL = rect.minX + r
            let cxR = rect.maxX - r
            let cy = rect.midY

            if d <= straight {
                let x = cxL + d
                return (CGPoint(x: x, y: rect.minY), CGPoint(x: 0, y: -1))
            }
            d -= straight
            if d <= arcLen {
                let a = -CGFloat.pi * 0.5 + (d / arcLen) * CGFloat.pi
                return (CGPoint(x: cxR + cos(a) * r, y: cy + sin(a) * r), CGPoint(x: cos(a), y: sin(a)))
            }
            d -= arcLen
            if d <= straight {
                let x = cxR - d
                return (CGPoint(x: x, y: rect.maxY), CGPoint(x: 0, y: 1))
            }
            d -= straight
            let a = CGFloat.pi * 0.5 + (d / arcLen) * CGFloat.pi
            return (CGPoint(x: cxL + cos(a) * r, y: cy + sin(a) * r), CGPoint(x: cos(a), y: sin(a)))
        }

        var path = Path()
        for i in 0...steps {
            let frac = CGFloat(i) / CGFloat(steps)
            let u = startOffset + frac * total
            let (pt, normal) = pointOnCapsule(u: u)
            let w1 = sin(frac * 6.28318 * 2.0 + s * 0.7) * 0.55
            let w2 = cos(frac * 6.28318 * 5.0 + s * 1.3) * 0.28
            let endLift = frac > 0.88 ? (frac - 0.88) * 3.8 : 0
            let offset = (w1 + w2) * amplitude + endLift * (variant == 0 ? 0.55 : -0.55)
            let p = CGPoint(x: pt.x + normal.x * offset, y: pt.y + normal.y * offset)
            if i == 0 {
                path.move(to: p)
            } else {
                path.addLine(to: p)
            }
        }
        return path
    }
}

private struct HushwoodContactPopover: View {
    let emailAddress: String
    let mailtoURL: URL
    let onDismiss: () -> Void

    @State private var didCopy = false
    @State private var copyResetTask: Task<Void, Never>?

    var body: some View {
        VStack(alignment: .leading, spacing: 12) {
            VStack(alignment: .leading, spacing: 3) {
                Text(String(localized: "Studio inbox"))
                    .font(.system(size: 12))
                    .foregroundStyle(TurnaDesignPalette.inkSecondary)
                Text(verbatim: emailAddress)
                    .font(.system(size: 14, weight: .medium))
                    .monospacedDigit()
                    .foregroundStyle(TurnaDesignPalette.inkPrimary)
                    .textSelection(.enabled)
            }

            HStack(spacing: 8) {
                TurnaPillButton(
                    String(localized: "Write email"),
                    size: .standard,
                    prominence: .primary
                ) {
                    NSWorkspace.shared.open(mailtoURL)
                    onDismiss()
                }

                TurnaPillButton(
                    didCopy
                        ? String(localized: "Copied")
                        : String(localized: "Copy address"),
                    size: .standard,
                    prominence: .secondary
                ) {
                    copyAddress()
                }
            }
        }
        .padding(14)
        .frame(width: 248, alignment: .leading)
        .fixedSize(horizontal: false, vertical: true)
        .onDisappear {
            copyResetTask?.cancel()
            copyResetTask = nil
            didCopy = false
        }
    }

    private func copyAddress() {
        NSPasteboard.general.clearContents()
        NSPasteboard.general.setString(emailAddress, forType: .string)
        didCopy = true
        copyResetTask?.cancel()
        copyResetTask = Task { @MainActor in
            try? await Task.sleep(for: .seconds(1.6))
            guard !Task.isCancelled else { return }
            didCopy = false
            copyResetTask = nil
        }
    }
}

private struct HushwoodPeerToolRow: View {
    let tool: HushwoodStudioPage.PeerTool
    let action: () -> Void

    @Environment(\.accessibilityReduceMotion) private var reduceMotion
    @State private var isHovering = false

    var body: some View {
        let shape = RoundedRectangle(cornerRadius: 9, style: .continuous)
        Button(action: action) {
            HStack(alignment: .center, spacing: 10) {
                ColophonTotem(
                    monochromeAsset: tool.monochromeAsset,
                    colorAsset: tool.colorAsset,
                    size: 24,
                    isHovering: isHovering
                )

                Text(verbatim: tool.name)
                    .font(.system(size: 13.5, weight: .medium))
                    .foregroundStyle(TurnaDesignPalette.inkPrimary)
                    .lineLimit(1)
                    .frame(width: 100, alignment: .leading)

                Text(tool.detail)
                    .font(.system(size: 13))
                    .foregroundStyle(TurnaDesignPalette.inkSecondary)
                    .lineLimit(1)
                    .truncationMode(.tail)
                    .frame(maxWidth: .infinity, alignment: .leading)

                Image("HushwoodCircleGo")
                    .renderingMode(.template)
                    .resizable()
                    .interpolation(.high)
                    .scaledToFit()
                    .frame(width: 15, height: 15)
                    .foregroundStyle(TurnaDesignPalette.inkPrimary.opacity(isHovering ? 0.64 : 0.18))
                    .accessibilityHidden(true)
            }
            .padding(.horizontal, 10)
            .frame(height: 38)
            .frame(maxWidth: .infinity, alignment: .leading)
            .background {
                if isHovering {
                    shape.fill(ColophonPalette.overlay(0.05))
                }
            }
            .contentShape(shape)
            .animation(reduceMotion ? nil : .easeOut(duration: 0.10), value: isHovering)
        }
        .buttonStyle(.plain)
        .pointerStyle(.link)
        .onHover { hovering in
            guard isHovering != hovering else { return }
            isHovering = hovering
        }
        .help(Text(verbatim: tool.url.absoluteString.replacingOccurrences(of: "https://", with: "")))
    }
}

// MARK: - Mist Disclosure Tray & Smooth Height Reveal

/// Divider-free, flat shadowless disclosure tray shared by About Colophon sections.
struct ColophonMistDisclosureTray<Content: View>: View {
    let title: String
    let summary: String
    let isExpanded: Bool
    let onToggle: () -> Void
    private let content: () -> Content

    @Environment(\.accessibilityReduceMotion) private var reduceMotion
    @Environment(\.accessibilityReduceTransparency) private var reduceTransparency
    @Environment(\.colorSchemeContrast) private var colorSchemeContrast
    @State private var isHeaderHovering = false

    init(
        title: String,
        summary: String = "",
        isExpanded: Bool,
        onToggle: @escaping () -> Void,
        @ViewBuilder content: @escaping () -> Content
    ) {
        self.title = title
        self.summary = summary
        self.isExpanded = isExpanded
        self.onToggle = onToggle
        self.content = content
    }

    private var showsBorder: Bool {
        reduceTransparency || colorSchemeContrast == .increased
    }

    private var hoverAnimation: Animation? {
        reduceMotion ? nil : .easeOut(duration: 0.10)
    }

    private var revealAnimation: Animation? {
        reduceMotion ? nil : .easeInOut(duration: 0.20)
    }

    var body: some View {
        let shape = RoundedRectangle(cornerRadius: 14, style: .continuous)
        let fillAlpha: Double = {
            if colorSchemeContrast == .increased {
                return isHeaderHovering ? 0.088 : 0.056
            }
            return isHeaderHovering ? 0.048 : 0.032
        }()

        VStack(alignment: .leading, spacing: 0) {
            Button(action: onToggle) {
                HStack(alignment: .center, spacing: 12) {
                    Text(verbatim: title)
                        .font(.system(size: 14, weight: .medium))
                        .foregroundStyle(TurnaDesignPalette.inkPrimary)
                        .lineLimit(1)

                    Spacer(minLength: 12)

                    if !summary.isEmpty {
                        Text(verbatim: summary)
                            .font(.system(size: 13))
                            .monospacedDigit()
                            .foregroundStyle(TurnaDesignPalette.inkSecondary.opacity(isHeaderHovering ? 0.92 : 0.78))
                            .lineLimit(1)
                            .truncationMode(.tail)
                    }

                    Image(systemName: "chevron.right")
                        .font(.system(size: 11.5, weight: .semibold))
                        .foregroundStyle(TurnaDesignPalette.inkSecondary.opacity(isHeaderHovering ? 0.95 : 0.65))
                        .rotationEffect(.degrees(isExpanded ? 90 : 0))
                        .animation(revealAnimation, value: isExpanded)
                        .frame(width: 14, height: 14)
                        .accessibilityHidden(true)
                }
                .padding(.horizontal, 16)
                .padding(.vertical, 13)
                .frame(minHeight: 48)
                .contentShape(.rect)
            }
            .buttonStyle(.plain)
            .onHover { hovering in
                guard isHeaderHovering != hovering else { return }
                withAnimation(hoverAnimation) {
                    isHeaderHovering = hovering
                }
            }
            .onKeyPress(.leftArrow) {
                guard isExpanded else { return .ignored }
                onToggle()
                return .handled
            }
            .onKeyPress(.rightArrow) {
                guard !isExpanded else { return .ignored }
                onToggle()
                return .handled
            }
            .accessibilityElement(children: .combine)
            .accessibilityValue(
                isExpanded
                    ? Text(String(localized: "Expanded"))
                    : Text(String(localized: "Collapsed"))
            )

            ColophonHeightReveal(isExpanded: isExpanded, reduceMotion: reduceMotion) {
                content()
                    .padding(.horizontal, 16)
                    .padding(.top, 2)
                    .padding(.bottom, 16)
                    .frame(maxWidth: .infinity, alignment: .leading)
            }
            .clipped()
        }
        .frame(maxWidth: .infinity, alignment: .leading)
        .background {
            shape
                .fill(ColophonPalette.overlay(fillAlpha))
                .animation(hoverAnimation, value: isHeaderHovering)
        }
        .clipShape(shape)
        .overlay {
            if showsBorder {
                shape.strokeBorder(TurnaDesignPalette.trayHairline, lineWidth: reduceTransparency ? 1 : 0.5)
            }
        }
    }
}

private struct ColophonRevealLayout: Layout {
    var fraction: CGFloat

    var animatableData: CGFloat {
        get { fraction }
        set { fraction = newValue }
    }

    func sizeThatFits(proposal: ProposedViewSize, subviews: Subviews, cache: inout ()) -> CGSize {
        guard let child = subviews.first else { return .zero }
        let natural = child.sizeThatFits(ProposedViewSize(width: proposal.width, height: nil))
        return CGSize(width: natural.width, height: natural.height * min(max(fraction, 0), 1))
    }

    func placeSubviews(in bounds: CGRect, proposal: ProposedViewSize, subviews: Subviews, cache: inout ()) {
        guard let child = subviews.first else { return }
        child.place(
            at: bounds.origin,
            anchor: .topLeading,
            proposal: ProposedViewSize(width: bounds.width, height: nil)
        )
    }
}

private struct ColophonHeightReveal<Content: View>: View {
    let isExpanded: Bool
    let reduceMotion: Bool
    private let content: () -> Content

    @State private var keepMountedWhileCollapsing: Bool

    init(
        isExpanded: Bool,
        reduceMotion: Bool,
        @ViewBuilder content: @escaping () -> Content
    ) {
        self.isExpanded = isExpanded
        self.reduceMotion = reduceMotion
        self.content = content
        self._keepMountedWhileCollapsing = State(initialValue: isExpanded)
    }

    var body: some View {
        let shouldMount = isExpanded || (!reduceMotion && keepMountedWhileCollapsing)
        ColophonRevealLayout(fraction: isExpanded ? 1 : 0) {
            if shouldMount {
                content()
                    .allowsHitTesting(isExpanded)
                    .accessibilityHidden(!isExpanded)
                    .transition(.identity)
            }
        }
        .animation(reduceMotion ? nil : .easeInOut(duration: 0.20), value: isExpanded)
        .onChange(of: isExpanded) { _, expanded in
            if expanded {
                var transaction = Transaction(animation: nil)
                transaction.disablesAnimations = true
                withTransaction(transaction) {
                    keepMountedWhileCollapsing = true
                }
            } else if reduceMotion {
                keepMountedWhileCollapsing = false
            }
        }
        .task(id: isExpanded) {
            guard !isExpanded, keepMountedWhileCollapsing else { return }
            if !reduceMotion {
                try? await Task.sleep(for: .milliseconds(250))
            }
            guard !Task.isCancelled, !isExpanded else { return }
            var transaction = Transaction(animation: nil)
            transaction.disablesAnimations = true
            withTransaction(transaction) {
                keepMountedWhileCollapsing = false
            }
        }
    }
}

// MARK: - Unified Full-Width Release Notes Stream

/// Cardless full-width release notes reading stream with a minimalist text-only underline category
/// filter bar whenever two or more structured categories are present.
struct TurnaReleaseNotesStreamView: View {
    let digest: ReleaseNotesDigest
    var fallbackNotes: String? = nil

    @Environment(\.accessibilityReduceMotion) private var reduceMotion
    @State private var selectedCategory: ReleaseNoteCategory?
    @Namespace private var filterUnderlineNamespace

    private var showsFilterBar: Bool {
        digest.isStructuredOnly && digest.sections.count >= 2
    }

    private var visibleSections: [ReleaseNotesDigest.Section] {
        guard let selectedCategory else { return digest.sections }
        return digest.sections.filter { $0.category == selectedCategory }
    }

    var body: some View {
        VStack(alignment: .leading, spacing: 14) {
            if digest.isStructuredOnly {
                if showsFilterBar {
                    filterBar
                }

                VStack(alignment: .leading, spacing: 16) {
                    ForEach(visibleSections) { section in
                        categoryBlock(section, showsHeading: selectedCategory == nil)
                    }
                }
                .textSelection(.enabled)
            } else if let fallbackNotes,
                      !fallbackNotes.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty
            {
                fallbackReleaseNotesView(fallbackNotes)
            }
        }
        .frame(maxWidth: .infinity, alignment: .leading)
        .onChange(of: digest) { _, newDigest in
            if let selectedCategory,
               !newDigest.sections.contains(where: { $0.category == selectedCategory })
            {
                self.selectedCategory = nil
            }
        }
    }

    private var filterBar: some View {
        HStack(spacing: 18) {
            TurnaReleaseNotesFilterTab(
                title: String(localized: "All"),
                count: nil,
                isSelected: selectedCategory == nil,
                underlineNamespace: filterUnderlineNamespace
            ) {
                selectCategory(nil)
            }

            ForEach(digest.sections) { section in
                TurnaReleaseNotesFilterTab(
                    title: categoryTitle(for: section.category),
                    count: section.bullets.count,
                    isSelected: selectedCategory == section.category,
                    underlineNamespace: filterUnderlineNamespace
                ) {
                    selectCategory(section.category)
                }
            }

            Spacer(minLength: 0)
        }
        .overlay(alignment: .bottom) {
            Rectangle()
                .fill(ColophonPalette.overlay(0.065))
                .frame(height: 1)
        }
    }

    private func selectCategory(_ category: ReleaseNoteCategory?) {
        if reduceMotion {
            selectedCategory = category
        } else {
            withAnimation(.snappy(duration: 0.2)) {
                selectedCategory = category
            }
        }
    }

    private func categoryBlock(_ section: ReleaseNotesDigest.Section, showsHeading: Bool) -> some View {
        let tint = categoryTint(for: section.category)
        return VStack(alignment: .leading, spacing: 8) {
            if showsHeading {
                HStack(spacing: 7) {
                    Circle()
                        .fill(tint.opacity(0.85))
                        .frame(width: 5.5, height: 5.5)
                        .accessibilityHidden(true)
                    Text(verbatim: categoryTitle(for: section.category))
                        .font(.system(size: 13, weight: .semibold))
                        .foregroundStyle(TurnaDesignPalette.inkPrimary.opacity(0.90))
                }
            }

            VStack(alignment: .leading, spacing: 7) {
                ForEach(Array(section.bullets.enumerated()), id: \.offset) { _, bullet in
                    HStack(alignment: .top, spacing: 9) {
                        Circle()
                            .fill(showsHeading ? ColophonPalette.overlay(0.28) : tint.opacity(0.75))
                            .frame(width: showsHeading ? 4 : 5.5, height: showsHeading ? 4 : 5.5)
                            .padding(.top, showsHeading ? 6.5 : 5.75)
                            .accessibilityHidden(true)

                        inlineMarkdownText(bullet)
                            .font(.system(size: 13))
                            .foregroundStyle(TurnaDesignPalette.inkSecondary)
                            .lineSpacing(3.5)
                            .fixedSize(horizontal: false, vertical: true)
                            .frame(maxWidth: .infinity, alignment: .leading)
                    }
                    .padding(.leading, showsHeading ? 12.5 : 0)
                }
            }
        }
    }

    private func categoryTint(for category: ReleaseNoteCategory) -> Color {
        switch category {
        case .newFeatures:
            return ColophonPalette.newFeaturesDot
        case .bugFixes:
            return ColophonPalette.bugFixesDot
        case .refinements:
            return ColophonPalette.refinementsDot
        }
    }

    private func categoryTitle(for category: ReleaseNoteCategory) -> String {
        switch category {
        case .newFeatures:
            return String(localized: "New features")
        case .refinements:
            return String(localized: "Refinements")
        case .bugFixes:
            return String(localized: "Bug fixes")
        }
    }

    private func fallbackReleaseNotesView(_ notes: String) -> some View {
        var lines = notes.split(separator: "\n", omittingEmptySubsequences: false)
        if let heading = lines.firstIndex(where: { !$0.trimmingCharacters(in: .whitespaces).isEmpty }) {
            let firstHeading = lines[heading].trimmingCharacters(in: .whitespaces)
            if firstHeading.hasPrefix("## Turna ") || firstHeading.hasPrefix("## [") {
                lines.remove(at: heading)
            }
        }
        while let first = lines.first, first.trimmingCharacters(in: .whitespaces).isEmpty {
            lines.removeFirst()
        }

        return VStack(alignment: .leading, spacing: 6) {
            ForEach(Array(lines.enumerated()), id: \.offset) { index, line in
                let text = line.trimmingCharacters(in: .whitespaces)
                if isMarkdownHorizontalRule(text) {
                    EmptyView()
                } else if text.hasPrefix("#### ") {
                    inlineMarkdownText(String(text.dropFirst(5)))
                        .font(.system(size: 13, weight: .semibold))
                        .foregroundStyle(TurnaDesignPalette.inkPrimary)
                        .padding(.top, index == 0 ? 0 : 6)
                } else if text.hasPrefix("### ") {
                    inlineMarkdownText(String(text.dropFirst(4)))
                        .font(.system(size: 13, weight: .semibold))
                        .foregroundStyle(TurnaDesignPalette.inkPrimary)
                        .padding(.top, index == 0 ? 0 : 6)
                } else if text.hasPrefix("## ") {
                    inlineMarkdownText(String(text.dropFirst(3)))
                        .font(.system(size: 13, weight: .semibold))
                        .foregroundStyle(TurnaDesignPalette.inkPrimary)
                        .padding(.top, index == 0 ? 0 : 6)
                } else if let bullet = fallbackBulletText(from: text) {
                    HStack(alignment: .top, spacing: 8) {
                        Circle()
                            .fill(TurnaDesignPalette.inkTertiary)
                            .frame(width: 4, height: 4)
                            .padding(.top, 6.5)
                            .accessibilityHidden(true)
                        inlineMarkdownText(bullet)
                            .lineSpacing(3.5)
                    }
                } else if text.isEmpty {
                    Color.clear.frame(height: 4)
                } else {
                    inlineMarkdownText(text)
                        .lineSpacing(3.5)
                }
            }
        }
        .font(.system(size: 13))
        .foregroundStyle(TurnaDesignPalette.inkSecondary)
        .textSelection(.enabled)
        .fixedSize(horizontal: false, vertical: true)
        .frame(maxWidth: .infinity, alignment: .leading)
    }

    private func fallbackBulletText(from text: String) -> String? {
        for prefix in ["- ", "* ", "• ", "– ", "— "] {
            if text.hasPrefix(prefix) {
                return String(text.dropFirst(prefix.count))
            }
        }
        return nil
    }

    private func isMarkdownHorizontalRule(_ text: String) -> Bool {
        let compact = text.filter { $0 != " " && $0 != "\t" }
        guard compact.count >= 3, let first = compact.first else { return false }
        guard first == "-" || first == "*" || first == "_" else { return false }
        return compact.allSatisfy { $0 == first }
    }

    private func inlineMarkdownText(_ source: String) -> Text {
        let attributed = (try? AttributedString(
            markdown: source,
            options: AttributedString.MarkdownParsingOptions(
                interpretedSyntax: .inlineOnlyPreservingWhitespace
            )
        )) ?? AttributedString(source)
        return Text(attributed)
    }
}

private struct TurnaReleaseNotesFilterTab: View {
    let title: String
    let count: Int?
    let isSelected: Bool
    let underlineNamespace: Namespace.ID
    let action: () -> Void

    @Environment(\.accessibilityReduceMotion) private var reduceMotion
    @State private var isHovering = false

    var body: some View {
        Button(action: action) {
            HStack(alignment: .firstTextBaseline, spacing: 4) {
                Text(verbatim: title)
                    .font(.system(size: 13, weight: isSelected ? .medium : .regular))
                    .foregroundStyle(
                        isSelected
                            ? TurnaDesignPalette.inkPrimary
                            : (isHovering ? TurnaDesignPalette.inkPrimary.opacity(0.84) : TurnaDesignPalette.inkSecondary)
                    )
                if let count {
                    Text(verbatim: "\(count)")
                        .font(.system(size: 11.5))
                        .monospacedDigit()
                        .foregroundStyle(TurnaDesignPalette.inkSecondary.opacity(isSelected ? 0.78 : 0.52))
                }
            }
            .padding(.bottom, 8)
            .overlay(alignment: .bottom) {
                if isSelected {
                    Capsule(style: .continuous)
                        .fill(TurnaDesignPalette.inkPrimary.opacity(0.86))
                        .frame(height: 1.5)
                        .matchedGeometryEffect(id: "turnaReleaseNotesFilterUnderline", in: underlineNamespace)
                }
            }
            .contentShape(.rect)
        }
        .buttonStyle(.plain)
        .onHover { hovering in
            guard isHovering != hovering else { return }
            if reduceMotion {
                isHovering = hovering
            } else {
                withAnimation(.easeOut(duration: 0.10)) {
                    isHovering = hovering
                }
            }
        }
        .accessibilityAddTraits(isSelected ? [.isSelected, .isButton] : .isButton)
    }
}

// MARK: - Update Channel Segmented Control & Circle-Go External Link

struct UpdateChannelSegmentControl: View {
    @Binding var selection: UpdateChannel

    @Environment(\.colorScheme) private var colorScheme
    @Environment(\.accessibilityReduceMotion) private var reduceMotion
    @Environment(\.accessibilityReduceTransparency) private var reduceTransparency
    @Environment(\.isEnabled) private var isEnabled
    @Namespace private var segmentNamespace

    private var activeFill: Color {
        if reduceTransparency {
            return TurnaDesignPalette.cardActiveFill
        }
        return colorScheme == .dark ? Color.white.opacity(0.16) : Color.white.opacity(0.92)
    }

    var body: some View {
        HStack(spacing: 2) {
            ForEach(UpdateChannel.allCases) { channel in
                let isSelected = selection == channel
                Button {
                    guard selection != channel else { return }
                    if reduceMotion {
                        selection = channel
                    } else {
                        withAnimation(.snappy(duration: 0.2)) {
                            selection = channel
                        }
                    }
                } label: {
                    Text(verbatim: channel.displayName)
                        .font(.system(size: 12.5, weight: isSelected ? .medium : .regular))
                        .foregroundStyle(isSelected ? TurnaDesignPalette.inkPrimary : TurnaDesignPalette.inkSecondary)
                        .lineLimit(1)
                        .padding(.horizontal, 10)
                        .frame(height: 24)
                        .background {
                            if isSelected {
                                Capsule(style: .continuous)
                                    .fill(activeFill)
                                    .shadow(
                                        color: colorScheme == .dark || reduceTransparency ? .clear : Color.black.opacity(0.08),
                                        radius: 2,
                                        x: 0,
                                        y: 1
                                    )
                                    .overlay {
                                        if reduceTransparency {
                                            Capsule(style: .continuous)
                                                .strokeBorder(TurnaDesignPalette.trayHairline, lineWidth: 0.5)
                                        }
                                    }
                                    .matchedGeometryEffect(id: "turnaUpdateChannelSegment", in: segmentNamespace)
                            }
                        }
                        .contentShape(Capsule(style: .continuous))
                }
                .buttonStyle(.plain)
                .accessibilityAddTraits(isSelected ? [.isSelected, .isButton] : .isButton)
            }
        }
        .padding(2.5)
        .background {
            Capsule(style: .continuous)
                .fill(ColophonPalette.overlay(0.06))
        }
        .opacity(isEnabled ? 1 : 0.45)
        .pointerStyle(.default)
        .accessibilityElement(children: .contain)
    }
}

struct CircleGoTextLink: View {
    let title: String
    let destination: URL
    let help: String

    @Environment(\.openURL) private var openURL
    @Environment(\.accessibilityReduceMotion) private var reduceMotion
    @State private var isHovering = false

    var body: some View {
        Button {
            openURL(destination)
        } label: {
            HStack(spacing: 5) {
                Text(verbatim: title)
                    .font(.system(size: 13, weight: .medium))
                    .foregroundStyle(TurnaDesignPalette.inkPrimary.opacity(isHovering ? 0.94 : 0.72))
                Image("HushwoodCircleGo")
                    .renderingMode(.template)
                    .resizable()
                    .interpolation(.high)
                    .scaledToFit()
                    .frame(width: 14, height: 14)
                    .foregroundStyle(TurnaDesignPalette.inkPrimary.opacity(isHovering ? 0.78 : 0.46))
                    .accessibilityHidden(true)
            }
            .contentShape(.rect)
            .animation(reduceMotion ? nil : .easeOut(duration: 0.10), value: isHovering)
        }
        .buttonStyle(.plain)
        .pointerStyle(.link)
        .onHover { hovering in
            guard isHovering != hovering else { return }
            isHovering = hovering
        }
        .help(Text(verbatim: help))
    }
}

// MARK: - Turna About Colophon Page

/// Cardless book-colophon About settings page for Turna:
/// Layer 1 live identity & update header + Layer 2 three mist disclosure trays (What's new,
/// Update preferences, Credits & licenses).
struct TurnaAboutColophonView: View {
    @Environment(\.locale) private var locale
    @Environment(\.accessibilityReduceMotion) private var reduceMotion

    private var checker: UpdateChecker { TurnaUpdates.checker }
    private var updater: AppUpdater { TurnaUpdates.updater }

    @State private var isTotemHovering = false
    @State private var isReleaseNotesExpanded = false
    @State private var showingInstalledNotes = false
    @State private var isPreferencesExpanded = false
    @State private var isCreditsExpanded = false
    @State private var isLicensePopoverPresented = false
    @State private var autoUpdateRefreshTick: Int = 0
    @State private var channelRefreshTick: Int = 0

    @MainActor
    private static let relativeDateFormatter: RelativeDateTimeFormatter = {
        let formatter = RelativeDateTimeFormatter()
        formatter.unitsStyle = .full
        return formatter
    }()

    @MainActor
    private static let isoDateFormatterFractional: ISO8601DateFormatter = {
        let formatter = ISO8601DateFormatter()
        formatter.formatOptions = [.withInternetDateTime, .withFractionalSeconds]
        return formatter
    }()

    @MainActor
    private static let isoDateFormatterStandard: ISO8601DateFormatter = {
        let formatter = ISO8601DateFormatter()
        formatter.formatOptions = [.withInternetDateTime]
        return formatter
    }()

    private static let creditColumns = Array(
        repeating: GridItem(.flexible(), spacing: 16, alignment: .topLeading),
        count: 2
    )

    private struct CreditEntry: Identifiable {
        let id: String
        let name: String
        let role: LocalizedStringResource
    }

    private static let creditEntries: [CreditEntry] = [
        CreditEntry(
            id: "app-update-kit",
            name: "AppUpdateKit",
            role: "Signed in-app updates and release notes"
        ),
        CreditEntry(
            id: "turna-core",
            name: "TurnaCore",
            role: "Local quota checks, atomic switching and storage"
        ),
        CreditEntry(
            id: "hushwood-studio",
            name: "Hushwood Studio",
            role: "Open-source design system and family marks"
        ),
        CreditEntry(
            id: "apple-frameworks",
            name: "Apple Frameworks",
            role: "Native AppKit menu bar and SwiftUI settings"
        ),
    ]

    private var toggleAnimation: Animation? {
        reduceMotion ? nil : .easeInOut(duration: 0.20)
    }

    var body: some View {
        let availableUpdate = activeAvailableUpdate
        let currentNotes = currentVersionNotes
        let hasCurrentNotes = !currentNotes.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty
        let currentDigest = hasCurrentNotes ? ReleaseNotesDigest.parse(currentNotes) : ReleaseNotesDigest(sections: [])
        let availableNotes = availableUpdate != nil ? availableUpdateNotes : ""
        let hasAvailableNotes = availableUpdate != nil && !availableNotes.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty
        let availableDigest = hasAvailableNotes ? ReleaseNotesDigest.parse(availableNotes) : ReleaseNotesDigest(sections: [])

        VStack(alignment: .leading, spacing: 0) {
            colophonHeaderSection

            VStack(alignment: .leading, spacing: 10) {
                if hasAvailableNotes || hasCurrentNotes {
                    releaseNotesTray(
                        availableUpdate: availableUpdate,
                        currentNotes: currentNotes,
                        hasCurrentNotes: hasCurrentNotes,
                        currentDigest: currentDigest,
                        availableNotes: availableNotes,
                        hasAvailableNotes: hasAvailableNotes,
                        availableDigest: availableDigest
                    )
                }

                updatePreferencesTray

                creditsAndLicensesTray
            }
        }
        .frame(maxWidth: .infinity, alignment: .leading)
        .onAppear {
            if activeAvailableUpdate != nil || matchingJustUpdatedNotice != nil {
                isReleaseNotesExpanded = true
            }
        }
        .onChange(of: activeAvailableUpdate?.version) { _, version in
            if version != nil {
                if let toggleAnimation {
                    withAnimation(toggleAnimation) {
                        isReleaseNotesExpanded = true
                    }
                } else {
                    isReleaseNotesExpanded = true
                }
            } else {
                showingInstalledNotes = false
            }
        }
        .onChange(of: matchingJustUpdatedNotice?.version) { _, version in
            if version != nil && activeAvailableUpdate == nil {
                if let toggleAnimation {
                    withAnimation(toggleAnimation) {
                        isReleaseNotesExpanded = true
                    }
                } else {
                    isReleaseNotesExpanded = true
                }
            }
        }
        .onDisappear {
            let displayingInstalled = !hasAvailableNotes || showingInstalledNotes
            if isReleaseNotesExpanded && displayingInstalled && matchingJustUpdatedNotice != nil {
                updater.dismissJustUpdated()
            }
        }
    }

    // MARK: - Layer 1: Colophon Identity & Live Update Header

    private var colophonHeaderSection: some View {
        HStack(alignment: .center, spacing: 16) {
            ColophonTotem(
                monochromeAsset: "FamilyTotemTurna",
                colorAsset: "FamilyTotemTurnaColor",
                size: 58,
                isHovering: isTotemHovering
            )
            .onHover { hovering in
                guard isTotemHovering != hovering else { return }
                isTotemHovering = hovering
            }

            VStack(alignment: .leading, spacing: 5) {
                identityTitleRow
                liveStatusLine
            }

            Spacer(minLength: 12)

            actionSlot
        }
        .padding(.bottom, 22)
    }

    private var identityTitleRow: some View {
        let _ = checker.channel
        let _ = channelRefreshTick
        let selectedChannel = TurnaUpdates.selectedChannel
        let displayChannel: UpdateChannel? = selectedChannel != .stable
            ? selectedChannel
            : runningPrereleaseChannel

        return HStack(alignment: .firstTextBaseline, spacing: 6) {
            Text(verbatim: "Turna")
                .font(.system(size: 20, weight: .semibold))
                .foregroundStyle(TurnaDesignPalette.inkPrimary)

            Text(verbatim: installedVersionText)
                .font(.system(size: 14))
                .monospacedDigit()
                .foregroundStyle(TurnaDesignPalette.inkSecondary)

            Text(verbatim: "(\(installedBuildText))")
                .font(.system(size: 13))
                .monospacedDigit()
                .foregroundStyle(TurnaDesignPalette.inkSecondary.opacity(0.70))

            if let displayChannel {
                Text(verbatim: "·")
                    .font(.system(size: 13))
                    .foregroundStyle(TurnaDesignPalette.inkSecondary.opacity(0.45))
                    .accessibilityHidden(true)

                Text(verbatim: displayChannel.displayName)
                    .font(.system(size: 13))
                    .foregroundStyle(TurnaDesignPalette.inkSecondary.opacity(0.65))
            }
        }
        .lineLimit(1)
    }

    @ViewBuilder
    private var liveStatusLine: some View {
        Group {
            if case .downloading(let fraction) = updater.phase {
                VStack(alignment: .leading, spacing: 6) {
                    Text(verbatim: updater.phase.localizedStatusText ?? String(localized: "Downloading update…"))
                        .foregroundStyle(TurnaDesignPalette.inkSecondary)
                        .lineLimit(1)
                    TurnaSlimProgressBar(fraction: fraction)
                        .frame(maxWidth: 180)
                }
            } else if updater.phase == .verifying || updater.phase == .installing {
                VStack(alignment: .leading, spacing: 6) {
                    Text(verbatim: updater.phase.localizedStatusText ?? "")
                        .foregroundStyle(TurnaDesignPalette.inkSecondary)
                        .lineLimit(1)
                    TurnaIndeterminateSlimProgressBar()
                        .frame(maxWidth: 180)
                }
            } else if let ready = readyUpdate, newerAvailableUpdate == nil {
                statusDotLine(
                    color: TurnaDesignPalette.semanticOK,
                    text: String(localized: "Version \(ready.version.releaseVersionString) is ready to install")
                )
            } else if checker.state == .checking {
                HStack(spacing: 6) {
                    ProgressView()
                        .controlSize(.mini)
                        .scaleEffect(0.75)
                        .frame(width: 12, height: 12)
                    Text(String(localized: "Checking for updates…"))
                        .foregroundStyle(TurnaDesignPalette.inkSecondary)
                        .lineLimit(1)
                }
            } else if case .failed(let error) = updater.phase {
                statusDotLine(
                    color: TurnaDesignPalette.warningAmber,
                    text: error.localizedMessage,
                    lineLimit: 2
                )
            } else if case .failed(let error) = checker.state {
                statusDotLine(
                    color: TurnaDesignPalette.warningAmber,
                    text: error.localizedMessage,
                    lineLimit: 2
                )
            } else if case .pendingDigest = checker.state {
                statusDotLine(
                    color: TurnaDesignPalette.warningAmber,
                    text: checker.state.localizedStatusText,
                    lineLimit: 2
                )
            } else if let update = activeAvailableUpdate {
                statusDotLine(
                    color: TurnaDesignPalette.primaryActionFill,
                    text: availableUpdateStatusText(for: update)
                )
            } else if checker.state == .unsupported {
                Text(verbatim: checker.state.localizedStatusText)
                    .foregroundStyle(TurnaDesignPalette.inkSecondary)
                    .lineLimit(1)
            } else if let notice = matchingJustUpdatedNotice {
                statusDotLine(
                    color: TurnaDesignPalette.semanticOK,
                    text: String(localized: "Updated to \(notice.version)")
                )
            } else if checker.state == .upToDate {
                if let lastCheckedAt = checker.lastCheckedAt {
                    TimelineView(.everyMinute) { context in
                        Text(
                            verbatim: "\(String(localized: "Up to date")) · \(checkedRelativeText(for: lastCheckedAt, relativeTo: context.date))"
                        )
                        .foregroundStyle(TurnaDesignPalette.inkSecondary)
                        .lineLimit(1)
                    }
                } else {
                    Text(String(localized: "Up to date"))
                        .foregroundStyle(TurnaDesignPalette.inkSecondary)
                        .lineLimit(1)
                }
            } else if let lastCheckedAt = checker.lastCheckedAt {
                TimelineView(.everyMinute) { context in
                    Text(verbatim: checkedRelativeText(for: lastCheckedAt, relativeTo: context.date))
                        .foregroundStyle(TurnaDesignPalette.inkSecondary)
                        .lineLimit(1)
                }
            } else {
                Text(String(localized: "Not checked yet"))
                    .foregroundStyle(TurnaDesignPalette.inkSecondary)
                    .lineLimit(1)
            }
        }
        .font(.system(size: 13))
        .monospacedDigit()
    }

    private func statusDotLine(color: Color, text: String, lineLimit: Int = 1) -> some View {
        HStack(alignment: .firstTextBaseline, spacing: 6) {
            Circle()
                .fill(color)
                .frame(width: 6.5, height: 6.5)
                .offset(y: -1)
                .accessibilityHidden(true)
            Text(verbatim: text)
                .foregroundStyle(TurnaDesignPalette.inkSecondary)
                .lineLimit(lineLimit)
                .fixedSize(horizontal: false, vertical: lineLimit > 1)
        }
    }

    @ViewBuilder
    private var actionSlot: some View {
        if let ready = readyUpdate, let newer = newerAvailableUpdate {
            HStack(spacing: 8) {
                ColophonRecheckIconButton(
                    isChecking: checker.isChecking,
                    isDisabled: checker.state == .unsupported || isUpdaterBusy
                ) {
                    Task { await TurnaUpdates.checkForUpdatesNow() }
                }

                ColophonActionCapsuleButton(
                    title: String(localized: "Restart now"),
                    prominentBlue: false
                ) {
                    TurnaUpdates.installUpdateNow()
                }
                .help(String(localized: "Installs Turna \(ready.version.releaseVersionString) and relaunches"))

                ColophonActionCapsuleButton(
                    title: String(localized: "Update"),
                    prominentBlue: true
                ) {
                    TurnaUpdates.prepareAvailableUpdate()
                }
                .help(String(localized: "Downloads Turna \(newer.version.releaseVersionString)"))
            }
        } else if let ready = readyUpdate {
            HStack(spacing: 8) {
                ColophonRecheckIconButton(
                    isChecking: checker.isChecking,
                    isDisabled: checker.state == .unsupported || isUpdaterBusy
                ) {
                    Task { await TurnaUpdates.checkForUpdatesNow() }
                }

                ColophonActionCapsuleButton(
                    title: String(localized: "Restart now"),
                    prominentBlue: true
                ) {
                    TurnaUpdates.installUpdateNow()
                }
                .help(String(localized: "Installs Turna \(ready.version.releaseVersionString) and relaunches"))
            }
        } else if let update = newerAvailableUpdate, !isUpdaterBusy {
            HStack(spacing: 8) {
                ColophonRecheckIconButton(
                    isChecking: checker.isChecking,
                    isDisabled: checker.state == .unsupported || isUpdaterBusy
                ) {
                    Task { await TurnaUpdates.checkForUpdatesNow() }
                }

                ColophonActionCapsuleButton(
                    title: String(localized: "Update"),
                    prominentBlue: true
                ) {
                    TurnaUpdates.prepareAvailableUpdate()
                }
                .help(String(localized: "Downloads Turna \(update.version.releaseVersionString)"))
            }
        } else if case .downloading(let fraction) = updater.phase {
            let clamped = min(max(fraction, 0), 1)
            Text(verbatim: clamped.formatted(.percent.precision(.fractionLength(0))))
                .font(.system(size: 13, weight: .medium))
                .monospacedDigit()
                .foregroundStyle(TurnaDesignPalette.inkSecondary)
                .frame(height: 29)
        } else if updater.phase == .verifying || updater.phase == .installing {
            ColophonActionCapsuleButton(
                title: updater.phase == .verifying
                    ? String(localized: "Verifying update…")
                    : String(localized: "Installing update…"),
                prominentBlue: false,
                isDisabled: true
            ) {}
        } else {
            ColophonActionCapsuleButton(
                title: checker.isChecking
                    ? String(localized: "Checking…")
                    : String(localized: "Check for updates"),
                prominentBlue: false,
                isDisabled: checker.isChecking || checker.state == .unsupported || isUpdaterBusy
            ) {
                Task { await TurnaUpdates.checkForUpdatesNow() }
            }
        }
    }

    // MARK: - Layer 2A: Release Notes Tray

    private func releaseNotesTray(
        availableUpdate: AvailableUpdate?,
        currentNotes: String,
        hasCurrentNotes: Bool,
        currentDigest: ReleaseNotesDigest,
        availableNotes: String,
        hasAvailableNotes: Bool,
        availableDigest: ReleaseNotesDigest
    ) -> some View {
        let canSwitchNotes = hasAvailableNotes && hasCurrentNotes
        let displayingIncoming = hasAvailableNotes && (!showingInstalledNotes || !hasCurrentNotes)
        let activeNotes = displayingIncoming ? availableNotes : currentNotes
        let activeDigest = displayingIncoming ? availableDigest : currentDigest
        let title: String = if displayingIncoming, let update = availableUpdate {
            String(localized: "What's new in \(update.version.releaseVersionString)")
        } else if matchingJustUpdatedNotice != nil {
            String(localized: "New in \(installedVersionText)")
        } else {
            String(localized: "What's new in \(installedVersionText)")
        }
        let summary = categorySummary(for: activeDigest) ?? ""

        return ColophonMistDisclosureTray(
            title: title,
            summary: summary,
            isExpanded: isReleaseNotesExpanded
        ) {
            let willCollapse = isReleaseNotesExpanded
            if let toggleAnimation {
                withAnimation(toggleAnimation) {
                    isReleaseNotesExpanded.toggle()
                }
            } else {
                isReleaseNotesExpanded.toggle()
            }
            if willCollapse && !displayingIncoming && hasCurrentNotes && matchingJustUpdatedNotice != nil {
                updater.dismissJustUpdated()
            }
        } content: {
            VStack(alignment: .leading, spacing: 14) {
                TurnaReleaseNotesStreamView(
                    digest: activeDigest,
                    fallbackNotes: activeNotes
                )

                HStack(alignment: .center, spacing: 12) {
                    if displayingIncoming, let update = availableUpdate {
                        Text(verbatim: verificationSummary(for: update))
                            .font(.system(size: 11.5))
                            .foregroundStyle(TurnaDesignPalette.inkSecondary.opacity(0.75))
                            .lineLimit(1)
                            .truncationMode(.tail)
                    }

                    Spacer(minLength: 12)

                    HStack(spacing: 14) {
                        if canSwitchNotes, let update = availableUpdate {
                            Button {
                                let leavingInstalled = !displayingIncoming
                                if let toggleAnimation {
                                    withAnimation(toggleAnimation) {
                                        showingInstalledNotes.toggle()
                                    }
                                } else {
                                    showingInstalledNotes.toggle()
                                }
                                if leavingInstalled && hasCurrentNotes && matchingJustUpdatedNotice != nil {
                                    updater.dismissJustUpdated()
                                }
                            } label: {
                                Text(
                                    verbatim: displayingIncoming
                                        ? (matchingJustUpdatedNotice != nil
                                            ? String(localized: "View new in \(installedVersionText)")
                                            : String(localized: "View \(installedVersionText) notes"))
                                        : String(localized: "Back to \(update.version.releaseVersionString)")
                                )
                                .font(.system(size: 13, weight: .medium))
                                .foregroundStyle(TurnaDesignPalette.primaryActionFill)
                                .lineLimit(1)
                            }
                            .buttonStyle(.plain)
                            .pointerStyle(.link)
                        }

                        if displayingIncoming, let update = availableUpdate {
                            CircleGoTextLink(
                                title: String(localized: "Release notes"),
                                destination: TurnaUpdates.releasesURL
                                    .appending(path: "tag")
                                    .appending(path: "v\(update.version.releaseVersionString)"),
                                help: String(localized: "Open the release on GitHub")
                            )
                        } else {
                            CircleGoTextLink(
                                title: String(localized: "All release notes"),
                                destination: TurnaUpdates.releasesURL,
                                help: String(localized: "View all releases on GitHub")
                            )
                        }
                    }
                }
                .padding(.top, 2)
            }
        }
    }

    // MARK: - Layer 2B: Update Preferences Tray

    private var updatePreferencesTray: some View {
        let _ = autoUpdateRefreshTick
        let _ = checker.channel
        let _ = channelRefreshTick
        let autoUpdate = TurnaUpdates.isAutoUpdateEnabled
        let activeChannel = TurnaUpdates.selectedChannel
        let summary = "\(autoUpdate ? String(localized: "Automatic updates") : String(localized: "Manual install")) · \(activeChannel.displayName)"
        let autoSubtitle = autoUpdate
            ? String(localized: "Downloads new versions in the background and installs them when you are away.")
            : String(localized: "Automatic background checks and downloads are off; you can still check manually anytime.")

        return ColophonMistDisclosureTray(
            title: String(localized: "Update preferences"),
            summary: summary,
            isExpanded: isPreferencesExpanded
        ) {
            if let toggleAnimation {
                withAnimation(toggleAnimation) {
                    isPreferencesExpanded.toggle()
                }
            } else {
                isPreferencesExpanded.toggle()
            }
        } content: {
            VStack(alignment: .leading, spacing: 16) {
                HStack(alignment: .center, spacing: 16) {
                    VStack(alignment: .leading, spacing: 2) {
                        Text(String(localized: "Automatically update"))
                            .font(.system(size: 13.5, weight: .medium))
                            .foregroundStyle(TurnaDesignPalette.inkPrimary)

                        Text(verbatim: autoSubtitle)
                            .font(.system(size: 12.5))
                            .foregroundStyle(TurnaDesignPalette.inkSecondary)
                            .fixedSize(horizontal: false, vertical: true)
                    }

                    Spacer(minLength: 12)

                    Toggle(
                        String(localized: "Automatically update"),
                        isOn: Binding(
                            get: {
                                let _ = autoUpdateRefreshTick
                                return TurnaUpdates.isAutoUpdateEnabled
                            },
                            set: { newValue in
                                TurnaUpdates.isAutoUpdateEnabled = newValue
                                autoUpdateRefreshTick &+= 1
                            }
                        )
                    )
                    .labelsHidden()
                    .toggleStyle(.switch)
                    .controlSize(.small)
                }

                VStack(alignment: .leading, spacing: 8) {
                    HStack(alignment: .center, spacing: 12) {
                        Text(String(localized: "Update channel"))
                            .font(.system(size: 13.5, weight: .medium))
                            .foregroundStyle(TurnaDesignPalette.inkPrimary)

                        Spacer(minLength: 12)

                        UpdateChannelSegmentControl(
                            selection: Binding(
                                get: {
                                    let _ = checker.channel
                                    let _ = channelRefreshTick
                                    return TurnaUpdates.selectedChannel
                                },
                                set: { newChannel in
                                    TurnaUpdates.selectedChannel = newChannel
                                    channelRefreshTick &+= 1
                                }
                            )
                        )
                        .disabled(isUpdaterBusy)
                        .accessibilityLabel(Text(String(localized: "Update channel")))
                    }

                    Text(verbatim: activeChannel.detail(runningVersion: checker.currentVersion))
                        .font(.system(size: 12.5))
                        .foregroundStyle(TurnaDesignPalette.inkSecondary)
                        .fixedSize(horizontal: false, vertical: true)
                }
            }
            .padding(.top, 2)
        }
    }

    // MARK: - Layer 2C: Credits & Licenses Tray

    private var creditsAndLicensesTray: some View {
        ColophonMistDisclosureTray(
            title: String(localized: "Credits & licenses"),
            summary: String(localized: "MITNC-1.0 · Open-source notices"),
            isExpanded: isCreditsExpanded
        ) {
            if let toggleAnimation {
                withAnimation(toggleAnimation) {
                    isCreditsExpanded.toggle()
                }
            } else {
                isCreditsExpanded.toggle()
            }
        } content: {
            VStack(alignment: .leading, spacing: 18) {
                HStack(alignment: .center, spacing: 16) {
                    VStack(alignment: .leading, spacing: 3) {
                        Text(String(localized: "License"))
                            .font(.system(size: 12))
                            .foregroundStyle(TurnaDesignPalette.inkSecondary)
                        Text(verbatim: "MITNC-1.0 License")
                            .font(.system(size: 14, weight: .semibold))
                            .foregroundStyle(TurnaDesignPalette.inkPrimary)
                        Text(String(localized: "Turna is open-source software released under the MITNC-1.0 License."))
                            .font(.system(size: 12.5))
                            .foregroundStyle(TurnaDesignPalette.inkSecondary)
                            .fixedSize(horizontal: false, vertical: true)
                    }

                    Spacer(minLength: 12)

                    TurnaPillButton(
                        String(localized: "about.license.view", defaultValue: "View"),
                        size: .standard,
                        prominence: .secondary
                    ) {
                        isLicensePopoverPresented.toggle()
                    }
                    .colophonAnchoredPopover(isPresented: $isLicensePopoverPresented, arrowEdge: .bottom) {
                        TurnaLicensePopoverView()
                    }
                }

                VStack(alignment: .leading, spacing: 10) {
                    LazyVGrid(columns: Self.creditColumns, alignment: .leading, spacing: 10) {
                        ForEach(Self.creditEntries) { entry in
                            VStack(alignment: .leading, spacing: 2) {
                                Text(verbatim: entry.name)
                                    .font(.system(size: 13, weight: .semibold))
                                    .foregroundStyle(TurnaDesignPalette.inkPrimary)
                                Text(entry.role)
                                    .font(.system(size: 11.5))
                                    .foregroundStyle(TurnaDesignPalette.inkSecondary)
                                    .fixedSize(horizontal: false, vertical: true)
                            }
                            .accessibilityElement(children: .combine)
                        }
                    }

                    Text(String(localized: "Provider names and marks belong to their respective owners."))
                        .font(.system(size: 11.5))
                        .foregroundStyle(TurnaDesignPalette.inkSecondary)
                        .fixedSize(horizontal: false, vertical: true)
                }
            }
            .padding(.top, 2)
        }
    }

    // MARK: - Derived Update & Formatting Helpers

    private var preferredLanguageCode: String {
        if let preferred = Bundle.main.preferredLocalizations.first,
           preferred.lowercased().hasPrefix("zh")
        {
            return "zh-Hans"
        }
        if let first = Locale.preferredLanguages.first,
           first.lowercased().hasPrefix("zh")
        {
            return "zh-Hans"
        }
        return "en"
    }

    private var installedVersionText: String {
        if let version = checker.currentVersion {
            return version.releaseVersionString
        }
        return TurnaUpdates.bundleReleaseVersionString()
    }

    private var installedBuildText: String {
        if let version = checker.currentVersion {
            return String(version.build)
        }
        return Bundle.main.object(forInfoDictionaryKey: "CFBundleVersion") as? String ?? "1"
    }

    private var runningPrereleaseChannel: UpdateChannel? {
        guard let channel = checker.currentVersion?.channel, channel != .stable else {
            return nil
        }
        return channel
    }

    private var readyUpdate: AvailableUpdate? {
        if case .ready(let ready) = updater.phase {
            return ready
        }
        return nil
    }

    private var newerAvailableUpdate: AvailableUpdate? {
        if case .available(let available) = checker.state {
            if let ready = readyUpdate, available.version <= ready.version {
                return nil
            }
            return available
        }
        return nil
    }

    private var activeAvailableUpdate: AvailableUpdate? {
        if let newer = newerAvailableUpdate {
            return newer
        }
        return readyUpdate
    }

    private var isUpdaterBusy: Bool {
        switch updater.phase {
        case .downloading, .verifying, .installing:
            return true
        case .idle, .ready, .failed:
            return false
        }
    }

    private func noticeMatchesInstalledVersion(_ notice: UpdateNotice) -> Bool {
        ReleaseNotesDigest.matchesInstalledVersion(
            notice.version,
            installed: checker.currentVersion,
            fallbackVersionText: installedVersionText
        )
    }

    private var matchingJustUpdatedNotice: UpdateNotice? {
        guard let notice = updater.justUpdated,
              noticeMatchesInstalledVersion(notice)
        else {
            return nil
        }
        return notice
    }

    private var storedInstalledNotes: String? {
        if let stored = updater.installedReleaseNotes,
           noticeMatchesInstalledVersion(stored),
           !stored.notes.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty
        {
            return stored.notes
        }
        if let notice = matchingJustUpdatedNotice,
           !notice.notes.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty
        {
            return notice.notes
        }
        return nil
    }

    private var currentVersionNotes: String {
        ReleaseNotesDigest.resolvedNotes(
            remoteNotes: storedInstalledNotes,
            bundledChangelog: TurnaUpdates.bundledChangelogText(),
            versionText: installedVersionText,
            languageCode: preferredLanguageCode
        ) ?? ""
    }

    private var availableUpdateNotes: String {
        ReleaseNotesDigest.selectedNotes(
            activeAvailableUpdate?.feed.notes,
            languageCode: preferredLanguageCode
        ) ?? ""
    }

    private func availableUpdateStatusText(for update: AvailableUpdate) -> String {
        var parts = [
            String(localized: "Version \(update.version.releaseVersionString) available"),
        ]
        if let publishedDate = Self.parsePublishedDate(update.feed.publishedAt) {
            parts.append(publishedDate.formatted(date: .abbreviated, time: .omitted))
        }
        if update.feed.size > 0 {
            parts.append(ByteCountFormatStyle(style: .file).format(update.feed.size))
        }
        return parts.joined(separator: " · ")
    }

    private func verificationSummary(for update: AvailableUpdate) -> String {
        let isStagedForUpdate: Bool = if case .ready(let ready) = updater.phase {
            ready.version == update.version
        } else {
            false
        }
        let status = isStagedForUpdate
            ? String(localized: "Signature & SHA-256 verified")
            : String(localized: "Signed disk image · Signature & SHA-256 checked on install")
        guard update.feed.size > 0 else { return status }
        let formattedSize = ByteCountFormatStyle(style: .file).format(update.feed.size)
        return "\(status) · \(formattedSize)"
    }

    private func categorySummary(for digest: ReleaseNotesDigest) -> String? {
        guard digest.isStructuredOnly else { return nil }
        var parts: [String] = []
        let newFeatures = digest.count(for: .newFeatures)
        if newFeatures > 0 {
            parts.append(
                newFeatures == 1
                    ? String(localized: "1 new feature")
                    : String(localized: "\(newFeatures) new features")
            )
        }
        let refinements = digest.count(for: .refinements)
        if refinements > 0 {
            parts.append(
                refinements == 1
                    ? String(localized: "1 refinement")
                    : String(localized: "\(refinements) refinements")
            )
        }
        let bugFixes = digest.count(for: .bugFixes)
        if bugFixes > 0 {
            parts.append(
                bugFixes == 1
                    ? String(localized: "1 fix")
                    : String(localized: "\(bugFixes) fixes")
            )
        }
        return parts.isEmpty ? nil : parts.joined(separator: " · ")
    }

    private func checkedRelativeText(for date: Date, relativeTo now: Date) -> String {
        if now.timeIntervalSince(date) < 60 {
            return String(localized: "Checked just now")
        }
        Self.relativeDateFormatter.locale = locale
        let relative = Self.relativeDateFormatter.localizedString(for: min(date, now), relativeTo: now)
        return String(localized: "Checked \(relative)")
    }

    private static func parsePublishedDate(_ raw: String?) -> Date? {
        guard let trimmed = raw?.trimmingCharacters(in: .whitespacesAndNewlines),
              !trimmed.isEmpty
        else {
            return nil
        }
        return isoDateFormatterFractional.date(from: trimmed)
            ?? isoDateFormatterStandard.date(from: trimmed)
    }
}

// MARK: - Supporting Colophon Controls

private struct TurnaSlimProgressBar: View {
    let fraction: Double

    @Environment(\.accessibilityReduceMotion) private var reduceMotion

    var body: some View {
        let clamped = min(max(fraction, 0), 1)
        GeometryReader { proxy in
            let width = proxy.size.width
            ZStack(alignment: .leading) {
                Capsule(style: .continuous)
                    .fill(ColophonPalette.overlay(0.10))
                if clamped > 0 {
                    Capsule(style: .continuous)
                        .fill(TurnaDesignPalette.primaryActionFill)
                        .frame(width: max(3, width * CGFloat(clamped)))
                        .animation(reduceMotion ? nil : .linear(duration: 0.08), value: clamped)
                }
            }
        }
        .frame(height: 3)
        .accessibilityElement(children: .ignore)
        .accessibilityLabel(Text(String(localized: "Updating Turna")))
        .accessibilityValue(Text(verbatim: clamped.formatted(.percent.precision(.fractionLength(0)))))
    }
}

private struct TurnaIndeterminateSlimProgressBar: View {
    @Environment(\.accessibilityReduceMotion) private var reduceMotion

    var body: some View {
        TimelineView(.animation(minimumInterval: 1.0 / 30.0, paused: reduceMotion)) { timeline in
            let phase = reduceMotion
                ? 0.35
                : (timeline.date.timeIntervalSinceReferenceDate.truncatingRemainder(dividingBy: 1.6)) / 1.6
            GeometryReader { proxy in
                let width = proxy.size.width
                let segmentWidth = max(24, width * 0.36)
                let offsetX = reduceMotion
                    ? (width - segmentWidth) * 0.5
                    : -segmentWidth + (width + segmentWidth) * CGFloat(phase)
                ZStack(alignment: .leading) {
                    Capsule(style: .continuous)
                        .fill(ColophonPalette.overlay(0.10))
                    Capsule(style: .continuous)
                        .fill(TurnaDesignPalette.primaryActionFill.opacity(0.85))
                        .frame(width: segmentWidth)
                        .offset(x: offsetX)
                }
                .clipShape(Capsule(style: .continuous))
            }
        }
        .frame(height: 3)
        .accessibilityElement(children: .ignore)
        .accessibilityLabel(Text(String(localized: "Updating Turna")))
    }
}

private struct ColophonActionCapsuleButton: View {
    let title: String
    let prominentBlue: Bool
    var isDisabled: Bool = false
    let action: () -> Void

    @Environment(\.accessibilityReduceMotion) private var reduceMotion
    @State private var isHovering = false

    var body: some View {
        let shape = Capsule(style: .continuous)
        Button(action: action) {
            Text(verbatim: title)
                .font(.system(size: 12.5, weight: .medium))
                .lineLimit(1)
                .fixedSize(horizontal: true, vertical: false)
                .foregroundStyle(
                    prominentBlue
                        ? Color.white
                        : TurnaDesignPalette.inkPrimary.opacity(isHovering && !isDisabled ? 1.0 : 0.90)
                )
                .padding(.horizontal, prominentBlue ? 14 : 13)
                .frame(height: 29)
                .background {
                    if prominentBlue {
                        shape
                            .fill(TurnaDesignPalette.primaryActionFill)
                            .overlay {
                                shape
                                    .fill(isHovering && !isDisabled ? Color.white.opacity(0.10) : .clear)
                                    .animation(reduceMotion ? nil : .easeOut(duration: 0.10), value: isHovering)
                            }
                    } else {
                        shape
                            .fill(
                                isHovering && !isDisabled
                                    ? TurnaDesignPalette.subtlePillHoverFill
                                    : TurnaDesignPalette.subtlePillFill
                            )
                            .overlay {
                                shape.strokeBorder(TurnaDesignPalette.subtlePillBorder, lineWidth: 0.5)
                            }
                    }
                }
                .contentShape(shape)
        }
        .buttonStyle(.plain)
        .disabled(isDisabled)
        .opacity(isDisabled ? 0.45 : 1.0)
        .onHover { hovering in
            guard isHovering != hovering else { return }
            isHovering = hovering
        }
        .pointerStyle(.default)
    }
}

private struct ColophonRecheckIconButton: View {
    let isChecking: Bool
    var isDisabled: Bool = false
    let action: () -> Void

    @Environment(\.accessibilityReduceMotion) private var reduceMotion
    @State private var isHovering = false

    var body: some View {
        Button(action: action) {
            Group {
                if isChecking {
                    ProgressView()
                        .controlSize(.small)
                        .scaleEffect(0.72)
                } else {
                    Image(systemName: "arrow.clockwise")
                        .font(.system(size: 12, weight: .medium))
                        .foregroundStyle(TurnaDesignPalette.inkPrimary.opacity(isHovering && !isDisabled ? 0.96 : 0.72))
                }
            }
            .frame(width: 29, height: 29)
            .background {
                Circle()
                    .fill(
                        isHovering && !isDisabled
                            ? TurnaDesignPalette.subtlePillHoverFill
                            : TurnaDesignPalette.subtlePillFill
                    )
                    .overlay {
                        Circle().strokeBorder(TurnaDesignPalette.subtlePillBorder, lineWidth: 0.5)
                    }
            }
            .contentShape(Circle())
            .animation(reduceMotion ? nil : .easeOut(duration: 0.10), value: isHovering)
        }
        .buttonStyle(.plain)
        .disabled(isChecking || isDisabled)
        .opacity(isChecking || isDisabled ? 0.45 : 1.0)
        .onHover { hovering in
            guard isHovering != hovering else { return }
            isHovering = hovering
        }
        .pointerStyle(.default)
        .help(Text(verbatim: isChecking ? String(localized: "Checking…") : String(localized: "Check for updates")))
        .accessibilityLabel(Text(verbatim: isChecking ? String(localized: "Checking…") : String(localized: "Check for updates")))
    }
}

private struct TurnaLicensePopoverView: View {
    private let licenseText: String

    init() {
        if let url = Bundle.main.url(forResource: "LICENSE", withExtension: nil),
           let loaded = try? String(contentsOf: url, encoding: .utf8),
           !loaded.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty
        {
            self.licenseText = loaded
        } else {
            self.licenseText = String(localized: "The LICENSE file is missing from this copy of the app.")
        }
    }

    var body: some View {
        ScrollView {
            VStack(alignment: .leading, spacing: 10) {
                Text(verbatim: "Turna — MITNC-1.0 License")
                    .font(.system(size: 13.5, weight: .semibold))
                    .foregroundStyle(TurnaDesignPalette.inkPrimary)

                Text(verbatim: licenseText)
                    .font(.system(size: 12, design: .monospaced))
                    .foregroundStyle(TurnaDesignPalette.inkSecondary)
                    .lineSpacing(3)
                    .textSelection(.enabled)
                    .fixedSize(horizontal: false, vertical: true)
                    .frame(maxWidth: .infinity, alignment: .leading)
            }
            .padding(18)
            .frame(maxWidth: .infinity, alignment: .leading)
        }
        .frame(width: 460, height: 360)
    }
}
