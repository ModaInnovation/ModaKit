import AppKit
@preconcurrency import ObjectiveC

private enum ModaMenuAssociatedKeys {
    static let target: StaticString = "ModaKit.ModaMenuClosureTarget"
}

@MainActor
private final class ModaMenuClosureTarget: NSObject, NSMenuItemValidation {
    let action: @MainActor () -> Void
    let isEnabledProvider: (@MainActor () -> Bool)?
    init(isEnabledProvider: (@MainActor () -> Bool)? = nil, _ action: @escaping @MainActor () -> Void) {
        self.isEnabledProvider = isEnabledProvider; self.action = action
    }
    func validateMenuItem(_ menuItem: NSMenuItem) -> Bool { isEnabledProvider?() ?? menuItem.isEnabled }
    @objc func invoke(_ sender: Any?) {
        if let item = sender as? NSMenuItem { guard validateMenuItem(item) else { return } }
        else if let isEnabledProvider, !isEnabledProvider() { return }
        action()
    }
}

public struct ModaMenuItemSpec {
    public let title: String, keyEquivalent: String, modifiers: NSEvent.ModifierFlags
    public let icon: NSImage?, isEnabled: Bool, isSeparator: Bool
    public let isEnabledProvider: (@MainActor () -> Bool)?
    public let submenu: ModaMenuSpec?, action: (@MainActor () -> Void)?

    public static var separator: ModaMenuItemSpec {
        ModaMenuItemSpec(
            title: "", keyEquivalent: "", modifiers: [], icon: nil,
            isEnabled: false, isSeparator: true, isEnabledProvider: nil, submenu: nil, action: nil
        )
    }
    public static func item(
        _ title: String, keyEquivalent: String = "", modifiers: NSEvent.ModifierFlags = [.command],
        icon: NSImage? = nil, isEnabled: Bool = true,
        action: (@MainActor () -> Void)? = nil,
        isEnabledProvider: (@MainActor () -> Bool)? = nil
    ) -> ModaMenuItemSpec {
        ModaMenuItemSpec(
            title: title, keyEquivalent: keyEquivalent, modifiers: modifiers,
            icon: icon, isEnabled: isEnabled, isSeparator: false,
            isEnabledProvider: isEnabledProvider, submenu: nil, action: action
        )
    }
    public static func submenu(_ spec: ModaMenuSpec, icon: NSImage? = nil) -> ModaMenuItemSpec {
        ModaMenuItemSpec(
            title: spec.title, keyEquivalent: "", modifiers: [],
            icon: icon, isEnabled: true, isSeparator: false,
            isEnabledProvider: nil, submenu: spec, action: nil
        )
    }
}

public struct ModaMenuSpec {
    public let title: String, items: [ModaMenuItemSpec]
    public init(title: String, items: [ModaMenuItemSpec]) { self.title = title; self.items = items }
}

public struct ModaBuiltMainMenu {
    public let mainMenu, appMenu, editMenu, windowMenu, helpMenu: NSMenu
}

@MainActor
public struct ModaAppMenuBuilder {
    public let appName: String, locale: ModaLocale, includeSettingsItem: Bool
    public let onAbout, onCheckForUpdates, onSettings, onHelp, onQuit: (@MainActor () -> Void)?
    public let appMenuExtras, helpMenuItems: [ModaMenuItemSpec]
    public let customSubmenus: [ModaMenuSpec]

    public init(
        appName: String, locale: ModaLocale = .shared, includeSettingsItem: Bool = true,
        onAbout: (@MainActor () -> Void)? = nil, onCheckForUpdates: (@MainActor () -> Void)? = nil,
        onSettings: (@MainActor () -> Void)? = nil, onHelp: (@MainActor () -> Void)? = nil,
        onQuit: (@MainActor () -> Void)? = nil, appMenuExtras: [ModaMenuItemSpec] = [],
        customSubmenus: [ModaMenuSpec] = [], helpMenuItems: [ModaMenuItemSpec] = []
    ) {
        self.appName = appName; self.locale = locale; self.includeSettingsItem = includeSettingsItem
        self.onAbout = onAbout; self.onCheckForUpdates = onCheckForUpdates; self.onSettings = onSettings
        self.onHelp = onHelp; self.onQuit = onQuit; self.appMenuExtras = appMenuExtras
        self.customSubmenus = customSubmenus; self.helpMenuItems = helpMenuItems
    }

    public func buildMenuSet() -> ModaBuiltMainMenu {
        let mainMenu = NSMenu(), appMenu = makeAppMenu()
        let editMenu = makeStandardMenu(locale.string("编辑", "Edit"), [
            (locale.string("撤销", "Undo"), Selector(("undo:")), "z", [.command]),
            (locale.string("重做", "Redo"), Selector(("redo:")), "z", [.command, .shift]), nil,
            (locale.string("剪切", "Cut"), #selector(NSText.cut(_:)), "x", [.command]),
            (locale.string("拷贝", "Copy"), #selector(NSText.copy(_:)), "c", [.command]),
            (locale.string("粘贴", "Paste"), #selector(NSText.paste(_:)), "v", [.command]),
            (locale.string("删除", "Delete"), #selector(NSText.delete(_:)), "", []),
            (locale.string("全选", "Select All"), #selector(NSText.selectAll(_:)), "a", [.command]),
        ])
        let windowMenu = makeStandardMenu(locale.string("窗口", "Window"), [
            (locale.string("最小化", "Minimize"), #selector(NSWindow.performMiniaturize(_:)), "m", [.command]),
            (locale.string("缩放", "Zoom"), #selector(NSWindow.performZoom(_:)), "", []),
            (locale.string("关闭窗口", "Close Window"), #selector(NSWindow.performClose(_:)), "w", [.command]), nil,
            (locale.string("前置全部窗口", "Bring All to Front"), #selector(NSApplication.arrangeInFront(_:)), "", []),
        ])
        let helpMenu = NSMenu(title: locale.string("帮助", "Help"))
        helpMenu.addItem(menuItem(locale.string("\(appName) 帮助", "\(appName) Help"),
                                  selector: #selector(NSApplication.showHelp(_:)), closure: onHelp))
        if !helpMenuItems.isEmpty { helpMenu.addItem(.separator()); helpMenuItems.forEach { helpMenu.addItem(makeItem($0)) } }

        append(appMenu, title: appName, to: mainMenu)
        append(editMenu, title: editMenu.title, to: mainMenu)
        customSubmenus.forEach { append(makeMenu($0), title: $0.title, to: mainMenu) }
        append(windowMenu, title: windowMenu.title, to: mainMenu)
        append(helpMenu, title: helpMenu.title, to: mainMenu)
        return ModaBuiltMainMenu(mainMenu: mainMenu, appMenu: appMenu, editMenu: editMenu, windowMenu: windowMenu, helpMenu: helpMenu)
    }

    public func build() -> NSMenu { buildMenuSet().mainMenu }

    @discardableResult
    public func install(on application: NSApplication? = nil) -> ModaBuiltMainMenu {
        let app = application ?? .shared, built = buildMenuSet()
        app.mainMenu = built.mainMenu; app.windowsMenu = built.windowMenu; app.helpMenu = built.helpMenu
        return built
    }

    private func makeAppMenu() -> NSMenu {
        let menu = NSMenu(title: appName)
        menu.addItem(menuItem(locale.string("关于 \(appName)", "About \(appName)"),
                              selector: #selector(NSApplication.orderFrontStandardAboutPanel(_:)), closure: onAbout))
        if let onCheckForUpdates { menu.addItem(menuItem(locale.string("检查更新…", "Check for Updates…"), closure: onCheckForUpdates)) }
        appMenuExtras.forEach { menu.addItem(makeItem($0)) }
        if includeSettingsItem {
            menu.addItem(.separator())
            menu.addItem(menuItem(locale.string("设置…", "Settings…"), key: ",", isEnabled: onSettings != nil, closure: onSettings))
        }
        menu.addItem(.separator())
        menu.addItem(menuItem(locale.string("隐藏 \(appName)", "Hide \(appName)"), key: "h", selector: #selector(NSApplication.hide(_:))))
        menu.addItem(menuItem(locale.string("隐藏其他", "Hide Others"), key: "h", mods: [.option, .command], selector: #selector(NSApplication.hideOtherApplications(_:))))
        menu.addItem(menuItem(locale.string("全部显示", "Show All"), selector: #selector(NSApplication.unhideAllApplications(_:))))
        menu.addItem(.separator())
        menu.addItem(menuItem(locale.string("退出 \(appName)", "Quit \(appName)"), key: "q",
                              selector: #selector(NSApplication.terminate(_:)), closure: onQuit))
        return menu
    }

    private func makeStandardMenu(_ title: String, _ entries: [(String, Selector, String, NSEvent.ModifierFlags)?]) -> NSMenu {
        let menu = NSMenu(title: title)
        for entry in entries {
            guard let (label, sel, key, mods) = entry else { menu.addItem(.separator()); continue }
            menu.addItem(menuItem(label, key: key, mods: mods, selector: sel))
        }
        return menu
    }

    private func makeMenu(_ spec: ModaMenuSpec) -> NSMenu {
        let menu = NSMenu(title: spec.title); spec.items.forEach { menu.addItem(makeItem($0)) }; return menu
    }

    private func makeItem(_ spec: ModaMenuItemSpec) -> NSMenuItem {
        if spec.isSeparator { return .separator() }
        let item = menuItem(spec.title, key: spec.keyEquivalent, mods: spec.modifiers,
                            isEnabled: spec.isEnabled, isEnabledProvider: spec.isEnabledProvider,
                            closure: spec.submenu == nil ? spec.action : nil)
        item.image = spec.icon
        if let submenu = spec.submenu { item.submenu = makeMenu(submenu) }
        return item
    }

    private func menuItem(
        _ title: String, key: String = "", mods: NSEvent.ModifierFlags = [.command],
        selector: Selector? = nil, isEnabled: Bool = true,
        isEnabledProvider: (@MainActor () -> Bool)? = nil, closure: (@MainActor () -> Void)? = nil
    ) -> NSMenuItem {
        let item = NSMenuItem(title: title, action: selector, keyEquivalent: key)
        item.keyEquivalentModifierMask = key.isEmpty ? [] : mods
        item.isEnabled = isEnabled
        if let closure {
            let target = ModaMenuClosureTarget(isEnabledProvider: isEnabledProvider, closure)
            item.target = target; item.action = #selector(ModaMenuClosureTarget.invoke(_:))
            objc_setAssociatedObject(item, ModaMenuAssociatedKeys.target.utf8Start, target, .OBJC_ASSOCIATION_RETAIN_NONATOMIC)
        }
        return item
    }

    private func append(_ submenu: NSMenu, title: String, to mainMenu: NSMenu) {
        let item = NSMenuItem(title: title, action: nil, keyEquivalent: ""); item.submenu = submenu; mainMenu.addItem(item)
    }
}
