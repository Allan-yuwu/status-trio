import CoreWLAN
import CryptoKit
import Foundation

/// Only identifiers for explicitly selected networks are kept in local preferences.
/// Resolve display names from macOS each time the user opens Network settings.
struct WakeWiFiSelection: Codable, Equatable, Sendable {
    var preferred: [String] = []
    var hotspot: String?

    static func id(for name: String) -> String {
        SHA256.hash(data: Data(name.utf8)).map { String(format: "%02x", $0) }.joined()
    }

    var order: [String] { preferred + (hotspot.map { [$0] } ?? []) }

    /// Only saved Wi-Fi networks are join targets. The hotspot is an identity
    /// marker used to recognise when to look for a preferred network again;
    /// macOS Auto-Join Hotspot owns connecting to it.
    var joinTargets: [String] { preferred }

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

    /// A wake may upgrade a lower-ranked connection. After that, only the
    /// designated hotspot may be displaced. Never downgrade a selected Wi-Fi.
    /// The hotspot is never returned as a join target.
    func targets(current: String?, onWake: Bool) -> [String] {
        let currentID = current.map { Self.id(for: $0) }
        guard onWake || (hotspot != nil && currentID == hotspot) else { return [] }
        if let currentID, let index = preferred.firstIndex(of: currentID) {
            return Array(preferred.prefix(index))
        }
        return preferred
    }
}

/// A redacted SSID does not prove an association: macOS also reports an
/// active Wi-Fi service while the Mac is not joined to any network.
enum WakeWiFiIdentity: Equatable, Sendable {
    case associated
    case unknown
    case offline
}

struct WakeWiFiLink: Equatable, Sendable {
    let interface: String
    let ssid: String?
    var identity: WakeWiFiIdentity = .associated
}

protocol WakeWiFiRadio: Sendable {
    func link() async -> WakeWiFiLink?
    func available(on interface: String) async -> [String: String]
    func requestJoin(_ name: String, interface: String) async
}

actor MacWakeWiFiRadio: WakeWiFiRadio {
    private let known = NetworksetupWiFiKnownNetworkProvider()

    func link() -> WakeWiFiLink? {
        guard let radio = CWWiFiClient.shared().interface(), let device = radio.interfaceName,
              radio.powerOn(), radio.interfaceMode() != .hostAP, radio.interfaceMode() != .IBSS
        else { return nil }
        guard let ssid = radio.ssid() else {
            return WakeWiFiLink(
                interface: device,
                ssid: nil,
                identity: radio.serviceActive() ? .unknown : .offline
            )
        }
        return WakeWiFiLink(interface: device, ssid: ssid)
    }

    func knownNames() -> [String] {
        guard let radio = CWWiFiClient.shared().interface(), let device = radio.interfaceName else { return [] }
        var names = known.preferredNetworkSSIDs(interface: device)
        // Instant Hotspot can be the active connection without a preferred profile.
        if let current = radio.ssid() { names.insert(current) }
        return names.sorted { $0.localizedStandardCompare($1) == .orderedAscending }
    }

    func available(on interface: String) -> [String: String] {
        guard let radio = CWWiFiClient.shared().interface(withName: interface), radio.powerOn(),
              let scan = try? radio.scanForNetworks(withSSID: nil), !Task.isCancelled else { return [:] }
        let saved = known.preferredNetworkSSIDs(interface: interface)
        var result = [String: String]()
        for name in scan.compactMap(\.ssid) where saved.contains(name) {
            result[WakeWiFiSelection.id(for: name)] = name
        }
        WakeWiFiTrace.record("scan visiblePreferred=\(result.count)")
        return result
    }

    func requestJoin(_ name: String, interface: String) async {
        guard !Task.isCancelled else { return }
        // Pass the SSID as a single argument. Authentication stays with macOS.
        _ = await BoundedProcessInvocation.run(
            executableURL: URL(fileURLWithPath: "/usr/sbin/networksetup"),
            arguments: ["-setairportnetwork", interface, name],
            timeout: .seconds(10), outputLimit: 4096
        )
    }
}

enum WakeWiFiOutcome: Equatable, Sendable { case settled, retry, onHotspot, handoff }

struct WakeWiFiAttempt {
    let radio: any WakeWiFiRadio
    var settle: @Sendable () async throws -> Void = { try await Task.sleep(for: .seconds(1)) }

    func run(selection: WakeWiFiSelection, onWake: Bool) async throws -> WakeWiFiOutcome {
        try Task.checkCancellation()
        guard let initial = await radio.link() else {
            WakeWiFiTrace.record("link unavailable -> retry")
            return .retry
        }
        guard initial.identity == .associated else {
            WakeWiFiTrace.record("identity=\(String(describing: initial.identity)) -> retry")
            return .retry
        }
        let targets = selection.targets(current: initial.ssid, onWake: onWake)
        guard !targets.isEmpty else { return .settled }
        let visible = await radio.available(on: initial.interface)
        let joinable = targets.filter { visible[$0] != nil }
        if joinable.isEmpty {
            if let current = initial.ssid, WakeWiFiSelection.id(for: current) == selection.hotspot {
                WakeWiFiTrace.record("onHotspot preferred absent -> keep watching")
                return .onHotspot
            }
            // No preferred Wi-Fi is available. Do not keep scanning until the
            // wake window expires; hand the hotspot over to macOS.
            WakeWiFiTrace.record("handoff reason=noPreferredVisible")
            return .handoff
        }
        for id in joinable {
            try Task.checkCancellation()
            guard let name = visible[id] else { continue }
            // Recheck after the scan and between candidates. macOS or the user
            // can pick another network while scanning or authenticating.
            guard await radio.link() == initial else { return .retry }
            try Task.checkCancellation()
            WakeWiFiTrace.record("join requested id=\(String(id.prefix(8)))")
            await radio.requestJoin(name, interface: initial.interface)
            for _ in 0..<5 {
                try Task.checkCancellation()
                if let link = await radio.link() {
                    guard link.interface == initial.interface else { return .retry }
                    if link.ssid == name {
                        WakeWiFiTrace.record("join settled id=\(String(id.prefix(8)))")
                        return id == selection.hotspot && !selection.preferred.isEmpty ? .onHotspot : .settled
                    }
                    if let other = link.ssid, other != initial.ssid { return .retry }
                }
                try await settle()
            }
            WakeWiFiTrace.record("join unresolved id=\(String(id.prefix(8)))")
        }
        if let current = initial.ssid {
            if WakeWiFiSelection.id(for: current) == selection.hotspot { return .onHotspot }
            if selection.preferred.contains(WakeWiFiSelection.id(for: current)) { return .settled }
        }
        return .retry
    }
}
