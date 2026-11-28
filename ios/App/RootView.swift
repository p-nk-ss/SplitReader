import SwiftUI

struct RootView: View {
    var body: some View {
        NavigationStack {
            VStack(spacing: 24) {
                Text("Mirrolit")
                #if DEBUG
                NavigationLink("Bergamot probe") { BergamotProbeView() }
                #endif
            }
        }
    }
}
