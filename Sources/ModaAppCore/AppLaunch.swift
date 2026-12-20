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

    public static let pendingRelaunchTimestampKey = "ModaKit.AppLaunch.pendingRelaunchTimestamp"
    public static let defaultRelaunchMarkerTTL: TimeInterval = 30
    public static let defaultRelaunchLockRetryTimeout: TimeInterval = 3.0
    public static let defaultRelaunchLockRetryInterval: TimeInterval = 0.05

    /// Records that this instance is terminating as part of an intentional relaunch
    /// (e.g. Sparkle update or permission relaunch) so the successor process waits briefly
    /// if the lock file is still winding down.
    public static func markPendingRelaunch(
        defaults: UserDefaults = .standard,
        now: Date = Date()
    ) {
        defaults.set(now.timeIntervalSince1970, forKey: pendingRelaunchTimestampKey)
    }

    public static func hasPendingRelaunch(
        defaults: UserDefaults = .standard,
        now: Date = Date(),
        ttl: TimeInterval = defaultRelaunchMarkerTTL
    ) -> Bool {
        let timestamp = defaults.double(forKey: pendingRelaunchTimestampKey)
        guard timestamp > 0 else { return false }
        let age = now.timeIntervalSince1970 - timestamp
        return age >= -5 && age <= ttl
    }

    @discardableResult
    public static func consumePendingRelaunch(
        defaults: UserDefaults = .standard,
        now: Date = Date(),
        ttl: TimeInterval = defaultRelaunchMarkerTTL
    ) -> Bool {
        let pending = hasPendingRelaunch(defaults: defaults, now: now, ttl: ttl)
        if defaults.object(forKey: pendingRelaunchTimestampKey) != nil {
            defaults.removeObject(forKey: pendingRelaunchTimestampKey)
        }
        return pending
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
        let lockURL = directory.appendingPathComponent("instance.lock")

        if let immediateFD = tryOpenExclusiveLock(at: lockURL) {
            _ = Self.consumePendingRelaunch()
            recordHeldLock(immediateFD)
            return true
        }

        let isRelaunching = Self.consumePendingRelaunch()
        let liveCopies = Self.runningCopies(bundleIdentifier: id)
        if isRelaunching || liveCopies.isEmpty {
            if let retriedFD = acquireLock(
                at: lockURL,
                retryTimeout: Self.defaultRelaunchLockRetryTimeout,
                retryInterval: Self.defaultRelaunchLockRetryInterval,
                reopen: {}
            ) {
                recordHeldLock(retriedFD)
                return true
            }
            if self == .interactive {
                reopenRunningCopy(bundleIdentifier: id, onFailure: onReopenFailure)
            }
            return false
        }

        var reopenFailed = false
        if self == .interactive {
            reopenRunningCopy(bundleIdentifier: id) { error in
                reopenFailed = true
                onReopenFailure?(error)
            }
        }

        // If the existing instance exited while we were trying to forward reopen (for example,
        // during an update relaunch from an older build that did not set the relaunch marker),
        // retry claiming the lock instead of silently exiting.
        if reopenFailed || Self.runningCopies(bundleIdentifier: id).isEmpty {
            if let retriedFD = acquireLock(
                at: lockURL,
                retryTimeout: Self.defaultRelaunchLockRetryTimeout,
                retryInterval: Self.defaultRelaunchLockRetryInterval,
                reopen: {}
            ) {
                recordHeldLock(retriedFD)
                return true
            }
        }
        return false
    }

    public func claimInstance(at url: URL, reopen: () -> Void) -> Bool {
        guard let fd = acquireLock(at: url, reopen: reopen) else { return false }
        recordHeldLock(fd)
        return true
    }

    /// Acquires the exclusive lock file descriptor for tests or managed lifecycles.
    /// Returns `nil` when another holder owns the lock (and invokes `reopen` if `.interactive`).
    public func acquireLock(at url: URL, reopen: () -> Void) -> Int32? {
        acquireLock(
            at: url,
            retryTimeout: 0,
            retryInterval: Self.defaultRelaunchLockRetryInterval,
            reopen: reopen
        )
    }

    /// Acquires the exclusive lock file descriptor, optionally retrying for up to `retryTimeout`
    /// seconds when `EWOULDBLOCK` is encountered (for example, while a prior process is terminating
    /// during a Sparkle or permission relaunch).
    public func acquireLock(
        at url: URL,
        retryTimeout: TimeInterval,
        retryInterval: TimeInterval = defaultRelaunchLockRetryInterval,
        shouldContinueRetrying: (() -> Bool)? = nil,
        reopen: () -> Void
    ) -> Int32? {
        if let fd = tryOpenExclusiveLock(at: url) {
            return fd
        }

        if retryTimeout > 0 {
            let deadline = Date().addingTimeInterval(retryTimeout)
            let step = max(0.005, retryInterval)
            while Date() < deadline && (shouldContinueRetrying?() ?? true) {
                let remaining = deadline.timeIntervalSinceNow
                if remaining <= 0 { break }
                Thread.sleep(forTimeInterval: min(step, remaining))
                if let fd = tryOpenExclusiveLock(at: url) {
                    return fd
                }
            }
        }

        if self == .interactive { reopen() }
        return nil
    }

    private func tryOpenExclusiveLock(at url: URL) -> Int32? {
        let lock = open(url.path, O_CREAT | O_RDWR | O_EXLOCK | O_NONBLOCK | O_CLOEXEC | O_NOFOLLOW, 0o600)
        if lock < 0 {
            if errno == EWOULDBLOCK {
                return nil
            }
            return -1
        }
        return lock
    }

    private func recordHeldLock(_ descriptor: Int32) {
        if descriptor >= 0 {
            Self.heldLocks.withLock { $0.append(descriptor) }
        }
    }

    public static func releaseLock(_ descriptor: Int32) {
        guard descriptor >= 0 else { return }
        close(descriptor)
    }

    /// Releases every single-instance lock currently held by this process.
    /// Call before intentional termination/relaunch so the new process acquires the lock cleanly.
    public static func releaseAllLocks() {
        let descriptors = heldLocks.withLock { locks -> [Int32] in
            let current = locks
            locks.removeAll()
            return current
        }
        for descriptor in descriptors {
            releaseLock(descriptor)
        }
    }

    internal static var heldLockCount: Int {
        heldLocks.withLock { $0.count }
    }

    private static let heldLocks = OSAllocatedUnfairLock(initialState: [Int32]())

    @MainActor
    private static func runningCopies(bundleIdentifier: String) -> [NSRunningApplication] {
        NSRunningApplication.runningApplications(withBundleIdentifier: bundleIdentifier).filter {
            $0 != .current && !$0.isTerminated && $0.processIdentifier > 0
        }
    }

    @MainActor
    public func reopenRunningCopy(bundleIdentifier: String, onFailure: ((Error) -> Void)? = nil) {
        let copies = Self.runningCopies(bundleIdentifier: bundleIdentifier)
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
