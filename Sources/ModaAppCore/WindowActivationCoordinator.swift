import AppKit
import Foundation

@MainActor
public final class WindowActivationCoordinator {
    public static let shared = WindowActivationCoordinator()

    private struct WindowEntry {
        weak var window: NSWindow?
        let closeObserver: NSObjectProtocol
    }

    private let setActivationPolicy: (NSApplication.ActivationPolicy) -> Void
    private let activateApplication: () -> Void
    private var windows: [ObjectIdentifier: WindowEntry] = [:]
    private var tokens: Set<AnyHashable> = []
    public private(set) var currentPolicy: NSApplication.ActivationPolicy = .accessory

    public var activeWindowCount: Int {
        pruneReleasedWindows(updatePolicyIfEmpty: false)
        return windows.count + tokens.count
    }

    public init(
        setActivationPolicy: ((NSApplication.ActivationPolicy) -> Void)? = nil,
        activateApplication: (() -> Void)? = nil
    ) {
        self.setActivationPolicy = setActivationPolicy ?? { policy in
            NSApp?.setActivationPolicy(policy)
        }
        self.activateApplication = activateApplication ?? {
            NSApp?.activate(ignoringOtherApps: true)
        }
    }

    isolated deinit {
        for entry in windows.values {
            NotificationCenter.default.removeObserver(entry.closeObserver)
        }
    }

    public func register(_ window: NSWindow, activate: Bool = true) {
        pruneReleasedWindows(updatePolicyIfEmpty: false)
        let id = ObjectIdentifier(window)
        if windows[id] == nil {
            let observer = NotificationCenter.default.addObserver(
                forName: NSWindow.willCloseNotification,
                object: window,
                queue: .main
            ) { [weak self, weak window] _ in
                MainActor.assumeIsolated {
                    guard let self else { return }
                    if let window {
                        self.unregister(window)
                    } else {
                        self.reconcile()
                    }
                }
            }
            windows[id] = WindowEntry(window: window, closeObserver: observer)
        }
        promoteIfNeeded(activate: activate)
        ModaActivityTracker.shared.recordWindowInteraction()
    }

    public func unregister(_ window: NSWindow) {
        let id = ObjectIdentifier(window)
        if let entry = windows.removeValue(forKey: id) {
            NotificationCenter.default.removeObserver(entry.closeObserver)
        }
        pruneReleasedWindows(updatePolicyIfEmpty: true)
    }

    public func register(token: AnyHashable, activate: Bool = true) {
        pruneReleasedWindows(updatePolicyIfEmpty: false)
        tokens.insert(token)
        promoteIfNeeded(activate: activate)
        ModaActivityTracker.shared.recordWindowInteraction()
    }

    public func unregister(token: AnyHashable) {
        tokens.remove(token)
        pruneReleasedWindows(updatePolicyIfEmpty: true)
    }

    public func reconcile() {
        pruneReleasedWindows(updatePolicyIfEmpty: true)
    }

    private func promoteIfNeeded(activate: Bool) {
        if currentPolicy != .regular {
            currentPolicy = .regular
            setActivationPolicy(.regular)
        }
        if activate {
            activateApplication()
        }
    }

    private func pruneReleasedWindows(updatePolicyIfEmpty: Bool) {
        let deadKeys = windows.compactMap { key, entry in
            entry.window == nil ? key : nil
        }
        for key in deadKeys {
            if let entry = windows.removeValue(forKey: key) {
                NotificationCenter.default.removeObserver(entry.closeObserver)
            }
        }
        if updatePolicyIfEmpty && windows.isEmpty && tokens.isEmpty && currentPolicy == .regular {
            currentPolicy = .accessory
            setActivationPolicy(.accessory)
        }
    }
}
