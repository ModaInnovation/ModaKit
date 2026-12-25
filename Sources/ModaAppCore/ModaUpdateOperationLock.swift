import Foundation
import Darwin

public struct ModaUpdateOperationLease: Equatable, Hashable, Sendable {
    public let owner: String
    public let token: String
    public let lockURL: URL

    public init(owner: String, token: String, lockURL: URL) {
        self.owner = owner
        self.token = token
        self.lockURL = lockURL
    }
}

public enum ModaUpdateOperationLockError: Error, Equatable, Sendable {
    case alreadyOwned
    case invalidLease
    case cannotCreateLock
}

/// A process-safe lock shared by Moda Hub and Sparkle integrations.
///
/// The kernel-held descriptor is released automatically if a process terminates. The owner and
/// token are written to the lock file for diagnostics, while release still requires the exact
/// in-process lease to prevent one operation from releasing another operation's lock.
public final class ModaUpdateOperationLock: @unchecked Sendable {
    public static let defaultFileName = "moda-update-operation.lock"

    private let mutex = NSLock()
    public let fileURL: URL
    private var descriptor: Int32 = -1
    private var lease: ModaUpdateOperationLease?

    public init(fileURL: URL = ModaUpdateOperationLock.defaultFileURL()) {
        self.fileURL = fileURL
    }

    deinit {
        mutex.lock()
        if descriptor >= 0 {
            close(descriptor)
            descriptor = -1
        }
        mutex.unlock()
    }

    public static func sharedURL(
        forTargetBundleID targetBundleID: String,
        fileManager: FileManager = .default
    ) -> URL {
        let base = fileManager.urls(for: .applicationSupportDirectory, in: .userDomainMask).first
            ?? fileManager.temporaryDirectory
        return base
            .appendingPathComponent(sanitizedBundleComponent(targetBundleID), isDirectory: true)
            .appendingPathComponent(defaultFileName)
    }

    public static func defaultFileURL(
        fileManager: FileManager = .default,
        bundleIdentifier: String = Bundle.main.bundleIdentifier ?? "com.modainnovation.modahub"
    ) -> URL {
        sharedURL(forTargetBundleID: bundleIdentifier, fileManager: fileManager)
    }

    private static func sanitizedBundleComponent(_ raw: String) -> String {
        let trimmed = raw.trimmingCharacters(in: .whitespacesAndNewlines)
        guard !trimmed.isEmpty else { return "com.modainnovation.unknown" }
        var filtered = String()
        filtered.reserveCapacity(trimmed.count)
        for scalar in trimmed.unicodeScalars {
            let code = scalar.value
            let isSafe = (code >= 0x30 && code <= 0x39)
                || (code >= 0x41 && code <= 0x5A)
                || (code >= 0x61 && code <= 0x7A)
                || code == 0x2E // .
                || code == 0x5F // _
                || code == 0x2D // -
            filtered.append(isSafe ? Character(scalar) : "_")
        }
        while filtered.contains("..") {
            filtered = filtered.replacingOccurrences(of: "..", with: "_")
        }
        filtered = filtered.trimmingCharacters(in: CharacterSet(charactersIn: "."))
        return filtered.isEmpty ? "com.modainnovation.unknown" : filtered
    }

    public func acquire(owner: String) throws -> ModaUpdateOperationLease {
        mutex.lock()
        defer { mutex.unlock() }
        if let lease {
            if lease.owner == owner { return lease }
            throw ModaUpdateOperationLockError.alreadyOwned
        }

        let directory = fileURL.deletingLastPathComponent()
        do {
            try FileManager.default.createDirectory(at: directory, withIntermediateDirectories: true)
        } catch {
            throw ModaUpdateOperationLockError.cannotCreateLock
        }

        let fd = open(fileURL.path, O_CREAT | O_RDWR | O_EXLOCK | O_NONBLOCK | O_CLOEXEC | O_NOFOLLOW, 0o600)
        guard fd >= 0 else {
            let openErrno = errno
            if openErrno == EWOULDBLOCK || openErrno == EAGAIN {
                throw ModaUpdateOperationLockError.alreadyOwned
            }
            throw ModaUpdateOperationLockError.cannotCreateLock
        }

        let newLease = ModaUpdateOperationLease(owner: owner, token: UUID().uuidString, lockURL: fileURL)
        let metadata = "owner=\(owner)\ntoken=\(newLease.token)\n"
        _ = ftruncate(fd, 0)
        _ = metadata.withCString { pointer in
            write(fd, pointer, strlen(pointer))
        }
        descriptor = fd
        lease = newLease
        return newLease
    }

    public func release(_ lease: ModaUpdateOperationLease) throws {
        mutex.lock()
        defer { mutex.unlock() }
        guard self.lease == lease, descriptor >= 0 else {
            throw ModaUpdateOperationLockError.invalidLease
        }
        // Unlock explicitly: a child being spawned can briefly share this descriptor, and then
        // close() alone would leave the lock held.
        _ = flock(descriptor, LOCK_UN)
        close(descriptor)
        descriptor = -1
        self.lease = nil
    }

    public var currentLease: ModaUpdateOperationLease? {
        mutex.lock()
        defer { mutex.unlock() }
        return lease
    }

    public var isLockedByThisProcess: Bool {
        currentLease != nil
    }
}
