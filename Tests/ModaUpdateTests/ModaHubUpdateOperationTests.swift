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
}
