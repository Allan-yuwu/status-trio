import Foundation
import Testing
@testable import StatusTrioCore

private actor TunnelFixture {
    var owned: Set<String>? = []
    var requests: [Bool] = []
    var accepts = true
    var changes = true

    func open(_ connected: Bool) -> Bool {
        requests.append(connected)
        if accepts && changes { owned = connected ? ["utun10"] : [] }
        return accepts
    }
    func set(owned: Set<String>?, accepts: Bool = true, changes: Bool = true) {
        self.owned = owned
        self.accepts = accepts
        self.changes = changes
    }
}

struct ShadowrocketVPNTests {
    private let service = VPNServiceReading(serviceID: "client.configuration", name: "Shadowrocket",
                                           state: .disconnected, isEnabled: true, controlProvider: .shadowrocket)

    @Test func kernelUnitsAreOneBasedAndOtherControllersAreIgnored() {
        #expect(ShadowrocketTunnelReader.interface(controller: "com.apple.net.utun_control", unit: 11) == "utun10")
        #expect(ShadowrocketTunnelReader.interface(controller: "com.apple.net.utun_control", unit: 0) == nil)
        #expect(ShadowrocketTunnelReader.interface(controller: "other.controller", unit: 11) == nil)
    }

    @Test func onlyAnOwnedActiveTunnelConnectsTheClient() {
        #expect(ShadowrocketTunnelReader.connectionState(owned: ["utun10"], active: ["utun10"]) == .connected)
        #expect(ShadowrocketTunnelReader.connectionState(owned: ["utun10"], active: ["utun4"]) == .disconnected)
        #expect(ShadowrocketTunnelReader.connectionState(owned: [], active: ["utun4"]) == .disconnected)
        #expect(ShadowrocketTunnelReader.connectionState(owned: nil, active: ["utun10"]) == .invalid)
    }

    @Test func explicitConnectAndDisconnectAreConfirmedFromOwnership() async {
        let fixture = TunnelFixture()
        let controller = ShadowrocketVPNConnectionController(openAction: { await fixture.open($0) },
                                                             ownedTunnels: { await fixture.owned }, sleep: {}, checks: 3)
        #expect(await controller.setConnected(true, service: service) == .confirmed)
        #expect(await controller.setConnected(false, service: service) == .confirmed)
        #expect(await fixture.requests == [true, false])
    }

    @Test func rejectedOrUnconfirmedURLsDoNotClaimSuccess() async {
        let fixture = TunnelFixture()
        let controller = ShadowrocketVPNConnectionController(openAction: { await fixture.open($0) },
                                                             ownedTunnels: { await fixture.owned }, sleep: {}, checks: 3)
        await fixture.set(owned: [], accepts: false)
        #expect(await controller.setConnected(true, service: service) == .rejected)
        await fixture.set(owned: [], changes: false)
        #expect(await controller.setConnected(true, service: service) == .timedOut)
        await fixture.set(owned: nil)
        #expect(await controller.setConnected(true, service: service) == .rejected)
    }

    @Test func alreadyReachedStateDoesNotToggleItBack() async {
        let fixture = TunnelFixture()
        await fixture.set(owned: ["utun10"])
        let controller = ShadowrocketVPNConnectionController(openAction: { await fixture.open($0) },
                                                             ownedTunnels: { await fixture.owned }, sleep: {}, checks: 3)
        #expect(await controller.setConnected(true, service: service) == .confirmed)
        #expect(await fixture.requests.isEmpty)
    }

    @Test @MainActor func disconnectedClientKeepsTheReconnectButtonAndGreySlashedShield() throws {
        let status = VPNStatusResolver.resolve(VPNProbeReading(services: [service]))
        #expect(status.showsPowerControl)
        #expect(!status.powerControlIsOn)
        let suite = "ShadowrocketVPNTests.\(UUID().uuidString)"
        let defaults = try #require(UserDefaults(suiteName: suite))
        defer { defaults.removePersistentDomain(forName: suite) }
        let localization = Localization(defaults: defaults)
        let row = PanelPresentationMapper.vpn(status, localization: localization)
        #expect(row.tint == .secondary)
        #expect(row.vpnPower?.canSetPower == true)
        #expect(row.symbol == .symbol(name: "shield.slash", variableValue: nil, fallback: nil))
    }
}
