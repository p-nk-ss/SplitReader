import Foundation

/// Plural.kt: `singular` when count == 1, else `singular` + "s" ("1 day", "0 days", "2 days"). English only.
public func plural(_ count: Int, _ singular: String) -> String {
    count == 1 ? singular : singular + "s"
}
