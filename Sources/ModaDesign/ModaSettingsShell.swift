import AppKit
import SwiftUI

private typealias ViewState<Value> = SwiftUI.State<Value>

public enum ModaSettingsNavGroup: Equatable, Hashable, Sendable {
    case primary
    case system
}

public struct ModaSettingsNavItem<ID: Hashable>: Identifiable {
    public let id: ID
    public let title: String
    public let symbol: String
    public let group: ModaSettingsNavGroup
    public let hasBadge: Bool

    public init(
        id: ID,
        title: String,
        symbol: String,
        group: ModaSettingsNavGroup = .primary,
        hasBadge: Bool = false
    ) {
        self.id = id
        self.title = title
        self.symbol = symbol
        self.group = group
        self.hasBadge = hasBadge
    }
}

public enum ModaSettingsLayout {
    public static let defaultSize = CGSize(width: 760, height: 580)
    public static let titleBarHeight: CGFloat = 32
    public static let headingHeight: CGFloat = 40
    public static let sidebarWidth: CGFloat = 144
    public static let contentInset: CGFloat = 22
    public static let rowMinHeight: CGFloat = 50
}

@MainActor
public final class ModaSettingsWindow: NSWindow {
    private let managesActivationPolicy: Bool
    private var tabCount: Int
    private var onSelectTabIndex: ((Int) -> Void)?
    private var onDidBecomeKey: (() -> Void)?
    private var onWillClose: (() -> Void)?
    private var observers: [NSObjectProtocol] = []

    public init<Content: View>(
        title: String,
        size: CGSize = ModaSettingsLayout.defaultSize,
        tabCount: Int = 0,
        managesActivationPolicy: Bool = true,
        onSelectTabIndex: ((Int) -> Void)? = nil,
        onDidBecomeKey: (() -> Void)? = nil,
        onWillClose: (() -> Void)? = nil,
        @ViewBuilder content: () -> Content
    ) {
        self.managesActivationPolicy = managesActivationPolicy
        self.tabCount = tabCount
        self.onSelectTabIndex = onSelectTabIndex
        self.onDidBecomeKey = onDidBecomeKey
        self.onWillClose = onWillClose

        super.init(
            contentRect: CGRect(origin: .zero, size: size),
            styleMask: [.titled, .closable, .miniaturizable, .fullSizeContentView],
            backing: .buffered,
            defer: false
        )

        self.title = title
        titleVisibility = .hidden
        titlebarAppearsTransparent = true
        titlebarSeparatorStyle = .none
        isMovableByWindowBackground = true
        isReleasedWhenClosed = false
        appearance = NSAppearance(named: .aqua)
        backgroundColor = NSColor(ModaTheme.canvas)

        let host = NSHostingView(rootView: content())
        host.safeAreaRegions = []
        host.sizingOptions = []
        contentView = host
        center()

        let center = NotificationCenter.default
        observers.append(
            center.addObserver(forName: NSWindow.willCloseNotification, object: self, queue: .main) { [weak self] _ in
                Task { @MainActor [weak self] in
                    guard let self else { return }
                    if self.managesActivationPolicy {
                        NSApp.setActivationPolicy(.accessory)
                    }
                    self.onWillClose?()
                }
            }
        )
        observers.append(
            center.addObserver(forName: NSWindow.didBecomeKeyNotification, object: self, queue: .main) { [weak self] _ in
                Task { @MainActor [weak self] in
                    self?.onDidBecomeKey?()
                }
            }
        )
    }

    deinit {
        for observer in observers {
            NotificationCenter.default.removeObserver(observer)
        }
    }

    public func present() {
        if managesActivationPolicy {
            NSApp.setActivationPolicy(.regular)
        }
        NSApp.activate(ignoringOtherApps: true)
        makeKeyAndOrderFront(nil)
    }

    public override func performKeyEquivalent(with event: NSEvent) -> Bool {
        if event.modifierFlags.intersection([.command, .control, .option, .shift]) == .command {
            switch event.charactersIgnoringModifiers?.lowercased() {
            case "w":
                performClose(nil)
                return true
            case "q":
                NSApp.terminate(nil)
                return true
            case let key?:
                if let index = Int(key), index >= 1, index <= tabCount, let onSelectTabIndex {
                    onSelectTabIndex(index - 1)
                    return true
                }
            default:
                break
            }
        }
        return super.performKeyEquivalent(with: event)
    }
}

public struct ModaSettingsSidebar<ID: Hashable>: View {
    public let productSuffix: String
    public let brandPrefix: String
    public let appIcon: NSImage
    public let items: [ModaSettingsNavItem<ID>]
    @Binding public var selection: ID
    public let width: CGFloat
    public let onSelect: ((ID) -> Void)?

    public init(
        productSuffix: String,
        brandPrefix: String = "moda",
        appIcon: NSImage? = nil,
        items: [ModaSettingsNavItem<ID>],
        selection: Binding<ID>,
        width: CGFloat = ModaSettingsLayout.sidebarWidth,
        onSelect: ((ID) -> Void)? = nil
    ) {
        self.productSuffix = productSuffix
        self.brandPrefix = brandPrefix
        self.appIcon = appIcon ?? NSApplication.shared.applicationIconImage
        self.items = items
        self._selection = selection
        self.width = width
        self.onSelect = onSelect
    }

    public var body: some View {
        let primaryItems = items.filter { $0.group == .primary }
        let systemItems = items.filter { $0.group == .system }

        VStack(alignment: .leading, spacing: 0) {
            HStack(spacing: 4) {
                Image(nsImage: appIcon)
                    .resizable()
                    .scaledToFit()
                    .frame(width: 32, height: 32)
                    .accessibilityHidden(true)
                BrandName(productSuffix, prefix: brandPrefix, size: 18)
            }
            .frame(height: ModaSettingsLayout.headingHeight)
            .padding(.horizontal, 4)
            .padding(.top, ModaSettingsLayout.titleBarHeight)
            .padding(.bottom, 8)

            ForEach(primaryItems) { item in
                ModaSettingsNavRow(item: item, selected: item.id == selection) {
                    selection = item.id
                    onSelect?(item.id)
                }
            }

            if !primaryItems.isEmpty && !systemItems.isEmpty {
                Divider()
                    .padding(.horizontal, 10)
                    .padding(.vertical, 10)
            }

            ForEach(systemItems) { item in
                ModaSettingsNavRow(item: item, selected: item.id == selection) {
                    selection = item.id
                    onSelect?(item.id)
                }
            }

            Spacer(minLength: 0)
        }
        .padding(.horizontal, 8)
        .frame(width: width)
        .frame(maxHeight: .infinity, alignment: .topLeading)
        .background(ModaTheme.sidebar)
    }
}

private struct ModaSettingsNavRow<ID: Hashable>: View {
    let item: ModaSettingsNavItem<ID>
    let selected: Bool
    let action: () -> Void
    @ViewState private var hovered = false

    var body: some View {
        let shape = RoundedRectangle(cornerRadius: 8, style: .continuous)
        Button(action: action) {
            HStack(spacing: 8) {
                Image(systemName: item.symbol)
                    .font(.system(size: 14, weight: .medium))
                    .frame(width: 18)
                    .accessibilityHidden(true)
                Text(item.title)
                    .font(.system(size: 13, weight: selected ? .semibold : .medium))
                    .lineLimit(1)
                Spacer(minLength: 0)
                if item.hasBadge {
                    Circle()
                        .fill(ModaTheme.accent)
                        .frame(width: 6, height: 6)
                        .accessibilityHidden(true)
                }
            }
            .foregroundStyle(selected ? ModaTheme.accent : ModaTheme.ink)
            .padding(.horizontal, 10)
            .frame(height: 34)
            .background(selected ? ModaTheme.selectedFill : hovered ? ModaTheme.well : .clear, in: shape)
            .overlay(shape.strokeBorder(selected ? ModaTheme.selectedBorder : .clear, lineWidth: 1))
            .contentShape(shape)
        }
        .buttonStyle(.plain)
        .padding(.vertical, 1.5)
        .onHover { hovered = $0 }
        .accessibilityAddTraits(selected ? .isSelected : [])
        .help(item.title)
    }
}

public struct ModaSettingsContainer<ID: Hashable, Content: View>: View {
    public let productSuffix: String
    public let brandPrefix: String
    public let appIcon: NSImage
    public let items: [ModaSettingsNavItem<ID>]
    @Binding public var selection: ID
    public let pageTitle: String
    public let pageSubtitle: String?
    public let sidebarWidth: CGFloat
    public let onSelect: ((ID) -> Void)?
    @ViewBuilder public let content: () -> Content
    @Environment(\.accessibilityReduceMotion) private var reducedMotion

    public init(
        productSuffix: String,
        brandPrefix: String = "moda",
        appIcon: NSImage? = nil,
        items: [ModaSettingsNavItem<ID>],
        selection: Binding<ID>,
        pageTitle: String,
        pageSubtitle: String? = nil,
        sidebarWidth: CGFloat = ModaSettingsLayout.sidebarWidth,
        onSelect: ((ID) -> Void)? = nil,
        @ViewBuilder content: @escaping () -> Content
    ) {
        self.productSuffix = productSuffix
        self.brandPrefix = brandPrefix
        self.appIcon = appIcon ?? NSApplication.shared.applicationIconImage
        self.items = items
        self._selection = selection
        self.pageTitle = pageTitle
        self.pageSubtitle = pageSubtitle
        self.sidebarWidth = sidebarWidth
        self.onSelect = onSelect
        self.content = content
    }

    public var body: some View {
        HStack(spacing: 0) {
            ModaSettingsSidebar(
                productSuffix: productSuffix,
                brandPrefix: brandPrefix,
                appIcon: appIcon,
                items: items,
                selection: $selection,
                width: sidebarWidth,
                onSelect: onSelect
            )
            Rectangle()
                .fill(ModaTheme.line)
                .frame(width: 0.5)

            VStack(alignment: .leading, spacing: 0) {
                VStack(alignment: .leading, spacing: 2) {
                    Text(pageTitle)
                        .font(.system(size: 20, weight: .semibold))
                        .accessibilityAddTraits(.isHeader)
                    if let pageSubtitle, !pageSubtitle.isEmpty {
                        Text(pageSubtitle)
                            .font(.system(size: 12))
                            .foregroundStyle(ModaTheme.quiet)
                    }
                }
                .frame(maxWidth: .infinity, alignment: .leading)
                .frame(minHeight: ModaSettingsLayout.headingHeight, alignment: .leading)
                .padding(.top, ModaSettingsLayout.titleBarHeight)
                .padding(.bottom, 10)

                ScrollView {
                    VStack(alignment: .leading, spacing: 16) {
                        content()
                    }
                    .frame(maxWidth: .infinity, alignment: .topLeading)
                    .padding(.bottom, 20)
                }
                .scrollBounceBehavior(.basedOnSize)
                .scrollIndicators(.automatic)
                .id(selection)
                .transition(reducedMotion ? .identity : .opacity)
            }
            .padding(.horizontal, ModaSettingsLayout.contentInset)
            .frame(maxWidth: .infinity, maxHeight: .infinity, alignment: .topLeading)
        }
        .background(ModaTheme.canvas)
        .foregroundStyle(ModaTheme.ink)
        .tint(ModaTheme.accent)
        .preferredColorScheme(.light)
        .ignoresSafeArea()
        .animation(reducedMotion ? nil : .easeOut(duration: 0.15), value: selection)
    }
}

public struct ModaSettingsCard<Content: View>: View {
    public let paddingHorizontal: CGFloat
    public let paddingVertical: CGFloat
    @ViewBuilder public let content: Content

    public init(
        paddingHorizontal: CGFloat = 14,
        paddingVertical: CGFloat = 0,
        @ViewBuilder content: () -> Content
    ) {
        self.paddingHorizontal = paddingHorizontal
        self.paddingVertical = paddingVertical
        self.content = content()
    }

    public var body: some View {
        let shape = RoundedRectangle(cornerRadius: 12, style: .continuous)
        VStack(alignment: .leading, spacing: 0) {
            content
        }
        .frame(maxWidth: .infinity, alignment: .leading)
        .padding(.horizontal, paddingHorizontal)
        .padding(.vertical, paddingVertical)
        .background(ModaTheme.card, in: shape)
        .overlay(shape.strokeBorder(ModaTheme.line, lineWidth: 0.75))
    }
}

public struct ModaSettingsSection<Content: View>: View {
    public let title: String
    public let subtitle: String?
    @ViewBuilder public let content: Content

    public init(_ title: String, subtitle: String? = nil, @ViewBuilder content: () -> Content) {
        self.title = title
        self.subtitle = subtitle
        self.content = content()
    }

    public var body: some View {
        VStack(alignment: .leading, spacing: 6) {
            VStack(alignment: .leading, spacing: 2) {
                Text(title)
                    .font(.system(size: 13, weight: .semibold))
                    .accessibilityAddTraits(.isHeader)
                if let subtitle, !subtitle.isEmpty {
                    Text(subtitle)
                        .font(.system(size: 12))
                        .foregroundStyle(ModaTheme.quiet)
                        .fixedSize(horizontal: false, vertical: true)
                }
            }
            .padding(.leading, 2)

            ModaSettingsCard {
                content
            }
        }
    }
}

public struct ModaSettingsDivider: View {
    public init() {}

    public var body: some View {
        Divider().padding(.leading, 35)
    }
}

public struct ModaSettingRow<Control: View>: View {
    public let title: String
    public let symbol: String
    public let detail: String?
    @ViewBuilder public let control: Control

    public init(_ title: String, _ symbol: String, detail: String? = nil, @ViewBuilder control: () -> Control) {
        self.title = title
        self.symbol = symbol
        self.detail = detail
        self.control = control()
    }

    public var body: some View {
        HStack(spacing: 12) {
            Image(systemName: symbol)
                .font(.system(size: 15, weight: .medium))
                .foregroundStyle(ModaTheme.quiet)
                .frame(width: 23)
                .accessibilityHidden(true)

            VStack(alignment: .leading, spacing: 3) {
                Text(title)
                    .font(.system(size: 13.5, weight: .medium))
                if let detail, !detail.isEmpty {
                    Text(detail)
                        .font(.system(size: 12))
                        .foregroundStyle(ModaTheme.quiet)
                        .fixedSize(horizontal: false, vertical: true)
                }
            }

            Spacer(minLength: 8)
            control
        }
        .padding(.vertical, 8)
        .frame(minHeight: ModaSettingsLayout.rowMinHeight)
        .toggleStyle(.switch)
        .controlSize(.regular)
    }
}
