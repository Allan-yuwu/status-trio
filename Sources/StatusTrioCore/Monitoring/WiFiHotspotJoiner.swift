import CoreWLAN
import Foundation

/// Requests a join to the designated personal hotspot from the panel.
///
/// The hotspot is a WPA2/WPA3 personal network, so `networksetup` refuses the
/// join without a password (error -3900). The password is kept in the Keychain
/// by `WiFiHotspotPasswordStore`. macOS still owns waking a *sleeping* Instant
/// Hotspot: there is no public API to enumerate those BLE-discovered devices,
/// so a hotspot that is not broadcasting cannot be joined here. Callers must
/// fall back to the system Wi-Fi settings when this returns false, so the row
/// is never a dead button.
enum WiFiHotspotJoiner {
    private static let verificationWindow = 8

    /// The Wi-Fi menu shows a friendly device name that can differ from the
    /// broadcast SSID by whitespace. Join requests must use the exact SSID.
    static func matches(_ scanned: String, requested: String) -> Bool {
        let fold: (String) -> String = {
            $0.unicodeScalars
                .filter { !CharacterSet.whitespaces.contains($0) }
                .map { String($0) }
                .joined()
        }
        return fold(scanned) == fold(requested)
    }

    static func join(name: String) async -> Bool {
        guard !name.isEmpty,
              let interface = CWWiFiClient.shared().interface(),
              let device = interface.interfaceName
        else {
            WakeWiFiTrace.record("hotspot join skipped: no interface")
            return false
        }

        let ssid = resolvedSSID(for: name, on: interface) ?? name
        guard let password = WiFiHotspotPasswordStore.password(for: name)
                ?? WiFiHotspotPasswordStore.password(for: ssid),
              !password.isEmpty
        else {
            WakeWiFiTrace.record("hotspot join skipped: no stored password")
            return false
        }

        WakeWiFiTrace.record("hotspot join requested with stored credentials")
        let outcome = await BoundedProcessInvocation.run(
            executableURL: URL(fileURLWithPath: "/usr/sbin/networksetup"),
            arguments: ["-setairportnetwork", device, ssid, password],
            timeout: .seconds(10),
            outputLimit: 4096
        )
        guard case let .exited(output) = outcome else {
            WakeWiFiTrace.record("hotspot join command failed")
            return false
        }
        let response = String(decoding: output, as: UTF8.self)
        // networksetup exits 0 even when it refuses the join.
        if response.contains("Could not find network") {
            WakeWiFiTrace.record("hotspot join rejected: network not visible")
            return false
        }
        if response.contains("Failed to join network") {
            WakeWiFiTrace.record("hotspot join rejected: association failed")
            return false
        }

        for _ in 0..<verificationWindow {
            try? await Task.sleep(for: .seconds(1))
            if interface.ssid() == ssid {
                WakeWiFiTrace.record("hotspot join settled")
                return true
            }
        }
        WakeWiFiTrace.record("hotspot join unresolved -> hand off to system")
        return false
    }

    private static func resolvedSSID(for name: String, on interface: CWInterface) -> String? {
        guard let scan = try? interface.scanForNetworks(withSSID: nil, includeHidden: true) else {
            return nil
        }
        if let exact = scan.first(where: { $0.ssid == name })?.ssid { return exact }
        return scan.first(where: { matches($0.ssid ?? "", requested: name) })?.ssid
    }
}
