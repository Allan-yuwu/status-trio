import CoreWLAN
import Foundation

/// Requests a join to the designated personal hotspot from the panel.
///
/// macOS owns waking a sleeping Instant Hotspot: there is no public API to
/// enumerate those devices or to trigger the Bluetooth discovery path. This
/// issues the documented `networksetup` join request and verifies whether the
/// association actually appeared. Callers must fall back to the system Wi-Fi
/// settings when this returns false, so the row is never a dead button.
enum WiFiHotspotJoiner {
    private static let verificationWindow = 8

    static func join(name: String) async -> Bool {
        guard !name.isEmpty,
              let interface = CWWiFiClient.shared().interface()?.interfaceName
        else {
            WakeWiFiTrace.record("hotspot join skipped: no interface")
            return false
        }

        WakeWiFiTrace.record("hotspot join requested")
        let outcome = await BoundedProcessInvocation.run(
            executableURL: URL(fileURLWithPath: "/usr/sbin/networksetup"),
            arguments: ["-setairportnetwork", interface, name],
            timeout: .seconds(10),
            outputLimit: 4096
        )
        guard case .exited = outcome else {
            WakeWiFiTrace.record("hotspot join command failed")
            return false
        }

        for _ in 0..<verificationWindow {
            try? await Task.sleep(for: .seconds(1))
            if isJoined(name: name) {
                WakeWiFiTrace.record("hotspot join settled")
                return true
            }
        }
        WakeWiFiTrace.record("hotspot join unresolved -> hand off to system")
        return false
    }

    private static func isJoined(name: String) -> Bool {
        guard let interface = CWWiFiClient.shared().interface(),
              interface.powerOn(), interface.serviceActive()
        else { return false }
        return interface.ssid() == name
    }
}
