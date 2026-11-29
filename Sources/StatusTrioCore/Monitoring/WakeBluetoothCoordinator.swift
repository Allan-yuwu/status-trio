import AppKit
import Combine
import CoreBluetooth
import IOBluetooth

/// Recheck pairing and the live link before every connect, including retries.
private actor PairedBluetoothRadio {
    func connectIfNeeded(_ address: String) -> Bool {
        guard !Task.isCancelled, CBManager.authorization == .allowedAlways,
              IOBluetoothHostController.default()?.powerState == kBluetoothHCIPowerStateON,
              let paired = IOBluetoothDevice.pairedDevices() as? [IOBluetoothDevice],
              let device = paired.first(where: {
                  BluetoothDeviceActionTargeting.matches(reported: $0.addressString, wanted: address)
              }) else { return false }
        if device.isConnected() { return true }
        guard !Task.isCancelled else { return false }
        // A bounded Bluetooth page timeout (in 0.625 ms units) prevents an
        // out-of-range keyboard from holding up the other selected devices.
        _ = device.openConnection(nil, withPageTimeout: 3200, authenticationRequired: false)
        return device.isConnected()
    }
}

struct WakeBluetoothAttempt: Sendable {
    var connectIfNeeded: @Sendable (String) async -> Bool
    var sleep: @Sendable (Duration) async throws -> Void = { try await Task.sleep(for: $0) }

    func run(addresses: Set<String>) async throws {
        let deadline = ContinuousClock.now.advanced(by: .seconds(20))
        var pending = addresses.sorted()
        for delay in [Duration.milliseconds(350), .seconds(2), .seconds(4)] {
            guard !pending.isEmpty else { return }
            try await sleep(delay)
            var retry: [String] = []
            for address in pending {
                try Task.checkCancellation()
                guard .now < deadline else { return }
                if !(await connectIfNeeded(address)) { retry.append(address) }
            }
            pending = retry
        }
    }
}

@MainActor
final class WakeBluetoothCoordinator {
    private var observers = Set<AnyCancellable>()
    private var task: Task<Void, Never>?
    private let radio = PairedBluetoothRadio()

    func start(settings: SettingsStore) {
        let center = NSWorkspace.shared.notificationCenter
        settings.$wakeBluetoothEnabled.combineLatest(settings.$wakeBluetoothAddresses)
            .sink { [weak self] _, _ in self?.task?.cancel() }
            .store(in: &observers)
        center.publisher(for: NSWorkspace.willSleepNotification)
            .sink { [weak self] _ in self?.task?.cancel() }.store(in: &observers)
        center.publisher(for: NSWorkspace.didWakeNotification)
            .sink { [weak self, weak settings] _ in
                guard let self, let settings else { return }
                task?.cancel()
                let selected = settings.wakeBluetoothAddresses
                guard settings.wakeBluetoothEnabled, !selected.isEmpty, CBManager.authorization == .allowedAlways else { return }
                let work = WakeBluetoothAttempt { [radio] in await radio.connectIfNeeded($0) }
                task = Task { try? await work.run(addresses: selected) }
            }.store(in: &observers)
    }

    func stop() {
        observers.removeAll()
        task?.cancel()
        task = nil
    }
}
