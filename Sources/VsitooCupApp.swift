import SwiftUI

@main
struct VsitooCupApp: App {
    @StateObject private var cup = CupManager()
    @StateObject private var presets = PresetStore()

    var body: some Scene {
        WindowGroup {
            ContentView()
                .environmentObject(cup)
                .environmentObject(presets)
        }
    }
}
