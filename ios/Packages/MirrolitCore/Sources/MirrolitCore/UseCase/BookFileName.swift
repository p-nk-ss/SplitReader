import Foundation

/// The extension of an imported book's owned copy (`books/<key>.<ext>`): the longest of
/// `supported` (the parsers' `supportedExtensions`) that `name` ends with after a dot, ignoring
/// case, lower-cased; `"bin"` when there is none. Nothing else of the display name -- which may be
/// 300 characters long, hold a `/` or an emoji -- reaches the stored name.
public func storedExtension(forDisplayName name: String, supported: [String]) -> String {
    supported
        .filter { name.kotlinHasSuffixIgnoringCase(".\($0)") }
        .max { $0.unicodeScalars.count < $1.unicodeScalars.count }?
        .kotlinLowercased() ?? "bin"
}
