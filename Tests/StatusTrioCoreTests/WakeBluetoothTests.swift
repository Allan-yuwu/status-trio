import Foundation
import Testing
@testable import StatusTrioCore

private actor SimulatedPairedDevices {
    var attempts: [String: Int] = [:]
    func connect(_ id: String) -> Bool {
        attempts[id, default: 0] += 1
        return id == "keyboard"
    }
}

struct WakeBluetoothTests {
    @Test func retriesOnlyUnresolvedSelectedDevices() async throws {
        let radio = SimulatedPairedDevices()
        let attempt = WakeBluetoothAttempt(connectIfNeeded: { await radio.connect($0) }, sleep: { _ in })
        try await attempt.run(addresses: ["keyboard", "mouse"])
        #expect(await radio.attempts == ["keyboard": 1, "mouse": 3])
    }

    @Test func emptySelectionOrCancelledWakeMakesNoRequests() async throws {
        let radio = SimulatedPairedDevices()
        let attempt = WakeBluetoothAttempt(connectIfNeeded: { await radio.connect($0) },
                                           sleep: { _ in throw CancellationError() })
        try await attempt.run(addresses: [])
        await #expect(throws: CancellationError.self) { try await attempt.run(addresses: ["keyboard"]) }
        #expect(await radio.attempts.isEmpty)
    }

    @Test @MainActor func wakePreferencesAreOffByDefaultAndPersistLocally() throws {
        let suite = "WakeBluetoothTests.\(UUID().uuidString)"
        let defaults = try #require(UserDefaults(suiteName: suite))
        defer { defaults.removePersistentDomain(forName: suite) }
        let settings = SettingsStore(defaults: defaults)
        #expect(!settings.wakeBluetoothEnabled)
        #expect(settings.wakeBluetoothAddresses.isEmpty)
        settings.wakeBluetoothEnabled = true
        settings.wakeBluetoothAddresses = ["01:02:03:04:05:06"]
        let restored = SettingsStore(defaults: defaults)
        #expect(restored.wakeBluetoothEnabled)
        #expect(restored.wakeBluetoothAddresses == settings.wakeBluetoothAddresses)
    }
}

@MainActor
struct PanelWiFiJoinTests {
    let target = WiFiNetworkIdentity(ssid: " test network ", security: .wpa2Personal)

    @Test func failedAssociationReportsFailureAndAllowsRetry() async {
        let join = PanelWiFiJoinController { _, _ in false }
        await withCheckedContinuation { continuation in
            join.start(target, action: .joinSaved) { continuation.resume() }
            #expect(join.pending == target)
        }
        #expect(join.pending == nil)
        #expect(join.failed == target)
        join.cancel()
        #expect(join.failed == nil)
    }

    @Test func staleCompletionAfterCloseDoesNotRefresh() async {
        let join = PanelWiFiJoinController { _, _ in true }
        var refreshed = false
        join.start(target, action: .joinSaved) { refreshed = true }
        join.cancel()
        await Task.yield()
        #expect(!refreshed)
        #expect(join.pending == nil)
        #expect(join.failed == nil)
    }
}
