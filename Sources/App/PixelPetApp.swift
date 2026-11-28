import AppKit
import SwiftUI

@main
struct PixelPetApp: App {
    var body: some Scene {
        MenuBarExtra("PixelPet", systemImage: "pawprint") {
            Button("Quit PixelPet") {
                NSApplication.shared.terminate(nil)
            }
            .keyboardShortcut("q")
        }
    }
}
