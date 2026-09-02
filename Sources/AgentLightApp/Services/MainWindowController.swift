import AppKit
import SwiftUI

@MainActor
final class MainWindowController: NSWindowController {
    private static let frameName = NSWindow.FrameAutosaveName("NuphyMicro.MainWindow.v1")

    init(rootView: @escaping () -> AnyView) {
        let window = NSWindow(
            contentRect: NSRect(x: 0, y: 0, width: 1080, height: 720),
            styleMask: [.titled, .closable, .miniaturizable, .resizable, .fullSizeContentView],
            backing: .buffered,
            defer: false
        )
        window.title = "Nuphy Micro"
        window.titleVisibility = .hidden
        window.titlebarAppearsTransparent = true
        window.toolbarStyle = .unified
        // SwiftUI drag-and-drop begins inside the content view. Allowing the
        // window to move from any background point steals that gesture before
        // draggable assignment/source tokens can take ownership of it.
        window.isMovableByWindowBackground = false
        window.isReleasedWhenClosed = false
        window.backgroundColor = NSColor(
            srgbRed: 251.0 / 255.0,
            green: 251.0 / 255.0,
            blue: 251.0 / 255.0,
            alpha: 1
        )
        window.contentViewController = NSHostingController(rootView: rootView())
        window.setContentSize(NSSize(width: 1080, height: 720))
        window.minSize = NSSize(width: 820, height: 560)

        super.init(window: window)
        shouldCascadeWindows = false

        let restoredFrame = window.setFrameUsingName(Self.frameName, force: true)
        _ = window.setFrameAutosaveName(Self.frameName)
        if !restoredFrame {
            window.center()
        }
    }

    @available(*, unavailable)
    required init?(coder: NSCoder) {
        fatalError("init(coder:) has not been implemented")
    }

    func present() {
        guard let window else { return }
        NSApp.activate(ignoringOtherApps: true)
        if window.isMiniaturized {
            window.deminiaturize(nil)
        }
        showWindow(nil)
        window.makeKeyAndOrderFront(nil)
    }
}
