import AppKit
import SwiftUI

@main
struct DeskPetApp: App {
    @NSApplicationDelegateAdaptor(AppDelegate.self) private var delegate
    @Bindable private var model = AppModel.shared

    var body: some Scene {
        MenuBarExtra {
            Button(model.isVisible ? "Hide Pet" : "Show Pet") { model.toggleVisible() }
                .keyboardShortcut("p", modifiers: [.control, .option])
            Toggle("Show Controls", isOn: $model.isExpanded)
            PetPicker(model: model)
            Picker("Size", selection: $model.size) {
                ForEach(PetSize.allCases) { Text($0.label).tag($0) }
            }
            Toggle("Chime When It Needs Me", isOn: $model.chime)
            Divider()
            Button("Open Sprite Folder") { model.openSpriteFolder() }
            Button("Quit Desk Pet") { NSApp.terminate(nil) }
        } label: {
            Image(systemName: model.store.overallMood.needsYou ? "pawprint.fill" : "pawprint")
                .accessibilityLabel("Desk Pet")
        }
    }
}

final class AppDelegate: NSObject, NSApplicationDelegate {
    func applicationDidFinishLaunching(_ notification: Notification) {
        MainActor.assumeIsolated { AppModel.shared.start() }
    }
}
