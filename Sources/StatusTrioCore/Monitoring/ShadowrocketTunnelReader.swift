import Darwin
import Foundation

/// Resolves the kernel utun owned by Shadowrocket's packet-tunnel extension.
/// Read-only libproc calls run on the VPN reader's worker queue. No app data,
/// server configuration, passwords, or administrator access is involved.
struct ShadowrocketTunnelReader: Sendable {
    static let bundleID = "com.liguangming.Shadowrocket"
    private static let extensionID = "com.liguangming.Shadowrocket.PacketTunnel"

    /// nil means inspection failed. An empty set means no owned tunnel.
    func read() -> Set<String>? {
        let bytes = proc_listpids(UInt32(PROC_UID_ONLY), getuid(), nil, 0)
        guard bytes > 0 else { return nil }
        let capacity = min(Int(bytes) / MemoryLayout<pid_t>.stride + 64, 16_384)
        var pids = [pid_t](repeating: 0, count: capacity)
        let returned = pids.withUnsafeMutableBytes {
            proc_listpids(UInt32(PROC_UID_ONLY), getuid(), $0.baseAddress, Int32($0.count))
        }
        guard returned > 0, returned < capacity * MemoryLayout<pid_t>.stride else { return nil }
        var owned = Set<String>()
        for pid in pids.prefix(min(Int(returned) / MemoryLayout<pid_t>.stride, capacity)) where pid > 0 {
            var path = [CChar](repeating: 0, count: 4096)
            guard proc_pidpath(pid, &path, UInt32(path.count)) > 0 else { continue }
            let executable = String(decoding: path.prefix(while: { $0 != 0 }).map { UInt8(bitPattern: $0) }, as: UTF8.self)
            guard executable.hasSuffix("/MacPacketTunnel.appex/Contents/MacOS/MacPacketTunnel") else { continue }
            let bundle = URL(fileURLWithPath: executable).deletingLastPathComponent()
                .deletingLastPathComponent().deletingLastPathComponent()
            guard Bundle(url: bundle)?.bundleIdentifier == Self.extensionID else { continue }
            guard let tunnels = ownedTunnels(pid: pid) else { return nil }
            owned.formUnion(tunnels)
        }
        return owned
    }

    private func ownedTunnels(pid: pid_t) -> Set<String>? {
        let bytes = proc_pidinfo(pid, PROC_PIDLISTFDS, 0, nil, 0)
        guard bytes > 0 else { return nil }
        let capacity = min(Int(bytes) / MemoryLayout<proc_fdinfo>.stride + 64, 8192)
        var fds = [proc_fdinfo](repeating: proc_fdinfo(), count: capacity)
        let returned = fds.withUnsafeMutableBytes {
            proc_pidinfo(pid, PROC_PIDLISTFDS, 0, $0.baseAddress, Int32($0.count))
        }
        guard returned > 0, returned < capacity * MemoryLayout<proc_fdinfo>.stride else { return nil }
        var tunnels = Set<String>()
        for fd in fds.prefix(Int(returned) / MemoryLayout<proc_fdinfo>.stride) where fd.proc_fdtype == PROX_FDTYPE_SOCKET {
            var info = socket_fdinfo()
            let read = proc_pidfdinfo(pid, fd.proc_fd, PROC_PIDFDSOCKETINFO, &info, Int32(MemoryLayout<socket_fdinfo>.size))
            guard read == MemoryLayout<socket_fdinfo>.size else {
                if errno == EPERM || errno == EACCES { return nil }
                continue
            }
            guard info.psi.soi_kind == SOCKINFO_KERN_CTL else { continue }
            let control = info.psi.soi_proto.pri_kern_ctl
            let name = withUnsafeBytes(of: control.kcsi_name) {
                String(decoding: $0.prefix(while: { $0 != 0 }), as: UTF8.self)
            }
            if let interface = Self.interface(controller: name, unit: control.kcsi_unit) { tunnels.insert(interface) }
        }
        return tunnels
    }

    static func connectionState(owned: Set<String>?, active: Set<String>) -> VPNConnectionState {
        guard let owned else { return .invalid }
        return owned.isDisjoint(with: active) ? .disconnected : .connected
    }

    static func interface(controller: String, unit: UInt32) -> String? {
        guard controller == "com.apple.net.utun_control", unit > 0 else { return nil }
        return "utun\(unit - 1)"
    }
}
