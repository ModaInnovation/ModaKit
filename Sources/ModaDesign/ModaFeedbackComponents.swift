import AppKit
import ModaAppCore
import SwiftUI

public enum ModaBannerTone: Equatable, Hashable, Sendable {
    case info
    case success
    case warning
    case error

    public var accentColor: Color {
        switch self {
        case .info: ModaTheme.accentText
        case .success: ModaTheme.success
        case .warning: ModaTheme.warning
        case .error: ModaTheme.danger
        }
    }

    public var borderColor: Color {
        accentColor.opacity(0.32)
    }

    public var backgroundTint: Color {
        accentColor.opacity(0.08)
    }

    public var defaultSymbol: String? {
        switch self {
        case .info: "info.circle.fill"
        case .success: "checkmark.circle.fill"
        case .warning: "exclamationmark.triangle.fill"
        case .error: "xmark.octagon.fill"
        }
    }
}

public struct ModaInlineBanner: View {
    public let tone: ModaBannerTone
    public let title: String?
    public let message: String
    public let symbol: String?
    public let actionTitle: String?
    public let onAction: (() -> Void)?
    public let onDismiss: (() -> Void)?
    public let locale: ModaLocale

    public init(
        tone: ModaBannerTone = .info,
        message: String,
        title: String? = nil,
        symbol: String? = nil,
        actionTitle: String? = nil,
        locale: ModaLocale = .shared,
        onAction: (() -> Void)? = nil,
        onDismiss: (() -> Void)? = nil
    ) {
        self.tone = tone
        self.title = title
        self.message = message
        self.symbol = symbol
        self.actionTitle = actionTitle
        self.locale = locale
        self.onAction = onAction
        self.onDismiss = onDismiss
    }

    public var body: some View {
        let shape = RoundedRectangle(cornerRadius: ModaRadius.card, style: .continuous)
        HStack(alignment: .center, spacing: ModaSpacing.sm) {
            if let resolvedSymbol = symbol ?? tone.defaultSymbol {
                Image(systemName: resolvedSymbol)
                    .font(.system(size: 14, weight: .semibold))
                    .foregroundStyle(tone.accentColor)
                    .accessibilityHidden(true)
            }

            VStack(alignment: .leading, spacing: 2) {
                if let title, !title.isEmpty {
                    Text(title)
                        .font(.system(size: 12.5, weight: .semibold))
                        .foregroundStyle(ModaTheme.textPrimary)
                }
                Text(message)
                    .font(ModaTypography.caption)
                    .foregroundStyle(ModaTheme.textPrimary)
                    .fixedSize(horizontal: false, vertical: true)
            }

            Spacer(minLength: ModaSpacing.xs)

            if let actionTitle, !actionTitle.isEmpty, let onAction {
                Button(actionTitle, action: onAction)
                    .buttonStyle(ActionStyle(size: .small))
                    .fixedSize(horizontal: true, vertical: false)
                    .layoutPriority(1)
            }

            if let onDismiss {
                IconAction(title: locale.localized("关闭"), symbol: "xmark", action: onDismiss)
            }
        }
        .padding(.horizontal, ModaSpacing.md)
        .padding(.vertical, 9)
        .frame(maxWidth: .infinity, alignment: .leading)
        .background(ModaTheme.surfaceElevated, in: shape)
        .overlay(shape.fill(tone.backgroundTint).allowsHitTesting(false))
        .overlay(shape.strokeBorder(tone.borderColor, lineWidth: 0.75))
    }
}

public struct ModaEmptyState: View {
    public let symbol: String
    public let title: String
    public let message: String?
    public let actionTitle: String?
    public let onAction: (() -> Void)?

    public init(
        symbol: String,
        title: String,
        message: String? = nil,
        actionTitle: String? = nil,
        onAction: (() -> Void)? = nil
    ) {
        self.symbol = symbol
        self.title = title
        self.message = message
        self.actionTitle = actionTitle
        self.onAction = onAction
    }

    public var body: some View {
        VStack(spacing: ModaSpacing.sm) {
            Image(systemName: symbol)
                .font(.system(size: 28, weight: .medium))
                .foregroundStyle(ModaTheme.textSecondary)
                .frame(width: 48, height: 48)
                .background(ModaTheme.surfaceWell, in: RoundedRectangle(cornerRadius: ModaRadius.card, style: .continuous))
                .accessibilityHidden(true)

            Text(title)
                .font(.system(size: 14, weight: .semibold))
                .foregroundStyle(ModaTheme.textPrimary)
                .multilineTextAlignment(.center)

            if let message, !message.isEmpty {
                Text(message)
                    .font(ModaTypography.caption)
                    .foregroundStyle(ModaTheme.textSecondary)
                    .multilineTextAlignment(.center)
                    .fixedSize(horizontal: false, vertical: true)
                    .frame(maxWidth: 320)
            }

            if let actionTitle, !actionTitle.isEmpty, let onAction {
                Button(actionTitle, action: onAction)
                    .buttonStyle(ActionStyle(prominent: true))
                    .padding(.top, ModaSpacing.xxs)
            }
        }
        .frame(maxWidth: .infinity)
        .padding(.vertical, ModaSpacing.xl)
        .padding(.horizontal, ModaSpacing.lg)
    }
}

public struct ModaOnboardingStep: Identifiable, Hashable, Sendable {
    public let id: String
    public let title: String
    public let subtitle: String?
    public let symbol: String?
    public let icon: ModaIconName?

    public init(
        id: String,
        title: String,
        subtitle: String? = nil,
        symbol: String? = nil
    ) {
        self.id = id
        self.title = title
        self.subtitle = subtitle
        self.symbol = symbol
        self.icon = nil
    }

    public init(id: String, title: String, subtitle: String? = nil, icon: ModaIconName) {
        self.id = id; self.title = title; self.subtitle = subtitle; self.symbol = nil; self.icon = icon
    }
}

public struct ModaOnboardingFlow<StepContent: View>: View {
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

    public init(
        productSuffix: String,
        brandPrefix: String = "moda",
        appIcon: NSImage? = nil,
        steps: [ModaOnboardingStep],
        currentStep: Binding<Int>,
        locale: ModaLocale = .shared,
        canContinue: Bool = true,
        onSkip: (() -> Void)? = nil,
        onComplete: @escaping () -> Void,
        @ViewBuilder stepContent: @escaping (Int) -> StepContent
    ) {
        self.productSuffix = productSuffix
        self.brandPrefix = brandPrefix
        self.appIcon = appIcon ?? NSApplication.shared.applicationIconImage
        self.steps = steps
        self._currentStep = currentStep
        self.locale = locale
        self.canContinue = canContinue
        self.onSkip = onSkip
        self.onComplete = onComplete
        self.stepContent = stepContent
    }

    private var clampedIndex: Int {
        guard !steps.isEmpty else { return 0 }
        return min(max(currentStep, 0), steps.count - 1)
    }

    private var isLastStep: Bool {
        steps.isEmpty || clampedIndex >= steps.count - 1
    }

    public var body: some View {
        VStack(alignment: .leading, spacing: 0) {
            HStack(spacing: ModaSpacing.sm) {
                Image(nsImage: appIcon)
                    .resizable()
                    .scaledToFit()
                    .frame(width: 28, height: 28)
                    .accessibilityHidden(true)
                BrandName(productSuffix, prefix: brandPrefix, size: 19)
                Spacer(minLength: ModaSpacing.sm)
                if steps.count > 1 {
                    HStack(spacing: 6) {
                        ForEach(steps.indices, id: \.self) { index in
                            Capsule()
                                .fill(index == clampedIndex ? ModaTheme.accentFill : ModaTheme.separator)
                                .frame(width: index == clampedIndex ? 18 : 6, height: 6)
                        }
                    }
                    .animation(ModaMotion.animation(ModaMotion.snappy, reducedMotion: reducedMotion), value: clampedIndex)
                    .accessibilityElement(children: .ignore)
                    .accessibilityLabel("\(clampedIndex + 1) / \(steps.count)")
                }
            }
            .padding(.horizontal, ModaSpacing.xl)
            .padding(.top, ModaSettingsLayout.titleBarHeight)
            .padding(.bottom, ModaSpacing.md)

            Rectangle()
                .fill(ModaTheme.separator)
                .frame(height: 0.75)

            VStack(alignment: .leading, spacing: ModaSpacing.md) {
                if steps.indices.contains(clampedIndex) {
                    let step = steps[clampedIndex]
                    HStack(alignment: .top, spacing: ModaSpacing.sm) {
                        if let icon = step.icon {
                            ModaIcon(icon, size: 16, strokeWidth: 2, color: ModaTheme.accentText)
                                .frame(width: 30, height: 30)
                                .background(ModaTheme.accentSubtle, in: RoundedRectangle(cornerRadius: ModaRadius.control, style: .continuous))
                                .overlay(RoundedRectangle(cornerRadius: ModaRadius.control, style: .continuous).strokeBorder(ModaTheme.selectedBorder, lineWidth: 0.75))
                        } else if let symbol = step.symbol, !symbol.isEmpty {
                            Image(systemName: symbol)
                                .font(.system(size: 18, weight: .semibold))
                                .foregroundStyle(ModaTheme.accentText)
                                .frame(width: 30, height: 30)
                                .background(ModaTheme.accentSubtle, in: RoundedRectangle(cornerRadius: ModaRadius.control, style: .continuous))
                                .accessibilityHidden(true)
                        }
                        VStack(alignment: .leading, spacing: 3) {
                            Text(step.title)
                                .font(ModaTypography.pageTitle)
                                .accessibilityAddTraits(.isHeader)
                            if let subtitle = step.subtitle, !subtitle.isEmpty {
                                Text(subtitle)
                                    .font(ModaTypography.caption)
                                    .foregroundStyle(ModaTheme.textSecondary)
                                    .fixedSize(horizontal: false, vertical: true)
                            }
                        }
                    }
                }

                ScrollView {
                    stepContent(clampedIndex)
                        .frame(maxWidth: .infinity, alignment: .topLeading)
                }
                .scrollBounceBehavior(.basedOnSize)
            }
            .padding(.horizontal, ModaSpacing.xl)
            .padding(.vertical, ModaSpacing.lg)
            .frame(maxWidth: .infinity, maxHeight: .infinity, alignment: .topLeading)

            Rectangle()
                .fill(ModaTheme.separator)
                .frame(height: 0.75)

            HStack(spacing: ModaSpacing.sm) {
                if let onSkip, !isLastStep {
                    Button(ModaDesignLocalization.localized("跳过", in: locale), action: onSkip)
                        .buttonStyle(ActionStyle())
                }

                Spacer(minLength: 0)

                if clampedIndex > 0 {
                    Button(ModaDesignLocalization.localized("上一步", in: locale)) {
                        move(to: clampedIndex - 1)
                    }
                    .buttonStyle(ActionStyle())
                }

                Button(ModaDesignLocalization.localized(isLastStep ? "开始使用" : "下一步", in: locale)) {
                    if isLastStep {
                        onComplete()
                    } else {
                        move(to: clampedIndex + 1)
                    }
                }
                .buttonStyle(ActionStyle(prominent: true))
                .disabled(!canContinue)
            }
            .padding(.horizontal, ModaSpacing.xl)
            .padding(.vertical, 14)
        }
        .background(ModaTheme.surfaceWindow)
        .foregroundStyle(ModaTheme.textPrimary)
        .tint(ModaTheme.accentFill)
    }

    private func move(to next: Int) {
        let clamped = min(max(next, 0), max(steps.count - 1, 0))
        if reducedMotion {
            currentStep = clamped
        } else {
            withAnimation(ModaMotion.quick) {
                currentStep = clamped
            }
        }
    }
}
