import Foundation
import MirrolitCore

/// One file of a pack (`data/bergamot/BergamotManifest.kt`). Only the model carries `size` (its
/// uncompressed size) and `sha256` (the hash of the uncompressed model); vocab and shortlist carry a
/// path only.
public struct ManifestFile: Decodable, Equatable, Sendable {
    public let path: String
    public let size: Int64?
    public let sha256: String?

    public init(path: String, size: Int64? = nil, sha256: String? = nil) {
        self.path = path
        self.size = size
        self.sha256 = sha256
    }
}

/// One direction's model files. `targetVocab` exists only for packs with split vocabularies
/// (en→zh, en→ja, en→ko).
public struct ManifestPack: Decodable, Sendable {
    public let source: String
    public let target: String
    public let architecture: String
    public let model: ManifestFile
    public let vocab: ManifestFile
    public let targetVocab: ManifestFile?
    public let shortlist: ManifestFile
    /// Checked while decoding (Android touches every `pair` in `parse` to fail fast), so a parsed
    /// pack always has one.
    public let pair: ModelPair

    private enum CodingKeys: String, CodingKey {
        case source, target, architecture, model, vocab, targetVocab, shortlist
    }

    public init(from decoder: any Decoder) throws {
        let container = try decoder.container(keyedBy: CodingKeys.self)
        source = try container.decode(String.self, forKey: .source)
        target = try container.decode(String.self, forKey: .target)
        architecture = try container.decode(String.self, forKey: .architecture)
        model = try container.decode(ManifestFile.self, forKey: .model)
        vocab = try container.decode(ManifestFile.self, forKey: .vocab)
        targetVocab = try container.decodeIfPresent(ManifestFile.self, forKey: .targetVocab)
        shortlist = try container.decode(ManifestFile.self, forKey: .shortlist)
        let sourceLanguage = try Self.language(source)
        let targetLanguage = try Self.language(target)
        guard let pair = ModelPair(source: sourceLanguage, target: targetLanguage) else {
            throw BergamotManifestError(message: "no model pair \(source)-\(target)")
        }
        self.pair = pair
    }

    private static func language(_ code: String) throws -> Language {
        guard let language = Language.fromCodeOrNull(code) else {
            throw BergamotManifestError(message: "unknown language code \(code)")
        }
        return language
    }
}

/// A manifest that names a language the app does not know or a pair without English.
public struct BergamotManifestError: Error, Equatable, Sendable, CustomStringConvertible {
    public let message: String
    public var description: String { message }
}

/// The pinned copy of Mozilla's model registry for the app's languages: Android's
/// `assets/bergamot/manifest.json`, shipped unchanged. `version` is the on-disk invalidation key of
/// installed packs; `generated` is informational and not read.
public struct BergamotManifest: Sendable {
    public let version: Int
    public let baseUrl: String
    public let packs: [ManifestPack]

    public init(version: Int, baseUrl: String, packs: [ManifestPack]) {
        self.version = version
        self.baseUrl = baseUrl
        self.packs = packs
    }

    private struct Shape: Decodable {
        let version: Int
        let baseUrl: String
        let packs: [ManifestPack]
    }

    /// Throws on malformed JSON, a missing field, an unknown language code or a pair `ModelPair`
    /// refuses.
    public static func parse(_ json: Data) throws -> BergamotManifest {
        let shape = try JSONDecoder().decode(Shape.self, from: json)
        return BergamotManifest(version: shape.version, baseUrl: shape.baseUrl, packs: shape.packs)
    }

    /// The first pack for `pair`.
    public func find(_ pair: ModelPair) -> ManifestPack? {
        packs.first { $0.source == pair.source.code && $0.target == pair.target.code }
    }

    /// `baseUrl` without trailing slashes, "/", then the file's path (`BergamotModelStore.kt:211`).
    public func url(_ file: ManifestFile) -> URL? {
        var base = Substring(baseUrl)
        while base.hasSuffix("/") { base = base.dropLast() }
        return URL(string: "\(base)/\(file.path)")
    }
}
