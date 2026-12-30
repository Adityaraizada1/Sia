import Cocoa
import SwiftUI

/// Borderless, non-activating floating NSPanel anchored smoothly at top-center (below the MacBook notch).
/// Uses monotonic visibility generation tokens to prevent stale hide-completion race conditions,
/// while SwiftUI drives buttery 60–120fps spring scale/glide/blur appear & disappear transitions.
final class FloatingHUDPanel: NSPanel {
    private var visibilityGeneration: Int = 0
    private var lastWidth: CGFloat = 540
    private var lastHeight: CGFloat = 152
    private weak var anchoredScreen: NSScreen?
    private var userDraggedFrame: Bool = false

    init(rootView: AnyView) {
        super.init(
            contentRect: NSRect(x: 0, y: 0, width: 540, height: 152),
            styleMask: [.nonactivatingPanel, .borderless, .fullSizeContentView],
            backing: .buffered,
            defer: false
        )

        self.isFloatingPanel = true
        self.level = .statusBar
        self.collectionBehavior = [.canJoinAllSpaces, .fullScreenAuxiliary, .stationary, .ignoresCycle]
        self.isOpaque = false
        self.backgroundColor = .clear
        self.hasShadow = false
        self.hidesOnDeactivate = false
        self.isMovableByWindowBackground = true
        self.animationBehavior = .none

        let hosting = NSHostingView(rootView: rootView)
        hosting.wantsLayer = true
        hosting.layer?.backgroundColor = NSColor.clear.cgColor
        hosting.layer?.isOpaque = false
        hosting.translatesAutoresizingMaskIntoConstraints = false
        self.contentView = hosting
    }

    override var canBecomeKey: Bool { true }
    override var canBecomeMain: Bool { false }

    override func mouseDragged(with event: NSEvent) {
        super.mouseDragged(with: event)
        userDraggedFrame = true
    }

    /// Enables temporary click-through so NOCA-style GUI automation clicks never hit Sia's own HUD.
    func setClickThrough(_ enabled: Bool) {
        ignoresMouseEvents = enabled
    }

    private func topCenterRect(width: CGFloat, height: CGFloat, screen overrideScreen: NSScreen? = nil) -> NSRect? {
        let activeScreen: NSScreen?
        if let overrideScreen, NSScreen.screens.contains(overrideScreen) {
            activeScreen = overrideScreen
        } else {
            let mouseLocation = NSEvent.mouseLocation
            activeScreen = NSScreen.screens.first(where: { NSMouseInRect(mouseLocation, $0.frame, false) }) ?? NSScreen.main ?? NSScreen.screens.first
        }
        guard let screen = activeScreen else { return nil }

        let visibleFrame = screen.visibleFrame
        let x = visibleFrame.midX - (width / 2.0)
        // 26pt transparent top margin inside SwiftUI keeps soft glow & drop-in glide unclipped right below menu bar
        let y = visibleFrame.maxY - height + 18.0
        return NSRect(x: round(x), y: round(y), width: width, height: height)
    }

    /// Smoothly positions the panel on-screen immediately so SwiftUI can perform its spring entrance.
    func prepareAndShow(width: CGFloat, height: CGFloat) {
        visibilityGeneration &+= 1
        lastWidth = width
        lastHeight = height
        userDraggedFrame = false

        let mouseLocation = NSEvent.mouseLocation
        let screen = NSScreen.screens.first(where: { NSMouseInRect(mouseLocation, $0.frame, false) }) ?? NSScreen.main ?? NSScreen.screens.first
        anchoredScreen = screen

        guard let finalFrame = topCenterRect(width: width, height: height, screen: screen) else { return }
        setFrame(finalFrame, display: true)
        alphaValue = 1.0
        orderFrontRegardless()
    }

    /// Updates panel dimensions cleanly while keeping the top edge anchored rock-steady on the initial screen.
    func resizeTopCenter(width: CGFloat, height: CGFloat, animated: Bool = true) {
        visibilityGeneration &+= 1
        guard abs(width - lastWidth) > 2 || abs(height - lastHeight) > 2 else {
            orderFrontRegardless()
            return
        }
        lastWidth = width
        lastHeight = height

        let targetFrame: NSRect
        if userDraggedFrame {
            // Keep top-center of user's dragged position steady instead of snapping back
            let newX = round(frame.midX - width / 2.0)
            let newY = round(frame.maxY - height)
            targetFrame = NSRect(x: newX, y: newY, width: width, height: height)
        } else if let computed = topCenterRect(width: width, height: height, screen: anchoredScreen) {
            targetFrame = computed
        } else {
            return
        }

        if animated && isVisible {
            NSAnimationContext.runAnimationGroup { ctx in
                ctx.duration = 0.28
                ctx.timingFunction = CAMediaTimingFunction(controlPoints: 0.22, 1.0, 0.36, 1.0)
                self.animator().setFrame(targetFrame, display: true)
            }
        } else {
            self.setFrame(targetFrame, display: true)
        }
        orderFrontRegardless()
    }

    /// Orders the window out after SwiftUI's smooth exit animation completes — safe against rapid re-summon!
    func scheduleOrderOut(after delay: TimeInterval, completion: (() -> Void)? = nil) {
        visibilityGeneration &+= 1
        let expectedGen = visibilityGeneration

        DispatchQueue.main.asyncAfter(deadline: .now() + delay) { [weak self] in
            guard let self, self.visibilityGeneration == expectedGen else { return }
            self.orderOut(nil)
            completion?()
        }
    }
}
