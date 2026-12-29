import AppKit
import Combine
import ModaAppCore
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
    public static let minSize = CGSize(width: 720, height: 480)
    public static let maxSize = CGSize(width: 960, height: 920)
    public static let titleBarHeight: CGFloat = 32
    public static let headingHeight: CGFloat = 40
    public static let sidebarWidth: CGFloat = 188
    public static let contentInset: CGFloat = 22
    public static let rowMinHeight: CGFloat = 42
    public static let iconLeadingInset: CGFloat = 35
}

public enum ModaSettingsNavigation {
    public static func orderedItems<ID: Hashable>(_ items: [ModaSettingsNavItem<ID>]) -> [ModaSettingsNavItem<ID>] {
        items.filter { $0.group == .primary } + items.filter { $0.group == .system }
    }

    public static func adjacentID<ID: Hashable>(
        in items: [ModaSettingsNavItem<ID>],
        current: ID,
        delta: Int
    ) -> ID? {
        let ordered = orderedItems(items)
        guard !ordered.isEmpty else { return nil }
        guard let index = ordered.firstIndex(where: { $0.id == current }) else {
            return delta >= 0 ? ordered.first?.id : ordered.last?.id
        }
        let nextIndex = min(max(index + delta, 0), ordered.count - 1)
        return ordered[nextIndex].id
    }
}

@MainActor
public final class ModaSettingsWindow: NSWindow {
    /// Global shortcut recording flag that callers or `ShortcutRecorder` integrations can set
    /// while capturing key equivalents so `ModaSettingsWindow` does not intercept `⌘1..9` / `⌘W`.
    public static var isCapturingShortcut: Bool = false
    internal static let didSelectTabIndexNotification = Notification.Name("ModaSettingsWindow.didSelectTabIndex")
    internal static let tabIndexUserInfoKey = "tabIndex"

    private let managesActivationPolicy: Bool
    private let activationCoordinator: WindowActivationCoordinator
    private var tabCount: Int
    private var onSelectTabIndex: ((Int) -> Void)?
    private var onDidBecomeKey: (() -> Void)?
    private var onWillClose: (() -> Void)?
    private var isShortcutRecording: (() -> Bool)?
    private var observers: [NSObjectProtocol] = []

    public init<Content: View>(
        title: String,
        size: CGSize = ModaSettingsLayout.defaultSize,
        minSize: CGSize = ModaSettingsLayout.minSize,
        maxSize: CGSize = ModaSettingsLayout.maxSize,
        tabCount: Int = 0,
        managesActivationPolicy: Bool = true,
        activationCoordinator: WindowActivationCoordinator? = nil,
        isShortcutRecording: (() -> Bool)? = nil,
        onSelectTabIndex: ((Int) -> Void)? = nil,
        onDidBecomeKey: (() -> Void)? = nil,
        onWillClose: (() -> Void)? = nil,
        @ViewBuilder content: () -> Content
    ) {
        ModaDesignLocalization.register()
        self.managesActivationPolicy = managesActivationPolicy
        self.activationCoordinator = activationCoordinator ?? .shared
        self.tabCount = tabCount
        self.isShortcutRecording = isShortcutRecording
        self.onSelectTabIndex = onSelectTabIndex
        self.onDidBecomeKey = onDidBecomeKey
        self.onWillClose = onWillClose

        super.init(
            contentRect: CGRect(origin: .zero, size: size),
            styleMask: [.titled, .closable, .miniaturizable, .resizable, .fullSizeContentView],
            backing: .buffered,
            defer: false
        )

        self.title = title
        self.minSize = CGSize(
            width: min(minSize.width, size.width),
            height: min(minSize.height, size.height)
        )
        self.maxSize = CGSize(
            width: max(maxSize.width, size.width),
            height: max(maxSize.height, size.height)
        )
        titleVisibility = .hidden
        titlebarAppearsTransparent = true
        titlebarSeparatorStyle = .none
        isMovableByWindowBackground = true
        isReleasedWhenClosed = false
        backgroundColor = ModaTheme.nsCanvas

        let host = NSHostingView(rootView: content())
        host.safeAreaRegions = []
        host.sizingOptions = []
        contentView = host
        center()

        let center = NotificationCenter.default
        observers.append(
            center.addObserver(forName: NSWindow.willCloseNotification, object: self, queue: .main) { [weak self] _ in
                MainActor.assumeIsolated {
                    guard let self else { return }
                    if self.managesActivationPolicy {
                        self.activationCoordinator.unregister(self)
                    }
                    self.onWillClose?()
                }
            }
        )
        observers.append(
            center.addObserver(forName: NSWindow.didBecomeKeyNotification, object: self, queue: .main) { [weak self] _ in
                MainActor.assumeIsolated {
                    self?.onDidBecomeKey?()
                }
            }
        )
    }

    isolated deinit {
        for observer in observers {
            NotificationCenter.default.removeObserver(observer)
        }
    }

    public func present() {
        if managesActivationPolicy {
            activationCoordinator.register(self, activate: true)
        } else {
            NSApp?.activate(ignoringOtherApps: true)
        }
        makeKeyAndOrderFront(nil)
    }

    internal enum KeyEquivalentAction: Equatable {
        case closeWindow
        case terminateApp
        case selectTab(Int)
        case passthrough
    }

    internal static func resolveKeyEquivalentAction(
        key: String?,
        modifiers: NSEvent.ModifierFlags,
        tabCount: Int,
        firstResponder: NSResponder?,
        isCapturingShortcut: Bool
    ) -> KeyEquivalentAction {
        if isCapturingShortcut {
            return .passthrough
        }
        guard modifiers.intersection([.command, .control, .option, .shift]) == .command,
              let lowered = key?.lowercased() else {
            return .passthrough
        }
        switch lowered {
        case "w":
            return .closeWindow
        case "q":
            return .terminateApp
        default:
            let isTextInput = firstResponder is NSTextView || firstResponder is NSText
            if !isTextInput, let index = Int(lowered), index >= 1, index <= tabCount {
                return .selectTab(index - 1)
            }
            return .passthrough
        }
    }

    public override func performKeyEquivalent(with event: NSEvent) -> Bool {
        let capturing = Self.isCapturingShortcut || (isShortcutRecording?() ?? false)
        switch Self.resolveKeyEquivalentAction(
            key: event.charactersIgnoringModifiers,
            modifiers: event.modifierFlags,
            tabCount: tabCount,
            firstResponder: firstResponder,
            isCapturingShortcut: capturing
        ) {
        case .closeWindow:
            performClose(nil)
            return true
        case .terminateApp:
            NSApp?.terminate(nil)
            return true
        case .selectTab(let index):
            if let onSelectTabIndex {
                onSelectTabIndex(index)
                NotificationCenter.default.post(
                    name: Self.didSelectTabIndexNotification,
                    object: self,
                    userInfo: [Self.tabIndexUserInfoKey: index]
                )
                return true
            }
            return super.performKeyEquivalent(with: event)
        case .passthrough:
            return super.performKeyEquivalent(with: event)
        }
    }
}

public struct ModaSettingsSidebar<ID: Hashable>: View {
    public let productSuffix: String
    public let brandPrefix: String
    public let appIcon: NSImage
    public let items: [ModaSettingsNavItem<ID>]
    @Binding public var selection: ID
    public let width: CGFloat
    public let showsMoreApps: Bool
    public let allowsRemoteCatalog: Bool
    public let locale: ModaLocale
    public let ecosystemStore: ModaEcosystemStore?
    public let isMoreAppsSelected: Bool
    public let onSelectMoreApps: (() -> Void)?
    public let onSelect: ((ID) -> Void)?
    @ViewState private var showingMoreAppsSheet = false

    public init(
        productSuffix: String,
        brandPrefix: String = "moda",
        appIcon: NSImage? = nil,
        items: [ModaSettingsNavItem<ID>],
        selection: Binding<ID>,
        width: CGFloat = ModaSettingsLayout.sidebarWidth,
        showsMoreApps: Bool = true,
        allowsRemoteCatalog: Bool = false,
        locale: ModaLocale = .shared,
        ecosystemStore: ModaEcosystemStore? = nil,
        isMoreAppsSelected: Bool = false,
        onSelectMoreApps: (() -> Void)? = nil,
        onSelect: ((ID) -> Void)? = nil
    ) {
        ModaDesignLocalization.register()
        self.productSuffix = productSuffix
        self.brandPrefix = brandPrefix
        self.appIcon = appIcon ?? NSApplication.shared.applicationIconImage
        self.items = items
        self._selection = selection
        self.width = width
        self.showsMoreApps = showsMoreApps
        self.allowsRemoteCatalog = allowsRemoteCatalog
        self.locale = locale
        self.ecosystemStore = ecosystemStore
        self.isMoreAppsSelected = isMoreAppsSelected
        self.onSelectMoreApps = onSelectMoreApps
        self.onSelect = onSelect
    }

    private var shouldShowMoreApps: Bool {
        showsMoreApps && !(ecosystemStore?.isCurrentAppHub ?? ModaEcosystemCatalog.isCurrentAppHub())
    }

    public var body: some View {
        let primaryItems = items.filter { $0.group == .primary }
        let systemItems = items.filter { $0.group == .system }

        VStack(alignment: .leading, spacing: 0) {
            HStack(spacing: 6) {
                Image(nsImage: appIcon)
                    .resizable()
                    .scaledToFit()
                    .frame(width: 30, height: 30)
                    .accessibilityHidden(true)
                BrandName(productSuffix, prefix: brandPrefix, size: 18)
            }
            .frame(height: ModaSettingsLayout.headingHeight)
            .padding(.horizontal, 6)
            .padding(.top, ModaSettingsLayout.titleBarHeight)
            .padding(.bottom, 8)

            VStack(alignment: .leading, spacing: 0) {
                VStack(alignment: .leading, spacing: 2) {
                    ForEach(primaryItems) { item in
                        ModaSettingsNavRow(item: item, selected: item.id == selection && !isMoreAppsSelected) {
                            select(item.id)
                        }
                    }

                    if !primaryItems.isEmpty && !systemItems.isEmpty {
                        Rectangle()
                            .fill(ModaTheme.separator)
                            .frame(height: 0.75)
                            .padding(.horizontal, 10)
                            .padding(.vertical, 8)
                    }

                    ForEach(systemItems) { item in
                        ModaSettingsNavRow(item: item, selected: item.id == selection && !isMoreAppsSelected) {
                            select(item.id)
                        }
                    }
                }

                Spacer(minLength: 0)

                if shouldShowMoreApps {
                    Rectangle()
                        .fill(ModaTheme.separator)
                        .frame(height: 0.75)
                        .padding(.horizontal, 10)
                        .padding(.vertical, 8)

                    ModaSettingsNavRow(
                        item: ModaSettingsNavItem(
                            id: "moda-more-apps",
                            title: ModaDesignLocalization.localized("更多 Moda 应用", in: locale),
                            symbol: "square.grid.2x2",
                            group: .system,
                            hasBadge: false
                        ),
                        selected: isMoreAppsSelected
                    ) {
                        openMoreApps()
                    }
                    .padding(.bottom, 12)
                }
            }
            .focusable()
            .focusEffectDisabled()
            .onKeyPress(.upArrow) {
                moveSelection(by: -1)
            }
            .onKeyPress(.downArrow) {
                moveSelection(by: 1)
            }
        }
        .padding(.horizontal, 10)
        .frame(width: width)
        .frame(maxHeight: .infinity, alignment: .topLeading)
        .background {
            ModaVisualEffectView(
                material: .sidebar,
                blendingMode: .behindWindow,
                state: .followsWindowActiveState
            )
            // 系统侧栏材质偏暖灰，叠一层冷调底色，和右侧工作区保持同一色系。
            .overlay(ModaTheme.sidebarTint)
        }
        .sheet(isPresented: $showingMoreAppsSheet) {
            ModaMoreAppsSheet(
                store: ecosystemStore,
                locale: locale,
                allowsRemoteCatalog: allowsRemoteCatalog,
                onDismiss: { showingMoreAppsSheet = false }
            )
        }
    }

    private func select(_ id: ID) {
        selection = id
        onSelect?(id)
    }

    private func openMoreApps() {
        if let onSelectMoreApps {
            onSelectMoreApps()
        } else {
            showingMoreAppsSheet = true
        }
    }

    private func moveSelection(by delta: Int) -> KeyPress.Result {
        let ordered = ModaSettingsNavigation.orderedItems(items)
        let canNavigateMoreApps = shouldShowMoreApps && onSelectMoreApps != nil
        if isMoreAppsSelected {
            if delta < 0, let last = ordered.last {
                select(last.id)
            }
            return .handled
        }
        if delta > 0, canNavigateMoreApps, let last = ordered.last, selection == last.id {
            onSelectMoreApps?()
            return .handled
        }
        guard let next = ModaSettingsNavigation.adjacentID(in: items, current: selection, delta: delta) else {
            return .ignored
        }
        if next != selection {
            select(next)
        }
        return .handled
    }
}

private struct ModaSettingsNavRow<ID: Hashable>: View {
    let item: ModaSettingsNavItem<ID>
    let selected: Bool
    let action: () -> Void
    @ViewState private var hovered = false

    var body: some View {
        let shape = RoundedRectangle(cornerRadius: ModaRadius.control, style: .continuous)
        Button(action: action) {
            HStack(spacing: 8) {
                Image(systemName: item.symbol)
                    .font(.system(size: 14, weight: .medium))
                    .foregroundStyle(selected ? ModaTheme.accentText : ModaTheme.textPrimary)
                    .frame(width: 18)
                    .accessibilityHidden(true)
                Text(item.title)
                    .font(.system(size: 13, weight: selected ? .semibold : .medium))
                    .foregroundStyle(selected ? ModaTheme.selectedText : ModaTheme.textPrimary)
                    .lineLimit(1)
                    .truncationMode(.tail)
                Spacer(minLength: 4)
                if item.hasBadge {
                    Circle()
                        .fill(selected ? ModaTheme.accentText : ModaTheme.accent)
                        .frame(width: 6, height: 6)
                        .accessibilityHidden(true)
                }
            }
            .padding(.horizontal, 10)
            .frame(height: 32)
            .background(selected ? ModaTheme.selectedFill : hovered ? ModaTheme.surfaceWell : .clear, in: shape)
            .contentShape(shape)
        }
        .buttonStyle(.plain)
        .onHover { hovered = $0 }
        .accessibilityAddTraits(selected ? .isSelected : [])
        .help(item.title)
    }
}

@MainActor
private final class WeakWindowBox {
    weak var window: NSWindow?
}

private struct HostingWindowTracker: NSViewRepresentable {
    let box: WeakWindowBox

    final class ProbeView: NSView {
        weak var box: WeakWindowBox?

        override func viewDidMoveToWindow() {
            super.viewDidMoveToWindow()
            box?.window = window
        }
    }

    func makeNSView(context: Context) -> ProbeView {
        let view = ProbeView(frame: .zero)
        view.box = box
        return view
    }

    func updateNSView(_ nsView: ProbeView, context: Context) {
        nsView.box = box
        if let window = nsView.window {
            box.window = window
        }
    }
}

public struct ModaSettingsContainer<ID: Hashable, Content: View>: View {
    private static var scrollTopAnchorID: String { "moda-settings-scroll-top" }

    public let productSuffix: String
    public let brandPrefix: String
    public let appIcon: NSImage
    public let items: [ModaSettingsNavItem<ID>]
    @Binding public var selection: ID
    public let pageTitle: String
    public let pageSubtitle: String?
    public let sidebarWidth: CGFloat
    public let showsMoreApps: Bool
    public let allowsRemoteCatalog: Bool
    public let locale: ModaLocale
    public let ecosystemStore: ModaEcosystemStore?
    public let onSelect: ((ID) -> Void)?
    @ViewBuilder public let content: () -> Content
    @ViewState private var showingMoreApps = false
    @ViewState private var hostingWindowBox = WeakWindowBox()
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
        showsMoreApps: Bool = true,
        allowsRemoteCatalog: Bool = false,
        locale: ModaLocale = .shared,
        ecosystemStore: ModaEcosystemStore? = nil,
        onSelect: ((ID) -> Void)? = nil,
        @ViewBuilder content: @escaping () -> Content
    ) {
        ModaDesignLocalization.register()
        self.productSuffix = productSuffix
        self.brandPrefix = brandPrefix
        self.appIcon = appIcon ?? NSApplication.shared.applicationIconImage
        self.items = items
        self._selection = selection
        self.pageTitle = pageTitle
        self.pageSubtitle = pageSubtitle
        self.sidebarWidth = sidebarWidth
        self.showsMoreApps = showsMoreApps
        self.allowsRemoteCatalog = allowsRemoteCatalog
        self.locale = locale
        self.ecosystemStore = ecosystemStore
        self.onSelect = onSelect
        self.content = content
    }

    private var shouldShowMoreApps: Bool {
        showsMoreApps && !(ecosystemStore?.isCurrentAppHub ?? ModaEcosystemCatalog.isCurrentAppHub())
    }

    private var activeMoreApps: Bool {
        shouldShowMoreApps && showingMoreApps
    }

    public var body: some View {
        let activeTitle = activeMoreApps
            ? ModaDesignLocalization.localized("更多 Moda 应用", in: locale)
            : pageTitle
        let activeSubtitle: String? = activeMoreApps ? nil : pageSubtitle
        let transitionAnimation = ModaMotion.animation(ModaMotion.quick, reducedMotion: reducedMotion)

        HStack(spacing: 0) {
            ModaSettingsSidebar(
                productSuffix: productSuffix,
                brandPrefix: brandPrefix,
                appIcon: appIcon,
                items: items,
                selection: $selection,
                width: sidebarWidth,
                showsMoreApps: showsMoreApps,
                allowsRemoteCatalog: allowsRemoteCatalog,
                locale: locale,
                ecosystemStore: ecosystemStore,
                isMoreAppsSelected: activeMoreApps,
                onSelectMoreApps: {
                    showingMoreApps = true
                },
                onSelect: { id in
                    showingMoreApps = false
                    onSelect?(id)
                }
            )
            .animation(transitionAnimation, value: selection)
            .animation(transitionAnimation, value: activeMoreApps)

            Rectangle()
                .fill(ModaTheme.separator)
                .frame(width: 0.75)

            VStack(alignment: .leading, spacing: 0) {
                VStack(alignment: .leading, spacing: 0) {
                    // Fixed title height keeps the title aligned with the sidebar brand on every
                    // page, whether or not the page has a subtitle.
                    Text(activeTitle)
                        .font(ModaTypography.pageTitle)
                        .frame(height: ModaSettingsLayout.headingHeight)
                        .accessibilityAddTraits(.isHeader)
                    if let activeSubtitle, !activeSubtitle.isEmpty {
                        Text(activeSubtitle)
                            .font(ModaTypography.caption)
                            .foregroundStyle(ModaTheme.textSecondary)
                            .padding(.top, -6)
                    }
                }
                .frame(maxWidth: .infinity, alignment: .leading)
                .padding(.top, ModaSettingsLayout.titleBarHeight)
                .padding(.bottom, 10)
                .animation(transitionAnimation, value: selection)
                .animation(transitionAnimation, value: activeMoreApps)

                ScrollViewReader { proxy in
                    ScrollView {
                        VStack(alignment: .leading, spacing: ModaSpacing.lg) {
                            if activeMoreApps {
                                ModaMoreAppsView(
                                    store: ecosystemStore,
                                    locale: locale,
                                    allowsRemoteCatalog: allowsRemoteCatalog
                                )
                            } else {
                                content()
                            }
                        }
                        .frame(maxWidth: .infinity, alignment: .topLeading)
                        .id(Self.scrollTopAnchorID)
                        .padding(.bottom, 20)
                    }
                    .scrollBounceBehavior(.basedOnSize)
                    .scrollIndicators(.automatic)
                    .onChange(of: selection) { _, _ in
                        showingMoreApps = false
                        scrollToTop(proxy)
                    }
                    .onChange(of: showingMoreApps) { _, _ in
                        scrollToTop(proxy)
                    }
                }
            }
            .padding(.horizontal, ModaSettingsLayout.contentInset)
            .frame(maxWidth: .infinity, maxHeight: .infinity, alignment: .topLeading)
            .background(ModaTheme.surfaceWindow)
            .environment(\.modaOpenMoreApps, shouldShowMoreApps ? { showingMoreApps = true } : nil)
        }
        .foregroundStyle(ModaTheme.textPrimary)
        .tint(ModaTheme.accentFill)
        .background(HostingWindowTracker(box: hostingWindowBox).allowsHitTesting(false))
        .onReceive(NotificationCenter.default.publisher(for: ModaSettingsWindow.didSelectTabIndexNotification)) { notification in
            guard let senderWindow = notification.object as? NSWindow,
                  let hostingWindow = hostingWindowBox.window,
                  senderWindow === hostingWindow else {
                return
            }
            if showingMoreApps {
                showingMoreApps = false
            }
        }
        .ignoresSafeArea()
    }

    private func scrollToTop(_ proxy: ScrollViewProxy) {
        if reducedMotion {
            proxy.scrollTo(Self.scrollTopAnchorID, anchor: .top)
        } else {
            withAnimation(ModaMotion.quick) {
                proxy.scrollTo(Self.scrollTopAnchorID, anchor: .top)
            }
        }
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
        let shape = RoundedRectangle(cornerRadius: ModaRadius.card, style: .continuous)
        VStack(alignment: .leading, spacing: 0) {
            content
        }
        .frame(maxWidth: .infinity, alignment: .leading)
        .padding(.horizontal, paddingHorizontal)
        .padding(.vertical, paddingVertical)
        .background(ModaTheme.surfaceElevated, in: shape)
        .overlay(shape.strokeBorder(ModaTheme.separator, lineWidth: 0.75))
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
        VStack(alignment: .leading, spacing: ModaSpacing.xs) {
            VStack(alignment: .leading, spacing: 2) {
                Text(title)
                    .font(ModaTypography.sectionTitle)
                    .accessibilityAddTraits(.isHeader)
                if let subtitle, !subtitle.isEmpty {
                    Text(subtitle)
                        .font(ModaTypography.caption)
                        .foregroundStyle(ModaTheme.textSecondary)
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
    public let leadingInset: CGFloat

    public init(leadingInset: CGFloat = 0) {
        self.leadingInset = leadingInset
    }

    public init(hasIcon: Bool) {
        self.leadingInset = hasIcon ? ModaSettingsLayout.iconLeadingInset : 0
    }

    public var body: some View {
        Rectangle()
            .fill(ModaTheme.separator)
            .frame(height: 0.75)
            .padding(.leading, leadingInset)
    }
}

public struct ModaSettingRow<Control: View>: View {
    public let title: String
    public let symbol: String?
    public let detail: String?
    @ViewBuilder public let control: Control

    public init(
        _ title: String,
        _ symbol: String? = nil,
        detail: String? = nil,
        @ViewBuilder control: () -> Control
    ) {
        self.title = title
        self.symbol = symbol
        self.detail = detail
        self.control = control()
    }

    public var body: some View {
        HStack(spacing: ModaSpacing.md) {
            if let symbol, !symbol.isEmpty {
                Image(systemName: symbol)
                    .font(.system(size: 15, weight: .medium))
                    .foregroundStyle(ModaTheme.textSecondary)
                    .frame(width: 23)
                    .accessibilityHidden(true)
            }

            VStack(alignment: .leading, spacing: 2) {
                Text(title)
                    .font(ModaTypography.rowTitle)
                if let detail, !detail.isEmpty {
                    Text(detail)
                        .font(ModaTypography.caption)
                        .foregroundStyle(ModaTheme.textSecondary)
                        .fixedSize(horizontal: false, vertical: true)
                }
            }

            Spacer(minLength: ModaSpacing.sm)
            control
                .fixedSize(horizontal: true, vertical: false)
                .layoutPriority(1)
        }
        .padding(.vertical, 6)
        .frame(minHeight: ModaSettingsLayout.rowMinHeight)
        .toggleStyle(.modaSwitch)
        .controlSize(.regular)
    }
}
