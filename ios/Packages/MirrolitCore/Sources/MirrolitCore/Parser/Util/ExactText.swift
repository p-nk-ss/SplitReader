import Foundation

// Kotlin compares strings by their code units (`String.equals`, map keys, `in` on sets). A Swift
// `String` compares (and hashes) by canonical equivalence: the NFC and NFD spellings of "café" are
// `==` and one dictionary key. Parser code that stands for a Kotlin comparison uses these instead.

/// Exact text comparison: Unicode scalars, not `String ==` (canonical equivalence).
func scalarsEqual(_ a: String, _ b: String) -> Bool {
    a.unicodeScalars.elementsEqual(b.unicodeScalars)
}

/// Exact comparison of two lists of texts, element by element (see `scalarsEqual(_:_:)`).
func scalarsEqual(_ a: [String], _ b: [String]) -> Bool {
    a.count == b.count && zip(a, b).allSatisfy { scalarsEqual($0, $1) }
}

/// A String key compared and hashed scalar by scalar, as a Kotlin map or set key.
struct ExactKey: Hashable, Sendable {
    let scalars: [Unicode.Scalar]
    init(_ s: String) { scalars = Array(s.unicodeScalars) }
    var string: String { String(String.UnicodeScalarView(scalars)) }
}

/// A name -> value map with Kotlin's exact keys: two names that differ only by Unicode
/// normalization are two entries. Looked up by `String`, exactly.
public struct ExactNameMap<Value> {
    private var storage: [ExactKey: Value] = [:]

    public init() {}

    /// The value stored under exactly `name`'s scalars.
    public subscript(_ name: String) -> Value? { storage[ExactKey(name)] }

    /// Every name, in no particular order (the order lists of `ZipContents` carry the zip order).
    public var keys: [String] { storage.keys.map(\.string) }

    public var count: Int { storage.count }
    public var isEmpty: Bool { storage.isEmpty }

    /// `Dictionary.updateValue`: the previous value under exactly `name`, or nil if it is new.
    @discardableResult
    mutating func updateValue(_ value: Value, forKey name: String) -> Value? {
        storage.updateValue(value, forKey: ExactKey(name))
    }
}

extension ExactNameMap: Sendable where Value: Sendable {}
extension ExactNameMap: Equatable where Value: Equatable {}

extension ExactNameMap: ExpressibleByDictionaryLiteral {
    public init(dictionaryLiteral elements: (String, Value)...) {
        for (name, value) in elements { updateValue(value, forKey: name) }
    }
}
