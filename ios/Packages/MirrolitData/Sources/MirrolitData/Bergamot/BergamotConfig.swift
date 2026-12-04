import Foundation

/// Marian config for one Firefox-Translations pack (`data/bergamot/BergamotConfig.kt`): the settings
/// Firefox uses for base-memory/tiny models, plus `prefixFile`, the protected prefixes of the
/// language the model reads (`SplitPrefixes`).
///
/// Unlike Android every path is a double-quoted YAML scalar (`\` and `"` escaped), so a folder name
/// with `, [ ] { } : #` cannot break the config. The second vocab is `vocab.trg.spm` when that file
/// exists (en→zh/ja/ko packs), otherwise `vocab.spm` again.
public func bergamotConfigYaml(packDir: URL, prefixFile: URL? = nil) -> String {
    func path(_ name: String) -> String { quoted(packDir.appendingPathComponent(name).path) }
    let targetVocab = FileManager.default.fileExists(
        atPath: packDir.appendingPathComponent(BergamotModelStore.targetVocab).path
    ) ? BergamotModelStore.targetVocab : BergamotModelStore.vocab
    let yaml = """
    models: [\(path(BergamotModelStore.model))]
    vocabs: [\(path(BergamotModelStore.vocab)), \(path(targetVocab))]
    shortlist: [\(path(BergamotModelStore.shortlist)), false]
    beam-size: 1
    normalize: 1.0
    word-penalty: 0
    max-length-break: 128
    mini-batch-words: 1024
    workspace: 128
    max-length-factor: 2.0
    skip-cost: true
    cpu-threads: 0
    quiet: true
    quiet-translation: true
    gemm-precision: int8shiftAlphaAll
    alignment: soft
    """
    guard let prefixFile else { return yaml }
    return yaml + "\nssplit-prefix-file: \(quoted(prefixFile.path))"
}

/// A YAML double-quoted scalar: `\` and `"` escaped, everything else as it is.
private func quoted(_ path: String) -> String {
    "\"" + path.replacingOccurrences(of: "\\", with: "\\\\").replacingOccurrences(of: "\"", with: "\\\"") + "\""
}
