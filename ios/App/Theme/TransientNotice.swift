import Observation
import SwiftUI
import UIKit

/// Android's Toasts, one mechanism (the plan's "Differs from Android" 1): a short text shown for
/// `duration` (Android's `Toast.LENGTH_SHORT`) and posted to VoiceOver as an announcement. A newer
/// text replaces the one showing and restarts the time.
@MainActor
@Observable
final class TransientNotice {
    static let duration = Duration.seconds(2)

    /// The text showing now; nil when none is.
    private(set) var text: String?

    @ObservationIgnored private let clock: any Clock<Duration>
    @ObservationIgnored private let announce: @MainActor (String) -> Void
    /// The timer of the text showing; replaced (and cancelled) by the next `show`.
    @ObservationIgnored private var hiding: Task<Void, Never>?

    init(
        clock: any Clock<Duration> = ContinuousClock(),
        announce: @escaping @MainActor (String) -> Void = TransientNotice.voiceOver
    ) {
        self.clock = clock
        self.announce = announce
    }

    isolated deinit { hiding?.cancel() }

    /// Shows `text` (replacing any), announces it, hides it `duration` after this call.
    func show(_ text: String) {
        hiding?.cancel()
        self.text = text
        announce(text)
        let wait = clock.sleeper(after: Self.duration)
        hiding = Task { [weak self] in
            do { try await wait() } catch { return }
            guard let self, !Task.isCancelled else { return }
            self.text = nil
        }
    }

    /// Posts `text` as a VoiceOver announcement.
    static func voiceOver(_ text: String) {
        UIAccessibility.post(notification: .announcement, argument: text)
    }
}

private extension Clock where Self.Duration == Swift.Duration {
    /// A sleep until `duration` after now: the deadline is taken here, at the call, not when the
    /// sleep's task first runs.
    func sleeper(after duration: Swift.Duration) -> @Sendable () async throws -> Void {
        let deadline = now.advanced(by: duration)
        return { try await sleep(until: deadline, tolerance: nil) }
    }
}

/// The notice's capsule: the text verbatim, labelled with it; it takes no touches, so whatever is
/// under it keeps them (it is not reader chrome).
struct TransientNoticeView: View {
    let text: String

    @Environment(\.dynamicTypeSize) private var dynamicType

    init(text: String) {
        self.text = text
    }

    var body: some View {
        Text(text)
            .font(ChromeFonts.serif(14, dynamicType: dynamicType))
            .foregroundStyle(.primary)
            .multilineTextAlignment(.center)
            .padding(.horizontal, 16)
            .padding(.vertical, 8)
            .background(.regularMaterial, in: Capsule())
            .overlay(Capsule().strokeBorder(.separator, lineWidth: 1))
            .allowsHitTesting(false)
            .accessibilityElement(children: .ignore)
            .accessibilityLabel(text)
            .accessibilityIdentifier("transient_notice")
    }
}
