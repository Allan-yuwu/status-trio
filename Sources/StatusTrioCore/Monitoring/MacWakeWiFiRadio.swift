import CoreWLAN
import CryptoKit
import Foundation

extension WakeWiFiSelection {
    static func id(for name: String) -> String {
        SHA256.hash(data: Data(name.utf8)).map { String(format: "%02x", $0) }.joined()
    }
}

/// All synchronous CoreWLAN and preferred-profile reads run off the UI actor.
actor MacWakeWiFiRadio: WakeWiFiRadio {
    private let known = NetworksetupWiFiKnownNetworkProvider()

    func link() -> WakeWiFiLink? {
        guard let radio = CWWiFiClient.shared().interface(), let device = radio.interfaceName,
              radio.powerOn(), radio.interfaceMode() != .hostAP, radio.interfaceMode() != .IBSS
        else { return nil }
        let name = radio.ssid()
        guard name != nil || !radio.serviceActive() else { return nil }
        return WakeWiFiLink(interface: device, networkID: name.map { WakeWiFiSelection.id(for: $0) })
    }

    func knownNames() -> [String] {
        guard let radio = CWWiFiClient.shared().interface(), let device = radio.interfaceName else { return [] }
        var names = known.preferredNetworkSSIDs(interface: device)
        // Instant Hotspot can be associated without appearing in the preferred list.
        if let current = radio.ssid() { names.insert(current) }
        return names.sorted { $0.localizedStandardCompare($1) == .orderedAscending }
    }

    func available(on interface: String) -> [String: String] {
        guard !Task.isCancelled, let radio = CWWiFiClient.shared().interface(withName: interface), radio.powerOn(),
              let scan = try? radio.scanForNetworks(withSSID: nil), !Task.isCancelled else { return [:] }
        let saved = known.preferredNetworkSSIDs(interface: interface)
        var names = [String: String]()
        for name in scan.compactMap(\.ssid) where saved.contains(name) {
            names[WakeWiFiSelection.id(for: name)] = name
        }
        return names
    }

    func requestJoin(_ name: String, interface: String) async {
        guard !Task.isCancelled else { return }
        await Self.joinSaved(name, interface: interface)
    }

    static func joinSaved(_ name: String, interface: String) async {
        guard !Task.isCancelled else { return }
        _ = await BoundedProcessInvocation.run(
            executableURL: URL(fileURLWithPath: "/usr/sbin/networksetup"),
            arguments: ["-setairportnetwork", interface, name],
            timeout: .seconds(10), outputLimit: 4096
        )
    }
}
