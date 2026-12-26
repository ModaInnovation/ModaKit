import Darwin
import Foundation
import Testing
import ModaAppCore
@testable import ModaUpdate

@Suite("ModaUpdate operation lock")
struct ModaHubUpdateOperationTests {
    @Test("UpdateCenter claims and releases the shared operation lock")
    @MainActor
    func updateCenterClaimsAndReleasesLock() {
        let url = FileManager.default.temporaryDirectory.appendingPathComponent("ModaUpdateCenterLock-\(UUID().uuidString)")
        defer { try? FileManager.default.removeItem(at: url) }

        let firstLock = ModaUpdateOperationLock(fileURL: url)
        let secondLock = ModaUpdateOperationLock(fileURL: url)
        let first = UpdateCenter(bundle: .main, operationLock: firstLock)
        first.applyFoundUpdate(version: "2.0.0") { _ in }
        first.install()
        #expect(first.phase == .downloading)
        #expect(firstLock.isLockedByThisProcess)

        let second = UpdateCenter(bundle: .main, operationLock: secondLock)
        second.applyFoundUpdate(version: "2.0.0") { _ in }
        second.install()
        #expect(second.phase == .available("2.0.0"))
        #expect(second.blocker != nil)

        first.cancel()
        #expect(!firstLock.isLockedByThisProcess)
        second.install()
        #expect(second.phase == .downloading)
        #expect(secondLock.isLockedByThisProcess)
        second.cancel()
    }

    @Test("Release frees the lock even while another holder shares the descriptor")
    func releaseIgnoresSharedDescriptor() throws {
        let url = FileManager.default.temporaryDirectory.appendingPathComponent("ModaSharedDescriptor-\(UUID().uuidString)")
        defer { try? FileManager.default.removeItem(at: url) }
        let first = ModaUpdateOperationLock(fileURL: url)
        let lease = try first.acquire(owner: "first")

        // A dup stands in for the copy a child process holds between fork and exec.
        let descriptor = try #require((0..<getdtablesize()).first { fd in
            var path = [CChar](repeating: 0, count: Int(MAXPATHLEN))
            guard fcntl(fd, F_GETPATH, &path) == 0 else { return false }
            let decoded = String(decoding: path.prefix { $0 != 0 }.map { UInt8(bitPattern: $0) }, as: UTF8.self)
            return decoded.hasSuffix(url.lastPathComponent)
        })
        let shared = dup(descriptor)
        defer { close(shared) }

        try first.release(lease)
        let second = ModaUpdateOperationLock(fileURL: url)
        try second.release(second.acquire(owner: "second"))
    }

    @Test("Dismiss releases cancellable phases, while installing remains non-cancellable and locked")
    @MainActor
    func dismissLifecycleAcrossPhases() throws {
        for phase in ["available", "downloading", "extracting", "ready"] {
            let url = FileManager.default.temporaryDirectory.appendingPathComponent("ModaDismiss-\(phase)-\(UUID().uuidString)")
            defer { try? FileManager.default.removeItem(at: url) }
            let firstLock = ModaUpdateOperationLock(fileURL: url)
            let secondLock = ModaUpdateOperationLock(fileURL: url)
            let first = UpdateCenter(bundle: .main, operationLock: firstLock)
            first.applyFoundUpdate(version: "2.0.0") { _ in }

            switch phase {
            case "downloading":
                first.install()
            case "extracting":
                first.install()
                first.showDownloadDidStartExtractingUpdate()
            case "ready":
                first.showReady { _ in }
            default:
                break
            }
            first.dismissUpdateInstallation()
            #expect(!firstLock.isLockedByThisProcess)

            let second = UpdateCenter(bundle: .main, operationLock: secondLock)
            second.applyFoundUpdate(version: "2.0.0") { _ in }
            second.install()
            #expect(second.phase == .downloading)
            #expect(secondLock.isLockedByThisProcess)
            second.cancel()
        }

        let installingURL = FileManager.default.temporaryDirectory.appendingPathComponent("ModaDismiss-installing-\(UUID().uuidString)")
        defer { try? FileManager.default.removeItem(at: installingURL) }
        let installingLock = ModaUpdateOperationLock(fileURL: installingURL)
        let competingLock = ModaUpdateOperationLock(fileURL: installingURL)
        let installing = UpdateCenter(bundle: .main, operationLock: installingLock)
        installing.applyFoundUpdate(version: "2.0.0") { _ in }
        installing.install()
        installing.showReady { _ in }
        #expect(installing.phase == .installing)
        installing.dismissUpdateInstallation()
        #expect(installing.phase == .installing)
        #expect(installingLock.isLockedByThisProcess)

        let competing = UpdateCenter(bundle: .main, operationLock: competingLock)
        competing.applyFoundUpdate(version: "2.0.0") { _ in }
        competing.install()
        #expect(competing.phase == .available("2.0.0"))
        #expect(competing.blocker != nil)

        // Sparkle completion is the terminal release path for the non-cancellable phase.
        installing.showUpdateInstalledAndRelaunched(true) {}
        #expect(!installingLock.isLockedByThisProcess)
        competing.install()
        #expect(competing.phase == .downloading)
        competing.cancel()
    }

    @Test("Dismiss releases the lock object that acquired the lease even when operationLock is replaced")
    @MainActor
    func dismissUsesCapturedLockInstance() {
        let url = FileManager.default.temporaryDirectory.appendingPathComponent("ModaDismissReplacement-\(UUID().uuidString)")
        defer { try? FileManager.default.removeItem(at: url) }
        let acquiredLock = ModaUpdateOperationLock(fileURL: url)
        let replacementLock = ModaUpdateOperationLock(fileURL: url)
        let center = UpdateCenter(bundle: .main, operationLock: acquiredLock)
        center.applyFoundUpdate(version: "2.0.0") { _ in }
        center.install()
        #expect(acquiredLock.isLockedByThisProcess)
        center.operationLock = replacementLock

        // Dismiss releases the lock object that acquired the lease even when operationLock is replaced
        center.dismissUpdateInstallation()
        #expect(!acquiredLock.isLockedByThisProcess)
        #expect(!replacementLock.isLockedByThisProcess)
        let lease = try? replacementLock.acquire(owner: "replacement")
        #expect(lease != nil)
        if let lease { try? replacementLock.release(lease) }
    }

    @Test("Dismiss clears retryable .installing state and releases lock when termination is cancelled")
    @MainActor
    func dismissRetryableInstallingReleasesLockAndResetsPhase() {
        let url = FileManager.default.temporaryDirectory.appendingPathComponent("ModaRetryInstalling-\(UUID().uuidString)")
        defer { try? FileManager.default.removeItem(at: url) }

        let lock = ModaUpdateOperationLock(fileURL: url)
        let competingLock = ModaUpdateOperationLock(fileURL: url)
        let center = UpdateCenter(bundle: .main, operationLock: lock)
        center.applyFoundUpdate(version: "2.1.0", descriptionHTML: "<p>Notes</p>") { _ in }
        let availableView = ModaUpdateView(productSuffix: "Bar", center: center, autoStart: false)
        #expect(availableView.visibleControls == [.later, .updateNow])

        // Background-staged .ready update (before manual install click chains into .installing).
        center.showReady { _ in }
        let readyView = ModaUpdateView(productSuffix: "Bar", center: center, autoStart: false)
        #expect(readyView.visibleControls == [.later, .installAndRelaunch])

        center.install()
        center.showInstallingUpdate(withApplicationTerminated: false) {}
        #expect(center.phase == .installing)
        #expect(center.canRetryTermination)
        #expect(lock.isLockedByThisProcess)

        // User-facing .installing UI must NOT offer "Later" once Sparkle installation is armed.
        let retryView = ModaUpdateView(productSuffix: "Bar", center: center, autoStart: false)
        #expect(retryView.visibleControls == [.retryTermination])
        #expect(!retryView.visibleControls.contains(.later))
        _ = retryView.body

        // Sparkle-initiated teardown still cleans up retryable .installing state and releases the lock.
        center.dismissUpdateInstallation()
        #expect(center.phase == .idle)
        #expect(!center.canRetryTermination)
        #expect(center.availableVersion == nil)
        #expect(center.releaseNotesHTML == nil)
        #expect(center.releaseNotesSummary == nil)
        #expect(!lock.isLockedByThisProcess)

        let competing = UpdateCenter(bundle: .main, operationLock: competingLock)
        competing.applyFoundUpdate(version: "2.1.0") { _ in }
        competing.install()
        #expect(competing.phase == .downloading)
        competing.cancel()

        // Non-retryable .installing view branch shows no action buttons.
        center.showInstallingUpdate(withApplicationTerminated: true) {}
        #expect(!center.canRetryTermination)
        let installingView = ModaUpdateView(productSuffix: "Bar", center: center, autoStart: false)
        #expect(installingView.visibleControls.isEmpty)
        _ = installingView.body
    }
}
