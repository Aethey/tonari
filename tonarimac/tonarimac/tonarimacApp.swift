import AppKit
import SwiftUI

@MainActor
final class TonariAppDelegate: NSObject, NSApplicationDelegate {
    let model = CompanionModel()
    private lazy var studio = StudioWindowController(companion: model)

    func applicationDidFinishLaunching(_ notification: Notification) {
        DispatchQueue.main.async { [weak self] in self?.model.start() }
    }

    func openStudio() { studio.open() }
}

@main
struct TonariMacApp: App {
    @NSApplicationDelegateAdaptor(TonariAppDelegate.self) private var delegate

    var body: some Scene {
        MenuBarExtra("Tonari", systemImage: "dot.radiowaves.left.and.right") {
            ContentView(model: delegate.model, openStudio: delegate.openStudio)
        }
        .menuBarExtraStyle(.window)
    }
}
