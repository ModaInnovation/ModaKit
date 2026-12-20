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
        defaults: UserDefaults = .standard,
        onReopenFailure: ((Error) -> Void)? = nil
    ) -> Bool {
        guard let id = bundleIdentifier,
              let caches = FileManager.default.urls(for: .cachesDirectory, in: .userDomainMask).first else {
            return true
        }
        let directory = caches.appendingPathComponent(id, isDirectory: true)
        try? FileManager.default.createDirectory(at: directory, withIntermediateDirectories: true)
        let lockURL = directory.appendingPathComponent("instance.lock")
        return claimInstance(
            at: lockURL,
            bundleIdentifier: id,
            defaults: defaults,
            runningCopiesProvider: { Self.runningCopies(bundleIdentifier: $0) },
            reopenCopy: { bundleID, failure in
                self.reopenRunningCopy(bundleIdentifier: bundleID, onFailure: failure)
            },
            retryTimeout: Self.defaultRelaunchLockRetryTimeout,
            retryInterval: Self.defaultRelaunchLockRetryInterval,
            onReopenFailure: onReopenFailure
        )
    }

    @MainActor
    internal func claimInstance(
        at lockURL: URL,
        bundleIdentifier id: String,
        defaults: UserDefaults,
        runningCopiesProvider: (String) -> [NSRunningApplication],
        reopenCopy: (String, ((Error) -> Void)?) -> Void,
        retryTimeout: TimeInterval,
        retryInterval: TimeInterval,
        onReopenFailure: ((Error) -> Void)?
    ) -> Bool {
        if let immediateFD = tryOpenExclusiveLock(at: lockURL) {
            _ = Self.consumePendingRelaunch(defaults: defaults)
            recordHeldLock(immediateFD)
            return true
        }

        let isRelaunching = Self.consumePendingRelaunch(defaults: defaults)
        let liveCopies = runningCopiesProvider(id)
        if isRelaunching || liveCopies.isEmpty {
            let retriedFD = withoutActuallyEscaping(runningCopiesProvider) { copiesProvider in
                acquireLock(
                    at: lockURL,
                    retryTimeout: retryTimeout,
                    retryInterval: retryInterval,
                    shouldContinueRetrying: { isRelaunching || copiesProvider(id).isEmpty },
                    reopen: {}
                )
            }
            if let retriedFD {
                recordHeldLock(retriedFD)
                return true
            }
            if self == .interactive {
                reopenCopy(id, onReopenFailure)
            }
            return false
        }

        var deferredReopenError: Error?
        if self == .interactive {
            reopenCopy(id) { error in
                deferredReopenError = error
            }
        }

        // Only retry claiming the lock when the existing copy has exited (or the AppleEvent failed
        // with procNotFound / -600). Never stall the main thread for 3s when a healthy peer merely
        // timed out or rejected the AppleEvent.
        let peerNotFound = Self.isProcessNotFoundError(deferredReopenError)
        let shouldRetry = peerNotFound || runningCopiesProvider(id).isEmpty
        if shouldRetry {
            let retriedFD = withoutActuallyEscaping(runningCopiesProvider) { copiesProvider in
                acquireLock(
                    at: lockURL,
                    retryTimeout: retryTimeout,
                    retryInterval: retryInterval,
                    shouldContinueRetrying: { peerNotFound || copiesProvider(id).isEmpty },
                    reopen: {}
                )
            }
            if let retriedFD {
                recordHeldLock(retriedFD)
                return true
            }
        }

        if let deferredReopenError {
            onReopenFailure?(deferredReopenError)
        }
        return false
    }

    internal static func isProcessNotFoundError(_ error: Error?) -> Bool {
        guard let nsError = error as NSError? else { return false }
        if nsError.code == Int(procNotFound) {
            return true
        }
        if let underlying = nsError.userInfo[NSUnderlyingErrorKey] as? NSError {
            return underlying.code == Int(procNotFound)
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
            Self.installWillTerminateObserverIfNeeded()
            Self.heldLocks.withLock { $0.append(descriptor) }
        }
    }

    private static let willTerminateObserverInstalled = OSAllocatedUnfairLock(initialState: false)

    private static func installWillTerminateObserverIfNeeded() {
        let shouldInstall = willTerminateObserverInstalled.withLock { installed -> Bool in
            if installed { return false }
            installed = true
            return true
        }
        guard shouldInstall else { return }
        NotificationCenter.default.addObserver(
            forName: NSApplication.willTerminateNotification,
            object: nil,
            queue: nil
        ) { _ in
            AppLaunch.releaseAllLocks()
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
