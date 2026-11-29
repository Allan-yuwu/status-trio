import ApplicationServices
import Darwin
import Foundation

struct SystemVPNSwitchCandidate: Equatable {
    let labels: Set<String>
    let isOn: Bool
    let isEnabled: Bool
}

enum SystemVPNSwitchPolicy {
    static func targetIndex(name: String, allowsSingleSwitch: Bool, candidates: [SystemVPNSwitchCandidate]) -> Int? {
        let matches = candidates.indices.filter { candidates[$0].labels.contains(name) }
        if matches.count == 1 { return matches[0] }
        if matches.isEmpty && allowsSingleSwitch && candidates.count == 1 { return 0 }
        return nil
    }
}

/// Bounded, instance-scoped Accessibility access to the macOS VPN pane.
/// Hardware state and client credentials are not inspected here.
enum SystemVPNAccessibility {
    struct Target {
        let element: AXUIElement
        let candidate: SystemVPNSwitchCandidate
    }

    static func readState(serviceName: String, allowsSingleSwitch: Bool) -> VPNConnectionState? {
        guard let target = target(serviceName: serviceName, allowsSingleSwitch: allowsSingleSwitch) else { return nil }
        return target.candidate.isOn ? .connected : .disconnected
    }

    static func target(serviceName: String, allowsSingleSwitch: Bool) -> Target? {
        guard AXIsProcessTrusted(), let pid = processID() else { return nil }
        let app = AXUIElementCreateApplication(pid)
        AXUIElementSetMessagingTimeout(app, 0.25)
        guard let windows = attribute(app, kAXWindowsAttribute) as? [AXUIElement] else { return nil }
        let vpnWindows = windows.filter { attribute($0, kAXTitleAttribute) as? String == "VPN" }
        guard vpnWindows.count == 1 else { return nil }
        var found: [Target] = []
        var remaining = 800
        collect(in: vpnWindows[0], parent: nil, depth: 0, remaining: &remaining, found: &found)
        guard remaining > 0,
              let index = SystemVPNSwitchPolicy.targetIndex(name: serviceName, allowsSingleSwitch: allowsSingleSwitch,
                                                          candidates: found.map(\.candidate)) else { return nil }
        return found[index]
    }

    /// Navigate within the existing, possibly hidden Settings window. Never
    /// raise the window or send the app a URL, reopen or activation request.
    static func selectVPNPane() -> Bool {
        guard AXIsProcessTrusted(), let pid = processID() else { return false }
        let app = AXUIElementCreateApplication(pid)
        AXUIElementSetMessagingTimeout(app, 0.25)
        guard let windows = attribute(app, kAXWindowsAttribute) as? [AXUIElement],
              windows.count == 1 else { return false }
        if attribute(windows[0], kAXTitleAttribute) as? String == "VPN" { return true }
        var remaining = 400
        guard let sidebar = sidebar(in: windows[0], depth: 0, remaining: &remaining) else { return false }
        let rows = (attribute(sidebar, kAXChildrenAttribute) as? [AXUIElement] ?? []).filter {
            attribute($0, kAXRoleAttribute) as? String == kAXRowRole && labels(in: $0, depth: 0).contains("VPN")
        }
        guard rows.count == 1 else { return false }
        if (attribute(rows[0], kAXSelectedAttribute) as? NSNumber)?.boolValue == true { return true }
        if AXUIElementPerformAction(rows[0], kAXPressAction as CFString) == .success { return true }
        return AXUIElementSetAttributeValue(rows[0], kAXSelectedAttribute as CFString, kCFBooleanTrue) == .success
    }

    private static func sidebar(in element: AXUIElement, depth: Int, remaining: inout Int) -> AXUIElement? {
        guard depth < 12, remaining > 0 else { return nil }
        remaining -= 1
        if attribute(element, kAXIdentifierAttribute) as? String == "com.apple.settings.sidebar.collectionView" { return element }
        for child in attribute(element, kAXChildrenAttribute) as? [AXUIElement] ?? [] {
            if let result = sidebar(in: child, depth: depth + 1, remaining: &remaining) { return result }
        }
        return nil
    }

    private static func collect(in element: AXUIElement, parent: AXUIElement?, depth: Int,
                                remaining: inout Int, found: inout [Target]) {
        guard depth < 20, remaining > 0 else { return }
        remaining -= 1
        if attribute(element, kAXIdentifierAttribute) as? String == "com.apple.settings.sidebar.collectionView" { return }
        let role = attribute(element, kAXRoleAttribute) as? String
        if role == "AXSwitch" || role == kAXCheckBoxRole,
           let value = attribute(element, kAXValueAttribute) as? NSNumber {
            let labels = labels(in: parent ?? element, depth: 0)
            let enabled = (attribute(element, kAXEnabledAttribute) as? NSNumber)?.boolValue ?? false
            found.append(Target(element: element, candidate: SystemVPNSwitchCandidate(
                labels: labels, isOn: value.boolValue, isEnabled: enabled)))
            return
        }
        for child in attribute(element, kAXChildrenAttribute) as? [AXUIElement] ?? [] {
            collect(in: child, parent: element, depth: depth + 1, remaining: &remaining, found: &found)
        }
    }

    private static func labels(in element: AXUIElement, depth: Int) -> Set<String> {
        guard depth < 4 else { return [] }
        var result = Set([kAXTitleAttribute, kAXDescriptionAttribute, kAXValueAttribute].compactMap {
            attribute(element, $0) as? String
        })
        for child in (attribute(element, kAXChildrenAttribute) as? [AXUIElement] ?? []).prefix(40) {
            result.formUnion(labels(in: child, depth: depth + 1))
        }
        return result
    }

    private static func attribute(_ element: AXUIElement, _ key: String) -> CFTypeRef? {
        var value: CFTypeRef?
        guard AXUIElementCopyAttributeValue(element, key as CFString, &value) == .success else { return nil }
        return value
    }

    private static func processID() -> pid_t? {
        let bytes = proc_listpids(UInt32(PROC_UID_ONLY), getuid(), nil, 0)
        guard bytes > 0 else { return nil }
        let capacity = min(Int(bytes) / MemoryLayout<pid_t>.stride + 64, 16_384)
        var pids = [pid_t](repeating: 0, count: capacity)
        let size = pids.withUnsafeMutableBytes {
            proc_listpids(UInt32(PROC_UID_ONLY), getuid(), $0.baseAddress, Int32($0.count))
        }
        guard size > 0 else { return nil }
        for pid in pids.prefix(min(Int(size) / MemoryLayout<pid_t>.stride, capacity)) where pid > 0 {
            var path = [CChar](repeating: 0, count: 4096)
            guard proc_pidpath(pid, &path, UInt32(path.count)) > 0 else { continue }
            let executable = String(decoding: path.prefix(while: { $0 != 0 }).map { UInt8(bitPattern: $0) }, as: UTF8.self)
            if executable == "/System/Applications/System Settings.app/Contents/MacOS/System Settings" { return pid }
        }
        return nil
    }
}
