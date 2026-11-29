import Foundation

/// Deletes `prefix`-named subdirectories of `cacheDir` older than `maxAge` -- scratch folders a
/// parse that died mid-import (e.g. mid-EPUB-extraction) never got to remove itself. Only
/// directories (not files) whose name starts with `prefix` are candidates; `keep` (the calling
/// parse's own, about-to-be-used folder) is never touched, however old it looks, so a sweep can
/// never race a concurrent parse. Best-effort: a directory that can't be listed or deleted is
/// silently left alone. A symbolic link is also left alone, however old and prefix-matching it
/// looks: a delete through it may reach a directory this sweep never wrote and does not own.
public func sweepStaleSpillDirs(cacheDir: URL, prefix: String, maxAge: TimeInterval, keep: URL?, now: Date) {
    let keys: [URLResourceKey] = [.isSymbolicLinkKey, .isDirectoryKey, .contentModificationDateKey]
    guard let children = try? FileManager.default.contentsOfDirectory(
        at: cacheDir, includingPropertiesForKeys: keys, options: []
    ) else { return }
    let keepPath = keep?.standardizedFileURL.path
    for dir in children {
        if let keepPath, dir.standardizedFileURL.path == keepPath { continue }
        guard let values = try? dir.resourceValues(forKeys: Set(keys)) else { continue }
        // Kotlin checks isDirectory and the name first, then isSymbolicLink; its isDirectory follows
        // the link, here `isDirectory` does not, so the link check comes first. Every order skips
        // the same entries: a link (or one whose kind is unknown), a non-directory, a wrong name.
        if values.isSymbolicLink != false { continue }
        // By scalars, as Kotlin startsWith (hasPrefix compares Characters, canonically).
        let named = dir.lastPathComponent.unicodeScalars.starts(with: prefix.unicodeScalars)
        if values.isDirectory != true || !named { continue }
        guard let modified = values.contentModificationDate else { continue }
        if now.timeIntervalSince(modified) > maxAge {
            try? FileManager.default.removeItem(at: dir)
        }
    }
}
