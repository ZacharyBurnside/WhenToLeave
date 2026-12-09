import SwiftUI

@main
struct WhenToLeaveApp: App {
    @StateObject private var store = PlaceStore()
    @StateObject private var location = LocationProvider()

    var body: some Scene {
        WindowGroup {
            SearchView()
                .environmentObject(store)
                .environmentObject(location)
                .onAppear { location.start() }
        }
    }
}
