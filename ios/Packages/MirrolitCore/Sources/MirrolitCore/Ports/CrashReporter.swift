import Foundation

/// Reports non-fatal problems to crash monitoring. Lets domain code surface a caught error for
/// visibility without depending on a concrete crash backend. Uncaught crashes are captured by the
/// backend and don't need this.
public protocol CrashReporter: Sendable {
    /// Records a handled `error` as a non-fatal, optionally tagged with a context `message`.
    func recordNonFatal(_ error: any Error, message: String?)
}

public extension CrashReporter {
    func recordNonFatal(_ error: any Error) { recordNonFatal(error, message: nil) }
}

/// Reports nothing: for code built by hand (tests) where there is nothing to report to.
public struct NoCrashReporter: CrashReporter {
    public init() {}
    public func recordNonFatal(_ error: any Error, message: String?) {}
}

public extension CrashReporter where Self == NoCrashReporter {
    static var none: NoCrashReporter { NoCrashReporter() }
}
