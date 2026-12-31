import UniformTypeIdentifiers

/// The content types of the book files, for the file picker.
///
/// Files matches a file by its content type, never by its name, and the type of an extension is
/// whichever an installed app or the system declared for it. So every type known for an extension is
/// asked for, not only the app's own declarations (`project.yml`): a book whose extension another app
/// has claimed stays selectable.
enum BookFileTypes {
    /// The types of files with these `extensions` (without the dot). Of a compound one the last part
    /// counts, as for the system: `fb2.zip` is any zip, `fb2.xml` any XML.
    static func types(for extensions: [String]) -> [UTType] {
        var types: Set<UTType> = []
        for name in extensions {
            guard let tag = name.split(separator: ".").last else { continue }
            // Without a conformance: also a type its app has not declared as data. With `.data`: when
            // nobody has declared the extension, the made-up (dynamic) type a file of that name gets;
            // the one made up without a conformance is another type and matches no file.
            for supertype in [nil, UTType.data] {
                types.formUnion(UTType.types(tag: String(tag), tagClass: .filenameExtension, conformingTo: supertype))
            }
        }
        return Array(types)
    }
}
