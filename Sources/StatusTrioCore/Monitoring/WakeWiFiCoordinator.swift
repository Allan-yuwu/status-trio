import AppKit
import Combine

@MainActor
final class WakeWiFiCoordinator {
    private var subscriptions = Set<AnyCancellable>()
    private var task: Task<Void, Never>?
    private var generation = 0
    private var resumeHotspotChecksAfter: ContinuousClock.Instant?
    private var sleeping = false
    private var wakeDeadline: ContinuousClock.Instant?
    private var enabled = false
    private var selection = WakeWiFiSelection()
    private var access: WiFiNameAccess = .notDetermined
    private var state: WiFiState = .unavailable
    private var currentID: String?
    private let attempt = WakeWiFiAttempt(radio: MacWakeWiFiRadio())

    func start(settings: SettingsStore, store: SystemStatusStore) {
        let center = NSWorkspace.shared.notificationCenter
        NotificationCenter.default.publisher(for: PanelWiFiJoinController.manualJoin)
            .sink { [weak self] _ in
                guard let self else { return }
                wakeDeadline = nil
                resumeHotspotChecksAfter = .now.advanced(by: .seconds(45))
                cancel()
                schedule()
            }
            .store(in: &subscriptions)
        center.publisher(for: NSWorkspace.willSleepNotification)
            .sink { [weak self] _ in
                self?.sleeping = true
                self?.wakeDeadline = nil
                self?.cancel()
            }
            .store(in: &subscriptions)
        center.publisher(for: NSWorkspace.didWakeNotification)
            .sink { [weak self] _ in
                guard let self else { return }
                sleeping = false
                resumeHotspotChecksAfter = nil
                wakeDeadline = .now.advanced(by: .seconds(45))
                cancel()
                schedule()
            }
            .store(in: &subscriptions)
        settings.$wakeWiFiEnabled.combineLatest(settings.$wakeWiFiSelection)
            .sink { [weak self] enabled, selection in
                guard let self else { return }
                self.enabled = enabled
                self.selection = selection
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
                currentID = wifi.ssid.map { WakeWiFiSelection.id(for: $0) }
                if !eligible { cancel() }
                schedule()
            }
            .store(in: &subscriptions)
        settings.$wakeWiFiEnabled.combineLatest(settings.$wakeWiFiSelection, store.$snapshot.map(\.wifi.nameAccess))
            .map { enabled, selection, access in
                enabled && access == .authorized && selection.hotspot != nil && !selection.preferred.isEmpty
            }
            .removeDuplicates()
            .sink { [weak store] needed in store?.setWakeWiFiIdentityNeeded(needed) }
            .store(in: &subscriptions)
    }

    private var eligible: Bool {
        enabled && !selection.order.isEmpty && !sleeping && access == .authorized
            && state != .off && state != .shared && state != .temporary
    }

    private var inWakeWindow: Bool { wakeDeadline.map { .now < $0 } ?? false }
    private var monitoringHotspot: Bool {
        currentID != nil && selection.hotspot == currentID && !selection.preferred.isEmpty
    }

    private func schedule() {
        guard eligible, task == nil, inWakeWindow || monitoringHotspot else { return }
        let token = generation
        task = Task { [weak self] in
            guard let self else { return }
            defer { if token == generation { task = nil } }
            do {
                if let resumeHotspotChecksAfter { try await ContinuousClock().sleep(until: resumeHotspotChecksAfter) }
                if inWakeWindow { try await Task.sleep(for: .seconds(2)) }
                while !Task.isCancelled {
                    let outcome = try await attempt.run(selection: selection, onWake: inWakeWindow)
                    try Task.checkCancellation()
                    switch outcome {
                    case .settled:
                        wakeDeadline = nil
                        return
                    case .retry:
                        if inWakeWindow {
                            try await Task.sleep(for: .seconds(4))
                        } else if monitoringHotspot {
                            try await Task.sleep(for: .seconds(45))
                        } else {
                            return
                        }
                    case .onHotspot:
                        wakeDeadline = nil
                        try await Task.sleep(for: .seconds(45))
                    }
                }
            } catch { /* Sleep, opt-out, permission revocation, or edited priorities. */ }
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
