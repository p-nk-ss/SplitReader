import Foundation
import Testing
@testable import MirrolitCore

@Suite struct ReaderTextTests {

    @Test("toRoman", arguments: [
        (1, "I"), (4, "IV"), (9, "IX"), (14, "XIV"), (40, "XL"), (90, "XC"), (400, "CD"),
        (1994, "MCMXCIV"), (3999, "MMMCMXCIX"),
    ])
    func roman(number: Int, expected: String) {
        #expect(toRoman(number) == expected)
    }

    @Test("toRoman of zero or a negative number is empty, as on Android")
    func romanNonPositive() {
        #expect(toRoman(0) == "")
        #expect(toRoman(-3) == "")
    }

    @Test("percentText(0.999) is 99%")
    func percentTruncates() {
        #expect(percentText(0.999) == "99%")
        #expect(percentText(0) == "0%")
        #expect(percentText(1) == "100%")
        #expect(percentText(0.5) == "50%")
    }

    @Test("percentText of a NaN is 0%, never a trap")
    func percentNaN() {
        #expect(percentText(.nan) == "0%")
    }

    @Test("chapterTitle keeps a title and reads a blank one as Chapter N")
    func chapterTitles() {
        #expect(chapterTitle("The Mill", index: 0) == "The Mill")
        #expect(chapterTitle("", index: 0) == "Chapter 1")
        #expect(chapterTitle(" \t\u{3000}", index: 4) == "Chapter 5")
        #expect(chapterTitle(" x ", index: 4) == " x ")
    }
}
