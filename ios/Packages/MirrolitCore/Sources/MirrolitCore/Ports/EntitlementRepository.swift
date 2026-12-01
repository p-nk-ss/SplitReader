import Foundation

/// Single source of truth for the reader's premium ("unlimited library") entitlement. A port of
/// `EntitlementRepository.kt`: in Phase 1B a local flag with a debug override; the purchase arrives
/// in Phase 5 behind this same port, with no caller changes.
public protocol EntitlementRepository: Sendable {
    /// True once the reader has unlocked the unlimited library, false on the free tier.
    func isPremium() async -> Bool

    /// The entitlement: the current value first, then every change.
    func premiumUpdates() -> AsyncStream<Bool>

    /// Debug override only: callers other than the debug switch must not use it.
    func setPremium(_ premium: Bool)
}
