import Foundation
import MirrolitCore
import Synchronization
@testable import MirrolitData

/// A scripted `HTTPTransport`: records every request and answers each from `answers` in turn (the
/// last answer repeats). No network.
final class FakeTransport: HTTPTransport, Sendable {
    enum Answer: Sendable {
        case body(Data)
        case status(Int)
        case failure(URLError.Code)
    }

    private let state: Mutex<(answers: [Answer], requests: [URLRequest])>

    init(_ answers: Answer...) {
        state = Mutex((answers, []))
    }

    /// A 2xx answer with `json` as its body.
    convenience init(json: String) {
        self.init(.body(Data(json.utf8)))
    }

    var requests: [URLRequest] { state.withLock { $0.requests } }

    func send(_ request: URLRequest) async throws -> Data {
        let answer = state.withLock { state -> Answer in
            state.requests.append(request)
            return state.answers.count > 1 ? state.answers.removeFirst() : state.answers[0]
        }
        switch answer {
        case .body(let data): return data
        case .status(let status): throw TranslationHTTPError(status: status, reason: URLSessionTransport.reasonPhrase(status))
        case .failure(let code): throw URLError(code)
        }
    }
}

/// Keys held in memory (the Keychain store is Task 3's).
final class FakeKeyStore: TranslatorKeyStore, Sendable {
    private let keys: Mutex<[TranslationProvider: String]>

    init(_ keys: [TranslationProvider: String] = [:]) {
        self.keys = Mutex(keys)
    }

    func getKey(_ p: TranslationProvider) -> String? { keys.withLock { $0[p] } }
    func setKey(_ p: TranslationProvider, _ value: String?) { keys.withLock { $0[p] = value } }
}
