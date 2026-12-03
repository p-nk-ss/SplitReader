import MirrolitCore
import SwiftUI

extension View {
    /// "Library is full" (`LibraryLimitDialog.kt`): shown when a free-tier import would go past
    /// `FREE_BOOK_LIMIT`. The Upgrade button arrives with the purchase (Phase 5).
    func libraryLimitAlert(isPresented: Binding<Bool>) -> some View {
        alert("Library is full", isPresented: isPresented) {
            Button("Got it", role: .cancel) {}
        } message: {
            Text("The free version holds up to \(AddBookToLibraryUseCase.FREE_BOOK_LIMIT) books. Delete one to make room — or upgrade for an unlimited library.")
        }
    }
}
