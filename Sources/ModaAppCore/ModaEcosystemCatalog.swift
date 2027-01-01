import Foundation

public struct ModaEcosystemProduct: Identifiable, Codable, Equatable, Hashable, Sendable {
    public let productID: String
    public let slug: String
    public let bundleID: String
    public let displayName: String
    public let brandPrefix: String
    public let productSuffix: String
    public let summaryEN: String
    public let summaryZH: String
    public let localizedSummaries: [String: String]?
    public let symbolName: String
    public let iconResourceName: String?
    public let iconURL: URL?
    public let websiteURL: URL?
    public let isHub: Bool

    public var id: String { productID }

    public init(
        productID: String,
        slug: String,
        bundleID: String,
        displayName: String,
        brandPrefix: String,
        productSuffix: String,
        summaryEN: String,
        summaryZH: String,
        localizedSummaries: [String: String]? = nil,
        symbolName: String,
        iconResourceName: String? = nil,
        iconURL: URL? = nil,
        websiteURL: URL? = nil,
        isHub: Bool = false
    ) {
        self.productID = productID
        self.slug = slug
        self.bundleID = bundleID
        self.displayName = displayName
        self.brandPrefix = brandPrefix
        self.productSuffix = productSuffix
        self.summaryEN = summaryEN
        self.summaryZH = summaryZH
        self.localizedSummaries = localizedSummaries
        self.symbolName = symbolName
        self.iconResourceName = iconResourceName
        self.iconURL = iconURL
        self.websiteURL = websiteURL
        self.isHub = isHub
    }

    public func summary(in locale: ModaLocale = .shared) -> String {
        if let translated = localizedSummaries?[locale.language.rawValue], !translated.isEmpty {
            return translated
        }
        if locale.language == .chinese {
            return summaryZH.isEmpty ? summaryEN : summaryZH
        }
        return summaryEN.isEmpty ? summaryZH : summaryEN
    }
}

public enum ModaEcosystemCatalog {
    public static let hub = ModaEcosystemProduct(
        productID: "moda.hub",
        slug: "modahub",
        bundleID: "com.modainnovation.modahub",
        displayName: "Moda Hub",
        brandPrefix: "Moda ",
        productSuffix: "Hub",
        summaryEN: "Install and update every Moda app in one place",
        summaryZH: "一站安装与集中更新全部 Moda 应用",
        localizedSummaries: [
            "ja": "すべての Moda アプリを一括インストール・更新",
            "hu": "Minden Moda alkalmazás telepítése és frissítése egy helyen",
        ],
        symbolName: "square.grid.2x2",
        iconResourceName: "moda-icon-modahub",
        iconURL: nil,
        websiteURL: URL(string: "https://modainnovation.com/downloads"),
        isHub: true
    )

    public static let apps: [ModaEcosystemProduct] = [
        ModaEcosystemProduct(
            productID: "moda.shot",
            slug: "modashot",
            bundleID: "com.modashot.capture",
            displayName: "modaShot",
            brandPrefix: "moda",
            productSuffix: "Shot",
            summaryEN: "Screen capture and recording for Mac",
            summaryZH: "屏幕截图、标注与录屏工具",
            localizedSummaries: [
                "ja": "Mac 向けスクリーンショット・注釈・画面収録",
                "hu": "Képernyőkép-készítés, jelölés és rögzítés Macre",
            ],
            symbolName: "camera.viewfinder",
            iconResourceName: "moda-icon-modashot",
            iconURL: URL(string: "https://modainnovation.com/modashot/icon.png"),
            websiteURL: URL(string: "https://modainnovation.com/modashot"),
            isHub: false
        ),
        ModaEcosystemProduct(
            productID: "moda.paste",
            slug: "modapaste",
            bundleID: "com.modainnovation.modapaste",
            displayName: "modaPaste",
            brandPrefix: "moda",
            productSuffix: "Paste",
            summaryEN: "Clipboard history for Mac",
            summaryZH: "剪贴板历史记录与快捷粘贴",
            localizedSummaries: [
                "ja": "Mac 向けクリップボード履歴とクイックペースト",
                "hu": "Vágólap-előzmények és gyors beillesztés Macre",
            ],
            symbolName: "doc.on.clipboard",
            iconResourceName: "moda-icon-modapaste",
            iconURL: URL(string: "https://modainnovation.com/modapaste/icon.png"),
            websiteURL: URL(string: "https://modainnovation.com/modapaste"),
            isHub: false
        ),
        ModaEcosystemProduct(
            productID: "moda.bar",
            slug: "modabar",
            bundleID: "com.modainnovation.modabar",
            displayName: "modaBar",
            brandPrefix: "moda",
            productSuffix: "Bar",
            summaryEN: "Menu bar manager for Mac",
            summaryZH: "整理与收纳 Mac 菜单栏图标",
            localizedSummaries: [
                "ja": "Mac のメニューバーアイコンを整理・収納",
                "hu": "Menüsor-kezelő és ikonrendező Macre",
            ],
            symbolName: "menubar.rectangle",
            iconResourceName: "moda-icon-modabar",
            iconURL: URL(string: "https://modainnovation.com/modabar/icon.png"),
            websiteURL: URL(string: "https://modainnovation.com/modabar"),
            isHub: false
        ),
        ModaEcosystemProduct(
            productID: "moda.tile",
            slug: "modatile",
            bundleID: "com.modainnovation.modatile",
            displayName: "modaTile",
            brandPrefix: "moda",
            productSuffix: "Tile",
            summaryEN: "Window tiling for Mac",
            summaryZH: "窗口分屏与快捷键布局管理",
            localizedSummaries: [
                "ja": "Mac 向けウインドウ分割とレイアウト管理",
                "hu": "Ablakrendezés és gyorsbillentyűs elrendezés Macre",
            ],
            symbolName: "rectangle.split.2x2",
            iconResourceName: "moda-icon-modatile",
            iconURL: URL(string: "https://modainnovation.com/modatile/icon.png"),
            websiteURL: URL(string: "https://modainnovation.com/modatile"),
            isHub: false
        ),
        ModaEcosystemProduct(
            productID: "moda.nitor",
            slug: "modanitor",
            bundleID: "com.modainnovation.modanitor",
            displayName: "modaNitor",
            brandPrefix: "moda",
            productSuffix: "Nitor",
            summaryEN: "Diagnostics for Mac",
            summaryZH: "查清 Mac 为什么变慢、不休眠",
            localizedSummaries: [
                "ja": "Mac の動作低下やスリープしない原因を診断",
                "hu": "Mac diagnosztika: lassulás és alvásgátlás okai",
            ],
            symbolName: "waveform.path.ecg",
            iconResourceName: "moda-icon-modanitor",
            iconURL: URL(string: "https://modainnovation.com/modanitor/icon.png"),
            websiteURL: URL(string: "https://modainnovation.com/modanitor"),
            isHub: false
        ),
        ModaEcosystemProduct(
            productID: "moda.clean",
            slug: "modaclean",
            bundleID: "com.modainnovation.modaclean",
            displayName: "modaClean",
            brandPrefix: "moda",
            productSuffix: "Clean",
            summaryEN: "Clean up after AI agents",
            summaryZH: "清理 AI Agent 留下的文件",
            localizedSummaries: [
                "ja": "AI エージェントが残したファイルを整理",
                "hu": "AI-ügynökök által hagyott fájlok tisztítása",
            ],
            symbolName: "sparkles",
            iconResourceName: "moda-icon-modaclean",
            iconURL: URL(string: "https://modainnovation.com/modaclean/icon.png"),
            websiteURL: URL(string: "https://modainnovation.com/modaclean"),
            isHub: false
        ),
        ModaEcosystemProduct(
            productID: "moda.zip",
            slug: "modazip",
            bundleID: "com.modainnovation.modazip",
            displayName: "modaZip",
            brandPrefix: "moda",
            productSuffix: "Zip",
            summaryEN: "Preview, extract and create archives on Mac",
            summaryZH: "预览、解压和创建压缩包",
            localizedSummaries: [
                "ja": "アーカイブのプレビュー・展開・作成",
                "hu": "Archívumok előnézete, kibontása és létrehozása Macen",
            ],
            symbolName: "archivebox",
            iconResourceName: "moda-icon-modazip",
            iconURL: URL(string: "https://modainnovation.com/modazip/icon.png"),
            websiteURL: URL(string: "https://modainnovation.com/modazip"),
            isHub: false
        ),
        ModaEcosystemProduct(
            productID: "moda.todo",
            slug: "modatodo",
            bundleID: "com.modainnovation.modatodo",
            displayName: "modaTodo",
            brandPrefix: "moda",
            productSuffix: "Todo",
            summaryEN: "Capture to-dos and keep one in view",
            summaryZH: "从菜单栏记录待办，用桌面浮条查看当前任务",
            localizedSummaries: [
                "ja": "メニューバーでタスクを記録し、現在の作業を常に表示",
                "hu": "Teendők rögzítése a menüsorból és az aktív feladat követése",
            ],
            symbolName: "checkmark.circle",
            iconResourceName: "moda-icon-modatodo",
            iconURL: URL(string: "https://modainnovation.com/modatodo/icon.png"),
            websiteURL: URL(string: "https://modainnovation.com/modatodo"),
            isHub: false
        ),
    ]

    public static let builtinProducts: [ModaEcosystemProduct] = [hub] + apps

    public static func affinityOrder(for currentSlug: String) -> [String] {
        switch currentSlug.trimmingCharacters(in: .whitespacesAndNewlines).lowercased() {
        case "modashot":
            ["modapaste", "modabar", "modatile", "modazip", "modaclean", "modanitor", "modatodo"]
        case "modapaste":
            ["modashot", "modatile", "modabar", "modazip", "modaclean", "modanitor", "modatodo"]
        case "modabar":
            ["modatile", "modanitor", "modashot", "modapaste", "modaclean", "modazip", "modatodo"]
        case "modatile":
            ["modabar", "modapaste", "modashot", "modanitor", "modazip", "modaclean", "modatodo"]
        case "modaclean":
            ["modanitor", "modazip", "modabar", "modashot", "modapaste", "modatile", "modatodo"]
        case "modanitor":
            ["modaclean", "modabar", "modatile", "modazip", "modashot", "modapaste", "modatodo"]
        case "modazip":
            ["modaclean", "modapaste", "modashot", "modatile", "modabar", "modanitor", "modatodo"]
        case "modatodo":
            ["modapaste", "modashot", "modatile", "modabar", "modanitor", "modaclean", "modazip"]
        default:
            ["modashot", "modapaste", "modabar", "modatile", "modanitor", "modaclean", "modazip", "modatodo"]
        }
    }

    public static func currentProduct(
        bundleID: String? = Bundle.main.bundleIdentifier,
        in products: [ModaEcosystemProduct] = builtinProducts
    ) -> ModaEcosystemProduct? {
        guard let normalized = bundleID?.trimmingCharacters(in: .whitespacesAndNewlines).lowercased(),
              !normalized.isEmpty else {
            return nil
        }
        return products.first { $0.bundleID.lowercased() == normalized }
    }

    public static func isCurrentAppHub(bundleID: String? = Bundle.main.bundleIdentifier) -> Bool {
        currentProduct(bundleID: bundleID)?.isHub == true
    }

    /// Preserves all builtin entries (including curated copy, icon names, and ordering)
    /// while appending any newly published remote products not yet known to this binary.
    public static func mergeCatalog(
        builtin: [ModaEcosystemProduct] = builtinProducts,
        remote: [ModaEcosystemProduct]
    ) -> [ModaEcosystemProduct] {
        var merged = builtin
        var seenIDs = Set(builtin.map { $0.productID.lowercased() })
        var seenBundleIDs = Set(builtin.map { $0.bundleID.lowercased() })
        var seenSlugs = Set(builtin.map { $0.slug.lowercased() })

        for candidate in remote {
            let pid = candidate.productID.trimmingCharacters(in: .whitespacesAndNewlines).lowercased()
            let bid = candidate.bundleID.trimmingCharacters(in: .whitespacesAndNewlines).lowercased()
            let slug = candidate.slug.trimmingCharacters(in: .whitespacesAndNewlines).lowercased()
            guard !pid.isEmpty, !bid.isEmpty, !slug.isEmpty else { continue }
            guard !seenIDs.contains(pid),
                  !seenBundleIDs.contains(bid),
                  !seenSlugs.contains(slug) else {
                continue
            }
            seenIDs.insert(pid)
            seenBundleIDs.insert(bid)
            seenSlugs.insert(slug)
            merged.append(candidate)
        }
        return merged
    }

    internal static func brandParts(for displayName: String) -> (prefix: String, suffix: String) {
        if displayName.hasPrefix("Moda "), displayName.count > 5 {
            return ("Moda ", String(displayName.dropFirst(5)))
        }
        let lowered = displayName.lowercased()
        if lowered.hasPrefix("moda"), displayName.count > 4 {
            let splitIndex = displayName.index(displayName.startIndex, offsetBy: 4)
            return (String(displayName[..<splitIndex]), String(displayName[splitIndex...]))
        }
        return ("", displayName)
    }
}
