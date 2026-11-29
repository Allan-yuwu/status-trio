import AppKit
import ApplicationServices

/// Uses the switch in the system VPN pane. The client application is never
/// launched by this controller. One user request owns one bounded attempt.
@MainActor
final class SystemVPNConnectionController: VPNConnectionControlling {
    func setConnected(_ connected: Bool, service: VPNServiceReading) async -> VPNConnectionResult {
        guard service.isEnabled, !Task.isCancelled else { return .rejected }
        guard AXIsProcessTrusted() else {
            _ = AXIsProcessTrustedWithOptions(["AXTrustedCheckOptionPrompt": true] as CFDictionary)
            return .permissionRequired
        }
        if SystemVPNAccessibility.target(serviceName: service.name, allowsSingleSwitch: service.isOnlyConfiguredVPN) == nil {
            guard await openVPNPane() else { return .rejected }
        }
        var pressed = false
        for _ in 0..<40 {
            guard !Task.isCancelled else { return .failed }
            if let target = SystemVPNAccessibility.target(serviceName: service.name,
                                                         allowsSingleSwitch: service.isOnlyConfiguredVPN) {
                if target.candidate.isOn == connected { return .confirmed }
                if !pressed && target.candidate.isEnabled {
                    guard AXUIElementPerformAction(target.element, kAXPressAction as CFString) == .success else { return .rejected }
                    pressed = true
                }
            }
            do { try await Task.sleep(for: .milliseconds(500)) } catch { return .failed }
        }
        return .timedOut
    }

    private func openVPNPane() async -> Bool {
        guard let app = NSWorkspace.shared.urlForApplication(withBundleIdentifier: "com.apple.systempreferences"),
              let url = URL(string: "x-apple.systempreferences:com.apple.NetworkExtensionSettingsUI.NESettingsUIExtension") else { return false }
        let options = NSWorkspace.OpenConfiguration()
        options.activates = false
        // The Settings URL handler can show its window even without activation.
        // Ask Launch Services to keep this instance hidden as part of the open,
        // rather than showing it and hiding it after the request completes.
        options.hides = true
        options.promptsUserIfNeeded = false
        return await withCheckedContinuation { continuation in
            NSWorkspace.shared.open([url], withApplicationAt: app, configuration: options) { _, error in
                continuation.resume(returning: error == nil)
            }
        }
    }
}
