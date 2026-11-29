import Testing
@testable import StatusTrioCore

struct SystemVPNSwitchTests {
    @Test func exactNamedSwitchWinsOverOtherProfiles() {
        let candidates = [
            SystemVPNSwitchCandidate(labels: ["Home VPN"], isOn: false, isEnabled: true),
            SystemVPNSwitchCandidate(labels: ["Work VPN"], isOn: true, isEnabled: true)
        ]
        #expect(SystemVPNSwitchPolicy.targetIndex(name: "Work VPN", allowsSingleSwitch: false, candidates: candidates) == 1)
        #expect(SystemVPNSwitchPolicy.targetIndex(name: "Deleted VPN", allowsSingleSwitch: false, candidates: candidates) == nil)
    }

    @Test func unnamedSwitchRequiresOneConfiguredProfileAndOneVisibleSwitch() {
        let candidate = SystemVPNSwitchCandidate(labels: ["Connected"], isOn: true, isEnabled: true)
        #expect(SystemVPNSwitchPolicy.targetIndex(name: "VPN", allowsSingleSwitch: true, candidates: [candidate]) == 0)
        #expect(SystemVPNSwitchPolicy.targetIndex(name: "VPN", allowsSingleSwitch: false, candidates: [candidate]) == nil)
        #expect(SystemVPNSwitchPolicy.targetIndex(name: "VPN", allowsSingleSwitch: true, candidates: [candidate, candidate]) == nil)
    }

    @Test func duplicateNamesAreRejected() {
        let candidate = SystemVPNSwitchCandidate(labels: ["Work VPN"], isOn: false, isEnabled: true)
        #expect(SystemVPNSwitchPolicy.targetIndex(name: "Work VPN", allowsSingleSwitch: true, candidates: [candidate, candidate]) == nil)
    }

    @Test func soleConfiguredVPNCanShowTheDetectedTunnelWhenTheLegacyStateIsStale() {
        let service = VPNServiceReading(serviceID: "profile", name: "Work VPN", state: .disconnected,
                                       isEnabled: true, isOnlyConfiguredVPN: true)
        let status = VPNStatusResolver.resolve(VPNProbeReading(tunnelInterfaces: ["utun10"], services: [service]))
        #expect(status.powerControlIsOn)
        #expect(status.powerControlService?.serviceID == "profile")
    }
    @Test func observedOffSwitchWinsOverAnUnrelatedTunnel() {
        let service = VPNServiceReading(serviceID: "profile", name: "Work VPN", state: .disconnected,
                                       isEnabled: true, isOnlyConfiguredVPN: true, hasSystemSwitchState: true)
        let status = VPNStatusResolver.resolve(VPNProbeReading(tunnelInterfaces: ["utun4"], services: [service]))
        #expect(!status.powerControlIsOn)
    }
}
