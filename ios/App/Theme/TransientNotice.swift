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

    /// Shows `text` (replacing any), announces it, hides it `duration` (default `Self.duration`) after
    /// this call.
    func show(_ text: String, for duration: Duration = TransientNotice.duration) {
        hiding?.cancel()
        self.text = text
        announce(text)
        let wait = clock.sleeper(after: duration)
        hiding = Task { [weak self] in
            do { try await wait() } catch { return }
            guard let self, !Task.isCancelled else { return }
            self.text = nil
        }
    }

    /// A book became ready while its tab was not selected (a catalog download, an import): said for 4 s
    /// instead of opening it under the tab that shows.
    func showInLibrary(_ title: String) {
        show("“\(title)” is in your library", for: .seconds(4))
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

/// The notice's capsule: the text verbatim, labelled with it, wrapped (never cut) inside a 16 pt margin
/// on each side — a long notice at the largest text size takes several lines, so the shape is a
/// rounded rectangle (radius 18: a capsule for one line near the default text size, a rounded
/// rectangle for a taller line or several); it takes no touches, so whatever is under it keeps
/// them (it is not reader chrome). With a reader palette it is drawn as the reader's
/// other pills (`bg2`, a 1 pt `edge`, `ink2` text: `TranslationPillView`), so it belongs on every
/// theme (the reader and Words both pass theirs); without one in the system's look.
struct TransientNoticeView: View {
    let text: String
    let palette: ReaderPalette?

    @Environment(\.dynamicTypeSize) private var dynamicType

    /// Radius 18: a capsule for one line near the default text size (a radius over half the height is
    /// clamped), rounded corners that keep a taller or wrapped text inside otherwise.
    private static let shape = RoundedRectangle(cornerRadius: 18, style: .continuous)

    init(text: String, palette: ReaderPalette? = nil) {
        self.text = text
        self.palette = palette
    }

    var body: some View {
        Text(text)
            .font(ChromeFonts.serif(14, dynamicType: dynamicType))
            .foregroundStyle(palette.map { AnyShapeStyle(Color($0.ink2)) } ?? AnyShapeStyle(.primary))
            .multilineTextAlignment(.center)
            .padding(.horizontal, 16)
            .padding(.vertical, 8)
            .fixedSize(horizontal: false, vertical: true)
            .background(palette.map { AnyShapeStyle(Color($0.bg2)) } ?? AnyShapeStyle(.regularMaterial), in: Self.shape)
            .overlay(Self.shape.strokeBorder(
                palette.map { AnyShapeStyle(Color($0.edge)) } ?? AnyShapeStyle(.separator), lineWidth: 1))
            .padding(.horizontal, 16)
            .allowsHitTesting(false)
            .accessibilityElement(children: .ignore)
            .accessibilityLabel(text)
            .accessibilityIdentifier("transient_notice")
    }
}
