import SwiftUI

@main
struct MemoryAtlasApp: App {
    @State private var vault = Vault()

    var body: some Scene {
        WindowGroup {
            RootView()
                .environment(vault)
                .task { await vault.open() }
        }
    }
}
