import Foundation
import Testing
@testable import MirrolitCore
import MirrolitCoreTestSupport

/// A port of `AddBookToLibraryUseCaseTest.kt`. Guards the free-tier chokepoint: the single place
/// that decides whether a book may be added. The rules under test:
///  - premium bypasses the limit entirely,
///  - re-opening a book already in the library is never "new" (upsert), even at the limit,
///  - otherwise the library must be strictly below `FREE_BOOK_LIMIT`.
@Suite struct AddBookToLibraryUseCaseTests {
    private let limit = AddBookToLibraryUseCase.FREE_BOOK_LIMIT

    /// A library of `count` books; `existing` are among them.
    private func library(count: Int, existing: [String] = []) -> FakeBookLibraryRepository {
        let library = FakeBookLibraryRepository()
        existing.forEach { library.put($0) }
        for i in existing.count..<max(count, existing.count) { library.put("/other\(i).epub") }
        return library
    }

    private func book(_ path: String) -> Book {
        Book(title: "T", author: "A", chapters: [], filePath: path)
    }

    private func useCase(_ library: FakeBookLibraryRepository, premium: Bool) -> AddBookToLibraryUseCase {
        AddBookToLibraryUseCase(library: library, entitlement: FakeEntitlement(premium: premium))
    }

    @Test("the free tier holds three books")
    func limitIsThree() {
        #expect(AddBookToLibraryUseCase.FREE_BOOK_LIMIT == 3)
    }

    // MARK: - canAddNew

    @Test("free user under the limit can add a new book")
    func underLimitCanAdd() async throws {
        #expect(try await useCase(library(count: limit - 1), premium: false).canAddNew("/new.epub"))
    }

    @Test("free user at the limit cannot add a new book")
    func atLimitCannotAdd() async throws {
        #expect(try await !useCase(library(count: limit), premium: false).canAddNew("/new.epub"))
    }

    @Test("free user at the limit can still re-open a book already in the library")
    func atLimitReopens() async throws {
        let uc = useCase(library(count: limit, existing: ["/owned.epub"]), premium: false)
        #expect(try await uc.canAddNew("/owned.epub"))
    }

    @Test("premium user at the limit can add a new book")
    func premiumAtLimit() async throws {
        #expect(try await useCase(library(count: limit + 5), premium: true).canAddNew("/new.epub"))
    }

    @Test("free user at the limit with unknown uri cannot add")
    func atLimitUnknownUri() async throws {
        // uri == nil means identity isn't known yet: falls back to the count check.
        #expect(try await !useCase(library(count: limit), premium: false).canAddNew(nil))
    }

    @Test("free user under the limit with unknown uri can add")
    func underLimitUnknownUri() async throws {
        #expect(try await useCase(library(count: limit - 1), premium: false).canAddNew(nil))
    }

    // MARK: - add

    @Test("add saves and returns Added when under the limit")
    func addUnderLimit() async throws {
        let library = library(count: 0)
        let result = try await useCase(library, premium: false).add(book("/a.epub"))
        #expect(result == .added)
        #expect(library.books.map(\.uri) == ["/a.epub"])
    }

    @Test("add returns LimitReached and does not save when free user is at the limit")
    func addAtLimit() async throws {
        let library = library(count: limit)
        let before = library.books
        let result = try await useCase(library, premium: false).add(book("/blocked.epub"))
        #expect(result == .limitReached)
        #expect(library.books == before, "must not persist when blocked")
    }

    @Test("add re-opens an owned book at the limit without counting as new")
    func addReopensAtLimit() async throws {
        let library = library(count: limit, existing: ["/owned.epub"])
        let result = try await useCase(library, premium: false).add(book("/owned.epub"))
        #expect(result == .added)
        #expect(library.books.count == limit) // upsert: count unchanged
    }

    @Test("add lets a premium user exceed the limit")
    func premiumExceeds() async throws {
        let library = library(count: limit)
        let result = try await useCase(library, premium: true).add(book("/extra.epub"))
        #expect(result == .added)
        #expect(library.books.count == limit + 1)
    }

    // MARK: - iOS: the actor is SameBook's mutex

    @Test("two adds at once with one free slot add one book")
    func concurrentAddsShareTheLastSlot() async throws {
        let library = library(count: limit - 1)
        let gate = Gate()
        let calls = CallLog()
        library.beforeCount = {
            calls.add("count")
            if calls.entries.count == 1 { await gate.wait() }
        }
        let uc = useCase(library, premium: false)
        let first = Task { try await uc.add(book("/a.epub")) }
        await eventually { gate.reached }
        let second = Task { try await uc.add(book("/b.epub")) }
        // Without the mutex the second add counts the books (still limit - 1) while the first waits.
        // No signal: the waiter queues in the library's lock from another executor (the use case's
        // lock() hops off its actor) and the lock reports no waiter count (a production seam not added here).
        await settle(.milliseconds(50))
        gate.open()
        let results = [try await first.value, try await second.value]
        #expect(results == [.added, .limitReached])
        #expect(library.books.count == limit)
    }
}
