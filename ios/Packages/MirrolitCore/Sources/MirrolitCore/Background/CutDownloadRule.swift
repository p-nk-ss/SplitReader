/// "A download the system cut starts again", as one value (2026-12-25): the reader's paragraph
/// downloads ("Download and translate", keyed by language) and the Catalog's book download (keyed by
/// book) feed it events and carry out its decisions. It holds no clock, task or app activity: the
/// caller says whether the app was away (in the background) when the cut arrived.
///
/// - A cut while away waits; every return starts every waiting download again, each once. Cuts while
///   away are not counted: a download cut on every trip to the background starts again on every
///   return (each trip needs a real background and return, so there is no loop).
/// - A cut that arrives while not away (its report landed after the return) starts again at once,
///   once per tap; the next such cut gives up (the reader's button shows the failure, the Catalog's
///   row is idle).
/// - A tap and a forget (a close, a target change, another Read) clear the key: its count and its
///   wait. A return starts nothing that was forgotten, and nothing when nothing waits. The rule does
///   not remember forgotten keys: a caller never reports a cut for a download it dropped (the reader
///   checks its job is current; the Catalog's use case turns a cancelled caller's error into the
///   cancel), or the rule would park it.
///
/// What is shown while a download waits is the caller's ("Downloading…" kept in the reader, an idle
/// row in the Catalog). A cut is `BackgroundWorkCutError`, which background work reports itself.
public struct CutDownloadRule<Key: Hashable & Sendable>: Sendable {
    public enum Event: Sendable {
        /// The system cut `key`'s download; `away`: the app was in the background when the cut arrived.
        case cut(Key, away: Bool)
        /// The app came back from the background.
        case returned
        /// The reader tapped to download `key` (a new start: its count and wait are cleared).
        case tapped(Key)
        /// `key`'s download is no longer wanted (cancelled by its caller).
        case forgotten(Key)
        /// No download is wanted any more (a close, a target or translator change).
        case forgottenAll
    }

    public enum Decision: Equatable, Sendable {
        /// Nothing to do.
        case none
        /// The cut download waits for the return (shown as the caller shows a wait).
        case wait
        /// Start these downloads again now, in the order they were cut.
        case startAgain([Key])
        /// The download was cut again after its one restart: it ends (as a failure in the reader, an
        /// idle row in the Catalog).
        case giveUp
    }

    /// Cut while away, waiting for the return (in the order cut).
    public private(set) var waiting: [Key] = []
    /// Cut while not away and started again since the last tap.
    private var restarted: Set<Key> = []

    public init() {}

    @discardableResult
    public mutating func handle(_ event: Event) -> Decision {
        switch event {
        case let .cut(key, away):
            if away {
                if !waiting.contains(key) { waiting.append(key) }
                return .wait
            }
            waiting.removeAll { $0 == key }
            if restarted.contains(key) { return .giveUp }
            restarted.insert(key)
            return .startAgain([key])
        case .returned:
            let keys = waiting
            waiting = []
            return keys.isEmpty ? .none : .startAgain(keys)
        case let .tapped(key), let .forgotten(key):
            waiting.removeAll { $0 == key }
            restarted.remove(key)
            return .none
        case .forgottenAll:
            waiting = []
            restarted = []
            return .none
        }
    }
}
