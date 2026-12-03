#if DEBUG
import Foundation
import Testing
@testable import Mirrolit

/// The debug builds' launch arguments (the UI smoke test's and the screenshots' way in).
struct DebugLaunchTests {
    @Test("no arguments: nothing erased, nothing imported")
    func none() {
        let launch = DebugLaunch(arguments: ["/path/Mirrolit"])
        #expect(!launch.freshData)
        #expect(launch.imports.isEmpty)
    }

    @Test("-debugImport takes comma-separated paths, -debugFreshData stands alone")
    func both() {
        let launch = DebugLaunch(arguments: [
            "/path/Mirrolit", "-debugFreshData", "-debugImport", "/books/a book.epub,/books/b.fb2",
        ])
        #expect(launch.freshData)
        #expect(launch.imports == [URL(fileURLWithPath: "/books/a book.epub"), URL(fileURLWithPath: "/books/b.fb2")])
    }

    @Test("-debugImport without a value imports nothing")
    func importWithoutValue() {
        #expect(DebugLaunch(arguments: ["/path/Mirrolit", "-debugImport"]).imports.isEmpty)
        #expect(DebugLaunch(arguments: ["/path/Mirrolit", "-debugImport", ""]).imports.isEmpty)
    }
}
#endif
