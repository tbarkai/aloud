import AppKit

@MainActor
final class AppDelegate: NSObject, NSApplicationDelegate {
    private let server = Server()
    private let settings = Settings()
    private lazy var reader = ReaderWindow(settings: settings)
    private lazy var settingsWindow = SettingsWindow(settings: settings)
    private var statusItem: NSStatusItem!
    private var playPauseItem: NSMenuItem!
    private var stopItem: NSMenuItem!

    func applicationDidFinishLaunching(_ notification: Notification) {
        // The "Read in Aloud" entry in the right-click menu is declared under NSServices in Info.plist.
        NSApp.servicesProvider = self
        NSUpdateDynamicServices()
        NSApp.mainMenu = makeMainMenu()
        setUpStatusItem()
        settings.onVoiceChange = { [weak self] voice in self?.reader.setVoice(voice) }
        reader.onPlaybackChange = { [weak self] playing, canPlay in
            self?.updatePlaybackItems(playing: playing, canPlay: canPlay)
        }
        reader.onShow = { [weak self] in self?.becomeRegularApp() }
        settings.showReaderHotKey.action = { [weak self] in self?.showReader() }
        settings.applyShortcut()

        NotificationCenter.default.addObserver(
            forName: NSWindow.willCloseNotification, object: nil, queue: .main
        ) { [weak self] note in
            let closing = note.object as? NSWindow
            MainActor.assumeIsolated { self?.updateActivationPolicy(closing: closing) }
        }

        // Start the server (and its model warm-up) now, so the first selection reads quickly.
        Task {
            if let endpoint = try? await server.ensureRunning() { await settings.loadVoices(from: endpoint) }
        }
    }

    func applicationWillTerminate(_ notification: Notification) {
        server.stop()
    }

    func applicationShouldHandleReopen(_ sender: NSApplication, hasVisibleWindows: Bool) -> Bool {
        if Date() < AppActivation.ownReopenUntil { return false }
        showReader()
        return false
    }

    // MARK: Services

    @objc func readSelection(
        _ pboard: NSPasteboard, userData: String?, error: AutoreleasingUnsafeMutablePointer<NSString?>
    ) {
        guard let text = pboard.string(forType: .string)?.trimmingCharacters(in: .whitespacesAndNewlines),
              !text.isEmpty
        else {
            error.pointee = "No text was selected." as NSString
            return
        }
        read(text, showWindow: settings.showReaderForSelections)
    }

    // Files dropped on the Dock icon, or opened with Open With, and aloud:// links.
    func application(_ application: NSApplication, open urls: [URL]) {
        guard let url = urls.first else { return }
        if url.scheme == "aloud" {
            readLink(url)
            return
        }
        var encoding = String.Encoding.utf8
        guard let text = (try? String(contentsOf: url, encoding: .utf8))
                ?? (try? String(contentsOf: url, usedEncoding: &encoding))
        else {
            NSAlert(error: CocoaError(.fileReadInapplicableStringEncoding, userInfo: [NSURLErrorKey: url]))
                .runModal()
            return
        }
        // Opened in Aloud on purpose, so it shows the reader whatever the setting.
        read(text, markdown: ["md", "markdown"].contains(url.pathExtension.lowercased()))
    }

    /// `aloud://read?text=…&reader=shown|hidden`, for other apps to send text
    /// and say whether the reader opens. Without `reader`, the setting decides.
    private func readLink(_ url: URL) {
        let query = URLComponents(url: url, resolvingAgainstBaseURL: false)?.queryItems ?? []
        let value = { name in query.first { $0.name == name }?.value }
        guard url.host == "read",
              let text = value("text")?.trimmingCharacters(in: .whitespacesAndNewlines), !text.isEmpty
        else {
            NSSound.beep()
            return
        }
        let showWindow: Bool
        switch value("reader") {
        case "shown": showWindow = true
        case "hidden": showWindow = false
        default: showWindow = settings.showReaderForSelections
        }
        read(text, showWindow: showWindow)
    }

    private func read(_ text: String, markdown: Bool = false, showWindow: Bool = true) {
        reader.read(text, markdown: markdown, showWindow: showWindow)
        Task {
            do {
                reader.serverReady(at: try await server.ensureRunning())
            } catch {
                // An error has nowhere else to appear, so it opens the reader.
                reader.showMessage(error.localizedDescription)
            }
        }
    }

    // MARK: Actions

    @objc func readClipboard() {
        guard let text = NSPasteboard.general.string(forType: .string)?
            .trimmingCharacters(in: .whitespacesAndNewlines), !text.isEmpty
        else {
            NSSound.beep()
            return
        }
        read(text)
    }

    @objc func clearReader() {
        reader.clear()
    }

    @objc func togglePlay() {
        reader.togglePlay()
    }

    @objc func stopReading() {
        reader.stop()
    }

    @objc func showReader() {
        reader.show()
        Task {
            if let endpoint = try? await server.ensureRunning() { reader.serverReady(at: endpoint) }
        }
    }

    @objc func showSettings() {
        becomeRegularApp()
        // It may have been changed in System Settings since.
        settings.refreshStartAtLogin()
        settings.refreshServiceShortcut()
        settingsWindow.show()
        Task {
            if let endpoint = try? await server.ensureRunning() { await settings.loadVoices(from: endpoint) }
        }
    }

    // MARK: Dock and app switcher

    // A menu bar app is hidden from ⌘-Tab and the Dock. While one of its
    // windows is open it becomes a regular app, so it can be switched to.
    private func becomeRegularApp() {
        if NSApp.activationPolicy() != .regular { NSApp.setActivationPolicy(.regular) }
    }

    private func updateActivationPolicy(closing: NSWindow?) {
        let readerOpen = reader.window !== closing && reader.isShown
        let settingsOpen = settingsWindow.window !== closing && settingsWindow.window.isVisible
        let open = readerOpen || settingsOpen
        if !open { NSApp.setActivationPolicy(.accessory) }
    }

    // MARK: Menus

    private func makeMainMenu() -> NSMenu {
        let main = NSMenu()

        let appMenu = NSMenu()
        appMenu.addItem(withTitle: "Settings…", action: #selector(showSettings), keyEquivalent: ",")
        appMenu.addItem(.separator())
        appMenu.addItem(withTitle: "Hide Aloud", action: #selector(NSApplication.hide), keyEquivalent: "h")
        appMenu.addItem(withTitle: "Quit Aloud", action: #selector(NSApplication.terminate), keyEquivalent: "q")
        main.addItem(submenu: appMenu, title: "Aloud")

        let edit = NSMenu(title: "Edit")
        edit.addItem(withTitle: "Copy", action: #selector(NSText.copy(_:)), keyEquivalent: "c")
        // ⌘V reads the clipboard: the reader has no text field to paste into.
        edit.addItem(withTitle: "Read Clipboard", action: #selector(readClipboard), keyEquivalent: "v").target = self
        edit.addItem(withTitle: "Select All", action: #selector(NSText.selectAll(_:)), keyEquivalent: "a")
        edit.addItem(.separator())
        edit.addItem(withTitle: "Clear", action: #selector(clearReader), keyEquivalent: "k").target = self
        main.addItem(submenu: edit, title: "Edit")

        let window = NSMenu(title: "Window")
        window.addItem(withTitle: "Close", action: #selector(NSWindow.performClose), keyEquivalent: "w")
        window.addItem(withTitle: "Minimize", action: #selector(NSWindow.performMiniaturize), keyEquivalent: "m")
        main.addItem(submenu: window, title: "Window")
        NSApp.windowsMenu = window

        return main
    }

    private func setUpStatusItem() {
        statusItem = NSStatusBar.system.statusItem(withLength: NSStatusItem.squareLength)
        setStatusIcon(playing: false)

        let menu = NSMenu()
        // The only playback controls there are while text is read with the reader closed.
        menu.autoenablesItems = false
        playPauseItem = menu.addItem(withTitle: "Play", action: #selector(togglePlay), keyEquivalent: "")
        stopItem = menu.addItem(withTitle: "Stop", action: #selector(stopReading), keyEquivalent: "")
        updatePlaybackItems(playing: false, canPlay: false)
        menu.addItem(.separator())
        menu.addItem(withTitle: "Read Clipboard", action: #selector(readClipboard), keyEquivalent: "")
        menu.addItem(withTitle: "Show Reader", action: #selector(showReader), keyEquivalent: "")
        menu.addItem(withTitle: "Settings…", action: #selector(showSettings), keyEquivalent: "")
        menu.addItem(.separator())
        menu.addItem(withTitle: "Quit Aloud", action: #selector(NSApplication.terminate), keyEquivalent: "")
        for item in menu.items where item.action != #selector(NSApplication.terminate) { item.target = self }
        statusItem.menu = menu
    }

    // Filled while reading, so speech with the reader closed, which any app can
    // start through an aloud:// link, visibly comes from Aloud.
    private func setStatusIcon(playing: Bool) {
        // The default status-item size draws the circle small; 16pt fills the menu bar height.
        statusItem.button?.image = NSImage(
            systemSymbolName: playing ? "waveform.circle.fill" : "waveform.circle",
            accessibilityDescription: playing ? "Aloud, reading" : "Aloud"
        )?.withSymbolConfiguration(.init(pointSize: 16, weight: .regular))
    }

    private func updatePlaybackItems(playing: Bool, canPlay: Bool) {
        setStatusIcon(playing: playing)
        playPauseItem.title = playing ? "Pause" : "Play"
        playPauseItem.isEnabled = canPlay
        stopItem.isEnabled = canPlay
    }
}

private extension NSMenu {
    func addItem(submenu: NSMenu, title: String) {
        let item = NSMenuItem(title: title, action: nil, keyEquivalent: "")
        item.submenu = submenu
        addItem(item)
    }
}

MainActor.assumeIsolated {
    let app = NSApplication.shared
    let delegate = AppDelegate()
    app.delegate = delegate
    app.setActivationPolicy(.accessory)
    app.run()
}
