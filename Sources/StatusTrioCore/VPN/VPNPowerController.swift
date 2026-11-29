import Foundation

enum VPNConnectionResult: Equatable, Sendable {
    case confirmed
    case permissionRequired
    case rejected
    case failed
    case timedOut
}

protocol VPNConnectionControlling: AnyObject, Sendable {
    func setConnected(_ connected: Bool, service: VPNServiceReading) async -> VPNConnectionResult
}

enum VPNPowerFailure: Equatable, Sendable {
    case permissionRequired
    case requestRejected
    case failed
    case timedOut
}

struct VPNPowerState: Equatable, Sendable {
    var isChanging = false
    var failure: VPNPowerFailure?
}

/// Owns one in-flight user request per row. The system switch is re-read to
/// confirm the requested state. Missing permission and timeouts remain visible.
@MainActor
final class VPNPowerController: ObservableObject {
    private let backend: any VPNConnectionControlling
    var refresh: @MainActor () -> Void
    private var failureClearTask: Task<Void, Never>?

    @Published private(set) var state = VPNPowerState()

    init(
        backend: any VPNConnectionControlling,
        refresh: @escaping @MainActor () -> Void = {}
    ) {
        self.backend = backend
        self.refresh = refresh
    }

    /// `enabled` is the switch's desired state. While a request is pending the
    /// row is disabled, so a second action cannot race the first.
    func setPower(_ enabled: Bool, status: VPNStatus) async {
        guard !state.isChanging,
              status.showsPowerControl,
              let service = status.powerControlService,
              enabled != status.powerControlIsOn else {
            return
        }

        failureClearTask?.cancel()
        state = VPNPowerState(isChanging: true)
        let result = await backend.setConnected(enabled, service: service)
        state.isChanging = false

        switch result {
        case .confirmed:
            state.failure = nil
        case .permissionRequired:
            publishFailure(.permissionRequired)
        case .rejected:
            publishFailure(.requestRejected)
        case .failed:
            publishFailure(.failed)
        case .timedOut:
            publishFailure(.timedOut)
        }
        // Always re-read. A timeout is not proof of failure, and a rejection can
        // still leave the system reporting a transition.
        refresh()
    }

    private func publishFailure(_ failure: VPNPowerFailure) {
        state.failure = failure
        failureClearTask?.cancel()
        failureClearTask = Task { @MainActor [weak self] in
            try? await Task.sleep(for: .seconds(5))
            guard !Task.isCancelled else { return }
            self?.state.failure = nil
        }
    }
}
