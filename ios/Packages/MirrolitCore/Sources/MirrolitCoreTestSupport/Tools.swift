import CryptoKit
import Foundation

// The small tools every test target used in its own copy. This library is linked by the three test
// targets (Core's, Data's and the app's unit tests) and never by the app: it imports no `Testing`,
// UIKit, SwiftUI or GRDB, so waits that record an issue (`eventually`, `settle`) stay in each target.

/// Holds a step until the test opens it (Kotlin: `CompletableDeferred.await()`). `reached` is set
/// when the first caller arrives. Not cancellable: a waiter stays until `open()`.
public final class Gate: @unchecked Sendable {
    private let lock = NSLock()
    private var isOpen = false
    private var arrived = false
    private var waiters: [CheckedContinuation<Void, Never>] = []

    public init() {}

    public var reached: Bool { lock.withLock { arrived } }

    public func wait() async {
        await withCheckedContinuation { (c: CheckedContinuation<Void, Never>) in
            let resumeNow = lock.withLock { () -> Bool in
                arrived = true
                if isOpen { return true }
                waiters.append(c)
                return false
            }
            if resumeNow { c.resume() }
        }
    }

    public func open() {
        let toResume = lock.withLock { () -> [CheckedContinuation<Void, Never>] in
            isOpen = true
            defer { waiters = [] }
            return waiters
        }
        toResume.forEach { $0.resume() }
    }
}

/// An error a fake throws on demand; its message is its description.
public struct FakeFailure: Error, LocalizedError, Equatable {
    public let message: String
    public init(_ message: String) { self.message = message }
    public var errorDescription: String? { message }
}

/// The content key of `data` (the SHA-256, 64 lower-case hex): what the real `BookContentKeys` and
/// `FakeBookContentKeys` give its file.
public func contentKey(_ data: Data) -> String {
    SHA256.hash(data: data).map { String(format: "%02x", $0) }.joined()
}
