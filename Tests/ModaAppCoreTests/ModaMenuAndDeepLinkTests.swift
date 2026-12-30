import AppKit
import Foundation
import os
import Testing
@testable import ModaAppCore

@Suite("ModaMenuAndDeepLink", .serialized)
struct ModaMenuAndDeepLinkTests {
    @Test("ModaAppMenuBuilder produces EN and ZH localized menus, key equivalents, and retained closures")
    @MainActor
    func menuBuilderLocalizationKeysAndClosures() {
        _ = NSApplication.shared
        let suite = "ModaMenuBuilderTests.\(UUID().uuidString)"
        let defaults = UserDefaults(suiteName: suite)!
        defer { defaults.removePersistentDomain(forName: suite) }

        let en = ModaLocale(defaults: defaults, preferredLanguages: { ["en-US"] }, observeSystemLocaleChanges: false)
        var events: [String] = []

        var disabledFired = false
        var dynamicAllowed = false
        var dynamicFired = 0
        let builtEN: ModaBuiltMainMenu = {
            let builder = ModaAppMenuBuilder(
                appName: "ModaShot",
                locale: en,
                onAbout: { events.append("about") },
                onCheckForUpdates: { events.append("updates") },
                onSettings: { events.append("settings") },
                onHelp: { events.append("help") },
                onQuit: { events.append("quit") },
                appMenuExtras: [
                    .item("Diagnostics", keyEquivalent: "d", modifiers: [.command, .shift]) { events.append("diag") },
                    .item("Disabled Action", isEnabled: false) { disabledFired = true },
                    .item("Dynamic Action", action: { dynamicFired += 1 }, isEnabledProvider: { dynamicAllowed }),
                ],
                customSubmenus: [
                    ModaMenuSpec(title: "Capture", items: [
                        .item("Region", keyEquivalent: "4", modifiers: [.command, .shift]) { events.append("region") },
                        .separator,
                        .submenu(ModaMenuSpec(title: "Export", items: [.item("PNG") { events.append("png") }])),
                    ])
                ],
                helpMenuItems: [.item("Release Notes") { events.append("notes") }]
            )
            return builder.buildMenuSet()
        }()

        // Main menu order: App, Edit, Capture, Window, Help
        #expect(builtEN.mainMenu.items.map(\.title) == ["ModaShot", "Edit", "Capture", "Window", "Help"])

        // Verify standard key equivalents
        func item(in menu: NSMenu, key: String, modifiers: NSEvent.ModifierFlags) -> NSMenuItem? {
            menu.items.first { $0.keyEquivalent == key && $0.keyEquivalentModifierMask == modifiers }
        }
        #expect(item(in: builtEN.appMenu, key: "q", modifiers: [.command])?.title == "Quit ModaShot")
        #expect(item(in: builtEN.appMenu, key: "h", modifiers: [.command])?.title == "Hide ModaShot")
        #expect(item(in: builtEN.appMenu, key: "h", modifiers: [.option, .command])?.title == "Hide Others")
        #expect(item(in: builtEN.appMenu, key: ",", modifiers: [.command])?.title == "Settings…")
        #expect(item(in: builtEN.editMenu, key: "z", modifiers: [.command])?.title == "Undo")
        #expect(item(in: builtEN.editMenu, key: "z", modifiers: [.command, .shift])?.title == "Redo")
        #expect(item(in: builtEN.editMenu, key: "x", modifiers: [.command])?.title == "Cut")
        #expect(item(in: builtEN.editMenu, key: "c", modifiers: [.command])?.title == "Copy")
        #expect(item(in: builtEN.editMenu, key: "v", modifiers: [.command])?.title == "Paste")
        #expect(item(in: builtEN.editMenu, key: "a", modifiers: [.command])?.title == "Select All")
        #expect(item(in: builtEN.windowMenu, key: "m", modifiers: [.command])?.title == "Minimize")
        #expect(item(in: builtEN.windowMenu, key: "w", modifiers: [.command])?.title == "Close Window")
        #expect(builtEN.helpMenu.items.first?.title == "ModaShot Help")

        // Invoke closures after builder is out of scope to verify target retention.
        builtEN.appMenu.performActionForItem(at: builtEN.appMenu.indexOfItem(withTitle: "About ModaShot"))
        builtEN.appMenu.performActionForItem(at: builtEN.appMenu.indexOfItem(withTitle: "Check for Updates…"))
        builtEN.appMenu.performActionForItem(at: builtEN.appMenu.indexOfItem(withTitle: "Diagnostics"))
        builtEN.appMenu.performActionForItem(at: builtEN.appMenu.indexOfItem(withTitle: "Settings…"))
        builtEN.appMenu.performActionForItem(at: builtEN.appMenu.indexOfItem(withTitle: "Quit ModaShot"))
        builtEN.helpMenu.performActionForItem(at: builtEN.helpMenu.indexOfItem(withTitle: "ModaShot Help"))
        builtEN.helpMenu.performActionForItem(at: builtEN.helpMenu.indexOfItem(withTitle: "Release Notes"))
        let captureMenu = builtEN.mainMenu.item(withTitle: "Capture")!.submenu!
        captureMenu.performActionForItem(at: captureMenu.indexOfItem(withTitle: "Region"))
        let exportMenu = captureMenu.item(withTitle: "Export")!.submenu!
        exportMenu.performActionForItem(at: exportMenu.indexOfItem(withTitle: "PNG"))
        #expect(events == ["about", "updates", "diag", "settings", "quit", "help", "notes", "region", "png"])

        let disabledItem = builtEN.appMenu.item(withTitle: "Disabled Action")!
        let validator = disabledItem.target as! NSMenuItemValidation
        #expect(!validator.validateMenuItem(disabledItem))
        builtEN.appMenu.performActionForItem(at: builtEN.appMenu.indexOfItem(withTitle: "Disabled Action"))
        #expect(!disabledFired)
        disabledItem.isEnabled = true
        #expect(validator.validateMenuItem(disabledItem))

        // Dynamic enablement provider reads current state at validation time.
        let dynamicItem = builtEN.appMenu.item(withTitle: "Dynamic Action")!
        let dynamicValidator = dynamicItem.target as! NSMenuItemValidation
        #expect(!dynamicValidator.validateMenuItem(dynamicItem))
        builtEN.appMenu.performActionForItem(at: builtEN.appMenu.indexOfItem(withTitle: "Dynamic Action"))
        #expect(dynamicFired == 0)
        dynamicAllowed = true
        #expect(dynamicValidator.validateMenuItem(dynamicItem))
        builtEN.appMenu.performActionForItem(at: builtEN.appMenu.indexOfItem(withTitle: "Dynamic Action"))
        #expect(dynamicFired == 1)

        // Closure target deallocates once the menu is released.
        weak var weakTarget: AnyObject?
        autoreleasepool {
            let tempMenu = ModaAppMenuBuilder(appName: "Temp", locale: en, onAbout: {}).buildMenuSet()
            weakTarget = tempMenu.appMenu.items.first?.target
            #expect(weakTarget != nil)
        }
        #expect(weakTarget == nil)

        // install(on:) sets mainMenu, windowsMenu, and helpMenu cleanly.
        let prevMain = NSApp.mainMenu, prevWin = NSApp.windowsMenu, prevHelp = NSApp.helpMenu
        defer { NSApp.mainMenu = prevMain; NSApp.windowsMenu = prevWin; NSApp.helpMenu = prevHelp }
        let installed = ModaAppMenuBuilder(appName: "ModaHub", locale: en).install(on: NSApp)
        #expect(NSApp.mainMenu === installed.mainMenu)
        #expect(NSApp.windowsMenu === installed.windowMenu)
        #expect(NSApp.helpMenu === installed.helpMenu)

        // Disabled Settings item when no closure provided
        let noSettings = ModaAppMenuBuilder(appName: "ModaBar", locale: en).buildMenuSet()
        #expect(item(in: noSettings.appMenu, key: ",", modifiers: [.command])?.isEnabled == false)

        // Chinese localization
        let zh = ModaLocale(defaults: defaults, preferredLanguages: { ["zh-Hans"] }, observeSystemLocaleChanges: false)
        let builtZH = ModaAppMenuBuilder(appName: "ModaTile", locale: zh).buildMenuSet()
        #expect(builtZH.mainMenu.items.map(\.title) == ["ModaTile", "编辑", "窗口", "帮助"])
        #expect(item(in: builtZH.appMenu, key: "q", modifiers: [.command])?.title == "退出 ModaTile")
        #expect(item(in: builtZH.appMenu, key: "h", modifiers: [.option, .command])?.title == "隐藏其他")
        #expect(item(in: builtZH.editMenu, key: "z", modifiers: [.command, .shift])?.title == "重做")
        #expect(item(in: builtZH.windowMenu, key: "m", modifiers: [.command])?.title == "最小化")
        #expect(builtZH.helpMenu.items.first?.title == "ModaTile 帮助")
    }

    @Test("ModaDeepLink round-trips all app schemes and allows safe loopback redirect queries")
    func deepLinkValidRoundTrips() throws {
        #expect(Set(ModaAppScheme.allCases.map(\.rawValue)) == Set(ModaEcosystemCatalog.builtinProducts.map(\.slug)))
        #expect(ModaAppScheme.allCases.contains(.modazip))
        #expect(try ModaDeepLink.parse(ModaDeepLink.build(scheme: .modazip, action: "extract", pathSegments: ["archive.zip"])).scheme == .modazip)
        for scheme in ModaAppScheme.allCases {
            let link = try ModaDeepLink(
                scheme: scheme,
                action: "open-item",
                pathSegments: ["folder 1", "note_2"],
                queryItems: [
                    URLQueryItem(name: "q", value: "a&b=c+d 你好"),
                    URLQueryItem(name: "flag", value: nil),
                ]
            )
            let reparsed = try ModaDeepLink.parse(link.url)
            #expect(reparsed == link)
            #expect(reparsed.scheme == scheme)
            #expect(reparsed.action == "open-item")
            #expect(reparsed.pathSegments == ["folder 1", "note_2"])
            #expect(reparsed.queryValue(for: "q") == "a&b=c+d 你好")
            #expect(reparsed.queryItems.first(where: { $0.name == "flag" })?.value == nil)

            let builtURL = try ModaDeepLink.build(scheme: scheme, action: "ping")
            #expect(try ModaDeepLink.parse(builtURL).scheme == scheme)
        }

        // Case-insensitive scheme
        let upper = try ModaDeepLink.parse("MODAHUB://CheckUpdate/all")
        #expect(upper.scheme == .modahub && upper.action == "CheckUpdate" && upper.pathSegments == ["all"])

        // Loopback http/https query values are allowed
        for callback in [
            "http://127.0.0.1:8080/cb",
            "http://localhost:3000/done",
            "https://[::1]:9000/ok",
        ] {
            let link = try ModaDeepLink(
                scheme: .modahub,
                action: "callback",
                queryItems: [URLQueryItem(name: "redirect", value: callback)]
            )
            #expect(try ModaDeepLink.parse(link.url).queryValue(for: "redirect") == callback)
        }

        // Literal '%' round-trips cleanly via init + parse
        let literalPercent = try ModaDeepLink(
            scheme: .modapaste,
            action: "save",
            queryItems: [URLQueryItem(name: "note", value: "100% ok")]
        )
        #expect(try ModaDeepLink.parse(literalPercent.url).queryValue(for: "note") == "100% ok")

        // 21-char CJK path segment (> 128 wire bytes once percent-encoded, <= 128 decoded chars) round-trips.
        let cjkSegment = String(repeating: "剪", count: 21)
        let cjkLink = try ModaDeepLink(scheme: .modapaste, action: "open", pathSegments: [cjkSegment])
        #expect(try ModaDeepLink.parse(cjkLink.url).pathSegments == [cjkSegment])
    }

    @Test("ModaDeepLink rejects unknown schemes, traversal, NUL/control bytes, backslashes, and scheme injection")
    func deepLinkRejectsUnsafeInputs() {
        let invalidStrings = [
            "",
            "https://example.com/open",
            "http://127.0.0.1/open",
            "evilapp://open",
            "modashot:open",
            "modashot:///open",
            "modashot://a.b/open",
            "modashot://open%2Fbar",
            "modashot://user@open/x",
            "modashot://open:8080/x",
            "modashot://open:",
            "modashot://open:/path",
            "modashot://open#frag",
            "modashot://open//double",
            "modashot://open/../secret",
            "modashot://open/%2e%2e/secret",
            "modashot://open/%252e%252e/secret",
            "modashot://open/%2525252e%2525252e/secret",
            "modashot://open/" + String(repeating: "a", count: ModaDeepLink.maxURLLength),
            "modashot://open/a%00b",
            "modashot://open/a\\b",
            "modashot://open/a%5Cb",
            "modashot://open/a%2Fb",
            "modashot://open/c:drive",
            "modashot://open?path=../etc/passwd",
            "modashot://open?path=%2e%2e%2fetc",
            "modashot://open?path=%252e%252e%252fetc",
            "modashot://open?path=%2525252e%2525252e%2525252fetc",
            "modashot://open?bad=a\\b",
            "modashot://open?bad=a%00b",
            "modashot://open?bad=a%0Ab",
            "modashot://open?redirect=https://evil.com/phish",
            "modashot://open?redirect=http://127.0.0.1.evil.com/",
            "modashot://open?redirect=http://localhost:/ok",
            "modashot://open?redirect=http://[::1]:/ok",
            "modashot://open?redirect=http://[localhost]:8080/",
            "modashot://open?redirect=http://169.254.169.254/latest",
            "modashot://open?redirect=//evil.com/path",
            "modashot://open?redirect=javascript:alert(1)",
            "modashot://open?redirect=file:///etc/passwd",
            "modashot://open?redirect=ssh://host",
            "modashot://open?redirect=data:text/html,hi",
            "modashot://open?redirect=modaclean://wipe",
            "modashot://open?%ZZ=1",
            "modashot://open?a=1&&b=2",
        ]
        for raw in invalidStrings {
            #expect(throws: (any Error).self, "Expected rejection for: \(raw)") {
                _ = try ModaDeepLink.parse(raw)
            }
        }

        // Direct init rejects unsafe segments and query values too
        #expect(throws: ModaDeepLinkError.self) {
            _ = try ModaDeepLink(scheme: .modaclean, action: "clean", pathSegments: [".."])
        }
        #expect(throws: ModaDeepLinkError.self) {
            _ = try ModaDeepLink(scheme: .modaclean, action: "clean", pathSegments: ["a\\b"])
        }
        #expect(throws: ModaDeepLinkError.self) {
            _ = try ModaDeepLink(scheme: .modaclean, action: "clean", queryItems: [URLQueryItem(name: "url", value: "https://evil.example")])
        }
        #expect(throws: ModaDeepLinkError.self) {
            _ = try ModaDeepLink(scheme: .modaclean, action: "bad.action")
        }
        // > 4096 bytes rejected via init too
        #expect(throws: ModaDeepLinkError.self) {
            _ = try ModaDeepLink(scheme: .modaclean, action: "open", queryItems: [URLQueryItem(name: "q", value: String(repeating: "x", count: ModaDeepLink.maxURLLength))])
        }
        // 20x percent-encoded 'a' (~41 bytes, well under 4096) exceeds maxDecodeDepth and is rejected.
        var nested20 = "a"
        let alnum = CharacterSet.alphanumerics
        nested20 = nested20.addingPercentEncoding(withAllowedCharacters: CharacterSet())!
        for _ in 0..<19 { nested20 = nested20.addingPercentEncoding(withAllowedCharacters: alnum)! }
        #expect(nested20.utf8.count < ModaDeepLink.maxURLLength)
        #expect(throws: ModaDeepLinkError.self) {
            _ = try ModaDeepLink.parse("modashot://open?q=\(nested20)")
        }
    }

    @Test("AppLaunch async lock acquisition yields main actor without stalling and respects cancellation")
    @MainActor
    func appLaunchAsyncNonBlockingAndCancellation() async throws {
        let dir = FileManager.default.temporaryDirectory.appendingPathComponent("ModaLaunchAsync-\(UUID().uuidString)", isDirectory: true)
        try FileManager.default.createDirectory(at: dir, withIntermediateDirectories: true)
        defer { try? FileManager.default.removeItem(at: dir) }
        defer { AppLaunch.releaseAllLocks() }

        let suite = "ModaLaunchAsync.\(UUID().uuidString)"
        let defaults = UserDefaults(suiteName: suite)!
        defer { defaults.removePersistentDomain(forName: suite) }

        let lockURL = dir.appendingPathComponent("instance.lock")
        let holderFD = try #require(AppLaunch.interactive.acquireLock(at: lockURL) {})
        AppLaunch.markPendingRelaunch(defaults: defaults)

        DispatchQueue.global(qos: .userInitiated).asyncAfter(deadline: .now() + 0.12) {
            AppLaunch.releaseLock(holderFD)
        }

        // Concurrent @MainActor task must make progress while claimInstanceAsync waits.
        var mainTicks = 0
        let ticker = Task { @MainActor in
            for _ in 0..<5 {
                try? await Task.sleep(nanoseconds: 15_000_000)
                mainTicks += 1
            }
        }
        let claimed = await AppLaunch.interactive.claimInstanceAsync(
            at: lockURL,
            bundleIdentifier: "com.modainnovation.test.async",
            defaults: defaults,
            runningCopiesProvider: { _ in [NSRunningApplication.current] },
            reopenCopy: { _, _ in Issue.record("Unexpected reopen") },
            retryTimeout: 1.0,
            retryInterval: 0.02,
            onReopenFailure: { _ in Issue.record("Unexpected reopen failure") }
        )
        await ticker.value
        #expect(claimed)
        #expect(mainTicks >= 3)

        // Cancelled task returns nil quickly without reopening.
        let reopenedOnCancel = OSAllocatedUnfairLock(initialState: false)
        let waiter = Task {
            await AppLaunch.interactive.acquireLockAsync(at: lockURL, retryTimeout: 2.0, retryInterval: 0.05) { @Sendable in
                reopenedOnCancel.withLock { $0 = true }
            }
        }
        try? await Task.sleep(nanoseconds: 25_000_000)
        waiter.cancel()
        let cancelledFD = await waiter.value
        #expect(cancelledFD == nil)
        #expect(!reopenedOnCancel.withLock { $0 })

        // Pre-cancelled claimInstanceAsync suppresses onReopenFailure and does not acquire/leak lock.
        AppLaunch.releaseAllLocks()
        let freeURL = dir.appendingPathComponent("precancel.lock")
        var precancelFailure = false
        let precancelTask = Task { @MainActor in
            withUnsafeCurrentTask { $0?.cancel() }
            return await AppLaunch.interactive.claimInstanceAsync(
                at: freeURL,
                bundleIdentifier: "com.modainnovation.test.precancel",
                defaults: defaults,
                runningCopiesProvider: { _ in [] },
                reopenCopy: { _, onFail in onFail?(NSError(domain: "Test", code: 1)) },
                retryTimeout: 1.0,
                retryInterval: 0.02,
                onReopenFailure: { _ in precancelFailure = true }
            )
        }
        #expect(!(await precancelTask.value))
        #expect(!precancelFailure)
        #expect(AppLaunch.heldLockCount == 0)

        // Non-finite or non-positive retryTimeout returns immediately without hanging or trapping.
        let busyURL = dir.appendingPathComponent("busy.lock")
        let busyFD = try #require(AppLaunch.interactive.acquireLock(at: busyURL) {})
        defer { AppLaunch.releaseLock(busyFD) }
        for badTimeout in [Double.nan, .infinity, -1.0] {
            let start = ProcessInfo.processInfo.systemUptime
            let syncFD = AppLaunch.background.acquireLock(at: busyURL, retryTimeout: badTimeout, retryInterval: .nan, reopen: {})
            let asyncFD = await AppLaunch.background.acquireLockAsync(at: busyURL, retryTimeout: badTimeout, retryInterval: .infinity, reopen: { @Sendable in })
            #expect(syncFD == nil && asyncFD == nil)
            #expect(ProcessInfo.processInfo.systemUptime - start < 0.25)
        }

        // Compatibility path: claimInstance(at:) still acquires immediately when the lock is free.
        let syncID = "com.modainnovation.test.sync.\(UUID().uuidString)"
        let syncDirectory = FileManager.default.urls(for: .cachesDirectory, in: .userDomainMask)[0]
            .appendingPathComponent(syncID, isDirectory: true)
        try FileManager.default.createDirectory(at: syncDirectory, withIntermediateDirectories: true)
        defer { try? FileManager.default.removeItem(at: syncDirectory) }
        #expect(AppLaunch.interactive.claimInstance(
            at: syncDirectory.appendingPathComponent("instance.lock"),
            reopen: {}
        ))
        AppLaunch.releaseAllLocks()
    }

    @Test("ModaLocale observes system locale changes, ignores when pinned, cleans up on deinit, and is thread-safe")
    func modaLocaleObservationAndThreadSafety() async {
        let suite = "ModaLocaleObserve.\(UUID().uuidString)"
        let defaults = UserDefaults(suiteName: suite)!
        defer { defaults.removePersistentDomain(forName: suite) }

        let center = NotificationCenter()
        let prefsLock = LockedLanguages(["zh-Hans"])
        let notifications = OSAllocatedUnfairLock(initialState: 0)

        let token: NSObjectProtocol
        weak var weakLocale: ModaLocale?
        do {
            let locale = ModaLocale(
                defaults: defaults,
                preferredLanguages: { prefsLock.get() },
                notificationCenter: center,
                observeSystemLocaleChanges: true
            )
            weakLocale = locale
            token = center.addObserver(forName: ModaLocale.changedNotification, object: locale, queue: nil) { _ in
                notifications.withLock { $0 += 1 }
            }
            #expect(locale.language == .chinese)

            // Changing system preferred languages and posting system notification updates .system mode.
            prefsLock.set(["en-US"])
            center.post(name: NSLocale.currentLocaleDidChangeNotification, object: nil)
            #expect(locale.language == .english)
            #expect(notifications.withLock { $0 } == 1)

            // Posting again with no change does not fire duplicate notification.
            center.post(name: NSLocale.currentLocaleDidChangeNotification, object: nil)
            #expect(notifications.withLock { $0 } == 1)

            // Pinned preference ignores system locale change notification.
            locale.preference = .chinese
            #expect(locale.language == .chinese)
            let countBeforePinned = notifications.withLock { $0 }
            prefsLock.set(["en-US"])
            center.post(name: NSLocale.currentLocaleDidChangeNotification, object: nil)
            #expect(locale.language == .chinese)
            #expect(notifications.withLock { $0 } == countBeforePinned)
        }
        center.removeObserver(token)
        #expect(weakLocale == nil)
        // Posting after deinit must not crash.
        center.post(name: NSLocale.currentLocaleDidChangeNotification, object: nil)

        // Atomic (preference, language) observation consistency check.
        let atomicDefaultsSuite = "ModaLocaleAtomic.\(UUID().uuidString)"
        let atomicDefaults = UserDefaults(suiteName: atomicDefaultsSuite)!
        defer { atomicDefaults.removePersistentDomain(forName: atomicDefaultsSuite) }
        let atomicLocale = ModaLocale(
            defaults: atomicDefaults,
            preferredLanguages: { ["zh-Hans"] },
            notificationCenter: center,
            observeSystemLocaleChanges: false
        )
        let observedSnap = OSAllocatedUnfairLock<(ModaLanguage, ModaLanguage)?>(initialState: nil)
        let atomicToken = center.addObserver(forName: ModaLocale.changedNotification, object: atomicLocale, queue: nil) { _ in
            observedSnap.withLock { $0 = atomicLocale.snapshot }
        }
        defer { center.removeObserver(atomicToken) }
        let tracked = OSAllocatedUnfairLock(initialState: false)
        withObservationTracking {
            _ = atomicLocale.preference
            _ = atomicLocale.language
        } onChange: {
            tracked.withLock { $0 = true }
        }
        atomicLocale.preference = .english
        #expect(tracked.withLock { $0 })
        #expect(observedSnap.withLock { $0?.0 == .english && $0?.1 == .english })

        // Concurrent read/write/refresh stress test.
        let stressLocale = ModaLocale(
            defaults: defaults,
            preferredLanguages: { prefsLock.get() },
            notificationCenter: center,
            observeSystemLocaleChanges: false
        )
        await withTaskGroup(of: Void.self) { group in
            for i in 0..<8 {
                group.addTask {
                    for j in 0..<50 {
                        switch (i + j) % 3 {
                        case 0: stressLocale.preference = .english
                        case 1: stressLocale.preference = .chinese
                        default: stressLocale.preference = .system
                        }
                        let snap = stressLocale.snapshot
                        if snap.preference != .system {
                            #expect(snap.language == snap.preference)
                        }
                        _ = stressLocale.refresh()
                    }
                }
            }
        }
        #expect(defaults.string(forKey: ModaLocale.defaultsKey) == stressLocale.preference.rawValue)
    }
}

private final class LockedLanguages: @unchecked Sendable {
    private let lock = NSLock()
    private var values: [String]
    init(_ values: [String]) { self.values = values }
    func get() -> [String] { lock.lock(); defer { lock.unlock() }; return values }
    func set(_ newValues: [String]) { lock.lock(); defer { lock.unlock() }; values = newValues }
}
