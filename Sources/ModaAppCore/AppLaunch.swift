import AppKit
import Foundation
import os

public enum AppLaunch: Equatable, Sendable {
    case interactive
    case background

    public init(event: NSAppleEventDescriptor? = nil) {
        let source = event?.paramDescriptor(forKeyword: AEKeyword(keyAEPropData))?.enumCodeValue
        let isBackground = source == keyAELaunchedAsLogInItem || source == keyAELaunchedAsServiceItem
        self = isBackground ? .background : .interactive
    }

    @MainActor
    public static func current() -> AppLaunch {
        AppLaunch(event: NSAppleEventManager.shared().currentAppleEvent)
    }

    @MainActor
    public func claimInstance(
        bundleIdentifier: String? = Bundle.main.bundleIdentifier,
        onReopenFailure: ((Error) -> Void)? = nil
    ) -> Bool {
        guard let id = bundleIdentifier,
              let caches = FileManager.default.urls(for: .cachesDirectory, in: .userDomainMask).first else {
            return true
        }
        let directory = caches.appendingPathComponent(id, isDirectory: true)
        try? FileManager.default.createDirectory(at: directory, withIntermediateDirectories: true)
        return claimInstance(at: directory.appendingPathComponent("instance.lock")) {
            reopenRunningCopy(bundleIdentifier: id, onFailure: onReopenFailure)
        }
    }

    public func claimInstance(at url: URL, reopen: () -> Void) -> Bool {
        guard let fd = acquireLock(at: url, reopen: reopen) else { return false }
        if fd >= 0 {
            Self.heldLocks.withLock { $0.append(fd) }
        }
        return true
    }

    /// Acquires the exclusive lock file descriptor for tests or managed lifecycles.
    /// Returns `nil` when another holder owns the lock (and invokes `reopen` if `.interactive`).
    public func acquireLock(at url: URL, reopen: () -> Void) -> Int32? {
        let lock = open(url.path, O_CREAT | O_RDWR | O_EXLOCK | O_NONBLOCK | O_CLOEXEC | O_NOFOLLOW, 0o600)
        if lock < 0 {
            if errno == EWOULDBLOCK {
                if self == .interactive { reopen() }
                return nil
            }
            return -1
        }
        return lock
    }

    public static func releaseLock(_ descriptor: Int32) {
        guard descriptor >= 0 else { return }
        close(descriptor)
    }

    private static let heldLocks = OSAllocatedUnfairLock(initialState: [Int32]())

    @MainActor
    public func reopenRunningCopy(bundleIdentifier: String, onFailure: ((Error) -> Void)? = nil) {
        let copies = NSRunningApplication.runningApplications(withBundleIdentifier: bundleIdentifier).filter {
            $0 != .current && !$0.isTerminated && $0.processIdentifier > 0
        }
        guard let running = copies.first(where: \.isFinishedLaunching) ?? copies.first else { return }
        NSApp.yieldActivation(to: running)
        let target = NSAppleEventDescriptor(processIdentifier: running.processIdentifier)
        let reopen = NSAppleEventDescriptor(
            eventClass: AEEventClass(kCoreEventClass),
            eventID: AEEventID(kAEReopenApplication),
            targetDescriptor: target,
            returnID: AEReturnID(kAutoGenerateReturnID),
            transactionID: AETransactionID(kAnyTransactionID)
        )
        do {
            try reopen.sendEvent(options: [.noReply, .neverInteract], timeout: 1)
        } catch {
            onFailure?(error)
        }
    }
}
