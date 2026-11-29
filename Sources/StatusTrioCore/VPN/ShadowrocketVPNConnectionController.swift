import AppKit
import Foundation

/// Dispatches the installed client's explicit URL action, then verifies its
/// kernel tunnel. Opening the URL alone never completes a connect/disconnect.
final class ShadowrocketVPNConnectionController: VPNConnectionControlling, @unchecked Sendable {
    private let openAction: @Sendable (Bool) async -> Bool
    private let ownedTunnels: @Sendable () async -> Set<String>?
    private let sleep: @Sendable () async throws -> Void
    private let checks: Int

    init(
        openAction: @escaping @Sendable (Bool) async -> Bool = { await ShadowrocketVPNConnectionController.open(connected: $0) },
        ownedTunnels: @escaping @Sendable () async -> Set<String>? = {
            await Task.detached(priority: .utility) {
                guard let owned = ShadowrocketTunnelReader().read() else { return nil as Set<String>? }
                return owned.intersection(SystemTunnelInterfaceReader().readTunnelInterfaces())
            }.value
        },
        sleep: @escaping @Sendable () async throws -> Void = { try await Task.sleep(for: .milliseconds(500)) },
        checks: Int = 40
    ) {
        self.openAction = openAction
        self.ownedTunnels = ownedTunnels
        self.sleep = sleep
        self.checks = checks
    }

    func setConnected(_ connected: Bool, service: VPNServiceReading) async -> VPNConnectionResult {
        guard service.controlProvider == .shadowrocket, service.isEnabled, !Task.isCancelled,
              let initial = await ownedTunnels() else { return .rejected }
        if connected != initial.isEmpty { return .confirmed }
        guard await openAction(connected) else { return .rejected }
        for check in 0..<checks {
            guard !Task.isCancelled else { return .failed }
            if let owned = await ownedTunnels(), connected != owned.isEmpty { return .confirmed }
            if check < checks - 1 {
                do { try await sleep() } catch { return .failed }
            }
        }
        return .timedOut
    }

    @MainActor
    private static func open(connected: Bool) async -> Bool {
        guard let application = NSWorkspace.shared.urlForApplication(withBundleIdentifier: ShadowrocketTunnelReader.bundleID),
              let url = URL(string: connected ? "shadowrocket://connect" : "shadowrocket://disconnect") else { return false }
        let options = NSWorkspace.OpenConfiguration()
        options.activates = false
        return await withCheckedContinuation { continuation in
            NSWorkspace.shared.open([url], withApplicationAt: application, configuration: options) { _, error in
                continuation.resume(returning: error == nil)
            }
        }
    }
}
