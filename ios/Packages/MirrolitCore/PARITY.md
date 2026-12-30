# MirrolitCore: parity evidence

The Swift parsers reproduce what the Android parsers (Kotlin on the JVM, Jsoup 1.17.2, Android's
KXmlParser) produce: `golden/*.json` for the 62 fixture books and the corpus check prove it on real
books. This document keeps the evidence behind the compat layers (`KotlinText`, `JsoupCompat`,
`KXmlCompat`, `ZipReading`, the MOBI code): the facts they rely on, the decisive probe inputs with
both outputs, and how to re-run a probe. Source comments point here by section (`PARITY.md §n`).

Versions probed: JDK 17.0.20, kotlin-stdlib 2.0.21 (the app's `kotlin = "2.0.21"`), jsoup 1.17.2,
Robolectric 4.13 with android-all-instrumented 14 (the JVM run that writes the golden), SwiftSoup
2.14.5, ZIPFoundation 0.9.21, macOS / iOS 26 Foundation (`XMLParser` = libxml2). A version bump on
either side invalidates the section that names it: re-run its probes.

## §1 Kotlin text semantics (`KotlinText.swift`)

Facts (jshell on kotlin-stdlib 2.0.21; `javap -c` where a rule is read from bytecode):

- `String.length`, `take`, `substring` and indices count **UTF-16 units**: `"𠀋a".length` is 3.
- `Char.isWhitespace` is `Character.isWhitespace(c) || Character.isSpaceChar(c)` (`javap` of
  `CharsKt__CharJVMKt.isWhitespace`). Enumerating 0…0xFFFF gives U+0009–000D, U+001C–0020, U+00A0,
  U+1680, U+2000–200A, U+2028, U+2029, U+202F, U+205F, U+3000 — not U+0085 (`trim(" x​\u0085")`
  keeps length 3). The same set with kotlin-stdlib 2.4.21.
- `trim()` / `trimEnd()` / `isBlank()` use that set: `"  x 　".trim()` is `"x"`, `isBlank(" 　")` true.
- Java `String.trim()` (Jsoup's) strips chars up to U+0020 only.
- Java regex `\s` is ASCII: `Pattern.compile("\\s")` matches exactly U+0009–000D and U+0020;
  `Regex("\\s+").split(" a b ")` is `["", a, b, ""]`.
- `lowercase()` is `toLowerCase(Locale.ROOT)`: `"İ"` → U+0069 U+0307 (length 2), `"ΟΔΟΣ"` →
  `"οδος"`, `"ΑΣ'"` → `"ας'"`. `endsWith(_, ignoreCase = true)` uses Java's simple case mappings
  (`Character.toLowerCase(int)` / `toUpperCase(int)`): true for `BOOK.EPUB`/`.epub`, ı/`I`, ß/ẞ,
  U+10400/U+10428, Kelvin sign/`k`, `book.MOBİ`/`.mobi`; false for ß/`SS`. The 2,799 code points
  whose simple mapping is not themselves were dumped (`kotlin/cases.jsh`) and compared one by one.
- `String(bytes, ISO_8859_1)`: one char per byte (`[E9, 41]` → U+00E9 U+0041).
- `java.net.URLDecoder.decode(s, "UTF-8")`, `String.equalsIgnoreCase` and `java.util.Base64`
  vectors: `jdk/url.jsh`, `jdk/b64.jsh`; the values are the expectations in `KotlinTextTests`
  (`QUJDR`, `Y=`, `QUJDR===` throw "Last unit does not have enough valid bits" / "Input byte array
  has wrong 4-byte ending unit").

Known gap: `kotlinLowercased` implements Unicode's Final_Sigma; Java bounds it with a word
BreakIterator. They agree on every case probed; only contrived strings could differ.

## §2 Java charsets (`KotlinText.swift`, `JsoupCompat.decode`)

- The JDK UTF-8 decoder with REPLACE (`javaDecodeUTF8`): one U+FFFD per malformed *sequence* by the
  JDK's rules, not per byte. Kotlin run on
  `ED A0 80|E0 80 80|F0 80 80 80|F4 90 80 80|C0 AF|F8 88 80 80 80|80|F0 9F 98|E2 82 E2 82 AC|C3|end`
  → `�|�×3|�×4|�×4|�×2|�×5|�|�|�€|�|end`; a sequence cut at the end of input is one U+FFFD.
  Swift's `String(decoding:)` gives three U+FFFD for `ED A0 80`.
- `Jsoup.parse(stream, "UTF-8", "")` (`DataUtil.detectCharsetFromBom`, `javap`): with at least 4
  bytes, a UTF-32, UTF-16 or UTF-8 BOM overrides the given charset; `<meta charset>` is never read
  (`D0 9F D1 80` with `<meta charset="windows-1251">` → `Пр`). UTF-16 with REPLACE:
  `FF FE FE FF 61 00` → `"\u{FFFE}a"`; an unpaired surrogate is one U+FFFD.
- windows-1252 (`javaWindows1252`): 0x81, 0x8D, 0x8F, 0x90, 0x9D → U+FFFD (Foundation gives C1
  controls). US-ASCII (`javaUSASCIIString`): every byte ≥ 0x80 → U+FFFD. windows-1251
  (`javaWindows1251`): 0x98 → U+FFFD (libxml2/iconv gives U+0098). All 256 entries of each table were
  dumped with `mobi/cp.jsh` (and the windows-1251 variant of it) and are compared with the dump in
  `KotlinTextTests`.

## §3 Jsoup text and tag rules (`JsoupCompat.text`, `ownText`, `tag`)

Read from Jsoup 1.17.2's bytecode (`javap -c`): `StringUtil.isActuallyWhitespace` (space, \t, \n,
\f, \r, NBSP — not VT), `StringUtil.isInvisibleChar` (U+200B, U+00AD), `appendNormalisedWhitespace`,
`Element.text` / `ownText` / `appendNormalisedText` / `preserveWhitespace` (the element and its 5
nearest ancestors), `Element$TextAccumulator` head/tail, `TextNode.lastCharIsWhitespace`.

- `text()` drops U+200B and U+00AD: `<p>zero​width soft­hyphen</p>` → `zerowidth softhyphen`
  (SwiftSoup keeps both).
- A block element followed by inline content gets a space: `<dd><p>Inner</p>tail text</dd>` →
  `Inner tail text`; `<div>Four</div><font>Title</font>` → `Four Title` (SwiftSoup: no space).
- The tag table (`isBlock`, `formatAsBlock`, `preserveWhitespace`) was read from `Tag.Tags` by
  reflection; an unknown tag is not block, is `formatAsBlock`, preserves nothing. The table is
  per namespace: `svg`, `text` are SVG tags; `math`, `mi`, `mn`, `mo`, `msup`, `mtext` MathML; a
  name met in another namespace is unknown (`Tag.valueOf("p", svg)`, `Tag.valueOf("text", html)`).
- Namespaces (Jsoup trees printed with namespaces): `svg` / `math` start foreign content; a child
  of a foreign element stays foreign unless the parent is an integration point (`foreignObject`,
  `desc`, `title`; `mi`, `mo`, `mn`, `ms`, `mtext`) or the child is an HTML breakout tag.
  `<svg><g><image/>` keeps `image`; `<svg><h2><image/>`, `<svg><desc><image/>`,
  `<math><mi><image/>` make it `img`. 134 placement cases agreed (6 `<title>` cases: §4 item 6).

## §4 Jsoup's tree builder vs SwiftSoup (`JsoupCompat.parse`)

Each input below gives the Kotlin extractor's output (jshell, the app's compiled classes) and
SwiftSoup's. Differential runs: every HTML entry of every e2e EPUB (158 files, 22,271 output lines)
and every MOBI fragment (40 files): identical; 2 × 3,000 random tag-soup files: 176 / 185 differ,
all traced to items 7–11.

Adapted in `JsoupCompat`:
1. `SwiftSoup.parse` switches to its XML parser for input starting with `<?xml` (every EPUB
   chapter): `<?xml …?><html><body><h1>T</h1><p>One<p>Two</p>` → Kotlin `["One","Two"]`, XML parser
   nests the p's. `JsoupCompat` always uses `parseHTML`.
2. `<image>` outside foreign content becomes a void `img` (children moved after it):
   `<p>Text <image href='c.png' alt='C'/>here and more</p>` → Kotlin `Text Chere and more`.
3. The line feed right after `<pre>` / `<listing>` is dropped (`matchConsume("\n")`; SwiftSoup has
   `// todo: ignore LF`): `<div><img alt='A'/></div><pre>\nLICE was here</pre>` → `ALICE was here`.
4. `body()`: the `html` element's `body`/`frameset` child, not the first `body` anywhere.
5. `<hr>` closes an open `<p>` (`if (tb.inButtonScope("p")) tb.processEndTag("p")`; SwiftSoup's
   `.hr` lacks it): `<body><h1>T</h1><p>One<hr/>Two</p>` → Kotlin `["One"]`, SwiftSoup `["One Two"]`.
   Repaired by re-parsing with `</p>` inserted (see the comment at `parseClosingParagraphsAtHr`);
   SwiftSoup also reopens formatting elements around the `hr`, undone after the re-parse:
   `<p>a<b>b<hr/>c</b>d</p>` → Jsoup `p(a,b(b)),hr,b(c),d,p()`, SwiftSoup `p(a,b(b)),b(hr,c),d,p()`.

Not reproduced (malformed or unusual markup only; none occurs in the golden or the corpus):
6. `<title>` inside `<svg>`/`<math>` is foreign content in Jsoup, RCDATA in SwiftSoup:
   `<p>Text <svg><title><image alt='C' href='c.png'/></title></svg>more words</p>` → Kotlin
   `Text C more words`, Swift `Text <image alt='C' href='c.png'/> more words`.
7. CDATA in HTML: SwiftSoup merges it into the text, Jsoup keeps a CDataNode whose whitespace
    `text()` does not collapse. `&#10;` right after `<pre>`: Jsoup keeps it, the repair drops it.
8. `hr` cases the repair leaves alone (item 5's residual): listed in `JsoupCompat`'s header.
9. A heading opened right after closing a `<p>` inside another heading:
    `<body><h2>T</h2><h3><p>x<h4>Y</h4>Z</h3>` → Kotlin `["x","x","Y"]`, Swift `["x Y Z","x","Y"]`.
10. Block tags inside `<svg>` close an open `<p>` in SwiftSoup (no foreign content):
    `<h1>T</h1><p>One<svg><article>Two</article></svg>Three</p>` → Kotlin `["One Two Three"]`,
    Swift `["One"]`.
11. Adoption agency / formatting reconstruction for mis-nested formatting tags:
    `<h1>T</h1><p>A<a id='l'>B<h2>C<div>D<a name='n'>E</div>F</p>` → Kotlin `["A","C DE F","DE"]`,
    Swift `["A B","C DE F","DE"]`.
12. A `<` inside an unterminated tag ends the tag in Jsoup 1.17 ("out of spec, but clear author
    intent") but not in SwiftSoup: `<h2>Title</h2x<p>Para one.</p><p>Para two.</p>` → Kotlin title
    `Title Para one. Para two.`, main `[Para one., Para two.]`; Swift title `TitlePara one. Para
    two.`, main `[Para two.]` (46 of 3,410 fuzzed MOBI files).
13. SwiftSoup's own parse is quadratic on input that literally nests formatting elements across
    paragraphs: `<p><b>a</p><hr>` × N parses in 0.04 / 0.13 / 0.47 / 13.3 s at N = 1,000 / 2,000 /
    4,000 / 20,000 (release, final review I4). The `hr` repair re-parses `<p><b>a<hr>` × N as that
    shape, so that input pays it too before the depth guard keeps the plain parse.
14. OPF cover ids put into `item[id=…]` (`EpubParser.parseOpf`, `jdk/ids.jsh`, `jdk/opf.jsh`; 18
    ids, 15 agree): Jsoup throws `SelectorParseException` (Android fails the book) for an id with an
    odd number of `'` or `"`, a lone `\` or an unbalanced `[` (`c'x`, `\`, `a[b`), where SwiftSoup
    matches or finds nothing; both throw for `a]b`. The 17 OPF shapes of `jdk/opf.jsh` (nested
    markup, entities, CDATA in `dc:title`, prefixed and case-varied names) agree.

## §5 KXmlParser vs XMLParser (`KXmlCompat.swift`, `KXmlCompat+Markup.swift`)

How KXmlParser was run: Robolectric's `XmlPullParserFactory` (android-all-instrumented 14) creates
`com.android.org.kxml2.io.KXmlParser` (javap: `ldc "com.android.org.kxml2.io.KXmlParser"`), the
parser a device uses. `kxml/Ev.java` runs it on JDK 17 with no shadows and reads events exactly as
`Fb2Parser` does (`setNamespaceAware(false)`, `setInput(in, null)`, `next()` to END_DOCUMENT, href =
the first attribute ending in "href", `getAttributeValue(null, "id")`). Charset detection and
"Dangling <": `javap -c` of `KXmlParser.setInput` and `peekType`.

K = KXmlParser, S = XMLParser:

| Input | K | S |
|---|---|---|
| `<P>t&amp;u&#x41;&#66;v<![CDATA[c<d]]>w<?pi x?>z</P>` | one `T "t&uABvc<dwz"` | 8 pieces (joined by KXmlCompat) |
| `EF BB BF`, `encoding="windows-1251"`, `D0 9F` | `T "П"` (BOM wins) | `T "РŸ"` (declaration wins) |
| invalid UTF-8 `ED A0 80 \| F4 90 80 80 \| C0 AF \| E2 82` | `�\|����\|��\|�` | error 9 |
| `<p>` + `D0 9F D1 80`, no declaration | `T "Ð�р"` (bytes before the charset is known are Latin-1) | — |
| truncated after `…<p>tw`, `…</section>`, `<FictionBook><body>` | END_DOCUMENT, no error | premature end |
| truncated with a `<` among the last 3 chars | "Dangling <" | error |
| `<!ENTITY e "...">` + `&e;`; billion laughs | unresolved | expands |
| `<!DOCTYPE … SYSTEM "fb2.dtd">` + `a&nbsp;b&mdash;c` | `T "abc"` | `T "abc"` |
| `<p>a\x0cb\x01c\x1fd\x0be</p>`, `<p>a\x00b</p>` | control chars kept | rejected |
| `</FictionBook>` + NUL padding; `<p\x01>` | ignored; a name end | rejected |
| 100,000 nesting levels; a 30 MB text node | OK | OK (58 pieces) |

Observed on the XMLParser side: `XMLParser(stream:)` hands libxml2 each read's bytes before the next
read, and libxml2 reports every complete token of those bytes then — so when `KXmlInput` is asked
for more after the book's last bytes, the open-element list is current (`KXmlInput.closers`).

Differences that remain are listed in `KXmlCompat.swift` ("Known differences that remain").

## §6 Zip (`ZipReading.swift`; Java `ZipInputStream`, `jdk/zis.jsh`, `jdk/name.jsh`)

- A non-zip or empty file: `getNextEntry()` is null — an empty map. A zero-length entry is present
  with 0 bytes. `../evil.xhtml` is returned with its name as written. Duplicate names: the later
  entry wins (Kotlin's LinkedHashMap).
- A directory is a name ending in `/` (not ZIPFoundation's mode bits).
- Declared size 10, real content 2 MB or 100 B: `ZipException: invalid entry size (expected 10 but
  got N bytes)` at the end of the entry; over budget, the per-chunk budget check fires first.
- Entry names are UTF-8 whatever the flag says; a malformed name is `IllegalArgumentException:
  malformed input`.
- `Files.move(REPLACE_EXISTING, ATOMIC_MOVE)` is `rename(2)` (`jdk/move.jsh`); `UUID.randomUUID()`
  prints lowercase; `[^A-Za-z0-9._-]` replaces per code point (a surrogate pair is one `_`);
  Java's `$` matches before one final line terminator (LF, CRLF, CR, U+0085; U+2028/9 from the
  `Pattern` javadoc) — `jdk/regex.jsh`.
- The entry-count check mirrors ZIPFoundation 0.9.21's own EOCD lookup (its count is not public);
  re-verify on a version bump (comment in `Package.swift`).

## §7 MOBI: regex, integer and charset semantics (`MobiChapterSplitter`, `MobiFile`, `MobiCodec`)

Every row run in jshell against the app's classes (`mobi/split.jsh`, `mobi/cp.jsh`, `mobi/dump.jsh`):

| What | Input | Kotlin/JVM | Swift |
|---|---|---|---|
| `IGNORE_CASE` + `UNICODE_CASE` | `pagebreaK` (U+212A), `alwayſ`, `rİght`, `rıght` | match (only these 4 beyond ASCII, all code points enumerated) | literal match by hand |
| `\s` | NBSP, U+2028 | not whitespace | ASCII set |
| `\b` (JDK 17 `Pattern.Bound`) | é, U+0301, U+0663, `_`, U+2000B after the literal | no boundary | a letter/digit (by code point), `_` or Mn is a word char |
| regex backtracking | 200k × `<page-break-before:` with no `>` | quadratic | linear scan, same matches |
| Int overflow | `16 + mobiHeaderLength`, `start + 12`, `p + len` | wraps (Int32) | `Int32` with `&+` |
| `copyOfRange` with a wrapped end | EXTH length 0x7FFFFFF0 | OutOfMemoryError | out-of-bounds error |
| `coerceIn` on an empty range | record start > size | IllegalArgumentException | throws |

Decisive splitter output: `kelvin pagebreak -> 2`, `long s always -> 2`, `nbsp after < -> 1`,
`e-acute after -> 1`, `hyphen after -> 2`, `emoji after -> 2`; `MobiFile: short78 throws AIOOBE ·
short82 -> 1 record · rec 3 (start > size) throws IAE · rec 4 (start -5) len 140`.
A 3,410-file MOBI corpus (`Random(42)` mutations of the fixtures) was run through both pipelines:
identical except the 46 files of §4 item 12.

## §8 Re-running a probe

Needs JDK 17 (`jshell`, `javac`, `java`) and one Android build of the app
(`./gradlew :app:testDebugUnitTest` once: it fills `~/.gradle` with jsoup-1.17.2.jar,
kotlin-stdlib-2.0.21.jar and the Robolectric 4.13 jars, Robolectric puts android-all-instrumented 14 in `~/.m2`, and Gradle writes the
app's classes to `app/build/tmp/kotlin-classes/debug`), and for the MOBI pipeline an Android SDK platform's `android.jar` (`$ANDROID_HOME` or `~/Library/Android/sdk`). The scripts are in `Tests/parity-probes/`
(not compiled by the package); `classpath.sh` finds the jars, `run.sh` runs a probe:

    Tests/parity-probes/run.sh jsoup <dir>    # Kotlin HtmlChapterExtractor on every file of <dir>
    Tests/parity-probes/run.sh mobi <dir> <out.txt>  # the Kotlin MOBI pipeline on every file
    Tests/parity-probes/run.sh kxml <file>    # KXmlParser's events for one FB2
    Tests/parity-probes/run.sh jsh <script>   # one of jdk/*.jsh, kotlin/*.jsh, mobi/cp.jsh

`run.sh jsoup` prints, per file, `== name: heading=[…]` then `pre[…]`, `epi[…]`, `main[…]` and
`img src@anchor` lines, every UTF-16 unit outside 0x20–0x7E as `\uXXXX` (`*.bin` files go through
`parse(ByteArray)`, the EPUB path; other files through `parse(String)`, the MOBI path). For the
Swift side, print `HtmlChapterExtractor.parse` the same way from a scratch `@testable` test and
`diff` the two outputs. For KXmlParser, compare `run.sh kxml` with the events `readKXmlEvents`
hands over (`KXmlCompatTests.events` prints them in the same `S`/`T`/`E` shape).

## §9 Limits that are Swift only (final review)

Each is a thrown error where Android would run on, chosen so that no real book comes near:
- HTML output budget (ruling R24): per document, at most 64 × input + 1,048,576 UTF-16 units and
  input + 65,536 paragraphs → `BookTooLargeException`. Over the golden's and the corpus's 163 HTML
  documents the most was 1.98 × input. v25's and v26's paragraph lists are each held to it (the
  larger total counts, not their sum: both read the same text), and the factor is 64, not 32
  (Plan 1B ruling R4). Since every text is read once, nested `<blockquote>`s no longer come near it.
- HTML work budget (Plan 1B Task 1): per document, the extractor's per-element helpers (a block's
  text and blank check, a list item's copy, a cell's walks, a pre's text, the
  glyph rule's replacement — as many as the image has ancestors) may visit, copy or move under at
  most 32 × nodes + 100,000 nodes → `BookTooLargeException`. Over the golden's and the corpus's
  163 HTML documents the most was 1.99 per node (0.99 in the golden); 32 is 16× that. It ends the
  shapes that are quadratic without producing output, which the output budget cannot see: list
  items nested through tables (`liOwnClone`), nested tables with a link in every row
  (`isLinkTargetCell`), `p`s nested through `button`s, glyphs replaced under deep ancestors.
- `hr` repair (R23): at most 8 re-parses, a re-parse at most 8 levels deeper than the plain
  parse, and an undo of the reopened formatting elements walking at most 4 × nodes + 100,000
  ancestors (`hr`s to undo × their depth; checked before each re-parse and before the undo);
  otherwise the plain parse is kept (no error). No golden or corpus book has an `hr` to undo. The
  undo checks for cancellation at each `hr`.
- FB2: more than 4,096 open elements (R25) → `IllegalStateException`; more than 1,024 attributes
  in one tag → `XmlPullParserException` (libxml2 is quadratic in them); strings made from the
  text buffer count against the text budget a second time (`Fb2DocumentBuilder.madeBytes`).
- Markup budget (`MarkupBudget`): NOT Swift only. The weights are Android's, so that both refuse the
  same shapes at the same share of the memory limit. Android's repeated reading of nested quotes
  (`countRepeats`) is only counted here, never done.
- Tree limit (`ParserEnvironment.treeLimit`): a deliberate difference from Android, which lets a tree and
  the text weigh twice the text limit together. Here a tree may also weigh no more than 1/32 of the
  device's memory (96 MB on a 3 GB device). Reading a document of the usual kind takes 2.3 to 3.6 times
  the weight (macOS, release), about 0.11 of the memory at the limit. Contrived pages may take 0.35 to 0.5
  of it: nothing but `<img>` without a `src` 6 to 11 times the weight, nested `<i>` with 26 attributes 10,
  attribute names SwiftSoup has to trim 13, those on `<p>` and `<hr>` 16. Of 41 real books the Greek Iliad
  is the heaviest, with a sixth of the limit of a 3 GB device; a dictionary of 30,000 `<dt>`/`<dd>` in one
  file takes half of it. The text limit is as before.
- Not guarded: SwiftSoup reopens every formatting element left open in each following paragraph (Jsoup the
  last twelve), so thousands of different unclosed formatting tags make its tree grow far beyond the
  weight. No estimate is made of it: one that was tried refused ordinary books.

## §10 Random documents, both parsers (reading order, December 2026)

The same files read by Kotlin and by Swift, every field compared: 36,000 HTML documents (12,000 well
formed, 24,000 tag soup) and 24,000 FB2 event streams for the extractor and the builder; 6,300 whole
books (EPUB and FB2) for the parsers. No difference where the trees are the same, but for two soups:
an element that Jsoup made as SVG/MathML (or as HTML) and then moved out of (into) foreign content keeps
its first namespace, where `JsoupNamespaces` goes by its place, so `text()` has a space more or less
around it (`<math>..</object><br>..<nav>..</i>`). In 1.4 % of the soups SwiftSoup builds another tree
(`select` and block tags in foreign content, headings and formatting left open: §4).
