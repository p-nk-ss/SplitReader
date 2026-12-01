import GRDB

/// The database schema: Room v6's six tables, so the iOS database has the Android app's shape.
///
/// The statements are the `createSql` strings of
/// `app/schemas/com.example.splitreader.data.local.AppDatabase/6.json` with `${TABLE_NAME}`
/// substituted, copied, not rewritten (`SchemaTests` compares the result with that JSON). Room's own
/// `room_master_table` is not created.
enum Schema {
    static func migrator() -> DatabaseMigrator {
        var migrator = DatabaseMigrator()
        migrator.registerMigration("v6") { db in
            try db.execute(sql: """
                CREATE TABLE IF NOT EXISTS `translation_cache` (`id` TEXT NOT NULL, `originalText` TEXT NOT NULL, `translatedText` TEXT NOT NULL, `targetLanguage` TEXT NOT NULL, `timestamp` INTEGER NOT NULL, PRIMARY KEY(`id`))
                """)
            try db.execute(sql: """
                CREATE TABLE IF NOT EXISTS `books` (`uri` TEXT NOT NULL, `title` TEXT NOT NULL, `author` TEXT NOT NULL, `coverPath` TEXT, `lastOpenedAt` INTEGER NOT NULL, `chapterCount` INTEGER NOT NULL, `synopsis` TEXT, `removedAt` INTEGER, `contentKey` TEXT, PRIMARY KEY(`uri`))
                """)
            try db.execute(sql: """
                CREATE TABLE IF NOT EXISTS `bookmarks` (`id` INTEGER PRIMARY KEY AUTOINCREMENT NOT NULL, `bookUri` TEXT NOT NULL, `chapterIndex` INTEGER NOT NULL, `paragraphIndex` INTEGER NOT NULL, `label` TEXT, `createdAt` INTEGER NOT NULL, FOREIGN KEY(`bookUri`) REFERENCES `books`(`uri`) ON UPDATE NO ACTION ON DELETE CASCADE )
                """)
            try db.execute(sql: """
                CREATE INDEX IF NOT EXISTS `index_bookmarks_bookUri` ON `bookmarks` (`bookUri`)
                """)
            try db.execute(sql: """
                CREATE TABLE IF NOT EXISTS `notes` (`bookUri` TEXT NOT NULL, `chapterIndex` INTEGER NOT NULL, `paragraphIndex` INTEGER NOT NULL, `body` TEXT NOT NULL, `isHighlight` INTEGER NOT NULL, `createdAt` INTEGER NOT NULL, `updatedAt` INTEGER NOT NULL, PRIMARY KEY(`bookUri`, `chapterIndex`, `paragraphIndex`), FOREIGN KEY(`bookUri`) REFERENCES `books`(`uri`) ON UPDATE NO ACTION ON DELETE CASCADE )
                """)
            try db.execute(sql: """
                CREATE INDEX IF NOT EXISTS `index_notes_bookUri` ON `notes` (`bookUri`)
                """)
            try db.execute(sql: """
                CREATE TABLE IF NOT EXISTS `saved_words` (`id` INTEGER PRIMARY KEY AUTOINCREMENT NOT NULL, `word` TEXT NOT NULL, `partOfSpeech` TEXT, `sourceLang` TEXT NOT NULL, `targetLang` TEXT NOT NULL, `translation` TEXT NOT NULL, `bookUri` TEXT, `bookTitle` TEXT NOT NULL, `chapterIndex` INTEGER NOT NULL, `paragraphIndex` INTEGER NOT NULL, `contextSnippet` TEXT NOT NULL, `note` TEXT, `savedAt` INTEGER NOT NULL, FOREIGN KEY(`bookUri`) REFERENCES `books`(`uri`) ON UPDATE NO ACTION ON DELETE SET NULL )
                """)
            try db.execute(sql: """
                CREATE INDEX IF NOT EXISTS `index_saved_words_bookUri` ON `saved_words` (`bookUri`)
                """)
            try db.execute(sql: """
                CREATE INDEX IF NOT EXISTS `index_saved_words_sourceLang` ON `saved_words` (`sourceLang`)
                """)
            try db.execute(sql: """
                CREATE TABLE IF NOT EXISTS `reading_sessions` (`id` INTEGER PRIMARY KEY AUTOINCREMENT NOT NULL, `bookUri` TEXT, `bookTitle` TEXT NOT NULL, `sourceLang` TEXT NOT NULL, `startedAt` INTEGER NOT NULL, `endedAt` INTEGER NOT NULL, `durationSeconds` INTEGER NOT NULL, `paragraphsRead` INTEGER NOT NULL, FOREIGN KEY(`bookUri`) REFERENCES `books`(`uri`) ON UPDATE NO ACTION ON DELETE SET NULL )
                """)
            try db.execute(sql: """
                CREATE INDEX IF NOT EXISTS `index_reading_sessions_startedAt` ON `reading_sessions` (`startedAt`)
                """)
            try db.execute(sql: """
                CREATE INDEX IF NOT EXISTS `index_reading_sessions_bookUri` ON `reading_sessions` (`bookUri`)
                """)
        }
        return migrator
    }
}
