import Combine
import CoreWLAN
import Foundation

/// A confirmed association, not the command's exit status, completes the row.
actor PanelWiFiRadio {
    func join(_ key: WiFiNetworkIdentity, action: WiFiNetworkRowAction) async -> Bool {
        guard !Task.isCancelled, !key.ssid.isEmpty,
              let radio = CWWiFiClient.shared().interface(), let interface = radio.interfaceName,
              radio.powerOn(), radio.interfaceMode() != .hostAP, radio.interfaceMode() != .IBSS,
              let scan = try? radio.scanForNetworks(withSSID: Data(key.ssid.utf8))
        else { return false }
        let matches = scan.filter { $0.ssid == key.ssid && CoreWLANNetworkWorker.securityKind(for: $0) == key.security }
        guard let target = matches.max(by: { $0.rssiValue < $1.rssiValue }), !Task.isCancelled else { return false }

        switch action {
        case .joinSaved:
            // networksetup selects by SSID alone. Leave ambiguous, mixed-security
            // names to the system pane instead of joining the other network.
            guard !scan.contains(where: { $0.ssid == key.ssid && CoreWLANNetworkWorker.securityKind(for: $0) != key.security }),
                  NetworksetupWiFiKnownNetworkProvider().preferredNetworkSSIDs(interface: interface).contains(key.ssid),
                  !Task.isCancelled else { return false }
            await MacWakeWiFiRadio.joinSaved(key.ssid, interface: interface)
        case .joinOpen:
            guard [.open, .owe, .oweTransition].contains(key.security) else { return false }
            do { try radio.associate(to: target, password: nil) } catch { return false }
        case .none, .openSettings:
            return false
        }

        let accessPoints = Set(matches.compactMap { $0.bssid?.lowercased() })
        for attempt in 0..<12 {
            guard !Task.isCancelled, radio.powerOn() else { return false }
            if radio.ssid() == key.ssid,
               let current = radio.bssid()?.lowercased(), accessPoints.contains(current) { return true }
            if attempt < 11 {
                do { try await Task.sleep(for: .milliseconds(500)) } catch { return false }
            }
        }
        return false
    }
}

@MainActor
final class PanelWiFiJoinController: ObservableObject {
    static let manualJoin = Notification.Name("StatusTrioManualWiFiJoin")
    @Published private(set) var pending: WiFiNetworkIdentity?
    @Published private(set) var failed: WiFiNetworkIdentity?
    private let connect: @Sendable (WiFiNetworkIdentity, WiFiNetworkRowAction) async -> Bool
    private var task: Task<Void, Never>?

    init(connect: @escaping @Sendable (WiFiNetworkIdentity, WiFiNetworkRowAction) async -> Bool = {
        await PanelWiFiRadio().join($0, action: $1)
    }) {
        self.connect = connect
    }

    func start(_ key: WiFiNetworkIdentity, action: WiFiNetworkRowAction, refresh: @escaping () -> Void) {
        guard task == nil, action == .joinSaved || action == .joinOpen else { return }
        failed = nil
        pending = key
        NotificationCenter.default.post(name: Self.manualJoin, object: nil)
        task = Task { [weak self, connect] in
            guard !Task.isCancelled else { return }
            let joined = await connect(key, action)
            guard !Task.isCancelled, let self else { return }
            pending = nil
            failed = joined ? nil : key
            task = nil
            refresh()
        }
    }

    func cancel() {
        task?.cancel()
        task = nil
        pending = nil
        failed = nil
    }
}
