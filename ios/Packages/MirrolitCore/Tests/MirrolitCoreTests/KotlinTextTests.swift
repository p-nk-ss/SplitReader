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

    // Values from JDK 17 in jshell (task-4 report): java.net.URLDecoder.decode(s, "UTF-8").
    @Test func javaURLDecodeFollowsURLDecoder() {
        let decoded: [(String, String?)] = [
            ("a%20b", "a b"), ("a+b", "a b"), ("%E2%82%AC.png", "\u{20AC}.png"), ("%c3%a9", "\u{E9}"),
            ("%C3", "\u{FFFD}"), ("%C3x", "\u{FFFD}x"), ("%F0%9F%98", "\u{FFFD}"),
            ("caf%C3%A9 %ED%A0%80x", "caf\u{E9} \u{FFFD}x"),
            ("%+1", "\u{1}"), ("%+f", "\u{F}"), ("%\u{663}\u{663}", "3"),
            ("%\u{FF21}\u{FF21}", "\u{FFFD}"), ("%\u{FF41}1", "\u{FFFD}"),
            ("%zz", nil), ("%", nil), ("100%", nil), ("%4", nil), ("%e", nil), ("%-1", nil),
            ("%\u{1F600}", nil), ("%41%", nil), ("a%2", nil), ("%%41", nil),
        ]
        for (input, expected) in decoded {
            let actual = javaURLDecode(input)
            #expect(actual.map { Array($0.unicodeScalars) } == expected.map { Array($0.unicodeScalars) }, "\(input)")
        }
    }

    // Values from JDK 17 in jshell (task-4 report): String.equalsIgnoreCase.
    @Test func kotlinEqualsIgnoringCaseIsJavasEqualsIgnoreCase() {
        #expect("META-INF/container.xml".kotlinEqualsIgnoringCase("meta-inf/CONTAINER.XML"))
        #expect("\u{1C5}".kotlinEqualsIgnoringCase("\u{1C6}"))
        #expect(!"\u{DF}".kotlinEqualsIgnoringCase("SS"))
        #expect("\u{130}".kotlinEqualsIgnoringCase("i"))
        #expect("\u{131}".kotlinEqualsIgnoringCase("I"))
        #expect("K".kotlinEqualsIgnoringCase("\u{212A}"))
        #expect("\u{10400}".kotlinEqualsIgnoringCase("\u{10428}"))
        #expect("\u{3C3}".kotlinEqualsIgnoringCase("\u{3C2}"))
        #expect(!"ab".kotlinEqualsIgnoringCase("abc"))
        #expect(!"e\u{301}".kotlinEqualsIgnoringCase("\u{E9}"))
    }

    @Test func kotlinSubstringsAndSplitByOneChar() {
        #expect(scalarsEqual("a.b#c#d".kotlinSubstringBefore("#"), "a.b"))
        #expect(scalarsEqual("abc".kotlinSubstringBefore("#"), "abc"))
        #expect(scalarsEqual("OEBPS/x/c.xhtml".kotlinSubstringBeforeLast("/", missing: ""), "OEBPS/x"))
        #expect(scalarsEqual("c.xhtml".kotlinSubstringBeforeLast("/", missing: ""), ""))
        #expect(scalarsEqual("c.xhtml".kotlinSubstringBeforeLast("/"), "c.xhtml"))
        #expect(scalarsEqual("a/b.tar.gz".kotlinSubstringAfterLast("."), "gz"))
        #expect(scalarsEqual("a/b".kotlinSubstringAfterLast("."), "a/b"))
        #expect(scalarsEqual("a/b".kotlinSubstringAfterLast(".", missing: "jpg"), "jpg"))
        #expect(scalarsEqual("a.".kotlinSubstringAfterLast("."), ""))
        #expect("/a//b/".kotlinSplit("/").map { Array($0.unicodeScalars) } == ["", "a", "", "b", ""].map { Array($0.unicodeScalars) })
        #expect("".kotlinSplit("/").map { Array($0.unicodeScalars) } == [[]])
    }

    /// Every expected value is `java.util.Base64.getDecoder().decode(s)` on JDK 17 (jshell, task-5
    /// report); nil where it throws.
    @Test func javaBase64DecodeFollowsTheJDKBasicDecoder() {
        let vectors: [(String, String?)] = [
            ("aGVsbG8=", "68656c6c6f"), ("aGVsbG8", "68656c6c6f"), ("aGVsbA", "68656c6c"), ("aGVsbA=", nil),
            ("aGVsbA==", "68656c6c"), ("aGVsbG8=x", nil), ("a", nil), ("ab", "69"), ("abc", "69b7"), ("=", nil),
            ("", ""), ("AAAA====", nil), ("AAAA=", nil), ("aGV-", nil), ("aGVsbG9=", "68656c6c6f"), ("YQ==YQ==", nil),
            ("YQ", "61"), ("YR==", "61"), ("YQ=", nil), ("Y===", nil), ("QUJD", "414243"), ("QUJDRA", "41424344"),
            ("QUJDRA=", nil), ("+/+/", "fbffbf"), ("_-_-", nil), ("YQ==\u{E9}", nil), ("Y\u{E9}Q=", nil), ("AA==", "00"),
            ("AB==", "00"), ("AAB=", "0000"), ("AAE=", "0001"),
            // "Last unit does not have enough valid bits"
            ("QUJDR", nil), ("Y=", nil), ("QUJDR===", nil),
        ]
        for (input, expected) in vectors {
            let actual = javaBase64Decode(input).map { $0.map { String(format: "%02x", $0) }.joined() }
            #expect(actual == expected, "\(input)")
        }
    }

    @Test func javaUTF8StreamDecoderEqualsOneDecodeWhereverTheInputIsCut() {
        // Valid text of every length class, the JDK's malformed cases, and truncated sequences.
        let bytes: [UInt8] = Array("aП€😀".utf8) + [0xED, 0xA0, 0x80, 0x7C, 0xF4, 0x90, 0x80, 0x80, 0x7C, 0xC0, 0xAF,
            0x7C, 0xE2, 0x82, 0x7C, 0xF0, 0x9F, 0x98, 0x41, 0x80, 0xFF, 0xE2, 0x82]
        let whole = javaDecodeUTF8(Data(bytes))
        for size in 1...bytes.count {
            var decoder = JavaUTF8StreamDecoder()
            var out = ""
            var i = 0
            while i < bytes.count {
                out += decoder.feed(Array(bytes[i..<min(i + size, bytes.count)]))
                i += size
            }
            out += decoder.finish()
            #expect(scalarsEqual(out, whole), "chunk size \(size)")
        }
    }

    @Test func kotlinHasSuffixComparesCharactersExactly() {
        #expect("l:href".kotlinHasSuffix("href"))
        #expect("href".kotlinHasSuffix("href"))
        #expect(!"l:HREF".kotlinHasSuffix("href"))
        #expect(!"ref".kotlinHasSuffix("href"))
        // Kotlin: "é".endsWith("e") is true; Swift's hasSuffix (graphemes) says false.
        #expect("e\u{301}".kotlinHasSuffix("\u{301}"))
        #expect(!"\u{E9}".kotlinHasSuffix("e\u{301}"))
    }

    @Test func kotlinContainsIgnoringCaseFindsAnyWindow() {
        #expect("PK\u{3}\u{4}mimetypeapplication/EPUB+zip".kotlinContainsIgnoringCase("epub"))
        #expect("x\u{130}y".kotlinContainsIgnoringCase("I"))
        #expect(!"ep ub".kotlinContainsIgnoringCase("epub"))
        #expect("abc".kotlinContainsIgnoringCase(""))
        #expect(!"ep".kotlinContainsIgnoringCase("epub"))
    }
}
