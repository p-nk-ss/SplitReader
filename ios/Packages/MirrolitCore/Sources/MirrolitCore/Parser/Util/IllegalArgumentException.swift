import Foundation

/// Kotlin's `IllegalArgumentException(message)`: what `ParseBookUseCase` throws (and catches) for a
/// file no parser claims; its message is shown.
struct IllegalArgumentException: Error, LocalizedError, Equatable {
    let message: String
    var errorDescription: String? { message }
}
