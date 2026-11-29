import Foundation

/// Picks the highest-`priority` parser whose `canParse` matches. `canParse` predicates overlap
/// (e.g. FB2 claims generic text/xml), so priority — with a stable type-name tie-break — makes the
/// choice deterministic. Kotlin's final `System.identityHashCode` key (two instances of one class)
/// is replaced by the position in `parsers`: of equal candidates the first one wins, which is also
/// what Kotlin's `maxWithOrNull` returns among elements that compare equal.
public func selectParser(
    _ parsers: [any BookParser],
    fileName: String,
    mimeType: String,
    header: Data
) -> (any BookParser)? {
    var best: (parser: any BookParser, typeName: String)?
    for parser in parsers where parser.canParse(fileName: fileName, mimeType: mimeType, header: header) {
        let typeName = String(reflecting: type(of: parser))
        guard let current = best else {
            best = (parser, typeName)
            continue
        }
        if parser.priority > current.parser.priority
            || (parser.priority == current.parser.priority && typeName > current.typeName) {
            best = (parser, typeName)
        }
    }
    return best?.parser
}
