import AppKit
import Combine
import SwiftUI
import FP82Kit

/// A borderless window (the artwork draws its own title bar) that can still take key focus.
final class LauncherWindow: NSWindow {
    override var canBecomeKey: Bool { true }
    override var canBecomeMain: Bool { true }
}

@MainActor
final class AppDelegate: NSObject, NSApplicationDelegate, NSMenuDelegate {
    var window: LauncherWindow!
    var model: LauncherModel!
    var watch: AnyCancellable?

    func applicationDidFinishLaunching(_ notification: Notification) {
        Fonts.register()
        buildMenu()
        model = LauncherModel()
        window = LauncherWindow(contentRect: NSRect(x: 0, y: 0, width: 640, height: 420), styleMask: [.borderless, .miniaturizable], backing: .buffered, defer: false)
        window.title = "Futureport '82"
        window.hasShadow = true
        window.isReleasedWhenClosed = false
        window.contentView = NSHostingView(rootView: RootView(model: model))
        window.center()
        window.makeKeyAndOrderFront(nil)
        NSApp.activate(ignoringOtherApps: true)

        // Switch between the splash and the larger setup screen, keeping the window centered where it was.
        watch = model.$showSetup.removeDuplicates().dropFirst().sink { [weak self] show in
            guard let w = self?.window else { return }
            let size = show ? NSSize(width: 800, height: 600) : NSSize(width: 640, height: 420)
            let f = w.frame
            w.setFrame(NSRect(x: f.midX - size.width / 2, y: f.midY - size.height / 2, width: size.width, height: size.height), display: true)
        }
        // First bring the launcher itself up to date (it reopens if it did), then the game.
        Task {
            if let github = model.source as? GitHubSource,
               await SelfUpdater.run(github, status: { [model] in model?.setState($0, busy: true) }) {
                NSApp.terminate(nil)
                return
            }
            model.run(); model.loadReleases()
        }
    }

    func applicationShouldTerminateAfterLastWindowClosed(_ sender: NSApplication) -> Bool { true }

    func applicationWillTerminate(_ notification: Notification) { model?.cancel() }

    func buildMenu() {
        let main = NSMenu(), appItem = NSMenuItem()
        main.addItem(appItem)
        let appMenu = NSMenu()
        appMenu.addItem(withTitle: "Hide Futureport '82", action: #selector(NSApplication.hide(_:)), keyEquivalent: "h")
        appMenu.addItem(withTitle: "Minimize", action: #selector(NSWindow.performMiniaturize(_:)), keyEquivalent: "m")
        appMenu.addItem(.separator())
        appMenu.addItem(withTitle: "Quit Futureport '82", action: #selector(NSApplication.terminate(_:)), keyEquivalent: "q")
        appItem.submenu = appMenu
        // Game: show in Finder, move, uninstall (the same items as right-clicking the artwork).
        let gameItem = NSMenuItem(), gameMenu = NSMenu(title: "Game")
        gameMenu.autoenablesItems = false
        gameMenu.delegate = self
        gameItem.submenu = gameMenu
        main.addItem(gameItem)
        NSApp.mainMenu = main
    }

    func menuNeedsUpdate(_ menu: NSMenu) {
        menu.removeAllItems()
        model?.menuItems().forEach(menu.addItem)
    }
}

let app = NSApplication.shared
let delegate = MainActor.assumeIsolated { AppDelegate() }
app.delegate = delegate
app.setActivationPolicy(.regular)
app.run()
