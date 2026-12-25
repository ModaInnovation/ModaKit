import AppKit
import SwiftUI
import os

internal final class GlobalMouseMonitorBox: @unchecked Sendable {
    private let monitor: Any
    private let remover: @Sendable (Any) -> Void
    private let removed = OSAllocatedUnfairLock(initialState: false)

    init(_ monitor: Any, remover: @escaping @Sendable (Any) -> Void = { NSEvent.removeMonitor($0) }) {
        self.monitor = monitor
        self.remover = remover
    }

    func remove() {
        let shouldRemove = removed.withLock { alreadyRemoved -> Bool in
            if alreadyRemoved { return false }
            alreadyRemoved = true
            return true
        }
        guard shouldRemove else { return }
        if Thread.isMainThread {
            remover(monitor)
        } else {
            DispatchQueue.main.async { [box = self] in
                box.remover(box.monitor)
            }
        }
    }
}

public enum ModaFloatingPanelStyle: Equatable, Sendable {
    case adaptive(material: NSVisualEffectView.Material = .popover)
    case darkHUD(material: NSVisualEffectView.Material = .hudWindow)

    public var material: NSVisualEffectView.Material {
        switch self {
        case .adaptive(let material), .darkHUD(let material):
            return material
        }
    }

    public var isDarkHUD: Bool {
        if case .darkHUD = self { return true }
        return false
    }
}

public enum ModaPanelPlacement {
    public static func clamp(
        _ origin: CGPoint,
        size: CGSize,
        in visibleFrame: CGRect,
        padding: CGFloat = 8
    ) -> CGRect {
        let padded = visibleFrame.insetBy(dx: padding, dy: padding)
        let bounds = (padded.width > 0 && padded.height > 0) ? padded : visibleFrame

        let clampedX: CGFloat
        if size.width >= bounds.width {
            clampedX = bounds.midX - size.width / 2
        } else {
            clampedX = min(max(origin.x, bounds.minX), bounds.maxX - size.width)
        }

        let clampedY: CGFloat
        if size.height >= bounds.height {
            clampedY = bounds.midY - size.height / 2
        } else {
            clampedY = min(max(origin.y, bounds.minY), bounds.maxY - size.height)
        }

        return CGRect(origin: CGPoint(x: clampedX, y: clampedY), size: size)
    }

    public static func centeredFrame(
        size: CGSize,
        in visibleFrame: CGRect,
        verticalOffset: CGFloat = 0,
        padding: CGFloat = 8
    ) -> CGRect {
        let origin = CGPoint(
            x: visibleFrame.midX - size.width / 2,
            y: visibleFrame.midY - size.height / 2 + verticalOffset
        )
        return clamp(origin, size: size, in: visibleFrame, padding: padding)
    }

    public static func anchoredFrame(
        size: CGSize,
        anchor: CGRect,
        preferredEdge: NSRectEdge = .minY,
        spacing: CGFloat = 8,
        in visibleFrame: CGRect,
        padding: CGFloat = 8
    ) -> CGRect {
        let minY = visibleFrame.minY + padding
        let maxY = visibleFrame.maxY - padding
        let minX = visibleFrame.minX + padding
        let maxX = visibleFrame.maxX - padding

        var origin: CGPoint
        switch preferredEdge {
        case .minY:
            let belowY = anchor.minY - spacing - size.height
            let aboveY = anchor.maxY + spacing
            let y = (belowY < minY && aboveY + size.height <= maxY) ? aboveY : belowY
            origin = CGPoint(x: anchor.midX - size.width / 2, y: y)
        case .maxY:
            let aboveY = anchor.maxY + spacing
            let belowY = anchor.minY - spacing - size.height
            let y = (aboveY + size.height > maxY && belowY >= minY) ? belowY : aboveY
            origin = CGPoint(x: anchor.midX - size.width / 2, y: y)
        case .minX:
            let leftX = anchor.minX - spacing - size.width
            let rightX = anchor.maxX + spacing
            let x = (leftX < minX && rightX + size.width <= maxX) ? rightX : leftX
            origin = CGPoint(x: x, y: anchor.midY - size.height / 2)
        case .maxX:
            let rightX = anchor.maxX + spacing
            let leftX = anchor.minX - spacing - size.width
            let x = (rightX + size.width > maxX && leftX >= minX) ? leftX : rightX
            origin = CGPoint(x: x, y: anchor.midY - size.height / 2)
        @unknown default:
            origin = CGPoint(x: anchor.midX - size.width / 2, y: anchor.minY - spacing - size.height)
        }

        return clamp(origin, size: size, in: visibleFrame, padding: padding)
    }

    public static func cursorFrame(
        size: CGSize,
        cursor: CGPoint,
        offset: CGPoint = CGPoint(x: 12, y: -12),
        in visibleFrame: CGRect,
        padding: CGFloat = 8
    ) -> CGRect {
        let minX = visibleFrame.minX + padding
        let maxX = visibleFrame.maxX - padding
        let minY = visibleFrame.minY + padding
        let maxY = visibleFrame.maxY - padding

        var x = cursor.x + offset.x
        if x + size.width > maxX {
            let flippedX = cursor.x - abs(offset.x) - size.width
            if flippedX >= minX {
                x = flippedX
            }
        }

        var y = cursor.y + offset.y - size.height
        if y < minY {
            let flippedY = cursor.y + abs(offset.y)
            if flippedY + size.height <= maxY {
                y = flippedY
            }
        }

        return clamp(CGPoint(x: x, y: y), size: size, in: visibleFrame, padding: padding)
    }
}

@MainActor
open class ModaFloatingPanel: NSPanel {
    public var allowsKeyFocus: Bool = true
    public var dismissOnResignKey: Bool = true
    public var dismissOnOutsideClick: Bool = true {
        didSet {
            if dismissOnOutsideClick, isVisible, globalMouseMonitor == nil {
                startOutsideClickMonitorIfNeeded()
            }
        }
    }
    public var onDismiss: (() -> Void)?
    public let cornerRadius: CGFloat
    public let panelStyle: ModaFloatingPanelStyle

    nonisolated(unsafe) private var globalMouseMonitor: GlobalMouseMonitorBox?
    private var isDismissing = false

    public init<Content: View>(
        contentSize: CGSize,
        cornerRadius: CGFloat = ModaRadius.panel,
        style: ModaFloatingPanelStyle = .adaptive(),
        allowsKeyFocus: Bool = true,
        dismissOnResignKey: Bool = true,
        dismissOnOutsideClick: Bool = true,
        @ViewBuilder content: () -> Content
    ) {
        self.cornerRadius = cornerRadius
        self.panelStyle = style
        self.allowsKeyFocus = allowsKeyFocus
        self.dismissOnResignKey = dismissOnResignKey
        self.dismissOnOutsideClick = dismissOnOutsideClick

        super.init(
            contentRect: CGRect(origin: .zero, size: contentSize),
            styleMask: [.nonactivatingPanel, .borderless, .fullSizeContentView],
            backing: .buffered,
            defer: false
        )

        isOpaque = false
        backgroundColor = .clear
        hasShadow = true
        isFloatingPanel = true
        hidesOnDeactivate = false
        isReleasedWhenClosed = false
        level = .floating
        collectionBehavior = [.canJoinAllSpaces, .fullScreenAuxiliary, .transient]

        if style.isDarkHUD {
            appearance = NSAppearance(named: .darkAqua)
        }

        let wrappedContent = ModaFloatingPanelBackdrop(
            cornerRadius: cornerRadius,
            style: style,
            content: content()
        )
        let hostingView = NSHostingView(rootView: wrappedContent)
        hostingView.safeAreaRegions = []
        hostingView.sizingOptions = []
        hostingView.frame = CGRect(origin: .zero, size: contentSize)
        contentView = hostingView
    }

    deinit {
        if let monitor = globalMouseMonitor {
            globalMouseMonitor = nil
            monitor.remove()
        }
    }

    override open var canBecomeKey: Bool {
        allowsKeyFocus
    }

    override open var canBecomeMain: Bool {
        false
    }

    internal var hasOutsideClickMonitor: Bool {
        globalMouseMonitor != nil
    }

    internal func shouldDismissOnResignKey(currentKeyWindow: NSWindow?) -> Bool {
        guard dismissOnResignKey, isVisible else { return false }
        if let currentKeyWindow {
            if currentKeyWindow === attachedSheet {
                return false
            }
            if let childWindows, childWindows.contains(where: { $0 === currentKeyWindow }) {
                return false
            }
        }
        return true
    }

    override open func resignKey() {
        super.resignKey()
        if shouldDismissOnResignKey(currentKeyWindow: NSApp?.keyWindow) {
            dismiss()
        }
    }

    override open func orderOut(_ sender: Any?) {
        stopOutsideClickMonitor()
        super.orderOut(sender)
    }

    override open func close() {
        stopOutsideClickMonitor()
        super.close()
    }

    public func show(makeKey: Bool = true) {
        isDismissing = false
        if makeKey && allowsKeyFocus {
            makeKeyAndOrderFront(nil)
        } else {
            orderFrontRegardless()
        }
        startOutsideClickMonitorIfNeeded()
    }

    public func dismiss() {
        guard !isDismissing else { return }
        isDismissing = true
        stopOutsideClickMonitor()
        orderOut(nil)
        onDismiss?()
        isDismissing = false
    }

    public static func activeScreen(for point: CGPoint? = nil) -> NSScreen? {
        let target = point ?? NSEvent.mouseLocation
        if let match = NSScreen.screens.first(where: { $0.frame.contains(target) }) {
            return match
        }
        return NSScreen.main ?? NSScreen.screens.first
    }

    public func positionCentered(on screen: NSScreen? = nil, verticalOffset: CGFloat = 0, padding: CGFloat = 8) {
        guard let target = screen ?? Self.activeScreen() else { return }
        let next = ModaPanelPlacement.centeredFrame(
            size: frame.size,
            in: target.visibleFrame,
            verticalOffset: verticalOffset,
            padding: padding
        )
        setFrame(next, display: true)
    }

    public func position(
        anchoredTo anchor: CGRect,
        preferredEdge: NSRectEdge = .minY,
        spacing: CGFloat = 8,
        on screen: NSScreen? = nil,
        padding: CGFloat = 8
    ) {
        let centerPoint = CGPoint(x: anchor.midX, y: anchor.midY)
        guard let target = screen ?? Self.activeScreen(for: centerPoint) else { return }
        let next = ModaPanelPlacement.anchoredFrame(
            size: frame.size,
            anchor: anchor,
            preferredEdge: preferredEdge,
            spacing: spacing,
            in: target.visibleFrame,
            padding: padding
        )
        setFrame(next, display: true)
    }

    public func position(
        near cursor: CGPoint = NSEvent.mouseLocation,
        offset: CGPoint = CGPoint(x: 12, y: -12),
        on screen: NSScreen? = nil,
        padding: CGFloat = 8
    ) {
        guard let target = screen ?? Self.activeScreen(for: cursor) else { return }
        let next = ModaPanelPlacement.cursorFrame(
            size: frame.size,
            cursor: cursor,
            offset: offset,
            in: target.visibleFrame,
            padding: padding
        )
        setFrame(next, display: true)
    }

    internal func shouldDismissOnOutsideClick(at location: CGPoint) -> Bool {
        guard dismissOnOutsideClick, isVisible else { return false }
        return !frame.contains(location)
    }

    internal func handleOutsideClick(at location: CGPoint) {
        if shouldDismissOnOutsideClick(at: location) {
            dismiss()
        }
    }

    private func startOutsideClickMonitorIfNeeded() {
        stopOutsideClickMonitor()
        guard dismissOnOutsideClick else { return }
        let monitor = NSEvent.addGlobalMonitorForEvents(
            matching: [.leftMouseDown, .rightMouseDown, .otherMouseDown],
            handler: { [weak self] _ in
                let clickLocation = NSEvent.mouseLocation
                Task { @MainActor [weak self] in
                    self?.handleOutsideClick(at: clickLocation)
                }
            }
        )
        guard let monitor else { return }
        globalMouseMonitor = GlobalMouseMonitorBox(monitor)
    }

    private func stopOutsideClickMonitor() {
        if let monitor = globalMouseMonitor {
            globalMouseMonitor = nil
            monitor.remove()
        }
    }
}

private struct ModaFloatingPanelBackdrop<Content: View>: View {
    let cornerRadius: CGFloat
    let style: ModaFloatingPanelStyle
    let content: Content

    var body: some View {
        let shape = RoundedRectangle(cornerRadius: cornerRadius, style: .continuous)
        ZStack {
            ModaVisualEffectView(
                material: style.material,
                blendingMode: .behindWindow,
                state: .active,
                cornerRadius: cornerRadius
            )
            content
        }
        .clipShape(shape)
        .overlay {
            if style.isDarkHUD {
                shape
                    .strokeBorder(Color.white.opacity(0.18), lineWidth: 1)
                    .overlay(shape.strokeBorder(Color.black.opacity(0.45), lineWidth: 0.5))
            } else {
                shape.strokeBorder(ModaTheme.separator, lineWidth: 0.75)
            }
        }
    }
}
