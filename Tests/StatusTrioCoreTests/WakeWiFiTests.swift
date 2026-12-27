import Testing
@testable import StatusTrioCore

private actor FakeWakeRadio: WakeWiFiRadio {
    var current: String?
    var identity: WakeWiFiIdentity
    var visible: [String: String]
    var reject: Set<String>
    var moveDuringScan: String?
    var dropOnRejection: Bool
    var hasInterface: Bool
    private(set) var scans = 0
    private(set) var joins: [String] = []

    init(current: String? = nil, visible: [String], reject: Set<String> = [],
         moveDuringScan: String? = nil, hasInterface: Bool = true,
         identity: WakeWiFiIdentity = .associated, dropOnRejection: Bool = false) {
        self.current = current
        self.visible = Dictionary(uniqueKeysWithValues: visible.map { (WakeWiFiSelection.id(for: $0), $0) })
        self.reject = reject
        self.moveDuringScan = moveDuringScan
        self.hasInterface = hasInterface
        self.identity = identity
        self.dropOnRejection = dropOnRejection
    }

    func link() -> WakeWiFiLink? {
        hasInterface ? WakeWiFiLink(interface: "en1", ssid: current, identity: identity) : nil
    }

    func available(on interface: String) -> [String: String] {
        scans += 1
        if let moveDuringScan { current = moveDuringScan }
        return visible
    }

    func requestJoin(_ name: String, interface: String) {
        joins.append(name)
        if !reject.contains(name) {
            current = name
        } else if dropOnRejection {
            current = nil
        }
    }
}

struct WakeWiFiTests {
    private let office = WakeWiFiSelection.id(for: "Office")
    private let home = WakeWiFiSelection.id(for: "Home")
    private let phone = WakeWiFiSelection.id(for: "Phone")
    private var rule: WakeWiFiSelection {
        WakeWiFiSelection(preferred: [office, home], hotspot: phone)
    }

    @Test func wakePrefersCompanyRegardlessOfScanOrder() async throws {
        let radio = FakeWakeRadio(visible: ["Phone", "Home", "Office"])
        let result = try await WakeWiFiAttempt(radio: radio, settle: {}).run(selection: rule, onWake: true)
        #expect(result == .settled)
        #expect(await radio.joins == ["Office"])
    }

    @Test func failedAssociationFallsThroughToHome() async throws {
        let radio = FakeWakeRadio(visible: ["Office", "Home", "Phone"], reject: ["Office"])
        let result = try await WakeWiFiAttempt(radio: radio, settle: {}).run(selection: rule, onWake: true)
        #expect(result == .settled)
        #expect(await radio.joins == ["Office", "Home"])
    }

    @Test func noPreferredVisibleHandsOffToMacOS() async throws {
        let radio = FakeWakeRadio(visible: ["Cafe", "Phone"])
        let result = try await WakeWiFiAttempt(radio: radio, settle: {}).run(selection: rule, onWake: true)
        #expect(result == .handoff)
        #expect(await radio.joins.isEmpty)
    }

    @Test func hotspotIsNeverAJoinTarget() {
        #expect(rule.joinTargets == [office, home])
        #expect(!rule.targets(current: nil, onWake: true).contains(phone))
        #expect(!rule.targets(current: "Phone", onWake: false).contains(phone))
    }

    @Test(arguments: ["Office", "Home"])
    func hotspotReturnsToPreferredWiFi(name: String) async throws {
        let radio = FakeWakeRadio(current: "Phone", visible: ["Phone", name])
        let result = try await WakeWiFiAttempt(radio: radio, settle: {}).run(selection: rule, onWake: false)
        #expect(result == .settled)
        #expect(await radio.joins == [name])
    }

    @Test func failedUpgradeRetriesWhenLinkDrops() async throws {
        let radio = FakeWakeRadio(current: "Phone", visible: ["Office", "Home", "Phone"],
                                 reject: ["Office"], dropOnRejection: true)
        let result = try await WakeWiFiAttempt(radio: radio, settle: {}).run(selection: rule, onWake: false)
        #expect(result == .retry)
        #expect(await radio.joins == ["Office"])
    }

    @Test func rejectedPreferredNetworksNeverJoinTheHotspot() async throws {
        let radio = FakeWakeRadio(current: "Phone", visible: ["Office", "Home", "Phone"],
                                 reject: ["Office", "Home"], dropOnRejection: true)
        let result = try await WakeWiFiAttempt(radio: radio, settle: {}).run(selection: rule, onWake: false)
        #expect(result == .retry)
        let joins = await radio.joins
        #expect(!joins.contains("Phone"))
    }

    @Test func homeIsNotInterruptedAfterWake() async throws {
        let radio = FakeWakeRadio(current: "Home", visible: ["Office"])
        let result = try await WakeWiFiAttempt(radio: radio, settle: {}).run(selection: rule, onWake: false)
        #expect(result == .settled)
        #expect(await radio.scans == 0)
        #expect(await radio.joins.isEmpty)
    }

    @Test func wakeCanUpgradeAnAlreadyAssociatedHomeNetwork() async throws {
        let radio = FakeWakeRadio(current: "Home", visible: ["Office", "Home", "Phone"])
        _ = try await WakeWiFiAttempt(radio: radio, settle: {}).run(selection: rule, onWake: true)
        #expect(await radio.joins == ["Office"])
    }

    @Test func hotspotRemainsWhenPreferredNetworksAreAbsent() async throws {
        let radio = FakeWakeRadio(current: "Phone", visible: ["Cafe"])
        let result = try await WakeWiFiAttempt(radio: radio, settle: {}).run(selection: rule, onWake: false)
        #expect(result == .onHotspot)
        #expect(await radio.joins.isEmpty)
    }

    @Test func manualChangeDuringScanCancelsStaleJoin() async throws {
        let radio = FakeWakeRadio(current: "Phone", visible: ["Home"], moveDuringScan: "Cafe")
        let result = try await WakeWiFiAttempt(radio: radio, settle: {}).run(selection: rule, onWake: false)
        #expect(result == .retry)
        #expect(await radio.joins.isEmpty)
    }

    @Test func unavailableInterfaceIsNotPoweredOnOrScanned() async throws {
        let radio = FakeWakeRadio(visible: ["Office"], hasInterface: false)
        let result = try await WakeWiFiAttempt(radio: radio, settle: {}).run(selection: rule, onWake: true)
        #expect(result == .retry)
        #expect(await radio.scans == 0)
        #expect(await radio.joins.isEmpty)
    }

    @Test(arguments: [WakeWiFiIdentity.unknown, .offline])
    func unresolvedIdentityRetriesWithoutScanning(identity: WakeWiFiIdentity) async throws {
        let radio = FakeWakeRadio(visible: ["Office"], identity: identity)
        let result = try await WakeWiFiAttempt(radio: radio, settle: {}).run(selection: rule, onWake: true)
        #expect(result == .retry)
        #expect(await radio.scans == 0)
        #expect(await radio.joins.isEmpty)
    }

    @Test func cancellationStopsFallbacks() async {
        let radio = FakeWakeRadio(visible: ["Office", "Home", "Phone"], reject: ["Office"])
        let attempt = WakeWiFiAttempt(radio: radio, settle: { throw CancellationError() })
        await #expect(throws: CancellationError.self) { try await attempt.run(selection: rule, onWake: true) }
        #expect(await radio.joins == ["Office"])
    }

    @Test func selectionCanBeReorderedWithoutDuplicatingHotspot() {
        var selection = rule
        selection.move(home, to: office)
        selection.add(home)
        #expect(selection.order == [home, office, phone])
        selection.setHotspot(home)
        #expect(selection.order == [office, home])
        selection.setHotspot(nil)
        #expect(selection.order == [office])
    }
}
