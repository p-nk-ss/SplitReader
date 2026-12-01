import Foundation
import GRDB
import Testing
@testable import MirrolitData

/// The parts of Room's exported schema (`app/schemas/…/6.json`) the tests compare against.
private struct RoomSchema: Decodable {
    struct Database: Decodable { let version: Int; let entities: [Entity] }
    struct Entity: Decodable {
        let tableName: String
        let fields: [Field]
        let primaryKey: PrimaryKey
        let indices: [Index]?
        let foreignKeys: [ForeignKey]?
    }
    struct Field: Decodable { let columnName: String; let affinity: String; let notNull: Bool? }
    struct PrimaryKey: Decodable { let autoGenerate: Bool; let columnNames: [String] }
    struct ForeignKey: Decodable {
        let table: String
        let onDelete: String
        let onUpdate: String
        let columns: [String]
        let referencedColumns: [String]
    }
    struct Index: Decodable { let name: String; let unique: Bool; let columnNames: [String] }

    let database: Database

    static func load() throws -> RoomSchema {
        let url = repoRoot.appendingPathComponent("app/schemas/com.example.splitreader.data.local.AppDatabase/6.json")
        return try JSONDecoder().decode(RoomSchema.self, from: Data(contentsOf: url))
    }
}

/// One column as `PRAGMA table_info` reports it.
private struct Column: Equatable, CustomStringConvertible {
    let name: String
    let type: String
    let notNull: Bool
    /// 1-based position in the primary key, 0 when not part of it.
    let primaryKeyPosition: Int

    var description: String { "\(name) \(type)\(notNull ? " NOT NULL" : "") pk=\(primaryKeyPosition)" }
}

/// One index as `PRAGMA index_list` / `index_info` report it.
private struct IndexShape: Equatable, CustomStringConvertible {
    let name: String
    let unique: Bool
    let columns: [String]

    var description: String { "\(name)\(unique ? " UNIQUE" : "")(\(columns.joined(separator: ",")))" }
}

/// One foreign-key column as `PRAGMA foreign_key_list` reports it.
private struct ForeignKeyShape: Equatable, Comparable, CustomStringConvertible {
    let from: String
    let table: String
    let to: String
    let onUpdate: String
    let onDelete: String

    var description: String { "\(from) -> \(table)(\(to)) ON UPDATE \(onUpdate) ON DELETE \(onDelete)" }
    static func < (a: Self, b: Self) -> Bool { a.description < b.description }
}

struct SchemaTests {
    @Test func theTablesAndColumnsAreRoomV6s() throws {
        let room = try RoomSchema.load()
        #expect(room.database.version == 6)
        let db = try AppDatabase.inMemory()

        let tables = try db.writer.read { db in
            try String.fetchAll(db, sql: """
                SELECT name FROM sqlite_master
                WHERE type = 'table' AND name NOT LIKE 'sqlite_%' AND name != 'grdb_migrations'
                ORDER BY name
                """)
        }
        #expect(tables == room.database.entities.map(\.tableName).sorted())

        for entity in room.database.entities {
            let expected = entity.fields.map { field in
                Column(
                    name: field.columnName,
                    type: field.affinity,
                    notNull: field.notNull ?? false,
                    primaryKeyPosition: (entity.primaryKey.columnNames.firstIndex(of: field.columnName)).map { $0 + 1 } ?? 0
                )
            }
            let actual = try db.writer.read { db in
                try Row.fetchAll(db, sql: "PRAGMA table_info(\(entity.tableName.quotedDatabaseIdentifier))").map { row in
                    Column(name: row["name"], type: row["type"], notNull: row["notnull"] == 1, primaryKeyPosition: row["pk"])
                }
            }
            #expect(actual == expected, "\(entity.tableName)")
        }
    }

    @Test func theIndicesAreRoomV6s() throws {
        let room = try RoomSchema.load()
        let db = try AppDatabase.inMemory()

        for entity in room.database.entities {
            let expected = (entity.indices ?? [])
                .map { IndexShape(name: $0.name, unique: $0.unique, columns: $0.columnNames) }
                .sorted { $0.name < $1.name }
            let actual = try db.writer.read { db in
                // origin 'c' = made by CREATE INDEX (not the automatic primary-key / unique indices).
                try Row.fetchAll(db, sql: "PRAGMA index_list(\(entity.tableName.quotedDatabaseIdentifier))")
                    .filter { ($0["origin"] as String) == "c" }
                    .map { row -> IndexShape in
                        let name: String = row["name"]
                        let columns = try String.fetchAll(
                            db, sql: "SELECT name FROM pragma_index_info(?) ORDER BY seqno", arguments: [name])
                        return IndexShape(name: name, unique: row["unique"] == 1, columns: columns)
                    }
                    .sorted { $0.name < $1.name }
            }
            #expect(actual == expected, "\(entity.tableName)")
        }
    }

    @Test func deletingABookCascadesBookmarksAndNotesAndDetachesWordsAndSessions() throws {
        let db = try AppDatabase.inMemory()
        try db.writer.write { db in
            for uri in ["a", "b"] {
                try db.execute(sql: """
                    INSERT INTO books (uri, title, author, lastOpenedAt, chapterCount) VALUES (?, 'T', 'A', 1, 1)
                    """, arguments: [uri])
                try db.execute(sql: """
                    INSERT INTO bookmarks (bookUri, chapterIndex, paragraphIndex, createdAt) VALUES (?, 0, 0, 1)
                    """, arguments: [uri])
                try db.execute(sql: """
                    INSERT INTO notes (bookUri, chapterIndex, paragraphIndex, body, isHighlight, createdAt, updatedAt)
                    VALUES (?, 0, 0, 'n', 0, 1, 1)
                    """, arguments: [uri])
                try db.execute(sql: """
                    INSERT INTO saved_words (word, sourceLang, targetLang, translation, bookUri, bookTitle,
                        chapterIndex, paragraphIndex, contextSnippet, savedAt)
                    VALUES ('w', 'en', 'de', 't', ?, 'T', 0, 0, 'c', 1)
                    """, arguments: [uri])
                try db.execute(sql: """
                    INSERT INTO reading_sessions (bookUri, bookTitle, sourceLang, startedAt, endedAt,
                        durationSeconds, paragraphsRead)
                    VALUES (?, 'T', 'en', 1, 2, 1, 1)
                    """, arguments: [uri])
            }
            try db.execute(sql: "DELETE FROM books WHERE uri = 'a'")
        }

        func count(_ sql: String) throws -> Int {
            try db.writer.read { db in try Int.fetchOne(db, sql: sql) ?? -1 }
        }
        #expect(try count("SELECT COUNT(*) FROM books") == 1)
        #expect(try count("SELECT COUNT(*) FROM bookmarks WHERE bookUri = 'a'") == 0)
        #expect(try count("SELECT COUNT(*) FROM bookmarks WHERE bookUri = 'b'") == 1)
        #expect(try count("SELECT COUNT(*) FROM notes WHERE bookUri = 'a'") == 0)
        #expect(try count("SELECT COUNT(*) FROM notes WHERE bookUri = 'b'") == 1)
        #expect(try count("SELECT COUNT(*) FROM saved_words") == 2)
        #expect(try count("SELECT COUNT(*) FROM saved_words WHERE bookUri IS NULL") == 1)
        #expect(try count("SELECT COUNT(*) FROM reading_sessions") == 2)
        #expect(try count("SELECT COUNT(*) FROM reading_sessions WHERE bookUri IS NULL") == 1)
    }

    @Test func theAutoincrementKeysAreRoomV6s() throws {
        let room = try RoomSchema.load()
        let db = try AppDatabase.inMemory()

        for entity in room.database.entities {
            let sql = try db.writer.read { db in
                try String.fetchOne(
                    db, sql: "SELECT sql FROM sqlite_master WHERE type = 'table' AND name = ?",
                    arguments: [entity.tableName])
            }
            #expect(sql?.contains("AUTOINCREMENT") == entity.primaryKey.autoGenerate, "\(entity.tableName)")
        }
    }

    @Test func theForeignKeysAreRoomV6s() throws {
        let room = try RoomSchema.load()
        let db = try AppDatabase.inMemory()

        for entity in room.database.entities {
            let expected = (entity.foreignKeys ?? []).flatMap { key in
                zip(key.columns, key.referencedColumns).map { from, to in
                    ForeignKeyShape(from: from, table: key.table, to: to, onUpdate: key.onUpdate, onDelete: key.onDelete)
                }
            }.sorted()
            let actual = try db.writer.read { db in
                try Row.fetchAll(db, sql: "PRAGMA foreign_key_list(\(entity.tableName.quotedDatabaseIdentifier))").map { row in
                    ForeignKeyShape(
                        from: row["from"], table: row["table"], to: row["to"],
                        onUpdate: row["on_update"], onDelete: row["on_delete"])
                }
            }.sorted()
            #expect(actual == expected, "\(entity.tableName)")
        }
    }

    @Test func foreignKeysAreEnforced() throws {
        let db = try AppDatabase.inMemory()
        let error = #expect(throws: DatabaseError.self) {
            try db.writer.write { db in
                try db.execute(sql: """
                    INSERT INTO bookmarks (bookUri, chapterIndex, paragraphIndex, createdAt) VALUES ('unknown', 0, 0, 1)
                    """)
            }
        }
        #expect(error?.extendedResultCode == .SQLITE_CONSTRAINT_FOREIGNKEY)
        let count = try db.writer.read { db in try Int.fetchOne(db, sql: "SELECT COUNT(*) FROM bookmarks") }
        #expect(count == 0)
    }

    @Test func openingTwiceKeepsTheData() throws {
        try withTempDir { dir in
            // A folder that does not exist yet: opening creates it.
            let path = dir.appendingPathComponent("db/mirrolit.sqlite")
            do {
                let first = try AppDatabase(path: path)
                try first.writer.write { db in
                    try db.execute(sql: """
                        INSERT INTO books (uri, title, author, lastOpenedAt, chapterCount) VALUES ('a', 'T', 'A', 1, 1)
                        """)
                }
            }
            let second = try AppDatabase(path: path)
            let titles = try second.writer.read { db in try String.fetchAll(db, sql: "SELECT title FROM books") }
            #expect(titles == ["T"])
        }
    }
}
