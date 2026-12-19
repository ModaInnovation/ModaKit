import Foundation
import ModaAppCore
import Sparkle
import Testing
@testable import ModaUpdate

@Suite("ModaUpdate")
struct ModaUpdateTests {
    @Test("Transitions through check, download progress, extraction, ready, and blocker gating")
    @MainActor
    func updateStateMachineAndBlocker() {
        let center = UpdateCenter(bundle: .main)
        var events: [UpdateEvent] = []
        center.onEvent = { events.append($0) }

        var cancelled = false
        center.showUserInitiatedUpdateCheck { cancelled = true }
        #expect(center.phase == .checking)

        center.showDownloadInitiated { cancelled = true }
        #expect(center.phase == .downloading)
        center.showDownloadDidReceiveExpectedContentLength(100)
        center.showDownloadDidReceiveData(ofLength: 25)
        #expect(center.progress == 0.25)
        center.showDownloadDidReceiveData(ofLength: 100)
        #expect(center.progress == 1.0)

        center.showDownloadDidStartExtractingUpdate()
        #expect(center.phase == .extracting)
        #expect(center.progress == nil)
        center.showExtractionReceivedProgress(0.6)
        #expect(center.progress == 0.6)

        // Blocker prevents automatic install when ready.
        center.updateBlocker = { "Recording in progress" }
        var installedChoice: SPUUserUpdateChoice?
        center.showReady { choice in installedChoice = choice }
        #expect(center.phase == .ready)
        #expect(center.blocker == "Recording in progress")
        #expect(installedChoice == nil)
        #expect(events.contains(.blocked("Recording in progress")))

        // Clearing blocker allows install() to proceed with the retained choice.
        center.updateBlocker = nil
        center.install()
        #expect(center.phase == .installing)
        #expect(center.blocker == nil)
        #expect(installedChoice == .install)

        center.showUpdateInstalledAndRelaunched(true) {}
        #expect(center.phase == .installed)
        #expect(!cancelled)
    }

    @Test("Cancel dismisses active check and invokes cancellation handler")
    @MainActor
    func cancelResetsActivePhase() {
        let center = UpdateCenter(bundle: .main)
        var cancelled = false
        center.showUserInitiatedUpdateCheck { cancelled = true }
        #expect(center.phase == .checking)

        center.cancel()
        #expect(cancelled)
        #expect(center.phase == .idle)
    }

    @Test("Error phase persists across dismissUpdateInstallation for Retry UI")
    @MainActor
    func errorPhasePersistsForRetry() {
        let center = UpdateCenter(bundle: .main)
        var acknowledged = false
        let error = NSError(domain: "ModaUpdateTest", code: 42, userInfo: [NSLocalizedDescriptionKey: "Network offline"])
        center.showUpdaterError(error) { acknowledged = true }

        #expect(acknowledged)
        #expect(center.phase == .failed("Network offline"))

        center.dismissUpdateInstallation()
        #expect(center.phase == .failed("Network offline"))
    }

    @Test("Fallback version string reacts live to ModaLocale changes")
    @MainActor
    func versionReactsToLocaleChanges() {
        let original = ModaLocale.shared.preference
        defer { ModaLocale.shared.preference = original }

        let center = UpdateCenter(bundle: .main)
        ModaLocale.shared.preference = .chinese
        #expect(center.version == "开发版")

        ModaLocale.shared.preference = .english
        #expect(center.version == "Development")
    }
}
