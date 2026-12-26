import MirrolitCore
import MirrolitCoreTestSupport
import Testing
@testable import Mirrolit

/// The app's live appearance: a change made through it shows at once (a slider being dragged reads
/// it back on the next frame), is stored, and the store's echo never takes the value back; a
/// change made elsewhere still arrives.
@MainActor
struct LiveAppearanceTests {
    @Test("a change made through the holder is its value as soon as update returns, and is stored")
    func synchronous() {
        let preferences = FakeReadingPreferences()
        let live = LiveAppearance(preferences: preferences)
        live.update { var a = $0; a.textSize = 20; return a }
        #expect(live.value.textSize == 20)
        #expect(preferences.appearance.textSize == 20)
    }

    @Test("the holder's value is sanitized, as the stored one")
    func sanitized() {
        let preferences = FakeReadingPreferences()
        let live = LiveAppearance(preferences: preferences)
        live.update { var a = $0; a.textSize = 999; return a }
        #expect(live.value.textSize == ReadingDefaults.TEXT_SIZE_RANGE.upperBound)
        #expect(preferences.appearance.textSize == ReadingDefaults.TEXT_SIZE_RANGE.upperBound)
    }

    @Test("a fast drag never snaps back: the echoes of earlier steps do not replace the last one")
    func noSnapBack() async {
        let preferences = FakeReadingPreferences()
        let live = LiveAppearance(preferences: preferences)
        // Not before a rule: time for the stream's first value (the current one) to arrive, so the steps
        // below meet the echoes they test; arriving late, it is the stored value the holder already has.
        await settle(.milliseconds(50))
        for size: Float in [20, 21, 22, 23] {
            live.update { var a = $0; a.textSize = size; return a }
        }
        var seen: [Float] = []
        for _ in 0..<50 {
            if seen.last != live.value.textSize { seen.append(live.value.textSize) }
            await Task.yield()
        }
        #expect(seen == [23])
        #expect(preferences.appearance.textSize == 23)
    }

    @Test("a change made through the preferences elsewhere still arrives")
    func externalChange() async {
        let preferences = FakeReadingPreferences()
        let live = LiveAppearance(preferences: preferences)
        live.update { var a = $0; a.textSize = 20; return a }
        preferences.updateAppearance { var a = $0; a.theme = .NIGHT; return a }
        await eventually { live.value.theme == .NIGHT }
        #expect(live.value.textSize == 20)
        preferences.updateAppearance { var a = $0; a.textSize = 25; return a }
        await eventually { live.value.textSize == 25 }
    }
}
