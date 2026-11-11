import AppKit
import SPCBankCore
import UniformTypeIdentifiers

final class AppDelegate: NSObject, NSApplicationDelegate {
    private let model = AppModel()
    private var mainController: MainWindowController?
    private var pickerController: SongPickerController?
    private var pendingBankURL: URL?
    private var inspectWindows: [InspectWindowController] = []
    private lazy var settingsController = SettingsWindowController(model: model)

    func applicationDidFinishLaunching(_ notification: Notification) {
        NSApp.mainMenu = makeMainMenu()

        let picker = SongPickerController(model: model)
        pickerController = picker
        let main = MainWindowController(model: model, picker: picker, showSettings: { [weak self] in self?.showSettings() })
        mainController = main
        main.showWindow(nil)
        NSApp.activate(ignoringOtherApps: true)
        if let pending = pendingBankURL {
            pendingBankURL = nil
            picker.openBankFromFinder(pending)
        }
    }

    func application(_ application: NSApplication, open urls: [URL]) {
        guard let bank = urls.first(where: { SPCFiles.isBank($0) }) else { return }
        guard let picker = pickerController else {
            pendingBankURL = bank
            return
        }
        NSApp.activate(ignoringOtherApps: true)
        picker.openBankFromFinder(bank)
    }

    func applicationWillTerminate(_ notification: Notification) {
        pickerController?.tearDown()
        model.playlist.tearDown()
    }

    func applicationShouldTerminateAfterLastWindowClosed(_ sender: NSApplication) -> Bool {
        true
    }

    private func makeMainMenu() -> NSMenu {
        let name = ProcessInfo.processInfo.processName
        let menu = NSMenu()
        let appItem = NSMenuItem()
        menu.addItem(appItem)
        let appMenu = NSMenu(title: name)
        let settings = NSMenuItem(title: "Settings…", action: #selector(showSettings), keyEquivalent: ",")
        settings.target = self
        appMenu.addItem(settings)
        appMenu.addItem(.separator())
        appMenu.addItem(withTitle: "Quit \(name)", action: #selector(NSApplication.terminate(_:)), keyEquivalent: "q")
        appItem.submenu = appMenu

        let fileItem = NSMenuItem()
        menu.addItem(fileItem)
        let fileMenu = NSMenu(title: "File")
        let open = NSMenuItem(title: "Open…", action: #selector(openFiles), keyEquivalent: "o")
        open.target = self
        fileMenu.addItem(open)
        let inspect = NSMenuItem(title: "Inspect SPC…", action: #selector(inspectSPC), keyEquivalent: "")
        inspect.target = self
        fileMenu.addItem(inspect)
        fileItem.submenu = fileMenu
        return menu
    }

    @objc private func showSettings() {
        settingsController.showWindow(nil)
    }

    @objc private func openFiles() {
        mainController?.openFiles()
    }

    @objc private func inspectSPC() {
        let panel = NSOpenPanel()
        panel.title = "Inspect SPC File"
        panel.message = "Choose one .spc file. The file is read only and is not changed."
        panel.allowsMultipleSelection = false
        panel.canChooseDirectories = false
        panel.allowedContentTypes = [UTType(filenameExtension: "spc") ?? .data]
        panel.directoryURL = model.defaultSPCFolder
        guard panel.runModal() == .OK, let url = panel.url else { return }
        do {
            let data = try Data(contentsOf: url)
            let lines = try SPCInspector.report(fileName: url.lastPathComponent, data: data)
            let window = InspectWindowController(fileName: url.lastPathComponent, lines: lines)
            inspectWindows.append(window)
            window.showWindow(nil)
        } catch {
            Alerts.showError(title: "The file could not be inspected", message: error.localizedDescription, in: mainController?.window)
        }
    }
}
