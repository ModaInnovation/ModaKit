import AppKit
import ModaAppCore
import SwiftUI

public enum ModaOnboardingLayout {
    public static let defaultSize = CGSize(width: 540, height: 420)
    public static let minSize = CGSize(width: 480, height: 360)
}

public struct ModaOnboardingWindow<StepContent: View>: View {
    public let productSuffix: String
    public let brandPrefix: String
    public let appIcon: NSImage
    public let steps: [ModaOnboardingStep]
    @Binding public var currentStep: Int
    public let locale: ModaLocale
    public let canContinue: Bool
    public let onSkip: (() -> Void)?
    public let onComplete: () -> Void
    @ViewBuilder public let stepContent: (Int) -> StepContent
    @Environment(\.accessibilityReduceMotion) private var reducedMotion

    public init(productSuffix: String, brandPrefix: String = "moda", appIcon: NSImage? = nil, steps: [ModaOnboardingStep], currentStep: Binding<Int>, locale: ModaLocale = .shared, canContinue: Bool = true, onSkip: (() -> Void)? = nil, onComplete: @escaping () -> Void, @ViewBuilder stepContent: @escaping (Int) -> StepContent) {
        self.productSuffix = productSuffix; self.brandPrefix = brandPrefix
        self.appIcon = appIcon ?? NSApplication.shared.applicationIconImage
        self.steps = steps; self._currentStep = currentStep; self.locale = locale
        self.canContinue = canContinue; self.onSkip = onSkip; self.onComplete = onComplete; self.stepContent = stepContent
    }

    public static func clampedStepIndex(_ index: Int, count: Int) -> Int { count > 0 ? min(max(index, 0), count - 1) : 0 }
    public var clampedIndex: Int { Self.clampedStepIndex(currentStep, count: steps.count) }
    public var canGoBack: Bool { clampedIndex > 0 }
    public var isLastStep: Bool { steps.isEmpty || clampedIndex >= steps.count - 1 }

    public var body: some View {
        let shape = RoundedRectangle(cornerRadius: ModaRadius.panel, style: .continuous)
        VStack(alignment: .leading, spacing: 0) {
            HStack(spacing: ModaSpacing.sm) {
                Image(nsImage: appIcon).resizable().scaledToFit().frame(width: 24, height: 24).accessibilityHidden(true)
                BrandName(productSuffix, prefix: brandPrefix, size: 17)
                Spacer(minLength: ModaSpacing.sm)
                if steps.count > 1 {
                    HStack(spacing: 5) {
                        ForEach(steps.indices, id: \.self) { i in
                            Capsule().fill(i == clampedIndex ? ModaTheme.accentFill : ModaTheme.separator).frame(width: i == clampedIndex ? 16 : 6, height: 6)
                        }
                    }
                    .animation(ModaMotion.animation(ModaMotion.snappy, reducedMotion: reducedMotion), value: clampedIndex)
                    .accessibilityElement(children: .ignore).accessibilityLabel("\(clampedIndex + 1) / \(steps.count)")
                }
            }
            .padding(.horizontal, ModaSpacing.xl).padding(.top, ModaSettingsLayout.titleBarHeight).padding(.bottom, ModaSpacing.md)

            Rectangle().fill(ModaTheme.separator).frame(height: 0.75)

            VStack(alignment: .leading, spacing: ModaSpacing.md) {
                if steps.indices.contains(clampedIndex) {
                    let step = steps[clampedIndex]
                    HStack(alignment: .top, spacing: ModaSpacing.sm) {
                        if let icon = step.icon {
                            ModaIcon(icon, size: 16, strokeWidth: 2, color: ModaTheme.accentText)
                                .frame(width: 30, height: 30)
                                .background(ModaTheme.accentSubtle, in: RoundedRectangle(cornerRadius: ModaRadius.control, style: .continuous))
                                .overlay(RoundedRectangle(cornerRadius: ModaRadius.control, style: .continuous).strokeBorder(ModaTheme.selectedBorder, lineWidth: 0.75))
                        }
                        VStack(alignment: .leading, spacing: 2) {
                            Text(step.title).font(ModaTypography.pageTitle).accessibilityAddTraits(.isHeader)
                            if let subtitle = step.subtitle, !subtitle.isEmpty {
                                Text(subtitle).font(ModaTypography.caption).foregroundStyle(ModaTheme.textSecondary).fixedSize(horizontal: false, vertical: true)
                            }
                        }
                    }
                }
                ScrollView { stepContent(clampedIndex).frame(maxWidth: .infinity, alignment: .topLeading) }.scrollBounceBehavior(.basedOnSize)
            }
            .padding(.horizontal, ModaSpacing.xl).padding(.vertical, ModaSpacing.lg)
            .frame(maxWidth: .infinity, maxHeight: .infinity, alignment: .topLeading)

            Rectangle().fill(ModaTheme.separator).frame(height: 0.75)

            HStack(spacing: ModaSpacing.sm) {
                if let onSkip, !isLastStep { Button(ModaDesignLocalization.localized("跳过", in: locale), action: onSkip).buttonStyle(ActionStyle()) }
                Spacer(minLength: 0)
                if canGoBack { Button(ModaDesignLocalization.localized("上一步", in: locale)) { move(to: clampedIndex - 1) }.buttonStyle(ActionStyle()) }
                Button(ModaDesignLocalization.localized(isLastStep ? "开始使用" : "下一步", in: locale)) { if isLastStep { onComplete() } else { move(to: clampedIndex + 1) } }
                    .buttonStyle(ActionStyle(prominent: true)).disabled(!canContinue)
            }
            .padding(.horizontal, ModaSpacing.xl).padding(.vertical, 12)
        }
        .background {
            ModaVisualEffectView(material: .underWindowBackground, blendingMode: .behindWindow, state: .active, cornerRadius: ModaRadius.panel)
                .overlay(ModaTheme.surfaceWindow.opacity(0.72))
        }
        .clipShape(shape)
        .overlay(shape.strokeBorder(ModaTheme.separator, lineWidth: 0.75).allowsHitTesting(false))
        .foregroundStyle(ModaTheme.textPrimary).tint(ModaTheme.accentFill)
    }

    private func move(to next: Int) {
        let clamped = Self.clampedStepIndex(next, count: steps.count)
        if reducedMotion { currentStep = clamped } else { withAnimation(ModaMotion.quick) { currentStep = clamped } }
    }
}

@MainActor
public final class ModaOnboardingWindowController: NSWindowController {
    private let managesActivationPolicy: Bool
    private let activationCoordinator: WindowActivationCoordinator
    private var onWillClose: (() -> Void)?
    private var observers: [NSObjectProtocol] = []

    public static func makeWindow<Content: View>(title: String, size: CGSize = ModaOnboardingLayout.defaultSize, minSize: CGSize = ModaOnboardingLayout.minSize, @ViewBuilder content: () -> Content) -> NSWindow {
        let window = NSWindow(contentRect: CGRect(origin: .zero, size: size), styleMask: [.titled, .closable, .fullSizeContentView], backing: .buffered, defer: false)
        window.title = title
        window.minSize = CGSize(width: min(minSize.width, size.width), height: min(minSize.height, size.height))
        window.titleVisibility = .hidden; window.titlebarAppearsTransparent = true; window.titlebarSeparatorStyle = .none
        window.isMovableByWindowBackground = true; window.isReleasedWhenClosed = false
        window.isOpaque = false; window.backgroundColor = .clear
        let host = NSHostingView(rootView: content())
        host.safeAreaRegions = []; host.sizingOptions = []
        window.contentView = host; window.center()
        return window
    }

    public init<Content: View>(title: String, size: CGSize = ModaOnboardingLayout.defaultSize, minSize: CGSize = ModaOnboardingLayout.minSize, managesActivationPolicy: Bool = true, activationCoordinator: WindowActivationCoordinator? = nil, onWillClose: (() -> Void)? = nil, @ViewBuilder content: () -> Content) {
        ModaDesignLocalization.register()
        self.managesActivationPolicy = managesActivationPolicy
        self.activationCoordinator = activationCoordinator ?? .shared
        self.onWillClose = onWillClose
        let window = Self.makeWindow(title: title, size: size, minSize: minSize, content: content)
        super.init(window: window)
        observers.append(NotificationCenter.default.addObserver(forName: NSWindow.willCloseNotification, object: window, queue: .main) { [weak self] _ in
            MainActor.assumeIsolated {
                guard let self else { return }
                if self.managesActivationPolicy, let w = self.window { self.activationCoordinator.unregister(w) }
                self.onWillClose?()
            }
        })
    }

    @available(*, unavailable)
    public required init?(coder: NSCoder) { fatalError("init(coder:) is not supported") }

    isolated deinit { for observer in observers { NotificationCenter.default.removeObserver(observer) } }

    public func present() {
        guard let window else { return }
        if managesActivationPolicy { activationCoordinator.register(window, activate: true) } else { NSApp?.activate(ignoringOtherApps: true) }
        window.makeKeyAndOrderFront(nil)
    }

    public func dismiss() { window?.close() }
}
