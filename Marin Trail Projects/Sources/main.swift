import AppKit

final class AppDelegate: NSObject, NSApplicationDelegate {
    private var window: NSWindow!

    func applicationDidFinishLaunching(_ notification: Notification) {
        buildMenu()
        window = NSWindow(contentViewController: MapViewController())
        window.title = "Marin Trail Project"
        // Black (hard) trails need a light basemap to be readable, even in Dark Mode.
        window.appearance = NSAppearance(named: .aqua)
        window.styleMask = [.titled, .closable, .miniaturizable, .resizable]
        window.setContentSize(NSSize(width: 1280, height: 860))
        window.center()
        window.setFrameAutosaveName("MarinTrailMain")
        window.makeKeyAndOrderFront(nil)
        NSApp.activate(ignoringOtherApps: true)
        #if SELFTEST
        SelfTest(window: window).run()
        #endif
    }

    func applicationShouldTerminateAfterLastWindowClosed(_ sender: NSApplication) -> Bool { true }

    private func buildMenu() {
        let main = NSMenu()
        let appItem = NSMenuItem()
        main.addItem(appItem)
        let appMenu = NSMenu()
        appMenu.addItem(withTitle: "About Marin Trail Project", action: #selector(NSApplication.orderFrontStandardAboutPanel(_:)), keyEquivalent: "")
        appMenu.addItem(.separator())
        appMenu.addItem(withTitle: "Hide Marin Trail Project", action: #selector(NSApplication.hide(_:)), keyEquivalent: "h")
        appMenu.addItem(withTitle: "Quit Marin Trail Project", action: #selector(NSApplication.terminate(_:)), keyEquivalent: "q")
        appItem.submenu = appMenu

        let fileItem = NSMenuItem()
        main.addItem(fileItem)
        let fileMenu = NSMenu(title: "File")
        fileMenu.addItem(withTitle: "Save Route…", action: #selector(MapViewController.saveRoute(_:)), keyEquivalent: "s")
        let export = fileMenu.addItem(withTitle: "Export Route as GPX…", action: #selector(MapViewController.exportRoute(_:)), keyEquivalent: "e")
        export.keyEquivalentModifierMask = [.command, .shift]
        fileMenu.addItem(withTitle: "Show Saved Routes and Places in Finder", action: #selector(MapViewController.showPlannerFilesInFinder(_:)), keyEquivalent: "")
        fileMenu.addItem(.separator())
        fileMenu.addItem(withTitle: "Show Edited Trails in Finder", action: #selector(MapViewController.showEditsInFinder(_:)), keyEquivalent: "")
        fileMenu.addItem(withTitle: "Revert All Trail Edits…", action: #selector(MapViewController.revertAllEdits(_:)), keyEquivalent: "")
        fileItem.submenu = fileMenu

        let editItem = NSMenuItem()
        main.addItem(editItem)
        let editMenu = NSMenu(title: "Edit")
        editMenu.addItem(withTitle: "Undo Trail Edit", action: #selector(MapViewController.undoEdit(_:)), keyEquivalent: "z")
        editMenu.addItem(.separator())
        editMenu.addItem(withTitle: "Cut", action: #selector(NSText.cut(_:)), keyEquivalent: "x")
        editMenu.addItem(withTitle: "Copy", action: #selector(NSText.copy(_:)), keyEquivalent: "c")
        editMenu.addItem(withTitle: "Paste", action: #selector(NSText.paste(_:)), keyEquivalent: "v")
        editMenu.addItem(withTitle: "Select All", action: #selector(NSText.selectAll(_:)), keyEquivalent: "a")
        editMenu.addItem(.separator())
        editMenu.addItem(withTitle: "Edit Trails", action: #selector(MapViewController.toggleEditMode(_:)), keyEquivalent: "e")
        editMenu.addItem(withTitle: "Route Planner", action: #selector(MapViewController.toggleRoutePlanner(_:)), keyEquivalent: "r")
        editMenu.addItem(withTitle: "Reverse Route", action: #selector(MapViewController.reverseRoute(_:)), keyEquivalent: "")
        editMenu.addItem(withTitle: "Clear Route", action: #selector(MapViewController.clearRoute(_:)), keyEquivalent: "")
        editItem.submenu = editMenu

        let windowItem = NSMenuItem()
        main.addItem(windowItem)
        let windowMenu = NSMenu(title: "Window")
        windowMenu.addItem(withTitle: "Minimize", action: #selector(NSWindow.performMiniaturize(_:)), keyEquivalent: "m")
        windowMenu.addItem(withTitle: "Close", action: #selector(NSWindow.performClose(_:)), keyEquivalent: "w")
        windowItem.submenu = windowMenu
        NSApp.mainMenu = main
        NSApp.windowsMenu = windowMenu
    }
}

let app = NSApplication.shared
let delegate = AppDelegate()
app.delegate = delegate
app.setActivationPolicy(.regular)
app.run()
