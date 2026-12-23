import Foundation
import Testing
@testable import MirrolitCore

/// The read-aloud defaults, clamps and utterance-rate mapping (ReadingDefaults.kt:30-31, 43-44;
/// SettingsViewModel.kt `coerceIn`; plan "Differs" 4 and 7).
@Suite struct SpeechTuningTests {

    @Test("the read-aloud defaults and ranges are Android's")
    func defaultsAreAndroids() {
        #expect(ReadingDefaults.TTS_RATE == 1)
        #expect(ReadingDefaults.TTS_PITCH == 1)
        #expect(ReadingDefaults.TTS_RATE_RANGE == 0.5...2.0)
        #expect(ReadingDefaults.TTS_PITCH_RANGE == 0.5...2.0)
    }

    private static let inRange: [(Float, Float)] = [(0.5, 0.5), (2.0, 2.0), (1.37, 1.37)]
    private static let outOfRange: [(Float, Float)] = [(0.49, 0.5), (2.01, 2.0), (7, 2.0), (-1, 0.5), (0, 0.5)]
    private static let notFinite: [Float] = [.nan, .infinity, -.infinity]

    @Test("a rate inside the range is kept as it is")
    func rateInRangeIsKept() {
        #expect(Self.inRange.map { SpeechTuning.rate($0.0) } == Self.inRange.map(\.1))
    }

    @Test("a rate outside the range is clamped into it")
    func rateOutOfRangeIsClamped() {
        #expect(Self.outOfRange.map { SpeechTuning.rate($0.0) } == Self.outOfRange.map(\.1))
    }

    @Test("a rate that is not a finite number reads as the default")
    func rateNotFiniteIsTheDefault() {
        #expect(Self.notFinite.map { SpeechTuning.rate($0) } == [1.0, 1.0, 1.0])
    }

    @Test("a pitch inside the range is kept as it is")
    func pitchInRangeIsKept() {
        #expect(Self.inRange.map { SpeechTuning.pitch($0.0) } == Self.inRange.map(\.1))
    }

    @Test("a pitch outside the range is clamped into it")
    func pitchOutOfRangeIsClamped() {
        #expect(Self.outOfRange.map { SpeechTuning.pitch($0.0) } == Self.outOfRange.map(\.1))
    }

    @Test("a pitch that is not a finite number reads as the default")
    func pitchNotFiniteIsTheDefault() {
        #expect(Self.notFinite.map { SpeechTuning.pitch($0) } == [1.0, 1.0, 1.0])
    }

    @Test("the utterance rate is the system's normal times the clamped rate")
    func utteranceRateScalesTheNormal() {
        let rates: [Float] = [1.0, 0.5, 1.5, 2.0, 7, .nan]
        #expect(
            rates.map { SpeechTuning.utteranceRate($0, normal: 0.5, minimum: 0, maximum: 1) }
                == [0.5, 0.25, 0.75, 1.0, 1.0, 0.5]
        )
    }

    @Test("the utterance rate never leaves the system's minimum…maximum")
    func utteranceRateIsClampedToTheSystemsRange() {
        #expect(SpeechTuning.utteranceRate(2.0, normal: 0.6, minimum: 0, maximum: 1) == 1.0)
        #expect(SpeechTuning.utteranceRate(0.5, normal: 0.6, minimum: 0.4, maximum: 1) == 0.4)
    }
}
