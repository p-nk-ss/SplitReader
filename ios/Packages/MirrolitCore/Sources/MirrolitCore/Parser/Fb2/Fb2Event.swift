import Foundation

/// A namespace-agnostic FB2 XML event. The adapter resolves `href` (any *href attr, '#' stripped), `id`
/// and `label` (the name attr) so the builder stays free of parser/attribute concerns.
///
/// Equality is exact (scalar by scalar), as Kotlin's data-class `equals`.
enum Fb2Event: Equatable, Sendable {
    case start(name: String, href: String? = nil, id: String? = nil, label: String? = nil)
    case text(String)
    case end(name: String)

    static func == (lhs: Fb2Event, rhs: Fb2Event) -> Bool {
        func same(_ a: String?, _ b: String?) -> Bool {
            switch (a, b) {
            case (nil, nil): return true
            case let (a?, b?): return scalarsEqual(a, b)
            default: return false
            }
        }
        switch (lhs, rhs) {
        case let (.start(n1, h1, i1, l1), .start(n2, h2, i2, l2)): return scalarsEqual(n1, n2) && same(h1, h2) && same(i1, i2) && same(l1, l2)
        case let (.text(t1), .text(t2)): return scalarsEqual(t1, t2)
        case let (.end(n1), .end(n2)): return scalarsEqual(n1, n2)
        default: return false
        }
    }
}
