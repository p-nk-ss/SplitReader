import Foundation
import MirrolitCore

/// Records every non-fatal, in order.
public final class FakeCrashReporter: CrashReporter, @unchecked Sendable {
    public struct Call {
        public let error: any Error
        public let message: String?
    }

    private let lock = NSLock()
    private var recorded: [Call] = []

    public init() {}

    public var calls: [Call] { lock.withLock { recorded } }

    public func recordNonFatal(_ error: any Error, message: String?) {
        lock.withLock { recorded.append(Call(error: error, message: message)) }
    }
}
