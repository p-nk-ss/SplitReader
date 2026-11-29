import Foundation

/// Kotlin's `IllegalStateException(message)` (`error(…)` / `throw IllegalStateException`): an ordinary
/// parse failure whose message the use case shows.
struct IllegalStateException: Error, LocalizedError, Equatable {
    let message: String
    var errorDescription: String? { message }
}
