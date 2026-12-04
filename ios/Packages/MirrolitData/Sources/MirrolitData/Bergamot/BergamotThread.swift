import Foundation

/// A serial executor backed by one `Thread` of its own (named "bergamot" by default), never the
/// cooperative pool and never the main thread. `BergamotEngine` runs on it, so every Bergamot
/// bridge call (each blocks for a whole load or translate) and the thread-local error read right
/// after it happen on this one thread.
///
/// Jobs run one at a time in the order they were enqueued. The thread lives as long as this
/// executor: when the executor is released (with its engine), the thread runs what is still queued
/// and ends.
final class BergamotThread: SerialExecutor, @unchecked Sendable {
    /// The state shared with the thread. The thread holds this, not the executor, so a running
    /// thread does not keep its executor alive.
    private final class Queue: @unchecked Sendable {
        enum Item {
            case job(UnownedJob)
            case work(@Sendable () -> Void)
        }

        let condition = NSCondition()
        var items: [Item] = []  // guarded by `condition`
        var stopped = false  // guarded by `condition`
        /// Set once, before the thread starts; read only on the thread.
        var executor: UnownedSerialExecutor?
        /// Set by the thread before `init` returns; read-only afterwards.
        var threadID: pthread_t?

        func put(_ item: Item) {
            condition.lock()
            items.append(item)
            condition.signal()
            condition.unlock()
        }

        /// The next item, or nil when stopped and nothing is left.
        func take() -> Item? {
            condition.lock()
            defer { condition.unlock() }
            while items.isEmpty, !stopped { condition.wait() }
            return items.isEmpty ? nil : items.removeFirst()
        }

        func stop() {
            condition.lock()
            stopped = true
            condition.signal()
            condition.unlock()
        }

        var count: Int {
            condition.lock()
            defer { condition.unlock() }
            return items.count
        }

        /// Set by the thread as the last thing it does.
        var ended: Bool {
            get {
                condition.lock()
                defer { condition.unlock() }
                return endedFlag
            }
            set {
                condition.lock()
                endedFlag = newValue
                condition.unlock()
            }
        }

        private var endedFlag = false  // guarded by `condition`
    }

    private let queue = Queue()
    /// The thread's stack: 2 MB.
    static let stackSize = 2 << 20

    private let thread: Thread
    let name: String

    init(name: String = "bergamot") {
        let queue = queue
        let started = DispatchSemaphore(value: 0)
        thread = Thread {
            queue.threadID = pthread_self()
            started.signal()
            while let item = queue.take() {
                switch item {
                case .job(let job):
                    // Jobs come only from the actor that owns this executor, and the actor
                    // outlives its jobs, so the executor is alive while one runs.
                    job.runSynchronously(on: queue.executor!)
                case .work(let work):
                    work()
                }
            }
            queue.ended = true
        }
        thread.name = name
        // A translation is what the reader waits for on screen.
        thread.qualityOfService = .userInitiated
        // Marian recurses through its expression graph; a secondary thread's default 512 KB stack
        // is not what bergamot was built for (Android's thread gets the platform's ~1 MB default).
        // Neither the README nor Android names a size, so 2 MB.
        thread.stackSize = Self.stackSize
        self.name = name
        queue.executor = UnownedSerialExecutor(ordinary: self)
        thread.start()
        started.wait()  // `threadID` is set before anything can ask `checkIsolated`
    }

    deinit {
        queue.stop()
    }

    func enqueue(_ job: consuming ExecutorJob) {
        queue.put(.job(UnownedJob(job)))
    }

    func asUnownedSerialExecutor() -> UnownedSerialExecutor {
        UnownedSerialExecutor(ordinary: self)
    }

    func checkIsolated() {
        precondition(isOnThread, "not on the \(name) thread")
    }

    /// Runs `work` on the thread after everything already queued (the engine's last unloads).
    func run(_ work: @escaping @Sendable () -> Void) {
        queue.put(.work(work))
    }

    /// Whether the caller runs on this executor's thread.
    var isOnThread: Bool {
        guard let id = queue.threadID else { return false }
        return pthread_equal(pthread_self(), id) != 0
    }

    /// Items waiting to run (tests wait for a call to be queued behind a running one).
    var queuedCount: Int { queue.count }

    /// Whether the thread has left its loop, as a check that holds no reference to this executor
    /// (tests check that a released engine leaves no thread behind).
    var endedCheck: @Sendable () -> Bool {
        let queue = queue
        return { queue.ended }
    }
}
