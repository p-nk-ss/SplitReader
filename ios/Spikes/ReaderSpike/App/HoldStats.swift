import Foundation
import Observation

/// What the jump and the hold actually corrected (shown in `spike.debug`, printed by the tests).
@Observable
final class HoldStats {
    static let shared = HoldStats()
    private(set) var text = "jumpPasses=0 holdFixes=0 biggestFix=0"
    private var passes = 0
    private var fixes = 0
    private var biggest: Double = 0
    private var last = ""
    private var arrivals = 0

    /// A late translation arrived (any pane).
    func arrived() {
        arrivals += 1
        publish()
    }
    /// Free-form probe values from the SwiftUI list.
    var probe = "" { didSet { publish() } }

    func jumpPass(_ i: Int, from: Double, to: Double) {
        passes += 1
        if i > 0 { biggest = max(biggest, abs(to - from)) }
        publish()
    }

    func fix(from: Double, to: Double) {
        fixes += 1
        last = String(format: " last=%.1f->%.1f", from, to)
        biggest = max(biggest, abs(to - from))
        publish()
    }

    private func publish() {
        text = String(format: "jumpPasses=%d holdFixes=%d biggestFix=%.1f", passes, fixes, biggest) + " arrivals=\(arrivals)" + last + probe
    }
}
