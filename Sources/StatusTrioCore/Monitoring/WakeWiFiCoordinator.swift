import AppKit
import Combine

@MainActor
final class WakeWiFiCoordinator {
    private var subscriptions = Set<AnyCancellable>()
    private var task: Task<Void, Never>?
    private var generation = 0
    private var sleeping = false
    private var wakeDeadline: ContinuousClock.Instant?
    private var enabled = false
    private var selection = WakeWiFiSelection()
    private var access: WiFiNameAccess = .notDetermined
    private var state: WiFiState = .unavailable
    private var current: String?
    private let attempt = WakeWiFiAttempt(radio: MacWakeWiFiRadio())
    private static let wakeWindow: Duration = .seconds(90)

    func start(settings: SettingsStore, store: SystemStatusStore) {
        let center = NSWorkspace.shared.notificationCenter
        center.publisher(for: NSWorkspace.willSleepNotification)
            .sink { [weak self] _ in self?.sleeping = true; self?.cancel() }
            .store(in: &subscriptions)
        center.publisher(for: NSWorkspace.didWakeNotification)
            .sink { [weak self] _ in
                guard let self else { return }
                sleeping = false
                wakeDeadline = .now.advanced(by: Self.wakeWindow)
                WakeWiFiTrace.record("wake window=90s")
                cancel()
                schedule()
            }
            .store(in: &subscriptions)
        settings.$wakeWiFiEnabled.combineLatest(settings.$wakeWiFiSelection)
            .sink { [weak self, weak store] enabled, selection in
                guard let self else { return }
                self.enabled = enabled
                self.selection = selection
                store?.setWakeWiFiIdentityNeeded(enabled && selection.hotspot != nil && !selection.preferred.isEmpty)
                cancel()
                schedule()
            }
            .store(in: &subscriptions)
        store.$snapshot.map(\.wifi)
            .removeDuplicates { $0.state == $1.state && $0.nameAccess == $1.nameAccess && $0.ssid == $1.ssid }
            .sink { [weak self] wifi in
                guard let self else { return }
                state = wifi.state
                access = wifi.nameAccess
                current = wifi.ssid
                if !eligible { cancel() }
                schedule()
            }
            .store(in: &subscriptions)
    }

    private var eligible: Bool {
        enabled && !selection.order.isEmpty && !sleeping && access == .authorized
            && state != .off && state != .shared && state != .temporary
    }

    private var inWakeWindow: Bool { wakeDeadline.map { .now < $0 } ?? false }

    private func schedule() {
        let onHotspot = current.map { WakeWiFiSelection.id(for: $0) == selection.hotspot } ?? false
        guard eligible, task == nil, inWakeWindow || (onHotspot && !selection.preferred.isEmpty) else { return }
        let token = generation
        task = Task { [weak self] in
            guard let self else { return }
            defer { if token == generation { task = nil } }
            do {
                if inWakeWindow { try await Task.sleep(for: .seconds(2)) }
                while !Task.isCancelled {
                    let outcome = try await attempt.run(selection: selection, onWake: inWakeWindow)
                    try Task.checkCancellation()
                    switch outcome {
                    case .settled:
                        wakeDeadline = nil
                        return
                    case .retry:
                        guard inWakeWindow else { return }
                        try await Task.sleep(for: .seconds(4))
                    case .onHotspot:
                        wakeDeadline = nil
                        try await Task.sleep(for: .seconds(45))
                    case .handoff:
                        // macOS Auto-Join Hotspot owns the fallback connection.
                        // Keep the snapshot subscription alive so the existing
                        // onHotspot path can switch back to preferred Wi-Fi.
                        wakeDeadline = nil
                        WakeWiFiTrace.record("handoff: waiting for macOS Auto-Join Hotspot")
                        return
                    }
                }
            } catch is CancellationError {
                // Expected on sleep, opt-out, or a changed selection.
            } catch {
                WakeWiFiTrace.record("attempt failed error=\(String(describing: error))")
            }
        }
    }

    private func cancel() {
        generation += 1
        task?.cancel()
        task = nil
    }

    func stop() {
        subscriptions.removeAll()
        wakeDeadline = nil
        cancel()
    }
}
