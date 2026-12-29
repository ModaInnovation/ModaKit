import AppKit
import ModaAppCore
import SwiftUI

private typealias ViewState<Value> = SwiftUI.State<Value>

private struct ModaOpenMoreAppsKey: EnvironmentKey {
    nonisolated(unsafe) static let defaultValue: (() -> Void)? = nil
}

public extension EnvironmentValues {
    var modaOpenMoreApps: (() -> Void)? {
        get { self[ModaOpenMoreAppsKey.self] }
        set { self[ModaOpenMoreAppsKey.self] = newValue }
    }
}

@MainActor
internal enum ModaEcosystemIconCache {
    private static let cache = NSCache<NSString, NSImage>()

    static func image(for product: ModaEcosystemProduct) -> NSImage? {
        guard let resourceName = product.iconResourceName, !resourceName.isEmpty else {
            return nil
        }
        let key = resourceName as NSString
        if let cached = cache.object(forKey: key) {
            return cached
        }
        guard let bundle = ModaTheme.resolveResourceBundle(),
              let url = bundle.url(forResource: resourceName, withExtension: "png"),
              let image = NSImage(contentsOf: url) else {
            return nil
        }
        cache.setObject(image, forKey: key)
        return image
    }
}

public struct ModaEcosystemIconView: View {
    public let product: ModaEcosystemProduct
    public let size: CGFloat

    public init(product: ModaEcosystemProduct, size: CGFloat = 40) {
        self.product = product
        self.size = size
    }

    public var body: some View {
        let cornerRadius = max(7, size * 0.22)
        let shape = RoundedRectangle(cornerRadius: cornerRadius, style: .continuous)
        Group {
            if let image = ModaEcosystemIconCache.image(for: product) {
                Image(nsImage: image)
                    .resizable()
                    .interpolation(.high)
                    .scaledToFit()
                    .frame(width: size, height: size)
                    .clipShape(shape)
            } else {
                Image(systemName: product.symbolName)
                    .font(.system(size: max(14, size * 0.44), weight: .medium))
                    .foregroundStyle(ModaTheme.accentText)
                    .frame(width: size, height: size)
                    .background(ModaTheme.surfaceWell, in: shape)
                    .overlay(shape.strokeBorder(ModaTheme.separator, lineWidth: 0.75))
            }
        }
        .accessibilityHidden(true)
    }
}

/// Scheme 1: Compact cross-product recommendation card shown beneath the update card.
public struct ModaEcosystemPromoCard: View {
    @ObservedObject public var store: ModaEcosystemStore
    public let locale: ModaLocale
    public let allowsRemoteCatalog: Bool

    @Environment(\.modaOpenMoreApps) private var openMoreApps
    @ViewState private var showingMoreAppsSheet = false

    @MainActor
    public init(
        store: ModaEcosystemStore? = nil,
        locale: ModaLocale = .shared,
        allowsRemoteCatalog: Bool = false
    ) {
        ModaDesignLocalization.register()
        self.store = store ?? .shared
        self.locale = locale
        self.allowsRemoteCatalog = allowsRemoteCatalog
    }

    public var isVisible: Bool {
        !store.isDismissed && !store.isCurrentAppHub && store.recommendedProduct() != nil
    }

    internal func actionTitle(for product: ModaEcosystemProduct) -> String {
        if product.isHub {
            return ModaDesignLocalization.localized("获取 Moda Hub", in: locale)
        }
        switch store.destination(for: product, slot: .update, locale: locale) {
        case .openInHub:
            return ModaDesignLocalization.localized("在 Hub 安装", in: locale)
        case .openWebDownload:
            return ModaDesignLocalization.localized("了解与下载", in: locale)
        case .openInstalledApp:
            return ModaDesignLocalization.localized("打开", in: locale)
        }
    }

    public var body: some View {
        if !store.isDismissed,
           !store.isCurrentAppHub,
           let product = store.recommendedProduct() {
            let siblingCount = store.uninstalledSiblings().count
            let ctaTitle = actionTitle(for: product)

            ModaSettingsCard(paddingHorizontal: 14, paddingVertical: 12) {
                VStack(alignment: .leading, spacing: 10) {
                    HStack(spacing: 8) {
                        Text(ModaDesignLocalization.localized("更多 Moda 应用", in: locale))
                            .font(.system(size: 11.5, weight: .semibold))
                            .foregroundStyle(ModaTheme.textSecondary)
                            .lineLimit(1)

                        Spacer(minLength: 8)

                        if siblingCount > 1 {
                            quietTextButton(
                                ModaDesignLocalization.localized("换一个", in: locale),
                                action: { store.showNext() }
                            )
                        }

                        quietTextButton(
                            ModaDesignLocalization.localized("查看全部", in: locale),
                            action: {
                                if let openMoreApps {
                                    openMoreApps()
                                } else {
                                    showingMoreAppsSheet = true
                                }
                            }
                        )

                        Button {
                            store.setDismissed(true)
                        } label: {
                            Image(systemName: "xmark")
                                .font(.system(size: 10.5, weight: .semibold))
                                .foregroundStyle(ModaTheme.textTertiary)
                                .frame(width: 20, height: 20)
                                .contentShape(Rectangle())
                        }
                        .buttonStyle(.plain)
                        .accessibilityLabel(ModaDesignLocalization.localized("隐藏", in: locale))
                        .help(ModaDesignLocalization.localized("隐藏", in: locale))
                    }

                    HStack(alignment: .center, spacing: 12) {
                        ModaEcosystemIconView(product: product, size: 42)

                        VStack(alignment: .leading, spacing: 2) {
                            BrandName(product.productSuffix, prefix: product.brandPrefix, size: 15)

                            Text(product.summary(in: locale))
                                .font(ModaTypography.caption)
                                .foregroundStyle(ModaTheme.textSecondary)
                                .lineLimit(1)
                                .truncationMode(.tail)
                        }
                        .frame(maxWidth: .infinity, alignment: .leading)

                        Button(ctaTitle) {
                            store.open(product, slot: .update, locale: locale)
                        }
                        .buttonStyle(ActionStyle(size: .small))
                        .layoutPriority(1)
                        .accessibilityLabel("\(ctaTitle) \(product.displayName)")
                    }
                }
            }
            .onAppear {
                store.refresh(allowsRemoteCatalog: allowsRemoteCatalog)
            }
            .sheet(isPresented: $showingMoreAppsSheet) {
                ModaMoreAppsSheet(
                    store: store,
                    locale: locale,
                    allowsRemoteCatalog: allowsRemoteCatalog,
                    onDismiss: { showingMoreAppsSheet = false }
                )
            }
        }
    }

    private func quietTextButton(_ title: String, action: @escaping () -> Void) -> some View {
        Button(action: action) {
            Text(title)
                .font(.system(size: 11.5, weight: .medium))
                .foregroundStyle(ModaTheme.textSecondary)
                .lineLimit(1)
        }
        .buttonStyle(.plain)
        .accessibilityLabel(title)
        .help(title)
    }
}

/// Scheme 2: Full ecosystem catalog view embedded in Settings or presented in a modal sheet.
public struct ModaMoreAppsView: View {
    @ObservedObject public var store: ModaEcosystemStore
    public let locale: ModaLocale
    public let allowsRemoteCatalog: Bool
    public let autoRefresh: Bool

    @MainActor
    public init(
        store: ModaEcosystemStore? = nil,
        locale: ModaLocale = .shared,
        allowsRemoteCatalog: Bool = false,
        autoRefresh: Bool = true
    ) {
        ModaDesignLocalization.register()
        self.store = store ?? .shared
        self.locale = locale
        self.allowsRemoteCatalog = allowsRemoteCatalog
        self.autoRefresh = autoRefresh
    }

    private var hubProduct: ModaEcosystemProduct {
        store.snapshot.products.first(where: { $0.isHub }) ?? ModaEcosystemCatalog.hub
    }

    internal func rowActionTitle(for product: ModaEcosystemProduct) -> String {
        if product.isHub {
            return store.snapshot.isHubInstalled
                ? ModaDesignLocalization.localized("打开", in: locale)
                : ModaDesignLocalization.localized("下载 Moda Hub", in: locale)
        }
        switch store.destination(for: product, slot: .moreApps, locale: locale) {
        case .openInHub:
            return ModaDesignLocalization.localized("在 Hub 安装", in: locale)
        case .openWebDownload:
            return ModaDesignLocalization.localized("下载", in: locale)
        case .openInstalledApp:
            return ModaDesignLocalization.localized("打开", in: locale)
        }
    }

    public var body: some View {
        let hub = hubProduct
        let hubInstalled = store.snapshot.isHubInstalled
        let hubActionTitle = rowActionTitle(for: hub)
        let orderedApps = store.orderedAppsForMoreApps()
        let currentSlug = store.snapshot.currentSlug?.lowercased()

        VStack(alignment: .leading, spacing: ModaSpacing.lg) {
            ModaSettingsCard(paddingHorizontal: 14, paddingVertical: 12) {
                HStack(alignment: .center, spacing: 12) {
                    ModaEcosystemIconView(product: hub, size: 40)

                    VStack(alignment: .leading, spacing: 2) {
                        BrandName(hub.productSuffix, prefix: hub.brandPrefix, size: 16)

                        Text(hub.summary(in: locale))
                            .font(ModaTypography.caption)
                            .foregroundStyle(ModaTheme.textSecondary)
                            .fixedSize(horizontal: false, vertical: true)
                    }
                    .frame(maxWidth: .infinity, alignment: .leading)

                    Button(hubActionTitle) {
                        store.open(hub, slot: .moreApps, locale: locale)
                    }
                    .buttonStyle(ActionStyle(prominent: !hubInstalled, size: .small))
                    .layoutPriority(1)
                    .accessibilityLabel("\(hubActionTitle) \(hub.displayName)")
                }
            }

            ModaSettingsSection(ModaDesignLocalization.localized("全部应用", in: locale)) {
                ForEach(Array(orderedApps.enumerated()), id: \.element.id) { index, product in
                    if index > 0 {
                        ModaSettingsDivider(leadingInset: 48)
                    }
                    let isCurrent = product.slug.lowercased() == currentSlug
                    let ctaTitle = rowActionTitle(for: product)

                    HStack(alignment: .center, spacing: 12) {
                        ModaEcosystemIconView(product: product, size: 36)

                        VStack(alignment: .leading, spacing: 2) {
                            BrandName(product.productSuffix, prefix: product.brandPrefix, size: 14)

                            Text(product.summary(in: locale))
                                .font(ModaTypography.caption)
                                .foregroundStyle(ModaTheme.textSecondary)
                                .lineLimit(2)
                                .fixedSize(horizontal: false, vertical: true)
                        }
                        .frame(maxWidth: .infinity, alignment: .leading)

                        if isCurrent {
                            Text(ModaDesignLocalization.localized("当前应用", in: locale))
                                .font(.system(size: 11.5, weight: .medium))
                                .foregroundStyle(ModaTheme.textTertiary)
                                .padding(.horizontal, 8)
                                .padding(.vertical, 4)
                                .background(
                                    ModaTheme.surfaceWell,
                                    in: RoundedRectangle(cornerRadius: ModaRadius.control, style: .continuous)
                                )
                                .accessibilityLabel(ModaDesignLocalization.localized("当前应用", in: locale))
                        } else {
                            Button(ctaTitle) {
                                store.open(product, slot: .moreApps, locale: locale)
                            }
                            .buttonStyle(ActionStyle(size: .small))
                            .layoutPriority(1)
                            .accessibilityLabel("\(ctaTitle) \(product.displayName)")
                        }
                    }
                    .padding(.vertical, 10)
                    .frame(minHeight: ModaSettingsLayout.rowMinHeight)
                }
            }

            HStack(spacing: ModaSpacing.md) {
                Button {
                    store.openWebsite(slot: .moreApps, locale: locale)
                } label: {
                    HStack(spacing: 4) {
                        Text(ModaDesignLocalization.localized("访问官网", in: locale))
                        Image(systemName: "arrow.up.right")
                            .font(.system(size: 10.5, weight: .semibold))
                            .accessibilityHidden(true)
                    }
                    .font(.system(size: 12, weight: .medium))
                    .foregroundStyle(ModaTheme.textSecondary)
                }
                .buttonStyle(.plain)
                .accessibilityLabel(ModaDesignLocalization.localized("访问官网", in: locale))

                Spacer(minLength: 0)

                if store.isDismissed {
                    Button {
                        store.setDismissed(false)
                    } label: {
                        Text(ModaDesignLocalization.localized("显示更新页推荐", in: locale))
                            .font(.system(size: 12, weight: .medium))
                            .foregroundStyle(ModaTheme.accentText)
                    }
                    .buttonStyle(.plain)
                    .accessibilityLabel(ModaDesignLocalization.localized("显示更新页推荐", in: locale))
                }
            }
            .padding(.horizontal, 2)
        }
        .onAppear {
            if autoRefresh {
                store.refresh(allowsRemoteCatalog: allowsRemoteCatalog)
            }
        }
    }
}

/// Fallback modal sheet presenting `ModaMoreAppsView` when no sidebar host handles navigation.
public struct ModaMoreAppsSheet: View {
    @ObservedObject public var store: ModaEcosystemStore
    public let locale: ModaLocale
    public let allowsRemoteCatalog: Bool
    public let onDismiss: (() -> Void)?

    @Environment(\.dismiss) private var dismiss

    @MainActor
    public init(
        store: ModaEcosystemStore? = nil,
        locale: ModaLocale = .shared,
        allowsRemoteCatalog: Bool = false,
        onDismiss: (() -> Void)? = nil
    ) {
        ModaDesignLocalization.register()
        self.store = store ?? .shared
        self.locale = locale
        self.allowsRemoteCatalog = allowsRemoteCatalog
        self.onDismiss = onDismiss
    }

    private func close() {
        if let onDismiss {
            onDismiss()
        } else {
            dismiss()
        }
    }

    public var body: some View {
        VStack(alignment: .leading, spacing: 0) {
            HStack(spacing: ModaSpacing.sm) {
                Text(ModaDesignLocalization.localized("更多 Moda 应用", in: locale))
                    .font(ModaTypography.pageTitle)
                    .foregroundStyle(ModaTheme.textPrimary)
                    .accessibilityAddTraits(.isHeader)
                Spacer(minLength: 0)
            }
            .padding(.horizontal, ModaSettingsLayout.contentInset)
            .padding(.top, 18)
            .padding(.bottom, 14)

            Rectangle()
                .fill(ModaTheme.separator)
                .frame(height: 0.75)

            ScrollView {
                ModaMoreAppsView(
                    store: store,
                    locale: locale,
                    allowsRemoteCatalog: allowsRemoteCatalog
                )
                    .padding(.horizontal, ModaSettingsLayout.contentInset)
                    .padding(.vertical, ModaSpacing.lg)
            }
            .scrollBounceBehavior(.basedOnSize)

            Rectangle()
                .fill(ModaTheme.separator)
                .frame(height: 0.75)

            HStack {
                Spacer(minLength: 0)
                Button(locale.localized("关闭"), action: close)
                    .buttonStyle(ActionStyle())
                    .keyboardShortcut(.cancelAction)
                    .accessibilityLabel(locale.localized("关闭"))
            }
            .padding(.horizontal, ModaSettingsLayout.contentInset)
            .padding(.vertical, 12)
        }
        .background {
            Button(action: close) {
                EmptyView()
            }
            .keyboardShortcut("w", modifiers: .command)
            .opacity(0)
            .accessibilityHidden(true)
        }
        .frame(minWidth: 500, idealWidth: 540, minHeight: 460, idealHeight: 560)
        .background(ModaTheme.surfaceWindow)
        .foregroundStyle(ModaTheme.textPrimary)
        .tint(ModaTheme.accentFill)
    }
}
