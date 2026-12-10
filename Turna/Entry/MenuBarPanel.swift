import AppKit
import Foundation
import QuartzCore

/// Prewarmed `472pt`, borderless, non-activating frosted glass panel for Turna's `<16ms` menu bar popover.
///
/// Transient dismiss monitors are installed strictly while visible and removed immediately upon
/// dismissal so idle residency maintains zero lingering global event taps or observers.
@MainActor
final class MenuBarPanel: NSPanel {
    static let panelWidth: CGFloat = 472
    static let cornerRadius: CGFloat = 16
    static let initialHeight: CGFloat = 268
    static let minHeight: CGFloat = 220

    let glassContainerView: GlassPanelContainerView

    var onDidDismiss: (() -> Void)?

    private weak var anchorStatusButton: NSStatusBarButton?
    private var hasPresentedOnce = false
    private var globalMouseMonitor: Any?
    private var localMouseMonitor: Any?
    private var localKeyMonitor: Any?
    private var workspaceActivationObserver: NSObjectProtocol?
    private var screenParametersObserver: NSObjectProtocol?

    init(initialHeight: CGFloat = MenuBarPanel.initialHeight) {
        let clampedInitialHeight = max(Self.minHeight, initialHeight)
        let contentRect = NSRect(x: 0, y: 0, width: Self.panelWidth, height: clampedInitialHeight)
        let container = GlassPanelContainerView(frame: contentRect, cornerRadius: Self.cornerRadius)
        self.glassContainerView = container

        super.init(
            contentRect: contentRect,
            styleMask: [.borderless, .nonactivatingPanel],
            backing: .buffered,
            defer: false
        )

        isFloatingPanel = true
        level = .statusBar
        isOpaque = false
        backgroundColor = .clear
        hasShadow = true
        isReleasedWhenClosed = false
        hidesOnDeactivate = false
        isMovable = false
        isMovableByWindowBackground = false
        animationBehavior = .none
        collectionBehavior = [.canJoinAllSpaces, .fullScreenAuxiliary, .transient, .ignoresCycle]

        container.autoresizingMask = [.width, .height]
        contentView = container
    }

    override var canBecomeKey: Bool {
        true
    }

    override var canBecomeMain: Bool {
        false
    }

    override func cancelOperation(_ sender: Any?) {
        dismissPanel()
    }

    /// Presents the prewarmed panel at `origin` without activating the application, preserving
    /// the frontmost editor's focus while allowing `Esc` dismissal.
    func presentPanel(
        anchoredTo statusButton: NSStatusBarButton?,
        at origin: NSPoint,
        height: CGFloat
    ) {
        anchorStatusButton = statusButton

        let targetFrame = NSRect(
            x: origin.x.rounded(.toNearestOrAwayFromZero),
            y: origin.y.rounded(.toNearestOrAwayFromZero),
            width: Self.panelWidth,
            height: max(Self.minHeight, height).rounded(.up)
        )
        let currentFrame = frame
        let sizeChanged = abs(currentFrame.width - targetFrame.width) > 0.5
            || abs(currentFrame.height - targetFrame.height) > 0.5
        let originChanged = abs(currentFrame.minX - targetFrame.minX) > 0.5
            || abs(currentFrame.minY - targetFrame.minY) > 0.5

        if sizeChanged || originChanged {
            setFrame(targetFrame, display: false, animate: false)
        }
        if sizeChanged || !hasPresentedOnce {
            glassContainerView.layoutSubtreeIfNeeded()
            invalidateShadow()
            hasPresentedOnce = true
        }

        installTransientDismissListeners()
        orderFrontRegardless()
        makeKey()
    }

    /// Updates panel height while keeping the top edge pinned below the menu bar and clamped
    /// inside the current screen's visible bounds.
    func updateHeightKeepingTopEdge(_ newHeight: CGFloat) {
        let roundedHeight = max(Self.minHeight, newHeight.rounded(.up))
        let currentFrame = frame
        let topY = currentFrame.maxY

        let visibleFrame = (screen ?? NSScreen.main ?? NSScreen.screens.first)?.visibleFrame
        let clampedHeight: CGFloat
        let newOriginY: CGFloat
        if let visibleFrame {
            let maxAvailableHeight = max(Self.minHeight, (topY - visibleFrame.minY - 8).rounded(.down))
            clampedHeight = min(roundedHeight, maxAvailableHeight)
            newOriginY = max(visibleFrame.minY + 8, topY - clampedHeight)
        } else {
            clampedHeight = roundedHeight
            newOriginY = topY - clampedHeight
        }

        guard abs(currentFrame.height - clampedHeight) > 0.5 || abs(currentFrame.minY - newOriginY) > 0.5 else {
            return
        }

        let updatedFrame = NSRect(
            x: currentFrame.minX,
            y: newOriginY.rounded(.toNearestOrAwayFromZero),
            width: Self.panelWidth,
            height: clampedHeight
        )
        setFrame(updatedFrame, display: true, animate: false)
        glassContainerView.layoutSubtreeIfNeeded()
        invalidateShadow()
    }

    /// Dismisses the panel without deallocating it and unregisters every transient listener.
    func dismissPanel() {
        removeTransientDismissListeners()
        anchorStatusButton = nil

        guard isVisible else { return }
        orderOut(nil)
        onDidDismiss?()
    }

    /// Explicit teardown invoked when the menu bar controller shuts down.
    func teardown() {
        dismissPanel()
        onDidDismiss = nil
    }

    // MARK: - Transient Auto-Dismiss Listeners

    private func installTransientDismissListeners() {
        removeTransientDismissListeners()

        globalMouseMonitor = NSEvent.addGlobalMonitorForEvents(
            matching: [.leftMouseDown, .rightMouseDown]
        ) { [weak self] event in
            let targetWindowNumber = event.windowNumber
            let screenPoint = NSEvent.mouseLocation
            Task { @MainActor [weak self] in
                self?.handleExternalClick(at: screenPoint, windowNumber: targetWindowNumber)
            }
        }

        localMouseMonitor = NSEvent.addLocalMonitorForEvents(
            matching: [.leftMouseDown, .rightMouseDown]
        ) { [weak self] event in
            let targetWindowNumber = event.windowNumber
            let screenPoint = NSEvent.mouseLocation
            MainActor.assumeIsolated {
                guard let self, self.isVisible else { return }
                if targetWindowNumber == self.windowNumber {
                    return
                }
                if self.isAnchorStatusItemClick(windowNumber: targetWindowNumber, screenPoint: screenPoint) {
                    return
                }
                self.dismissPanel()
            }
            return event
        }

        localKeyMonitor = NSEvent.addLocalMonitorForEvents(matching: .keyDown) { [weak self] event in
            guard event.keyCode == 53 else { return event } // Escape
            let didDismiss: Bool = MainActor.assumeIsolated {
                guard let self, self.isVisible else { return false }
                self.dismissPanel()
                return true
            }
            return didDismiss ? nil : event
        }

        workspaceActivationObserver = NSWorkspace.shared.notificationCenter.addObserver(
            forName: NSWorkspace.didActivateApplicationNotification,
            object: nil,
            queue: .main
        ) { [weak self] notification in
            if let activatedApp = notification.userInfo?[NSWorkspace.applicationUserInfoKey] as? NSRunningApplication {
                if activatedApp == NSRunningApplication.current {
                    return
                }
                if let appBundleID = activatedApp.bundleIdentifier,
                   let mainBundleID = Bundle.main.bundleIdentifier,
                   appBundleID == mainBundleID
                {
                    return
                }
            }
            Task { @MainActor [weak self] in
                self?.dismissPanel()
            }
        }

        screenParametersObserver = NotificationCenter.default.addObserver(
            forName: NSApplication.didChangeScreenParametersNotification,
            object: nil,
            queue: .main
        ) { [weak self] _ in
            Task { @MainActor [weak self] in
                self?.dismissPanel()
            }
        }
    }

    private func removeTransientDismissListeners() {
        if let globalMouseMonitor {
            NSEvent.removeMonitor(globalMouseMonitor)
            self.globalMouseMonitor = nil
        }
        if let localMouseMonitor {
            NSEvent.removeMonitor(localMouseMonitor)
            self.localMouseMonitor = nil
        }
        if let localKeyMonitor {
            NSEvent.removeMonitor(localKeyMonitor)
            self.localKeyMonitor = nil
        }
        if let workspaceActivationObserver {
            NSWorkspace.shared.notificationCenter.removeObserver(workspaceActivationObserver)
            self.workspaceActivationObserver = nil
        }
        if let screenParametersObserver {
            NotificationCenter.default.removeObserver(screenParametersObserver)
            self.screenParametersObserver = nil
        }
    }

    private func handleExternalClick(at screenPoint: NSPoint, windowNumber: Int) {
        guard isVisible else { return }
        if (self.windowNumber > 0 && windowNumber == self.windowNumber)
            || frame.contains(screenPoint)
            || isAnchorStatusItemClick(windowNumber: windowNumber, screenPoint: screenPoint)
        {
            return
        }
        dismissPanel()
    }

    private func isAnchorStatusItemClick(windowNumber: Int, screenPoint: NSPoint) -> Bool {
        if let anchorWindowNumber = anchorStatusButton?.window?.windowNumber,
           anchorWindowNumber > 0,
           windowNumber == anchorWindowNumber
        {
            return true
        }
        return isPointInsideAnchorButton(screenPoint)
    }

    private func isPointInsideAnchorButton(_ screenPoint: NSPoint) -> Bool {
        guard let button = anchorStatusButton, let buttonWindow = button.window else {
            return false
        }
        let rectInWindow = button.convert(button.bounds, to: nil)
        let rectOnScreen = buttonWindow.convertToScreen(rectInWindow)
        return rectOnScreen.insetBy(dx: -2, dy: -2).contains(screenPoint)
    }
}

// MARK: - Frosted Glass Root Container

@MainActor
final class GlassPanelContainerView: NSVisualEffectView {
    private static var cornerMaskCache: [Int: NSImage] = [:]
    private let cornerRadiusValue: CGFloat
    private var lastAppliedIsDark: Bool?

    init(frame frameRect: NSRect, cornerRadius: CGFloat) {
        self.cornerRadiusValue = cornerRadius
        super.init(frame: frameRect)
        material = .popover
        blendingMode = .behindWindow
        state = .active
        maskImage = Self.makeCornerMaskImage(cornerRadius: cornerRadius)
        wantsLayer = true
        applyAppearanceStyling()
    }

    @available(*, unavailable)
    required init?(coder: NSCoder) {
        fatalError("init(coder:) has not been implemented")
    }

    override func viewDidChangeEffectiveAppearance() {
        super.viewDidChangeEffectiveAppearance()
        applyAppearanceStyling()
    }

    private func applyAppearanceStyling() {
        let isDark = effectiveAppearance.bestMatch(from: [.darkAqua, .aqua]) == .darkAqua
        guard lastAppliedIsDark != isDark else { return }
        lastAppliedIsDark = isDark
        effectiveAppearance.performAsCurrentDrawingAppearance {
            guard let layer else { return }
            layer.cornerRadius = cornerRadiusValue
            layer.cornerCurve = .continuous
            layer.masksToBounds = true
            layer.borderWidth = 0.5
            let borderColor = isDark
                ? NSColor(srgbRed: 1.0, green: 1.0, blue: 1.0, alpha: 0.14)
                : NSColor(srgbRed: 15.0 / 255.0, green: 23.0 / 255.0, blue: 36.0 / 255.0, alpha: 0.13)
            layer.borderColor = borderColor.cgColor
        }
    }

    /// Stretchable 9-slice continuous-corner mask image rendered with Core Animation's own
    /// `.continuous` curve so WindowServer clips both the behind-window frosted backdrop and
    /// drop shadow to match the `0.5pt` hairline border identically.
    private static func makeCornerMaskImage(cornerRadius: CGFloat) -> NSImage {
        let cacheKey = Int((cornerRadius * 10.0).rounded())
        if let cached = cornerMaskCache[cacheKey] {
            return cached
        }
        let cap = ceil(cornerRadius * CALayer.cornerCurveExpansionFactor(.continuous)) + 1.0
        let edge = (cap * 2.0) + 2.0
        let size = NSSize(width: edge, height: edge)
        let image = NSImage(size: size, flipped: false) { rect in
            guard let context = NSGraphicsContext.current?.cgContext else {
                return false
            }
            context.clear(rect)
            context.saveGState()
            context.translateBy(x: rect.minX, y: rect.minY)
            let maskLayer = CALayer()
            maskLayer.frame = CGRect(origin: .zero, size: rect.size)
            maskLayer.backgroundColor = NSColor.black.cgColor
            maskLayer.cornerRadius = cornerRadius
            maskLayer.cornerCurve = .continuous
            maskLayer.render(in: context)
            context.restoreGState()
            return true
        }
        image.capInsets = NSEdgeInsets(top: cap, left: cap, bottom: cap, right: cap)
        image.resizingMode = .stretch
        image.isTemplate = false
        cornerMaskCache[cacheKey] = image
        return image
    }
}
