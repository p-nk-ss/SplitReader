import Foundation
import Testing
@testable import MirrolitCore

/// Expected values are Kotlin's, taken from a run of kotlin-stdlib 2.0.21 on JDK 17 (jshell), not
/// from Swift. See the task-1 report for the probe.
@Suite struct KotlinTextTests {
    @Test func utf16LengthCountsANonBMPCharacterAsTwo() {
        #expect("𠀋a".utf16Length == 3)
        #expect("".utf16Length == 0)
    }

    @Test func takeUTF16CutsInUTF16Units() {
        #expect(scalarsEqual("абвгд".takeUTF16(3), "абв"))
        #expect(scalarsEqual("ab".takeUTF16(5), "ab"))
        #expect(scalarsEqual("ab".takeUTF16(0), ""))
        #expect(scalarsEqual("😀ab".takeUTF16(3), "😀a"))
    }

    @Test func takeUTF16InsideASurrogatePairDropsTheHalfPair() {
        // Kotlin keeps a lone high surrogate ("a\uD83D"); Swift cannot hold one, so it is dropped.
        #expect(scalarsEqual("a😀b".takeUTF16(2), "a"))
    }

    @Test func kotlinTrimStripsEveryCharIsWhitespaceCharacter() {
        #expect(scalarsEqual("\u{00A0} x \u{3000}".kotlinTrim(), "x"))
        let all = Self.kotlinWhitespace.map { String($0) }.joined()
        #expect(scalarsEqual((all + "x" + all).kotlinTrim(), "x"))
        #expect(scalarsEqual(" x\u{00A0} ".kotlinTrimEnd(), " x"))
    }

    @Test func kotlinTrimKeepsWhatCharIsWhitespaceDoesNot() {
        // U+0085 (NEL), U+200B (zero-width space), U+FEFF (BOM) and U+180E are not Char.isWhitespace.
        for scalar in ["\u{0085}", "\u{200B}", "\u{FEFF}", "\u{180E}"] {
            #expect(scalarsEqual((scalar + "x" + scalar).kotlinTrim(), scalar + "x" + scalar), "\(scalar.unicodeScalars.first!.value)")
        }
    }

    @Test func kotlinIsBlankUsesTheSameSet() {
        #expect("\u{00A0}\u{3000}\u{2028} \t".kotlinIsBlank)
        #expect("".kotlinIsBlank)
        #expect(!"\u{200B}".kotlinIsBlank)
        #expect(!" x ".kotlinIsBlank)
    }

    @Test func asciiWhitespaceIsJavaRegexBackslashS() {
        #expect(asciiWhitespace == Set(["\u{20}", "\u{09}", "\u{0A}", "\u{0B}", "\u{0C}", "\u{0D}"] as [Unicode.Scalar]))
    }

    @Test func splitASCIIWhitespaceLeavesNBSPInsideAPiece() {
        #expect("a\u{00A0}b".splitASCIIWhitespace() == ["a\u{00A0}b"])
    }

    @Test func splitASCIIWhitespaceKeepsEmptyEdgesLikeKotlinRegexSplit() {
        #expect(" a  b ".splitASCIIWhitespace() == ["", "a", "b", ""])
        #expect("".splitASCIIWhitespace() == [""])
    }

    @Test func collapseASCIIWhitespaceReplacesEachRunWithOneSpace() {
        #expect("a \t\n b".collapseASCIIWhitespace() == "a b")
        #expect(scalarsEqual(" a\u{00A0}\u{00A0}b ".collapseASCIIWhitespace(), " a\u{00A0}\u{00A0}b "))
    }

    @Test func latin1StringMapsEachByteToOneScalar() {
        #expect(scalarsEqual(latin1String(Data([0xE9, 0x41])), "éA"))
        let all = latin1String(Data(0...255))
        #expect(all.unicodeScalars.map(\.value) == Array(0...255))
    }

    @Test func asciiLowercasedTouchesOnlyASCII() {
        #expect(scalarsEqual("AbÉİ".asciiLowercased(), "abÉİ"))
    }

    @Test func kotlinLowercasedIsLocaleInvariantFullMapping() {
        // Kotlin "İ".lowercase() == "i̇" (String.toLowerCase(Locale.ROOT)): verified by jshell.
        #expect(scalarsEqual("İ".kotlinLowercased(), "i\u{0307}"))
        #expect(scalarsEqual("AÉΣZ".kotlinLowercased(), "aéσz"))
    }

    @Test func kotlinLowercasedMapsAWordFinalSigmaToFinalForm() {
        // Values from Java String.toLowerCase(Locale.ROOT) (what Kotlin lowercase() calls), via jshell.
        #expect(scalarsEqual("ΟΔΟΣ".kotlinLowercased(), "οδος"))
        #expect(scalarsEqual("ΟΔΟΣ ΑΒ".kotlinLowercased(), "οδος αβ"))
        #expect(scalarsEqual("Σ".kotlinLowercased(), "σ"))
        #expect(scalarsEqual("ΑΣ'".kotlinLowercased(), "ας'"))
    }

    @Test func kotlinHasSuffixIgnoringCaseComparesCharByChar() {
        // Kotlin endsWith(_, ignoreCase = true) results, via jshell.
        #expect("BOOK.EPUB".kotlinHasSuffixIgnoringCase(".epub"))
        #expect("x.\u{0131}".kotlinHasSuffixIgnoringCase(".I")) // dotless i uppercases to I
        #expect(!"x\u{00DF}".kotlinHasSuffixIgnoringCase("SS")) // no full mapping: ß is one char
        #expect("x\u{00DF}".kotlinHasSuffixIgnoringCase("\u{1E9E}")) // ß ~ ẞ through lowercase
        #expect("x\u{10400}".kotlinHasSuffixIgnoringCase("\u{10428}")) // Deseret, a non-BMP pair
        #expect("x\u{212A}".kotlinHasSuffixIgnoringCase("k")) // Kelvin sign ~ k through lowercase
        #expect(!"epub".kotlinHasSuffixIgnoringCase(".epub"))
        #expect("a".kotlinHasSuffixIgnoringCase(""))
    }

    @Test func kotlinHasSuffixIgnoringCaseMatchesDottedCapitalI() {
        // Java Character.toLowerCase(U+0130) is "i" (its full mapping is two scalars); via jshell.
        #expect("book.MOB\u{0130}".kotlinHasSuffixIgnoringCase(".mobi"))
        #expect("x.\u{0130}".kotlinHasSuffixIgnoringCase(".I"))
        #expect("x.i".kotlinHasSuffixIgnoringCase("\u{0130}"))
        #expect("x\u{1FB3}".kotlinHasSuffixIgnoringCase("\u{1FBC}"))
    }

    /// The 28 scalars whose full case mapping is several scalars but whose Java simple mapping is
    /// another single scalar: found by comparing every scalar against JDK 17's
    /// Character.toLowerCase / toUpperCase (jshell), values as Java gives them.
    @Test func javaSimpleCaseMappingsWhereTheFullMappingIsSeveralScalars() {
        #expect(Unicode.Scalar(0x0130)!.javaSimpleLower.value == 0x0069)
        #expect(Unicode.Scalar(0x0130)!.javaSimpleUpper.value == 0x0130)
        var expectedUpper: [UInt32: UInt32] = [0x1FB3: 0x1FBC, 0x1FC3: 0x1FCC, 0x1FF3: 0x1FFC]
        for base in [0x1F80, 0x1F90, 0x1FA0] as [UInt32] {
            for v in base...(base + 7) { expectedUpper[v] = v + 8 }
        }
        for (v, upper) in expectedUpper {
            let scalar = Unicode.Scalar(v)!
            #expect(scalar.javaSimpleUpper.value == upper, "U+\(String(v, radix: 16))")
            #expect(scalar.javaSimpleLower.value == v, "U+\(String(v, radix: 16))")
        }
        // An ordinary letter takes its one-scalar full mapping; ß has no simple uppercase.
        #expect(Unicode.Scalar("a").javaSimpleUpper == "A")
        #expect(Unicode.Scalar("\u{00DF}").javaSimpleUpper == "\u{00DF}")
    }

    /// Every Char with Kotlin `Char.isWhitespace()` true (kotlin-stdlib 2.0.21, JVM:
    /// `Character.isWhitespace(ch) || Character.isSpaceChar(ch)`), enumerated over 0...0xFFFF.
    static let kotlinWhitespace: [Unicode.Scalar] = [
        0x09, 0x0A, 0x0B, 0x0C, 0x0D, 0x1C, 0x1D, 0x1E, 0x1F, 0x20, 0xA0, 0x1680,
        0x2000, 0x2001, 0x2002, 0x2003, 0x2004, 0x2005, 0x2006, 0x2007, 0x2008, 0x2009, 0x200A,
        0x2028, 0x2029, 0x202F, 0x205F, 0x3000,
    ].map { Unicode.Scalar(UInt32($0))! }

    @Test func kotlinWhitespaceSetIsExact() {
        let fromHelper = (0...0xFFFF).compactMap { Unicode.Scalar(UInt32($0)) }.filter(\.isKotlinWhitespace)
        #expect(fromHelper == Self.kotlinWhitespace)
    }

    // Task 3 helpers; expected values from jshell on kotlin-stdlib 2.0.21 (task-3 report).

    @Test func kotlinTrimStartStripsLeadingWhitespaceOnly() {
        #expect(scalarsEqual(" \u{00A0}x ".kotlinTrimStart(), "x "))
        #expect(scalarsEqual(" \u{3000} ".kotlinTrimStart(), ""))
    }

    @Test func kotlinTrimWithCharsStripsOnlyThoseChars() {
        #expect(scalarsEqual("\n\r\nab\n\r".kotlinTrim(["\n", "\r"]), "ab"))
        #expect(scalarsEqual("\n\n".kotlinTrim(["\n", "\r"]), ""))
        #expect(scalarsEqual(" \nab\n ".kotlinTrim(["\n", "\r"]), " \nab\n "))
    }

    @Test func kotlinTrimEndWithCharsStripsOnlyTrailingOnes() {
        #expect(scalarsEqual("abc,.;:".kotlinTrimEnd([",", ".", ";", ":"]), "abc"))
        #expect(scalarsEqual("a,b ".kotlinTrimEnd([",", ".", ";", ":"]), "a,b "))
    }

    @Test func kotlinContainsMatchesCodeUnitsNotCharacters() {
        // Swift's Character-based contains says false here (the "m" carries a combining accent).
        #expect("poem\u{0301}".kotlinContains("poem"))
        #expect(!"e\u{0301}".kotlinContains("\u{00E9}"))
        #expect("abc".kotlinContains(""))
        #expect(!"ab".kotlinContains("abc"))
    }

    @Test func charClassesAreJavasPerUTF16Unit() {
        #expect(!"𠀋x".kotlinFirstCharIsLetter)
        #expect("\u{00E9}".kotlinFirstCharIsLetter)
        #expect(!"1".kotlinFirstCharIsLetter)
        #expect(!"".kotlinFirstCharIsLetter)
        #expect("123".kotlinAllCharsAreDigits)
        #expect("\u{0661}\u{0662}".kotlinAllCharsAreDigits)
        #expect(!"\u{1D7CE}".kotlinAllCharsAreDigits)
        #expect(!"\u{2014}.".kotlinAnyCharIsLetterOrDigit)
        #expect(!"𠀋".kotlinAnyCharIsLetterOrDigit)
        #expect("a".kotlinAnyCharIsLetterOrDigit)
    }
}
