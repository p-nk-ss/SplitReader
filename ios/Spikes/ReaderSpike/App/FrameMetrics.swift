import Darwin
import QuartzCore
import UIKit

/// Step 5 numbers, shown in `spike.metrics` with `-measure`: frames and dropped frames while the list
/// scrolls, peak memory footprint, time from process start to the first paragraph row on screen.
final class FrameMetrics: NSObject {
    static let shared = FrameMetrics()

    var scrolling = false { didSet { if autoFling != nil { scrolling = autoFling == true } } }
    /// `-autofling`: the app scrolls the list itself at `flingSpeed` until paragraph 500 is at the
    /// top (XCUITest swipes reached only ~110 paragraphs in 60 swipes). nil = off, true = running.
    private var autoFling: Bool?
    static let flingSpeed: CGFloat = 5000   // pt/s
    weak var flingTarget: UIScrollView?
    private var startedAt: CFTimeInterval = 0
    static var bookMs: Double = 0
    var topParagraph = 0
    private var link: CADisplayLink?
    private var last: CFTimeInterval = 0
    private var frames = 0
    /// The display link's actual frame interval (targetTimestamp − timestamp).
    private var interval: CFTimeInterval = 0
    private var dropped = 0
    private var peakBytes: UInt64 = 0
    private var firstRowMs: Double?
    private weak var model: SpikeModel?

    func start(model: SpikeModel) {
        guard model.options.measure, link == nil else { return }
        self.model = model
        let link = CADisplayLink(target: self, selector: #selector(tick(_:)))
        link.preferredFrameRateRange = CAFrameRateRange(minimum: 60, maximum: 120, preferred: 120)
        link.add(to: .main, forMode: .common)
        self.link = link
        if ProcessInfo.processInfo.arguments.contains("-autofling") { autoFling = false }
    }

    func firstRowShown() {
        guard firstRowMs == nil else { return }
        firstRowMs = (Date().timeIntervalSince1970 - FrameMetrics.processStart()) * 1000
    }

    @objc private func tick(_ link: CADisplayLink) {
        let expected = link.targetTimestamp - link.timestamp
        interval = expected
        if startedAt == 0 { startedAt = link.timestamp }
        if let fling = autoFling, let target = flingTarget, last > 0 {
            if !fling, link.timestamp - startedAt > 2 { autoFling = true; scrolling = true }
            if autoFling == true {
                if topParagraph >= 500 {
                    autoFling = false; scrolling = false; publish(); model?.metrics += " done"
                    return
                }
                target.contentOffset.y += FrameMetrics.flingSpeed * CGFloat(link.timestamp - last)
            }
        }
        if scrolling, last > 0 {
            frames += 1
            let delta = link.timestamp - last
            if delta > expected * 1.5 { dropped += max(1, Int((delta / expected).rounded()) - 1) }
        }
        last = link.timestamp
        peakBytes = max(peakBytes, FrameMetrics.footprint())
        if frames % 10 == 0, autoFling != false { publish() }
    }

    private func publish() {
        let total = frames + dropped
        let pct = total == 0 ? 0 : Double(dropped) * 100 / Double(total)
        model?.metrics = String(format: "row=%d frames=%d dropped=%d dropPct=%.1f peakMB=%.0f firstRowMs=%.0f bookMs=%.0f hz=%.0f",
                                topParagraph, frames, dropped, pct, Double(peakBytes) / 1_048_576, firstRowMs ?? -1,
                                FrameMetrics.bookMs, interval > 0 ? 1 / interval : 0)
    }

    static func footprint() -> UInt64 {
        var info = task_vm_info_data_t()
        var count = mach_msg_type_number_t(MemoryLayout<task_vm_info_data_t>.size / MemoryLayout<natural_t>.size)
        let kr = withUnsafeMutablePointer(to: &info) {
            $0.withMemoryRebound(to: integer_t.self, capacity: Int(count)) {
                task_info(mach_task_self_, task_flavor_t(TASK_VM_INFO), $0, &count)
            }
        }
        return kr == KERN_SUCCESS ? info.phys_footprint : 0
    }

    static func processStart() -> TimeInterval {
        var kinfo = kinfo_proc()
        var size = MemoryLayout<kinfo_proc>.size
        var mib: [Int32] = [CTL_KERN, KERN_PROC, KERN_PROC_PID, getpid()]
        sysctl(&mib, 4, &kinfo, &size, nil, 0)
        let t = kinfo.kp_proc.p_un.__p_starttime
        return TimeInterval(t.tv_sec) + TimeInterval(t.tv_usec) / 1_000_000
    }
}
