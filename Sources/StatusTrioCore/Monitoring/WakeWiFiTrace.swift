import os

let wakeWiFiLogger = Logger(
    subsystem: "com.lingsmbp.StatusTrio",
    category: "WakeWiFi"
)

/// State-only diagnostics for the on-wake connection rule. Never include
/// SSIDs, BSSIDs, or display names; only fingerprints and state transitions.
enum WakeWiFiTrace {
    static func record(_ event: String) {
        // .notice persists to the unified log; .info is memory-only on macOS
        // and cannot be read back with `log show` after a wake test.
        wakeWiFiLogger.notice("\(event, privacy: .public)")
    }
}
