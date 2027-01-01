import AppKit
@preconcurrency import ObjectiveC

internal enum ModaAppMenuLocalization {
    static let table = ModaModuleLocalization(
        domain: "ModaAppMenu",
        english: [
            "编辑": "Edit",
            "撤销": "Undo",
            "重做": "Redo",
            "剪切": "Cut",
            "拷贝": "Copy",
            "粘贴": "Paste",
            "删除": "Delete",
            "全选": "Select All",
            "窗口": "Window",
            "最小化": "Minimize",
            "缩放": "Zoom",
            "关闭窗口": "Close Window",
            "前置全部窗口": "Bring All to Front",
            "帮助": "Help",
            "%@ 帮助": "%@ Help",
            "关于 %@": "About %@",
            "检查更新…": "Check for Updates…",
            "设置…": "Settings…",
            "隐藏 %@": "Hide %@",
            "隐藏其他": "Hide Others",
            "全部显示": "Show All",
            "退出 %@": "Quit %@",
        ],
        translations: [
            .japanese: [
                "编辑": "編集",
                "撤销": "取り消す",
                "重做": "やり直す",
                "剪切": "カット",
                "拷贝": "コピー",
                "粘贴": "ペースト",
                "删除": "削除",
                "全选": "すべてを選択",
                "窗口": "ウインドウ",
                "最小化": "しまう",
                "缩放": "拡大/縮小",
                "关闭窗口": "ウインドウを閉じる",
                "前置全部窗口": "すべてを手前に移動",
                "帮助": "ヘルプ",
                "%@ 帮助": "%@ ヘルプ",
                "关于 %@": "%@ について",
                "检查更新…": "アップデートを確認…",
                "设置…": "設定…",
                "隐藏 %@": "%@ を非表示",
                "隐藏其他": "ほかを非表示",
                "全部显示": "すべてを表示",
                "退出 %@": "%@ を終了",
            ],
            .hungarian: [
                "编辑": "Szerkesztés",
                "撤销": "Visszavonás",
                "重做": "Újra",
                "剪切": "Kivágás",
                "拷贝": "Másolás",
                "粘贴": "Beillesztés",
                "删除": "Törlés",
                "全选": "Összes kijelölése",
                "窗口": "Ablak",
                "最小化": "Kis méret",
                "缩放": "Nagyítás",
                "关闭窗口": "Ablak bezárása",
                "前置全部窗口": "Összes előtérbe hozása",
                "帮助": "Súgó",
                "%@ 帮助": "%@ súgó",
                "关于 %@": "A(z) %@ névjegye",
                "检查更新…": "Frissítések keresése…",
                "设置…": "Beállítások…",
                "隐藏 %@": "%@ elrejtése",
                "隐藏其他": "Többi elrejtése",
                "全部显示": "Összes megjelenítése",
                "退出 %@": "Kilépés: %@",
            ],
        ]
    )

    static func localized(_ key: String, in locale: ModaLocale = .shared) -> String {
        table.localized(key, in: locale)
    }

    static func format(_ key: String, in locale: ModaLocale = .shared, _ arguments: CVarArg...) -> String {
        table.format(key, in: locale, arguments: arguments)
    }
}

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
        let editMenu = makeStandardMenu(ModaAppMenuLocalization.localized("编辑", in: locale), [
            (ModaAppMenuLocalization.localized("撤销", in: locale), Selector(("undo:")), "z", [.command]),
            (ModaAppMenuLocalization.localized("重做", in: locale), Selector(("redo:")), "z", [.command, .shift]), nil,
            (ModaAppMenuLocalization.localized("剪切", in: locale), #selector(NSText.cut(_:)), "x", [.command]),
            (ModaAppMenuLocalization.localized("拷贝", in: locale), #selector(NSText.copy(_:)), "c", [.command]),
            (ModaAppMenuLocalization.localized("粘贴", in: locale), #selector(NSText.paste(_:)), "v", [.command]),
            (ModaAppMenuLocalization.localized("删除", in: locale), #selector(NSText.delete(_:)), "", []),
            (ModaAppMenuLocalization.localized("全选", in: locale), #selector(NSText.selectAll(_:)), "a", [.command]),
        ])
        let windowMenu = makeStandardMenu(ModaAppMenuLocalization.localized("窗口", in: locale), [
            (ModaAppMenuLocalization.localized("最小化", in: locale), #selector(NSWindow.performMiniaturize(_:)), "m", [.command]),
            (ModaAppMenuLocalization.localized("缩放", in: locale), #selector(NSWindow.performZoom(_:)), "", []),
            (ModaAppMenuLocalization.localized("关闭窗口", in: locale), #selector(NSWindow.performClose(_:)), "w", [.command]), nil,
            (ModaAppMenuLocalization.localized("前置全部窗口", in: locale), #selector(NSApplication.arrangeInFront(_:)), "", []),
        ])
        let helpMenu = NSMenu(title: ModaAppMenuLocalization.localized("帮助", in: locale))
        helpMenu.addItem(menuItem(ModaAppMenuLocalization.format("%@ 帮助", in: locale, appName),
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
        menu.addItem(menuItem(ModaAppMenuLocalization.format("关于 %@", in: locale, appName),
                              selector: #selector(NSApplication.orderFrontStandardAboutPanel(_:)), closure: onAbout))
        if let onCheckForUpdates { menu.addItem(menuItem(ModaAppMenuLocalization.localized("检查更新…", in: locale), closure: onCheckForUpdates)) }
        appMenuExtras.forEach { menu.addItem(makeItem($0)) }
        if includeSettingsItem {
            menu.addItem(.separator())
            menu.addItem(menuItem(ModaAppMenuLocalization.localized("设置…", in: locale), key: ",", isEnabled: onSettings != nil, closure: onSettings))
        }
        menu.addItem(.separator())
        menu.addItem(menuItem(ModaAppMenuLocalization.format("隐藏 %@", in: locale, appName), key: "h", selector: #selector(NSApplication.hide(_:))))
        menu.addItem(menuItem(ModaAppMenuLocalization.localized("隐藏其他", in: locale), key: "h", mods: [.option, .command], selector: #selector(NSApplication.hideOtherApplications(_:))))
        menu.addItem(menuItem(ModaAppMenuLocalization.localized("全部显示", in: locale), selector: #selector(NSApplication.unhideAllApplications(_:))))
        menu.addItem(.separator())
        menu.addItem(menuItem(ModaAppMenuLocalization.format("退出 %@", in: locale, appName), key: "q",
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
