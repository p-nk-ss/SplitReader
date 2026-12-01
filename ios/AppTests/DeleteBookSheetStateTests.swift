import Testing
@testable import Mirrolit

/// The delete confirmation keeps the reader's place, bookmarks and notes unless they tick "Also
/// delete my reading progress, bookmarks and notes" -- which starts unticked. A port of
/// `DeleteBookDialogTest.kt` on the sheet's state.
struct DeleteBookSheetStateTests {
    private let emma = BookItem(uri: "b1", title: "Emma", author: "Jane Austen", coverPath: nil, chapterCount: 3)

    @Test("the checkbox starts unticked and Delete keeps the reading data")
    func startsUnticked() throws {
        var sheet = DeleteBookSheetState()
        sheet.open(emma)

        let pending = try #require(sheet.pending)
        #expect(pending.message.contains("\"Emma\" will be removed from your library."))
        #expect(!pending.alsoReadingData)
        #expect(pending.message.contains("Your place, bookmarks and notes are kept in case you add it again."))

        #expect(sheet.confirm() == DeleteBookSheetState.Deletion(uri: "b1", alsoReadingData: false))
        #expect(sheet.pending == nil)
    }

    @Test("ticking the checkbox makes Delete take the reading data too")
    func tickingTakesTheData() {
        var sheet = DeleteBookSheetState()
        sheet.open(emma)

        sheet.pending?.alsoReadingData = true
        #expect(sheet.pending?.message.contains("Your place, bookmarks and notes will be deleted with it.") == true)

        #expect(sheet.confirm() == DeleteBookSheetState.Deletion(uri: "b1", alsoReadingData: true))
    }

    @Test("Cancel deletes nothing, and the next time the checkbox is unticked again")
    func cancelResets() {
        var sheet = DeleteBookSheetState()
        sheet.open(emma)
        sheet.pending?.alsoReadingData = true
        sheet.cancel()
        #expect(sheet.pending == nil)
        #expect(sheet.confirm() == nil)

        sheet.open(emma)
        #expect(sheet.pending?.alsoReadingData == false)
    }

    @Test("a toggle that lands after the sheet closed does not reopen it")
    func lateToggleKeepsItClosed() throws {
        var sheet = DeleteBookSheetState()
        sheet.open(emma)
        var late = try #require(sheet.pending)
        _ = sheet.confirm()

        late.alsoReadingData = true
        sheet.update(late)
        #expect(sheet.pending == nil)

        sheet.open(emma)
        sheet.update(late)
        #expect(sheet.pending?.alsoReadingData == true)
    }
}
