import Foundation
import MirrolitCore
import Synchronization

/// After gutenberg.org fails, the Gutenberg tab uses the fallback for `openFor` before asking
/// gutenberg.org again: no hammering a site under maintenance (Kotlin `GutenbergBreaker`). It is a
/// time window, not a pin per search: each call is routed by the state at that moment (the catalog
/// screen only ever asks for page 1, so a search's pages cannot be split across backends today).
/// `now` is a monotonic clock (injectable for tests). One instance per app, shared by every call.
public final class GutenbergBreaker: Sendable {
    public static let openFor: Duration = .seconds(600)

    private let now: @Sendable () -> ContinuousClock.Instant
    /// Open while `now()` is before this instant; nil = never opened.
    private let openUntil = Mutex<ContinuousClock.Instant?>(nil)

    public init(now: @escaping @Sendable () -> ContinuousClock.Instant = { .now }) {
        self.now = now
    }

    public var isOpen: Bool {
        guard let until = openUntil.withLock({ $0 }) else { return false }
        return now() < until
    }

    public func open() {
        let until = now() + Self.openFor
        openUntil.withLock { $0 = until }
    }
}

/// The Gutenberg tab's `CatalogDownloadClient` (Kotlin `FailoverGutenbergClient`): gutenberg.org
/// (`primary`, OPDS) first; Gutendex + the gutenberg.pglaf.org mirror (`fallback`) when it is down.
///
/// Failures come in three kinds (`CatalogFailureKind`); anything else (a 4xx, a mirror 404, a feed
/// or JSON that cannot be read, a bug) is not an outage and is rethrown unchanged, from either
/// backend, so it reaches the screen as itself. One try each, no retry loops.
/// - The primary failed with any of the three kinds: the fallback is tried once. The breaker opens
///   (for 10 minutes every search and download goes to the fallback without asking gutenberg.org)
///   unless both failed `.offline`: that is a device without network, and it must not hold the tab
///   on the fallback once it is back online.
/// - The fallback failed with one of the three kinds: the device's network error when it failed
///   `.offline` and the primary did too (or was not asked); otherwise the neutral
///   `CatalogUnavailableError`.
/// - Downloads are routed by the breaker, not by which backend listed the book: a book listed by
///   the fallback (mirror urls) is fetched from gutenberg.org, by id, while the breaker is closed.
/// - A cancelled call is the cancellation, never an outage: it does not reach the fallback and does
///   not open the breaker, even when the backend's call then fails with its own error.
public struct FailoverGutenbergClient: CatalogDownloadClient {
    public let source: CatalogSource = .gutenberg
    private let primary: any CatalogDownloadClient
    private let fallback: any CatalogDownloadClient
    private let breaker: GutenbergBreaker

    public init(primary: any CatalogDownloadClient, fallback: any CatalogDownloadClient, breaker: GutenbergBreaker) {
        self.primary = primary
        self.fallback = fallback
        self.breaker = breaker
    }

    public func search(_ query: String, page: Int) async throws -> CatalogPage {
        try await withFailover(
            primary: { try await primary.search(query, page: page) },
            fallback: { try await fallback.search(query, page: page) }
        )
    }

    public func downloadEpub(_ book: CatalogBook, to file: URL) async throws {
        try await withFailover(
            primary: { try await primary.downloadEpub(book.with(epubUrl: GutenbergFeed.epubURL(id: book.id)), to: file) },
            fallback: { try await fallback.downloadEpub(book, to: file) }
        )
    }

    private func withFailover<T>(
        primary: () async throws -> T,
        fallback: () async throws -> T
    ) async throws -> T {
        if breaker.isOpen { return try await fallbackOrFailure(primaryFailure: nil, fallback) }
        let primaryFailure: any Error
        do {
            return try await primary()
        } catch {
            // A `CancellationError` is of no kind: rethrown here. A call that failed otherwise after
            // its caller was cancelled is stopped on entry to the fallback.
            if CatalogFailureKind.of(error) == nil { throw error }
            primaryFailure = error
        }
        return try await fallbackOrFailure(primaryFailure: primaryFailure, fallback)
    }

    /// Runs `fallback` once; on failure maps it per the type's rules (`primaryFailure` nil = breaker open).
    private func fallbackOrFailure<T>(
        primaryFailure: (any Error)?,
        _ fallback: () async throws -> T
    ) async throws -> T {
        do {
            // Kotlin's fallback enters a `withContext`, which throws for a cancelled caller.
            try Task.checkCancellation()
            let result = try await fallback()
            if primaryFailure != nil { breaker.open() }
            return result
        } catch {
            // A cancelled caller is not an outage: no breaker, whatever the call then failed with
            // (Kotlin checks only for a CancellationException here, so a fallback call that fails
            // after its caller was cancelled could open the breaker there).
            if error is CancellationError || Task.isCancelled { throw CancellationError() }
            let kind = CatalogFailureKind.of(error)
            let offline = kind == .offline
                && (primaryFailure.map { CatalogFailureKind.of($0) == .offline } ?? true)
            if offline { throw primaryFailure ?? error }
            if primaryFailure != nil { breaker.open() }
            if kind == nil { throw error }
            throw error as? CatalogUnavailableError ?? CatalogUnavailableError(source: source)
        }
    }
}
