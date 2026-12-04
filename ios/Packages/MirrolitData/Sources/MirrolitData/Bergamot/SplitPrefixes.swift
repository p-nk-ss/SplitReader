import Foundation
import MirrolitCore
import Synchronization

/// Lists of protected prefixes ("Mrs", "Dr", "St", …) for the engine's sentence splitter
/// (`data/bergamot/SplitPrefixes.kt`). Without one the engine ends a sentence at every
/// abbreviation's full stop ("миссис. Лонг говорит…", translation eval 2026-11-25). The lists are
/// Moses' nonbreaking_prefixes (LGPL 2.1), files `nonbreaking_prefix.<code>` in `directory`; a
/// language without a file gets none (the engine's plain splitter).
///
/// Differs from Android 10: the files are read where they are (the engine takes a path, and the
/// app bundle's files have one), so nothing is copied out.
public final class SplitPrefixes: AbbreviationSource {
    private let directory: URL
    private let parsed = Mutex<[Language: Abbreviations]>([:])

    public init(directory: URL) {
        self.directory = directory
    }

    /// The list's file for the engine, or nil when there is none or it is empty (translation then
    /// goes on without the list).
    public func fileFor(_ language: Language) -> URL? {
        let file = directory.appendingPathComponent("nonbreaking_prefix.\(language.code)")
        let values = try? file.resourceValues(forKeys: [.isRegularFileKey, .fileSizeKey])
        guard values?.isRegularFile == true, (values?.fileSize ?? 0) > 0 else { return nil }
        return file
    }

    /// The same list, parsed for the app's own splitter (`Sentences`): read once per language, and
    /// `.none` (kept) when there is no file or it cannot be read.
    public func forLanguage(_ language: Language) -> Abbreviations {
        if let known = parsed.withLock({ $0[language] }) { return known }
        let list = fileFor(language)
            .flatMap { try? Data(contentsOf: $0) }
            .map { Abbreviations.parse(String(decoding: $0, as: UTF8.self)) } ?? .none
        return parsed.withLock { parsed in
            if let known = parsed[language] { return known }   // a concurrent first read won
            parsed[language] = list
            return list
        }
    }
}
