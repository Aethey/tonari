import AppKit
import SwiftUI

@MainActor
final class StudioWindowController: NSWindowController, NSWindowDelegate {
    private let editor: StudioEditor
    private let profileSync: StudioProfileSync

    init(companion: CompanionModel) {
        let library = StudioLibrary()
        let editor = StudioEditor(library: library)
        let behaviors = StudioBehaviorEditor(library: library)
        self.editor = editor
        profileSync = StudioProfileSync(peripheral: companion.peripheral)
        let minimumContentSize = CGSize(width: 760, height: 550)
        let window = NSWindow(contentRect: CGRect(x: 0, y: 0, width: 1120, height: 700),
                              styleMask: [.titled, .closable, .miniaturizable, .resizable],
                              backing: .buffered, defer: false)
        super.init(window: window)
        window.title = "Tonari Studio"
        let workspace = StudioWorkspace(editor: editor, behaviors: behaviors, companion: companion,
                                        profileSync: profileSync)
            .frame(minWidth: minimumContentSize.width, minHeight: minimumContentSize.height)
        let hosting = NSHostingController(rootView: workspace)
        hosting.sizingOptions = .minSize
        window.contentViewController = hosting
        window.contentMinSize = minimumContentSize
        window.delegate = self
        window.isReleasedWhenClosed = false
        window.center()
    }

    @available(*, unavailable)
    required init?(coder: NSCoder) { fatalError("init(coder:) is unavailable") }

    func open() {
        if window?.isVisible != true { editor.reopenWindow() }
        showWindow(nil)
        window?.deminiaturize(nil)
        NSApp.activate()
        window?.makeKeyAndOrderFront(nil)
    }

    func windowWillClose(_ notification: Notification) {
        profileSync.cancel()
        editor.closeWindow()
    }
    func windowDidMiniaturize(_ notification: Notification) { editor.pause() }
}
