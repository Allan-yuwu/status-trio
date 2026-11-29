import Foundation

/// Local preferences hold only fingerprints of the networks the user selected.
/// The hotspot always comes last, separately from the reorderable Wi-Fi list.
struct WakeWiFiSelection: Codable, Equatable, Sendable {
    var preferred: [String] = []
    var hotspot: String?
    var order: [String] { preferred + (hotspot.map { [$0] } ?? []) }

    mutating func add(_ id: String) {
        guard !order.contains(id) else { return }
        preferred.append(id)
    }

    mutating func setHotspot(_ id: String?) {
        preferred.removeAll { $0 == id }
        hotspot = id
    }

    mutating func move(_ id: String, to destination: String) {
        guard let from = preferred.firstIndex(of: id),
              let to = preferred.firstIndex(of: destination), from != to else { return }
        preferred.insert(preferred.remove(at: from), at: to)
    }

    func targets(current: String?, onWake: Bool) -> [String] {
        guard onWake || (hotspot != nil && current == hotspot) else { return [] }
        if let current, let rank = order.firstIndex(of: current) { return Array(order.prefix(rank)) }
        // A working connection outside the list can be upgraded to preferred Wi-Fi.
        // Only a disconnected Mac should fall back to cellular.
        return current == nil ? order : preferred
    }
}

struct WakeWiFiLink: Equatable, Sendable {
    let interface: String
    let networkID: String?
}

protocol WakeWiFiRadio: Sendable {
    /// nil means the interface is off, unavailable, or its identity is redacted.
    func link() async -> WakeWiFiLink?
    func available(on interface: String) async -> [String: String]
    func requestJoin(_ name: String, interface: String) async
}

enum WakeWiFiOutcome: Equatable { case settled, retry, onHotspot }

struct WakeWiFiAttempt {
    let radio: any WakeWiFiRadio
    var settle: @Sendable () async throws -> Void = { try await Task.sleep(for: .seconds(1)) }

    func run(selection: WakeWiFiSelection, onWake: Bool) async throws -> WakeWiFiOutcome {
        try Task.checkCancellation()
        guard let initial = await radio.link() else { return .retry }
        var targets = selection.targets(current: initial.networkID, onWake: onWake)
        guard !targets.isEmpty else { return .settled }
        // Some failed associations drop the old link. In that case try the
        // remaining choices, then restore the original saved connection if visible.
        if let original = initial.networkID, selection.order.contains(original) {
            targets.append(original)
        }
        var expected = initial
        let visible = await radio.available(on: initial.interface)
        for id in targets {
            try Task.checkCancellation()
            guard let name = visible[id] else { continue }
            // macOS may have roamed, or the user may have switched connections
            // while the scan or the previous join was in flight.
            guard await radio.link() == expected else { return .retry }
            if id == expected.networkID { break }
            try Task.checkCancellation()
            await radio.requestJoin(name, interface: initial.interface)
            for check in 0...5 {
                if check > 0 { try await settle() }
                try Task.checkCancellation()
                if let link = await radio.link() {
                    guard link.interface == initial.interface else { return .retry }
                    if link.networkID == id {
                        return id == selection.hotspot && !selection.preferred.isEmpty ? .onHotspot : .settled
                    }
                    if let other = link.networkID, other != initial.networkID { return .retry }
                }
            }
            guard let after = await radio.link(), after.interface == initial.interface,
                  after.networkID == nil || after.networkID == initial.networkID else { return .retry }
            expected = after
        }
        guard expected == initial, await radio.link() == initial else { return .retry }
        if let current = initial.networkID {
            if current == selection.hotspot { return .onHotspot }
            if selection.preferred.contains(current) { return .settled }
        }
        return .retry
    }
}
