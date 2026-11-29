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
            guard await loadSettingsInBackground() else { return .rejected }
        }
        var pressed = false
        var selectedPane = false
        for _ in 0..<40 {
            guard !Task.isCancelled else { return .failed }
            if let target = SystemVPNAccessibility.target(serviceName: service.name,
                                                         allowsSingleSwitch: service.isOnlyConfiguredVPN) {
                if target.candidate.isOn == connected { return .confirmed }
                if !pressed && target.candidate.isEnabled {
                    guard AXUIElementPerformAction(target.element, kAXPressAction as CFString) == .success else { return .rejected }
                    pressed = true
                }
            } else if !pressed && !selectedPane {
                selectedPane = SystemVPNAccessibility.selectVPNPane()
            }
            do { try await Task.sleep(for: .milliseconds(500)) } catch { return .failed }
        }
        return .timedOut
    }

    private func loadSettingsInBackground() async -> Bool {
        guard let app = NSWorkspace.shared.urlForApplication(withBundleIdentifier: "com.apple.systempreferences") else { return false }
        let options = NSWorkspace.OpenConfiguration()
        options.activates = false
        // Opening a settings URL lets its handler show a window independently
        // of Launch Services' flags. Launch only the hidden application, then
        // select its VPN sidebar row through Accessibility without reopening it.
        options.hides = true
        options.promptsUserIfNeeded = false
        return await withCheckedContinuation { continuation in
            NSWorkspace.shared.openApplication(at: app, configuration: options) { _, error in
                continuation.resume(returning: error == nil)
            }
        }
    }
}
