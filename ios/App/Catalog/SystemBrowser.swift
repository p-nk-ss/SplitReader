import UIKit

/// The system's browser, never a web view in the app: the page belongs to the reader's own session.
@MainActor
enum SystemBrowser {
    /// Opens `page` in the default browser; false when no app could open it.
    static func open(_ page: URL) async -> Bool {
        await UIApplication.shared.open(page)
    }
}
