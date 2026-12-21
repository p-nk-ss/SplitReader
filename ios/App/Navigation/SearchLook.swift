import SwiftUI
import UIKit

/// How a screen's always-shown search field (`.navigationBarDrawer(displayMode: .always)`) presents
/// itself while focused.
@MainActor
enum SearchLook {
    /// On the iPad the title and the tab bar stay while the field is focused (`.avoidHidingContent`):
    /// with the system's default the iPad hid them, the content moved up, and the first tap on the
    /// Catalog's source tabs only ended the search. On the iPhone the system's standard look
    /// (`.automatic`). By idiom, not size class, and passed as a value, so the view keeps its identity.
    static var toolbarBehavior: SearchPresentationToolbarBehavior {
        UIDevice.current.userInterfaceIdiom == .pad ? .avoidHidingContent : .automatic
    }
}
