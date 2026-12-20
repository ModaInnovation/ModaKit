import AppKit
import SwiftUI

public typealias ModaHUDView = ModaToastView
public typealias ModaToast = ModaHUD

public struct ModaToastView: View {
    public let symbol: String?
    public let message: String
    public let tone: ModaBannerTone
    public let actionTitle: String?
    public let onAction: (() -> Void)?

    public init(
        symbol: String? = nil,
        message: String,
        tone: ModaBannerTone = .info,
        actionTitle: String? = nil,
        onAction: (() -> Void)? = nil
    ) {
        self.symbol = symbol
        self.message = message
        self.tone = tone
        self.actionTitle = actionTitle
        self.onAction = onAction
    }

    public var body: some View {
        HStack(spacing: ModaSpacing.sm) {
            if let resolvedSymbol = symbol ?? tone.defaultSymbol {
                Image(systemName: resolvedSymbol)
                    .font(.system(size: 14, weight: .semibold))
                    .foregroundStyle(tone.accentColor)
                    .accessibilityHidden(true)
            }

            Text(message)
                .font(.system(size: 13, weight: .medium))
                .foregroundStyle(ModaTheme.textPrimary)
                .lineLimit(2)

            if let actionTitle, !actionTitle.isEmpty, let onAction {
                Button(actionTitle, action: onAction)
                    .buttonStyle(ActionStyle(size: .small))
            }
        }
        .padding(.horizontal, 14)
        .padding(.vertical, 10)
        .fixedSize(horizontal: true, vertical: true)
        .accessibilityElement(children: .combine)
    }
}

@MainActor
public final class ModaHUD {
    public static let shared = ModaHUD()

    private var panel: ModaFloatingPanel?
    private var dismissTask: Task<Void, Never>?

    public init() {}

    public func show(
        symbol: String? = nil,
        message: String,
        tone: ModaBannerTone = .info,
        actionTitle: String? = nil,
        action: (() -> Void)? = nil,
        duration: TimeInterval = 2.2,
        style: ModaFloatingPanelStyle = .adaptive(material: .hudWindow),
        on screen: NSScreen? = nil
    ) {
        dismissTask?.cancel()
        panel?.dismiss()

        let hasAction = actionTitle != nil && action != nil
        let view = ModaToastView(
            symbol: symbol,
            message: message,
            tone: tone,
            actionTitle: actionTitle,
            onAction: hasAction ? { [weak self] in
                action?()
                self?.dismiss()
            } : nil
        )

        let probe = NSHostingView(rootView: view)
        let fitting = probe.fittingSize
        let panelSize = CGSize(
            width: min(max(fitting.width, 140), 460),
            height: max(fitting.height, 40)
        )

        let hudPanel = ModaFloatingPanel(
            contentSize: panelSize,
            cornerRadius: ModaRadius.panel,
            style: style,
            allowsKeyFocus: false,
            dismissOnResignKey: false,
            dismissOnOutsideClick: false
        ) {
            view
        }
        hudPanel.level = .statusBar
        hudPanel.ignoresMouseEvents = !hasAction

        let targetScreen = screen ?? ModaFloatingPanel.activeScreen()
        if let visibleFrame = targetScreen?.visibleFrame {
            let bottomOffset = -visibleFrame.height * 0.32
            let frame = ModaPanelPlacement.centeredFrame(
                size: panelSize,
                in: visibleFrame,
                verticalOffset: bottomOffset,
                padding: 20
            )
            hudPanel.setFrame(frame, display: true)
        }

        hudPanel.alphaValue = 0
        hudPanel.show(makeKey: false)
        NSAnimationContext.runAnimationGroup { context in
            context.duration = 0.14
            hudPanel.animator().alphaValue = 1
        }

        panel = hudPanel

        if duration > 0 {
            let nanoseconds = UInt64(duration * 1_000_000_000)
            dismissTask = Task { @MainActor [weak self] in
                try? await Task.sleep(nanoseconds: nanoseconds)
                guard !Task.isCancelled else { return }
                self?.fadeOutAndDismiss()
            }
        }
    }

    public func dismiss() {
        dismissTask?.cancel()
        dismissTask = nil
        panel?.dismiss()
        panel = nil
    }

    private func fadeOutAndDismiss() {
        guard let currentPanel = panel else { return }
        NSAnimationContext.runAnimationGroup({ context in
            context.duration = 0.18
            currentPanel.animator().alphaValue = 0
        }, completionHandler: { [weak self, weak currentPanel] in
            Task { @MainActor [weak self, weak currentPanel] in
                guard let currentPanel else { return }
                currentPanel.dismiss()
                if self?.panel === currentPanel {
                    self?.panel = nil
                }
            }
        })
    }
}
