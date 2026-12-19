import Combine
import Foundation
import ServiceManagement

@MainActor
public final class LoginItemController: ObservableObject {
    public struct Service {
        public var status: () -> SMAppService.Status
        public var register: () throws -> Void
        public var unregister: () throws -> Void
        public var openSettings: () -> Void

        public init(
            status: @escaping () -> SMAppService.Status,
            register: @escaping () throws -> Void,
            unregister: @escaping () throws -> Void,
            openSettings: @escaping () -> Void
        ) {
            self.status = status
            self.register = register
            self.unregister = unregister
            self.openSettings = openSettings
        }

        public static var mainApp: Service {
            Service(
                status: { SMAppService.mainApp.status },
                register: { try SMAppService.mainApp.register() },
                unregister: { try SMAppService.mainApp.unregister() },
                openSettings: { SMAppService.openSystemSettingsLoginItems() }
            )
        }
    }

    private let service: Service
    public let isAvailable: Bool
    @Published public private(set) var status: SMAppService.Status
    @Published public private(set) var lastError: String?

    public var isEnabled: Bool { status == .enabled }
    public var requiresApproval: Bool { status == .requiresApproval }

    public init(
        service: Service = .mainApp,
        isAvailable: Bool = Bundle.main.bundleURL.pathExtension == "app"
    ) {
        self.service = service
        self.isAvailable = isAvailable
        self.status = service.status()
    }

    public func refresh() {
        status = service.status()
    }

    public func setEnabled(_ enabled: Bool) {
        lastError = nil
        do {
            if enabled {
                try service.register()
            } else {
                try service.unregister()
            }
        } catch {
            lastError = error.localizedDescription
        }
        status = service.status()
    }

    public func openSystemSettings() {
        service.openSettings()
    }
}
