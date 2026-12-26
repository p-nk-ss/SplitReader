import Foundation

/// The translator choice, keys and usage (`data/translator/TranslatorSettingsImpl.kt`): the only
/// writer of the chosen provider.
///
/// The actor is the one lock (Kotlin: one `Mutex`): each command writes, then rebuilds `config`
/// before it returns, so a stale config is never published. The stores are synchronous, so no
/// command suspends while it runs.
///
/// Differs from Android ("Differs" 3): never chosen → Offline HQ, always; clearing the current
/// provider removes the stored choice; a stored name this app does not have reads as no choice and
/// is left as it is until a choice is made. No LibreTranslate retirement, no notice. The first
/// `config` is built in `init` with every provider's config and usage (Android starts empty).
public actor TranslatorSettingsImpl: TranslatorSettings {
    private let stores: Stores
    private let publisher: ConfigPublisher

    public init(
        keys: any TranslatorKeyStore,
        endpoints: any TranslatorEndpointStore,
        usage: any TranslationUsageStats,
        prefs: any ReadingPreferences,
        providers: [TranslationProvider: any TranslationProviderApi]
    ) {
        let stores = Stores(keys: keys, endpoints: endpoints, usage: usage, prefs: prefs, providers: providers)
        self.stores = stores
        publisher = ConfigPublisher(stores.build())
    }

    deinit { publisher.finishAll() }

    public nonisolated var config: TranslatorConfigState { publisher.value }

    /// The current value first, then every rebuilt value that differs from the one before (as a
    /// Kotlin `StateFlow`). Each call is its own stream; a consumer that falls behind sees only the
    /// latest value. A stream whose consumer stops (cancelled, or the stream dropped) is forgotten.
    public nonisolated func configUpdates() -> AsyncStream<TranslatorConfigState> {
        publisher.subscribe()
    }

    /// Selecting the provider already in use writes nothing, so a default stays a non-choice.
    public func select(_ p: TranslationProvider) {
        if stores.current() != p { stores.prefs.setTranslatorProvider(p) }
        rebuild()
    }

    /// The key first (a nil key keeps the stored one), then the secondary value (only for a provider
    /// that has one), then the choice. A provider that needs a key is never saved without one: with
    /// no key given and none stored nothing is written (iOS, user's decision of 2026-12-11; Kotlin
    /// selects Azure keyless with a region alone).
    public func saveKey(_ p: TranslationProvider, key: String?, secondary: String?) {
        if key == nil, p.requiresApiKey, stores.keys.getKey(p) == nil {
            rebuild()
            return
        }
        if let key { stores.keys.setKey(p, key) }
        if p.secondaryLabel != nil, let secondary { stores.endpoints.setSecondary(p, secondary) }
        stores.prefs.setTranslatorProvider(p)
        rebuild()
    }

    /// Forgets `p`'s key; when `p` is the stored choice, the choice too (the default applies again).
    /// Azure's region stays: its key alone configures it, and a reset region would fail the next key.
    public func clear(_ p: TranslationProvider) {
        stores.keys.setKey(p, nil)
        if stores.prefs.getTranslatorProvider() == p { stores.prefs.clearTranslatorProvider() }
        rebuild()
    }

    public func resetUsage(_ p: TranslationProvider) {
        stores.usage.reset(p)
        rebuild()
    }

    public func refresh() { rebuild() }

    /// Number of live `configUpdates` streams (tests: a stopped consumer is not kept).
    nonisolated var subscriberCount: Int { publisher.subscriberCount }

    private func rebuild() { publisher.publish(stores.build()) }
}

extension TranslatorSettingsImpl {
    /// The stores and the provider registry, read the same way by `init` and by every command.
    private struct Stores: Sendable {
        let keys: any TranslatorKeyStore
        let endpoints: any TranslatorEndpointStore
        let usage: any TranslationUsageStats
        let prefs: any ReadingPreferences
        let providers: [TranslationProvider: any TranslationProviderApi]

        /// The reader's choice, or — never chosen, or a name this app does not have — Offline HQ.
        /// Computed every time, never persisted.
        func current() -> TranslationProvider { prefs.getTranslatorProvider() ?? .bergamot }

        /// `configured` is each provider's own `isConfigured()`; a provider missing from the registry
        /// is configured exactly when it is free.
        func build() -> TranslatorConfigState {
            let all = TranslationProvider.allCases
            let configs = Dictionary(uniqueKeysWithValues: all.map { p in
                (p, ProviderConfig(
                    configured: providers[p]?.isConfigured() ?? (p.category == .free),
                    secondaryValue: endpoints.getSecondary(p)
                ))
            })
            let usage = Dictionary(uniqueKeysWithValues: all.map { ($0, self.usage.usage($0)) })
            return TranslatorConfigState(current: current(), configs: configs, usage: usage)
        }
    }

    /// The last built config and the streams it is published to, behind one lock: `config` and
    /// `configUpdates()` are synchronous, read from outside the actor. A stream's end takes no lock a
    /// yield is made under: it only sets its `StreamEndFlag`, and ended streams are dropped here, under
    /// the lock, at the next publish, subscribe or count (never yielded to, never counted).
    private final class ConfigPublisher: @unchecked Sendable {
        private struct Subscriber {
            let continuation: AsyncStream<TranslatorConfigState>.Continuation
            let end: StreamEndFlag
        }

        private let lock = NSLock() // never held across a suspension
        private var _value: TranslatorConfigState
        private var subscribers: [UUID: Subscriber] = [:]

        init(_ value: TranslatorConfigState) { _value = value }

        var value: TranslatorConfigState { lock.withLock { _value } }

        var subscriberCount: Int {
            lock.withLock {
                dropEnded()
                return subscribers.count
            }
        }

        func subscribe() -> AsyncStream<TranslatorConfigState> {
            let (stream, continuation) = AsyncStream.makeStream(
                of: TranslatorConfigState.self, bufferingPolicy: .bufferingNewest(1)
            )
            let end = StreamEndFlag()
            continuation.onTermination = { _ in end.end() }
            // Registered and given the current value in one step: no publish can fall between them.
            lock.withLock {
                dropEnded()
                subscribers[UUID()] = Subscriber(continuation: continuation, end: end)
                continuation.yield(_value)
            }
            return stream
        }

        /// Stores `next` and yields it to every stream, in publish order; an equal value is dropped.
        func publish(_ next: TranslatorConfigState) {
            lock.withLock {
                guard next != _value else { return }
                _value = next
                dropEnded()
                for (id, subscriber) in subscribers where !subscriber.end.ended {
                    if case .terminated = subscriber.continuation.yield(next) { subscribers[id] = nil }
                }
            }
        }

        func finishAll() {
            let continuations = lock.withLock { () -> [AsyncStream<TranslatorConfigState>.Continuation] in
                defer { subscribers = [:] }
                return subscribers.values.map(\.continuation)
            }
            continuations.forEach { $0.finish() }
        }

        /// Drops the streams whose consumer has ended. Under the lock.
        private func dropEnded() {
            subscribers = subscribers.filter { !$0.value.end.ended }
        }
    }
}
