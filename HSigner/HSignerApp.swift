import SwiftUI

@main
struct HSignerApp: App {
    @StateObject private var store = AppStore()

    var body: some Scene {
        WindowGroup {
            ContentView()
                .environmentObject(store)
                .onOpenURL { url in
                    store.handleIncoming(url)
                }
        }
    }
}
