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
    public static let defaultSyncMainThreadRetryTimeout: TimeInterval = 0.5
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

    /// Recommended startup path. Retries a contended single-instance lock with
    /// `Task.sleep`, so a relaunch handoff never calls `Thread.sleep` on the main thread.
    @MainActor
    public func claimInstanceAsync(
        bundleIdentifier: String? = Bundle.main.bundleIdentifier,
        defaults: UserDefaults = .standard,
        retryTimeout: TimeInterval = defaultRelaunchLockRetryTimeout,
        retryInterval: TimeInterval = defaultRelaunchLockRetryInterval,
        onReopenFailure: ((Error) -> Void)? = nil
    ) async -> Bool {
        guard let (id, lockURL) = Self.lockFileURL(bundleIdentifier: bundleIdentifier) else { return true }
        return await claimInstanceAsync(
            at: lockURL, bundleIdentifier: id, defaults: defaults,
            runningCopiesProvider: { Self.runningCopies(bundleIdentifier: $0) },
            reopenCopy: { self.reopenRunningCopy(bundleIdentifier: $0, onFailure: $1) },
            retryTimeout: retryTimeout, retryInterval: retryInterval, onReopenFailure: onReopenFailure
        )
    }

    /// Synchronous single-instance claim. When the lock is contended this may
    /// `Thread.sleep` on the caller's thread, including the main thread.
    /// Prefer ``claimInstanceAsync(bundleIdentifier:defaults:retryTimeout:retryInterval:onReopenFailure:)``.
    @available(*, deprecated, message: "Use claimInstanceAsync(...) so relaunch lock retries do not block the main thread.")
    @MainActor
    public func claimInstance(
        bundleIdentifier: String? = Bundle.main.bundleIdentifier,
        defaults: UserDefaults = .standard,
        retryTimeout: TimeInterval = defaultRelaunchLockRetryTimeout,
        onReopenFailure: ((Error) -> Void)? = nil
    ) -> Bool {
        guard let (id, lockURL) = Self.lockFileURL(bundleIdentifier: bundleIdentifier) else { return true }
        return claimInstance(
            at: lockURL,
            bundleIdentifier: id,
            defaults: defaults,
            runningCopiesProvider: { Self.runningCopies(bundleIdentifier: $0) },
            reopenCopy: { self.reopenRunningCopy(bundleIdentifier: $0, onFailure: $1) },
            retryTimeout: retryTimeout,
            retryInterval: Self.defaultRelaunchLockRetryInterval,
            onReopenFailure: onReopenFailure
        )
    }

    private static func lockFileURL(bundleIdentifier: String?) -> (String, URL)? {
        guard let id = bundleIdentifier,
              let caches = FileManager.default.urls(for: .cachesDirectory, in: .userDomainMask).first else { return nil }
        let dir = caches.appendingPathComponent(id, isDirectory: true)
        try? FileManager.default.createDirectory(at: dir, withIntermediateDirectories: true)
        return (id, dir.appendingPathComponent("instance.lock"))
    }

    @MainActor
    internal func claimInstanceAsync(
        at lockURL: URL, bundleIdentifier id: String, defaults: UserDefaults,
        runningCopiesProvider: (String) -> [NSRunningApplication],
        reopenCopy: (String, ((Error) -> Void)?) -> Void,
        retryTimeout: TimeInterval, retryInterval: TimeInterval,
        onReopenFailure: ((Error) -> Void)?
    ) async -> Bool {
        guard !Task.isCancelled else { return false }
        if let fd = tryOpenExclusiveLock(at: lockURL) {
            _ = Self.consumePendingRelaunch(defaults: defaults); recordHeldLock(fd); return true
        }
        let isRelaunching = Self.consumePendingRelaunch(defaults: defaults)
        if isRelaunching || runningCopiesProvider(id).isEmpty {
            if let fd = await retryOpenExclusiveLockAsync(
                at: lockURL, retryTimeout: retryTimeout, retryInterval: retryInterval,
                shouldContinue: { isRelaunching || runningCopiesProvider(id).isEmpty }
            ) { recordHeldLock(fd); return true }
            if self == .interactive, !Task.isCancelled { reopenCopy(id, onReopenFailure) }
            return false
        }
        var deferredError: Error?
        if self == .interactive, !Task.isCancelled { reopenCopy(id) { deferredError = $0 } }
        let peerNotFound = Self.isProcessNotFoundError(deferredError)
        if !Task.isCancelled, (peerNotFound || runningCopiesProvider(id).isEmpty),
           let fd = await retryOpenExclusiveLockAsync(
               at: lockURL, retryTimeout: retryTimeout, retryInterval: retryInterval,
               shouldContinue: { peerNotFound || runningCopiesProvider(id).isEmpty }
           ) { recordHeldLock(fd); return true }
        if let deferredError, !Task.isCancelled { onReopenFailure?(deferredError) }
        return false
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
    ///
    /// A positive `retryTimeout` sleeps the calling thread. Startup code should use
    /// ``acquireLockAsync(at:retryTimeout:retryInterval:shouldContinueRetrying:reopen:)`` instead.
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

        if retryTimeout.isFinite && retryTimeout > 0 {
            let maxStep = Self.sanitizedRetryInterval(retryInterval)
            let deadline = ProcessInfo.processInfo.systemUptime + retryTimeout
            var currentStep = min(0.01, maxStep)
            while shouldContinueRetrying?() ?? true {
                let remaining = deadline - ProcessInfo.processInfo.systemUptime
                guard remaining.isFinite && remaining > 0 else { break }
                Thread.sleep(forTimeInterval: min(min(currentStep, remaining), 1.0))
                if let fd = tryOpenExclusiveLock(at: url) {
                    return fd
                }
                currentStep = min(currentStep * 1.5, maxStep)
            }
        }

        if self == .interactive { reopen() }
        return nil
    }

    /// Async lock acquisition that yields with `Task.sleep` instead of blocking the caller.
    public func acquireLockAsync(
        at url: URL, retryTimeout: TimeInterval = defaultRelaunchLockRetryTimeout,
        retryInterval: TimeInterval = defaultRelaunchLockRetryInterval,
        shouldContinueRetrying: (@Sendable () -> Bool)? = nil, reopen: @escaping @Sendable () -> Void
    ) async -> Int32? {
        guard !Task.isCancelled else { return nil }
        if let fd = tryOpenExclusiveLock(at: url) { return fd }
        if retryTimeout.isFinite && retryTimeout > 0, let fd = await retryOpenExclusiveLockAsync(
            at: url, retryTimeout: retryTimeout, retryInterval: retryInterval,
            shouldContinue: { shouldContinueRetrying?() ?? true }
        ) { return fd }
        if self == .interactive, !Task.isCancelled { reopen() }
        return nil
    }

    private static func sanitizedRetryInterval(_ interval: TimeInterval) -> TimeInterval {
        (interval.isFinite && interval > 0) ? max(0.005, min(interval, 1.0)) : defaultRelaunchLockRetryInterval
    }

    @MainActor
    private func retryOpenExclusiveLockAsync(at url: URL, retryTimeout: TimeInterval, retryInterval: TimeInterval, shouldContinue: () -> Bool) async -> Int32? {
        guard retryTimeout.isFinite && retryTimeout > 0 else { return nil }
        let maxStep = Self.sanitizedRetryInterval(retryInterval)
        let deadline = ProcessInfo.processInfo.systemUptime + retryTimeout
        var step = min(0.01, maxStep)
        while !Task.isCancelled && shouldContinue() {
            let remaining = deadline - ProcessInfo.processInfo.systemUptime
            guard remaining.isFinite && remaining > 0 else { break }
            let sleepSeconds = min(max(0, min(step, remaining)), 1.0)
            do { try await Task.sleep(nanoseconds: UInt64(sleepSeconds * 1_000_000_000)) } catch { return nil }
            guard !Task.isCancelled else { return nil }
            if let fd = tryOpenExclusiveLock(at: url) { return fd }
            step = min(step * 1.5, maxStep)
        }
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
