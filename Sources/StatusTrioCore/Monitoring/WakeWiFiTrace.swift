import os

let wakeWiFiLogger = Logger(
    subsystem: "com.lingsmbp.StatusTrio",
    category: "WakeWiFi"
)

/// State-only diagnostics for the on-wake connection rule. Never include
/// SSIDs, BSSIDs, or display names; only fingerprints and state transitions.
enum WakeWiFiTrace {
    static func record(_ event: String) {
        wakeWiFiLogger.info("\(event, privacy: .public)")
    }
}
