import Foundation
import MirrolitCore
import Synchronization
@testable import MirrolitData

/// A scripted `CatalogTransport`: answers each URL from its script (or, failing that, its host's)
/// and records every request, in order, before answering. No network. A URL with neither throws
/// `UnscriptedURLError`.
final class ScriptedCatalogTransport: CatalogTransport, Sendable {
    enum Answer: Sendable {
        /// A 2xx answer with this body (`download` writes it to the file).
        case body(Data)
        /// A non-2xx answer: throws `CatalogHTTPError(status:)`, as `URLSessionCatalogTransport` does.
        case status(Int)
        /// Throws this error unchanged.
        case failure(any Error)
        /// Never answers; ends with `CancellationError` when the calling task is cancelled.
        case hang
        /// Never answers; when the calling task is cancelled, throws this error instead (a blocking
        /// call that fails with its own timeout after its caller has gone).
        case failWhenCancelled(any Error)
    }

    /// The request named a URL the test did not script.
    struct UnscriptedURLError: Error, Equatable {
        let url: URL
    }

    private struct State {
        var answers: [URL: Answer] = [:]
        var hostAnswers: [String: Answer] = [:]
        var requests: [URL] = []
        /// Hanging calls by id: the continuation once stored, or nil when the call was cancelled first.
        var hanging: [Int: CheckedContinuation<Void, any Error>] = [:]
        var cancelledBeforeHanging: Set<Int> = []
        var nextHangId = 0
    }

    private let state = Mutex(State())
    private let arrivalsContinuation: AsyncStream<URL>.Continuation

    /// Every request's URL, yielded in the same locked step that appends it to `requests`, so a
    /// test can await "the call has reached the transport" instead of polling. One consumer
    /// (an `AsyncStream`); arrivals not yet read are buffered, none is dropped.
    let arrivals: AsyncStream<URL>

    init() {
        (arrivals, arrivalsContinuation) = AsyncStream.makeStream(of: URL.self)
    }

    deinit {
        arrivalsContinuation.finish()
    }

    /// Sets (or replaces) the answer for `url`.
    func script(_ url: URL, _ answer: Answer) {
        state.withLock { $0.answers[url] = answer }
    }

    /// Sets (or replaces) the answer for every URL on `host` that has no answer of its own.
    func script(host: String, _ answer: Answer) {
        state.withLock { $0.hostAnswers[host] = answer }
    }

    /// Every URL asked for, `get` and `download` alike, in the order asked.
    var requests: [URL] { state.withLock { $0.requests } }

    func get(_ url: URL) async throws -> Data {
        switch try await answer(for: url) {
        case .body(let data): return data
        case .status(let status): throw CatalogHTTPError(status: status)
        case .failure(let error): throw error
        case .hang: try await hang(); throw CancellationError()
        case .failWhenCancelled(let error): try? await hang(); throw error
        }
    }

    func download(_ url: URL, to file: URL) async throws {
        do {
            switch try await answer(for: url) {
            case .body(let data): try data.write(to: file)
            case .status(let status): throw CatalogHTTPError(status: status)
            case .failure(let error): throw error
            case .hang: try await hang(); throw CancellationError()
            case .failWhenCancelled(let error): try? await hang(); throw error
            }
        } catch {
            // As the real transport: on any error the file does not exist.
            try? FileManager.default.removeItem(at: file)
            throw error
        }
    }

    private func answer(for url: URL) async throws -> Answer {
        let answer = state.withLock { state -> Answer? in
            state.requests.append(url)
            arrivalsContinuation.yield(url)
            return state.answers[url] ?? url.host().flatMap { state.hostAnswers[$0] }
        }
        guard let answer else { throw UnscriptedURLError(url: url) }
        return answer
    }

    /// Suspends until the calling task is cancelled, then throws `CancellationError`. No timer: the
    /// cancellation handler resumes the stored continuation, or marks the id when it runs first.
    private func hang() async throws {
        let id = state.withLock { state -> Int in
            defer { state.nextHangId += 1 }
            return state.nextHangId
        }
        try await withTaskCancellationHandler {
            try await withCheckedThrowingContinuation { (continuation: CheckedContinuation<Void, any Error>) in
                let cancelled = state.withLock { state -> Bool in
                    if state.cancelledBeforeHanging.remove(id) != nil { return true }
                    state.hanging[id] = continuation
                    return false
                }
                if cancelled { continuation.resume(throwing: CancellationError()) }
            }
        } onCancel: {
            let continuation = state.withLock { state -> CheckedContinuation<Void, any Error>? in
                if let stored = state.hanging.removeValue(forKey: id) { return stored }
                state.cancelledBeforeHanging.insert(id)
                return nil
            }
            continuation?.resume(throwing: CancellationError())
        }
    }
}
